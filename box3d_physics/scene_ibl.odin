package box3d_odin

// Image based light of the GPU scene, as the official samples' renderer has it (box3d/samples/gfx/ibl.c, shaders/ibl/*): the Preetham
// sky, its diffuse irradiance as nine spherical harmonics, the sky prefiltered with GGX for seven roughness levels, and the split sum BRDF
// table. The official renderer bakes the sky and the prefilter into a cube map on the GPU; the Karl2D layer has no cube maps and WebGL may
// not filter float textures, so here everything is baked once on the CPU (again when the sun or the turbidity changes) into one RGBA32F
// atlas that the shaders read with texel fetches (shaders/shapes.glsl `b3_ibl_*`):
//   rows 0 .. 127   the sky as octahedral maps, level k is (128 >> k) square at x = 256 - 2 * (128 >> k), prefiltered at roughness k / 6
//   row 128         the nine SH coefficients (x 0 .. 8), Funk-Hecke weights applied: E(N) = sum(c[i] * Y_i(N))
//   rows 129 .. 160 the BRDF table (32 x 32): x = n_dot_v, y = roughness, rg = scale and bias of F0
//   row 161         the shadow values of the frame (GPU_SHADOW_ROW), written by the drawers every frame, not by the bake
// The octahedral map is coarser than the official 256 texel cube faces: it matters only for a mirror (roughness under about 0.17), and
// the presets of the samples start at 0.30.

import "base:intrinsics"
import "core:math"

GPU_IBL_WIDTH :: 256
GPU_IBL_HEIGHT :: 162                    // the last row holds the per frame shadow values (scene_shadow.odin)
GPU_IBL_LEVELS :: 7                      // GFX_IBL_CUBE_MIPS
GPU_IBL_SIZE :: 128                      // level 0
GPU_IBL_SH_ROW :: 128
GPU_IBL_LUT_ROW :: 129
GPU_IBL_LUT_SIZE :: 32
GPU_IBL_SAMPLES :: 1024                  // NUM_SAMPLES of prefilter.glsl and brdf_lut.glsl
GPU_IBL_SH_SAMPLES_PER_FACE :: 32        // IBL_SH_SAMPLES_PER_FACE
GPU_TURBIDITY :: 2.2                     // InitRenderer
// SkySunFadeWeight of gfx/sky.c: the sky fades out between these sines of the sun's elevation
GPU_SKY_FADE_START_SIN :: 0.0349
GPU_SKY_FADE_END_SIN :: 0.0872
PREETHAM_LUMINANCE_SCALE :: 0.06

#assert(GPU_IBL_SIZE * 2 <= GPU_IBL_WIDTH && GPU_IBL_LUT_ROW + GPU_IBL_LUT_SIZE <= GPU_IBL_HEIGHT)

// The atlas the drawers upload: `version` grows with every bake, a drawer uploads when its copy is older
GpuIbl :: struct {
    version:   int,
    sun_dir:   Vec3,
    turbidity: f32,
}

gpu_ibl: GpuIbl
@(private="file")
gpu_ibl_pixels: [GPU_IBL_WIDTH * GPU_IBL_HEIGHT][4]f32

GpuIblPixels :: proc() -> [][4]f32 {
    return gpu_ibl_pixels[:]
}

// Bakes the atlas when the sun or the turbidity differ from the last bake (RebuildImageBasedLightingIfDirty)
GpuIblUpdate :: proc(sun_dir: Vec3, turbidity: f32) {
    if gpu_ibl.version > 0 && gpu_ibl.sun_dir == sun_dir && gpu_ibl.turbidity == turbidity { return }
    GpuIblBake(gpu_ibl_pixels[:], sun_dir, turbidity)
    gpu_ibl.sun_dir = sun_dir
    gpu_ibl.turbidity = turbidity
    gpu_ibl.version += 1
}

// SkySunFadeWeight: 1 above 5 degrees of elevation, 0 under 2
GpuSkyFade :: proc "contextless" (sun_dir: Vec3) -> f32 {
    t: f32 = clamp((sun_dir.y - GPU_SKY_FADE_START_SIN) / (GPU_SKY_FADE_END_SIN - GPU_SKY_FADE_START_SIN), 0, 1)
    return t * t * (3 - 2 * t)
}

// The whole atlas into `pixels` (GPU_IBL_WIDTH * GPU_IBL_HEIGHT, row 0 first)
GpuIblBake :: proc(pixels: [][4]f32, sun_dir: Vec3, turbidity: f32) {
    sky: SkyParams = {sun_dir = sun_dir, turbidity = turbidity, fade = GpuSkyFade(sun_dir)}
    gpuIblBakeWith(pixels, skyRadiance, &sky)
}

@(private="file")
SkyParams :: struct {
    sun_dir:   Vec3,
    turbidity: f32,
    fade:      f32,
}

@(private="file")
skyRadiance :: proc(dir: Vec3, data: rawptr) -> Vec3 {
    sky: ^SkyParams = (^SkyParams)(data)
    return PreethamSkyScaled(dir, sky.sun_dir, sky.turbidity, sky.fade)
}

// The bake over any radiance (the tests give a constant sky)
@(private)
gpuIblBakeWith :: proc(pixels: [][4]f32, radiance: proc(dir: Vec3, data: rawptr) -> Vec3, data: rawptr) {
    assert(len(pixels) >= GPU_IBL_WIDTH * GPU_IBL_HEIGHT)
    // level 0: the sky itself (sky_to_cube.glsl, the mirror level of the prefilter reads it straight)
    for y in 0 ..< GPU_IBL_SIZE {
        for x in 0 ..< GPU_IBL_SIZE {
            dir: Vec3 = OctaDecode({(f32(x) + 0.5) / GPU_IBL_SIZE, (f32(y) + 0.5) / GPU_IBL_SIZE})
            c: Vec3 = radiance(dir, data)
            pixels[y * GPU_IBL_WIDTH + x] = {c.x, c.y, c.z, 1}
        }
    }
    for level in 1 ..< GPU_IBL_LEVELS {
        iblPrefilterLevel(pixels, level, f32(level) / f32(GPU_IBL_LEVELS - 1))
    }
    sh: [9]Vec3 = GpuShProject(radiance, data)
    for c, i in sh {
        pixels[GPU_IBL_SH_ROW * GPU_IBL_WIDTH + i] = {c.x, c.y, c.z, 0}
    }
    iblBrdfTable(pixels)
}

// Octahedral map of the sphere (z hemisphere in the middle, -z folded to the corners) to [0, 1]^2 and back
OctaEncode :: proc "contextless" (n: Vec3) -> [2]f32 {
    s: f32 = abs(n.x) + abs(n.y) + abs(n.z)
    p: [2]f32 = {n.x / s, n.y / s}
    if n.z < 0 {
        p = {(1 - abs(p.y)) * (p.x >= 0 ? 1 : -1), (1 - abs(p.x)) * (p.y >= 0 ? 1 : -1)}
    }
    return p * 0.5 + 0.5
}

OctaDecode :: proc "contextless" (uv: [2]f32) -> Vec3 {
    f: [2]f32 = uv * 2 - 1
    n: Vec3 = {f.x, f.y, 1 - abs(f.x) - abs(f.y)}
    t: f32 = max(-n.z, 0)
    n.x += n.x >= 0 ? -t : t
    n.y += n.y >= 0 ? -t : t
    return Vec3Normalize(n)
}

// Bilinear read of an octahedral level of the atlas, clamped at its border (the same read as b3_ibl_level of the shaders)
GpuIblLevelSample :: proc "contextless" (pixels: [][4]f32, level: int, dir: Vec3) -> Vec3 {
    size: int = GPU_IBL_SIZE >> uint(level)
    x0: int = GPU_IBL_WIDTH - 2 * size
    uv: [2]f32 = OctaEncode(dir)
    p: [2]f32 = {clamp(uv.x * f32(size) - 0.5, 0, f32(size - 1)), clamp(uv.y * f32(size) - 0.5, 0, f32(size - 1))}
    i: [2]int = {int(p.x), int(p.y)}
    j: [2]int = {min(i.x + 1, size - 1), min(i.y + 1, size - 1)}
    w: [2]f32 = {p.x - f32(i.x), p.y - f32(i.y)}
    a: [4]f32 = pixels[i.y * GPU_IBL_WIDTH + x0 + i.x]
    b: [4]f32 = pixels[i.y * GPU_IBL_WIDTH + x0 + j.x]
    c: [4]f32 = pixels[j.y * GPU_IBL_WIDTH + x0 + i.x]
    d: [4]f32 = pixels[j.y * GPU_IBL_WIDTH + x0 + j.x]
    r: [4]f32 = (a * (1 - w.x) + b * w.x) * (1 - w.y) + (c * (1 - w.x) + d * w.x) * w.y
    return r.xyz
}

@(private="file")
radicalInverse :: proc "contextless" (i: u32) -> f32 {
    return f32(intrinsics.reverse_bits(i)) * 2.3283064365386963e-10
}

// importanceSampleGGX of prefilter.glsl and brdf_lut.glsl: a half vector around +z, alpha = roughness^2
@(private="file")
ggxHalfVector :: proc "contextless" (i: u32, alpha: f32) -> Vec3 {
    xi: [2]f32 = {f32(i) / GPU_IBL_SAMPLES, radicalInverse(i)}
    a2: f32 = alpha * alpha
    phi: f32 = 2 * math.PI * xi.x
    cos_theta: f32 = math.sqrt((1 - xi.y) / (1 + (a2 - 1) * xi.y))
    sin_theta: f32 = math.sqrt(max(1 - cos_theta * cos_theta, 0))
    return {sin_theta * math.cos(phi), sin_theta * math.sin(phi), cos_theta}
}

// prefilter.glsl for one level, reading level 0 (V = N, Karis). The light directions of the lobe around +z are found once and turned
// to each texel's normal.
@(private="file")
iblPrefilterLevel :: proc(pixels: [][4]f32, level: int, roughness: f32) {
    lobe: [GPU_IBL_SAMPLES][4]f32
    count: int = 0
    alpha: f32 = roughness * roughness
    for i in 0 ..< u32(GPU_IBL_SAMPLES) {
        h: Vec3 = ggxHalfVector(i, alpha)
        l: Vec3 = 2 * h.z * h - Vec3{0, 0, 1}
        if l.z > 0 {
            lobe[count] = {l.x, l.y, l.z, l.z}
            count += 1
        }
    }
    size: int = GPU_IBL_SIZE >> uint(level)
    x0: int = GPU_IBL_WIDTH - 2 * size
    for y in 0 ..< size {
        for x in 0 ..< size {
            n: Vec3 = OctaDecode({(f32(x) + 0.5) / f32(size), (f32(y) + 0.5) / f32(size)})
            up: Vec3 = abs(n.z) < 0.999 ? {0, 0, 1} : {1, 0, 0}
            tangent: Vec3 = Vec3Normalize(Vec3Cross(up, n))
            bitangent: Vec3 = Vec3Cross(n, tangent)
            sum: Vec3
            total: f32 = 0
            for s in lobe[:count] {
                l: Vec3 = tangent * s.x + bitangent * s.y + n * s.z
                sum += GpuIblLevelSample(pixels, 0, l) * s.w
                total += s.w
            }
            c: Vec3 = sum / max(total, 1e-4)
            pixels[y * GPU_IBL_WIDTH + x0 + x] = {c.x, c.y, c.z, 1}
        }
    }
}

// The cube faces of ibl.c (right, up, forward), the SH projection walks them
@(private="file")
CUBE_FACES :: [6][3]Vec3{
    {{0, 0, -1}, {0, -1, 0}, {1, 0, 0}},
    {{0, 0, 1}, {0, -1, 0}, {-1, 0, 0}},
    {{1, 0, 0}, {0, 0, 1}, {0, 1, 0}},
    {{1, 0, 0}, {0, 0, -1}, {0, -1, 0}},
    {{1, 0, 0}, {0, -1, 0}, {0, 0, 1}},
    {{-1, 0, 0}, {0, -1, 0}, {0, 0, -1}},
}

// The real SH basis of band 0 .. 2 in the order and signs of ibl.c and pbrEvaluateShIrradiance
GpuShBasis :: proc "contextless" (d: Vec3) -> [9]f32 {
    return {
        0.282094791773878,
        -0.488602511902919 * d.y,
        0.488602511902919 * d.z,
        -0.488602511902919 * d.x,
        1.092548430592079 * d.x * d.y,
        -1.092548430592079 * d.y * d.z,
        0.315391565252520 * (3 * d.z * d.z - 1),
        -1.092548430592079 * d.x * d.z,
        0.546274215296039 * (d.x * d.x - d.y * d.y),
    }
}

// ProjectSkyToSh: the radiance at 32^2 texel centres of each cube face, weighted by the texel's solid angle, times the Funk-Hecke weights
// (pi, 2pi/3, pi/4) so the shader's dot product with the basis is the irradiance
GpuShProject :: proc(radiance: proc(dir: Vec3, data: rawptr) -> Vec3, data: rawptr) -> (coef: [9]Vec3) {
    N :: GPU_IBL_SH_SAMPLES_PER_FACE
    pix: f32 = 2.0 / f32(N)
    for face in CUBE_FACES {
        for row in 0 ..< N {
            for col in 0 ..< N {
                u: f32 = (f32(col) + 0.5) * pix - 1
                v: f32 = (f32(row) + 0.5) * pix - 1
                dir: Vec3 = Vec3Normalize(face[2] + u * face[0] + v * face[1])
                d2: f32 = u * u + v * v + 1
                dw: f32 = 4 / (math.sqrt(d2 * d2 * d2) * f32(N) * f32(N))
                l: Vec3 = radiance(dir, data)
                basis: [9]f32 = GpuShBasis(dir)
                for i in 0 ..< 9 { coef[i] += l * (basis[i] * dw) }
            }
        }
    }
    SCALE :: [9]f32{math.PI, math.PI * 2 / 3, math.PI * 2 / 3, math.PI * 2 / 3, math.PI / 4, math.PI / 4, math.PI / 4, math.PI / 4, math.PI / 4}
    scale: [9]f32 = SCALE
    for i in 0 ..< 9 { coef[i] *= scale[i] }
    return
}

GpuShIrradiance :: proc "contextless" (coef: [9]Vec3, n: Vec3) -> (e: Vec3) {
    basis: [9]f32 = GpuShBasis(n)
    for i in 0 ..< 9 { e += coef[i] * basis[i] }
    return
}

// brdf_lut.glsl integrateBRDF: the scale (A) and bias (B) of F0 for (n_dot_v, roughness)
GpuBrdfIntegrate :: proc "contextless" (n_dot_v, roughness: f32) -> [2]f32 {
    v: Vec3 = {math.sqrt(max(1 - n_dot_v * n_dot_v, 0)), 0, n_dot_v}
    alpha: f32 = roughness * roughness
    k: f32 = alpha * alpha * 0.5
    a, b: f32
    for i in 0 ..< u32(GPU_IBL_SAMPLES) {
        h: Vec3 = ggxHalfVector(i, alpha)
        l: Vec3 = 2 * Vec3Dot(v, h) * h - v
        n_dot_l: f32 = max(l.z, 0)
        n_dot_h: f32 = max(h.z, 0)
        v_dot_h: f32 = max(Vec3Dot(v, h), 0)
        if n_dot_l > 0 {
            g: f32 = (n_dot_v / (n_dot_v * (1 - k) + k)) * (n_dot_l / (n_dot_l * (1 - k) + k))
            g_vis: f32 = (g * v_dot_h) / max(n_dot_h * n_dot_v, 1e-5)
            fc: f32 = math.pow(max(0, 1 - v_dot_h), 5)
            a += (1 - fc) * g_vis
            b += fc * g_vis
        }
    }
    return {a, b} / GPU_IBL_SAMPLES
}

@(private="file")
iblBrdfTable :: proc(pixels: [][4]f32) {
    for y in 0 ..< GPU_IBL_LUT_SIZE {
        for x in 0 ..< GPU_IBL_LUT_SIZE {
            n_dot_v: f32 = max((f32(x) + 0.5) / GPU_IBL_LUT_SIZE, 1e-3)
            roughness: f32 = max((f32(y) + 0.5) / GPU_IBL_LUT_SIZE, 1e-3)
            ab: [2]f32 = GpuBrdfIntegrate(n_dot_v, roughness)
            pixels[(GPU_IBL_LUT_ROW + y) * GPU_IBL_WIDTH + x] = {ab.x, ab.y, 0, 0}
        }
    }
}

// common/preetham.glsl (the CPU mirror of ibl.c): linear sRGB radiance of the Preetham sky, scaled and faded as preethamSkyScaled.
// Y is up (the samples here are all Y up).
PreethamSkyScaled :: proc "contextless" (view_dir, sun_dir: Vec3, turbidity, fade: f32) -> Vec3 {
    perez :: proc "contextless" (cos_theta, cos_gamma, gamma, A, B, C, D, E: f32) -> f32 {
        return (1 + A * math.exp(B / max(cos_theta, 0.01))) * (1 + C * math.exp(D * gamma) + E * cos_gamma * cos_gamma)
    }
    sun_y: f32 = clamp(sun_dir.y, 0, 1)
    vc: Vec3 = Vec3Normalize({view_dir.x, max(view_dir.y, 0) + 0.01, view_dir.z})
    cos_theta: f32 = max(vc.y, 0)
    cos_gamma: f32 = clamp(Vec3Dot(sun_dir, vc), -1, 1)
    gamma: f32 = math.acos(cos_gamma)
    sun_theta: f32 = math.acos(sun_y)
    T: f32 = max(turbidity, 1)
    T2: f32 = T * T
    A_Y: f32 = 0.1787 * T - 1.4630
    B_Y: f32 = -0.3554 * T + 0.4275
    C_Y: f32 = -0.0227 * T + 5.3251
    D_Y: f32 = 0.1206 * T - 2.5771
    E_Y: f32 = -0.0670 * T + 0.3703
    A_x: f32 = -0.0193 * T - 0.2592
    B_x: f32 = -0.0665 * T + 0.0008
    C_x: f32 = -0.0004 * T + 0.2125
    D_x: f32 = -0.0641 * T - 0.8989
    E_x: f32 = -0.0033 * T + 0.0452
    A_y: f32 = -0.0167 * T - 0.2608
    B_y: f32 = -0.0950 * T + 0.0092
    C_y: f32 = -0.0079 * T + 0.2102
    D_y: f32 = -0.0441 * T - 1.6537
    E_y: f32 = -0.0109 * T + 0.0529
    ts: f32 = sun_theta
    ts2: f32 = ts * ts
    ts3: f32 = ts2 * ts
    x_z: f32 = (0.00166 * ts3 - 0.00375 * ts2 + 0.00209 * ts) * T2 + (-0.02903 * ts3 + 0.06377 * ts2 - 0.03202 * ts + 0.00394) * T + (0.11693 * ts3 - 0.21196 * ts2 + 0.06052 * ts + 0.25886)
    y_z: f32 = (0.00275 * ts3 - 0.00610 * ts2 + 0.00317 * ts) * T2 + (-0.04214 * ts3 + 0.08970 * ts2 - 0.04153 * ts + 0.00516) * T + (0.15346 * ts3 - 0.26756 * ts2 + 0.06670 * ts + 0.26688)
    chi: f32 = (4.0 / 9.0 - T / 120) * (math.PI - 2 * sun_theta)
    Y_z: f32 = (4.0453 * T - 4.9710) * math.tan(chi) - 0.2155 * T + 2.4192
    pY_v: f32 = perez(cos_theta, cos_gamma, gamma, A_Y, B_Y, C_Y, D_Y, E_Y)
    px_v: f32 = perez(cos_theta, cos_gamma, gamma, A_x, B_x, C_x, D_x, E_x)
    py_v: f32 = perez(cos_theta, cos_gamma, gamma, A_y, B_y, C_y, D_y, E_y)
    pY_z: f32 = perez(1, sun_y, sun_theta, A_Y, B_Y, C_Y, D_Y, E_Y)
    px_z: f32 = perez(1, sun_y, sun_theta, A_x, B_x, C_x, D_x, E_x)
    py_z: f32 = perez(1, sun_y, sun_theta, A_y, B_y, C_y, D_y, E_y)
    Y: f32 = max(Y_z * pY_v / max(pY_z, 1e-5), 0)
    x: f32 = x_z * px_v / max(px_z, 1e-5)
    y: f32 = y_z * py_v / max(py_z, 1e-5)
    yy: f32 = max(y, 1e-5)
    xyz: Vec3 = {Y * x / yy, Y, Y * (1 - x - y) / yy}
    rgb: Vec3 = {
        max(xyz.x * 3.2404542 + xyz.y * -1.5371385 + xyz.z * -0.4985314, 0),
        max(xyz.x * -0.9692660 + xyz.y * 1.8760108 + xyz.z * 0.0415560, 0),
        max(xyz.x * 0.0556434 + xyz.y * -0.2040259 + xyz.z * 1.0572252, 0),
    }
    return rgb * (PREETHAM_LUMINANCE_SCALE * fade)
}
