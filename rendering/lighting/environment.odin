package render_lighting

// Image based light of a sky, framework agnostic, as the official Box3D samples' renderer has it (box3d/samples/gfx/ibl.c, shaders/ibl/*): the
// Preetham sky, its diffuse irradiance as nine spherical harmonics, the sky prefiltered with GGX for seven roughness levels, and the split sum
// BRDF table. The official renderer bakes the sky and the prefilter into a cube map on the GPU; the Karl2D 3D layer has no cube maps and WebGL may
// not filter float textures, so everything is baked once on the CPU (again when the sun or the turbidity changes) into one RGBA32F atlas of the
// caller that the shaders read with texel fetches:
//   rows 0 .. 127   the sky as octahedral maps, level k is (128 >> k) square at x = 256 - 2 * (128 >> k), prefiltered at roughness k / 6
//   row 128         the nine SH coefficients (x 0 .. 8), Funk-Hecke weights applied: E(N) = sum(c[i] * Y_i(N))
//   rows 129 .. 160 the BRDF table (32 x 32): x = n_dot_v, y = roughness, rg = scale and bias of F0, b = the Burley diffuse over the
//                   hemisphere (Frostbite's DFG term: the sky light's diffuse matches the sun's Burley term; 1 would be Lambert)
// A drawer may give a taller buffer of the same width and keep rows of its own below (box3d_physics keeps its shadow values in row 161).
// The octahedral map is coarser than the official 256 texel cube faces: it matters only for a mirror (roughness under about 0.17), and the
// presets of the samples start at 0.30. Y is up.

import "base:intrinsics"
import "core:math"
import "core:sync"

ENVIRONMENT_WIDTH :: 256
ENVIRONMENT_HEIGHT :: 161
ENVIRONMENT_LEVELS :: 7                      // GFX_IBL_CUBE_MIPS
ENVIRONMENT_SIZE :: 128                      // level 0
ENVIRONMENT_SH_ROW :: 128
ENVIRONMENT_LUT_ROW :: 129
ENVIRONMENT_LUT_SIZE :: 32
ENVIRONMENT_SAMPLES :: 1024                  // NUM_SAMPLES of prefilter.glsl and brdf_lut.glsl
ENVIRONMENT_SH_SAMPLES_PER_FACE :: 32        // IBL_SH_SAMPLES_PER_FACE
SKY_TURBIDITY :: 2.2                         // InitRenderer
// SkySunFadeWeight of gfx/sky.c: the sky fades out between these sines of the sun's elevation
SKY_FADE_START_SIN :: 0.0349
SKY_FADE_END_SIN :: 0.0872
PREETHAM_LUMINANCE_SCALE :: 0.06

#assert(ENVIRONMENT_SIZE * 2 <= ENVIRONMENT_WIDTH && ENVIRONMENT_LUT_ROW + ENVIRONMENT_LUT_SIZE == ENVIRONMENT_HEIGHT)

// What the atlas of a drawer was baked for: `version` grows with every bake, an uploader sends the atlas when its copy is older
Environment :: struct {
    version:   int,
    sun_dir:   Vec3,
    turbidity: f32,
}

// Bakes `pixels` when the sun or the turbidity differ from the last bake (RebuildImageBasedLightingIfDirty); true when it baked
EnvironmentUpdate :: proc(env: ^Environment, pixels: [][4]f32, sun_dir: Vec3, turbidity: f32) -> bool {
    if env.version > 0 && env.sun_dir == sun_dir && env.turbidity == turbidity { return false }
    EnvironmentBake(pixels, sun_dir, turbidity)
    env.sun_dir = sun_dir
    env.turbidity = turbidity
    env.version += 1
    return true
}

// The factor that brings the sky light of `pixels` to `ambient` (the brightness of a flat ambient light, 0..1) on a surface that faces straight up: the
// irradiance of the SH row toward +y over pi, as luminance. A drawer without tone mapping (an LDR look with a flat ambient) multiplies `r_ibl` by it, so
// that the sky light changes the colour of the ambient light, not its strength.
EnvironmentAmbientScale :: proc "contextless" (pixels: [][4]f32, ambient: f32) -> f32 {
    coef: [9]Vec3
    for i in 0 ..< 9 { coef[i] = pixels[ENVIRONMENT_SH_ROW * ENVIRONMENT_WIDTH + i].xyz }
    e: Vec3 = ShIrradiance(coef, {0, 1, 0}) / math.PI
    luminance: f32 = e.x * 0.2126 + e.y * 0.7152 + e.z * 0.0722
    return luminance > 1e-6 ? ambient / luminance : 0
}

// SkySunFadeWeight: 1 above 5 degrees of elevation, 0 under 2
SkyFade :: proc "contextless" (sun_dir: Vec3) -> f32 {
    t: f32 = clamp((sun_dir.y - SKY_FADE_START_SIN) / (SKY_FADE_END_SIN - SKY_FADE_START_SIN), 0, 1)
    return t * t * (3 - 2 * t)
}

// The whole atlas of the Preetham sky into `pixels` (at least ENVIRONMENT_WIDTH * ENVIRONMENT_HEIGHT, row 0 first)
EnvironmentBake :: proc(pixels: [][4]f32, sun_dir: Vec3, turbidity: f32) {
    sky: SkyParams = {sun_dir = sun_dir, turbidity = turbidity, fade = SkyFade(sun_dir)}
    EnvironmentBakeWith(pixels, skyRadiance, &sky)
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

// The bake over any radiance (a constant sky in the tests, an environment of a game's own)
EnvironmentBakeWith :: proc(pixels: [][4]f32, radiance: proc(dir: Vec3, data: rawptr) -> Vec3, data: rawptr) {
    assert(len(pixels) >= ENVIRONMENT_WIDTH * ENVIRONMENT_HEIGHT)
    // level 0: the sky itself (sky_to_cube.glsl, the mirror level of the prefilter reads it straight)
    for y in 0 ..< ENVIRONMENT_SIZE {
        for x in 0 ..< ENVIRONMENT_SIZE {
            dir: Vec3 = OctaDecode({(f32(x) + 0.5) / ENVIRONMENT_SIZE, (f32(y) + 0.5) / ENVIRONMENT_SIZE})
            c: Vec3 = radiance(dir, data)
            pixels[y * ENVIRONMENT_WIDTH + x] = {c.x, c.y, c.z, 1}
        }
    }
    for level in 1 ..< ENVIRONMENT_LEVELS {
        prefilterLevel(pixels, level, f32(level) / f32(ENVIRONMENT_LEVELS - 1))
    }
    sh: [9]Vec3 = ShProject(radiance, data)
    for c, i in sh {
        pixels[ENVIRONMENT_SH_ROW * ENVIRONMENT_WIDTH + i] = {c.x, c.y, c.z, 0}
    }
    brdfTable(pixels)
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
    return normalize(n)
}

// Bilinear read of an octahedral level of the atlas, clamped at its border (the same read as the shaders of box3d_physics, `b3_ibl_level`)
EnvironmentLevelSample :: proc "contextless" (pixels: [][4]f32, level: int, dir: Vec3) -> Vec3 {
    size: int = ENVIRONMENT_SIZE >> uint(level)
    x0: int = ENVIRONMENT_WIDTH - 2 * size
    uv: [2]f32 = OctaEncode(dir)
    p: [2]f32 = {clamp(uv.x * f32(size) - 0.5, 0, f32(size - 1)), clamp(uv.y * f32(size) - 0.5, 0, f32(size - 1))}
    i: [2]int = {int(p.x), int(p.y)}
    j: [2]int = {min(i.x + 1, size - 1), min(i.y + 1, size - 1)}
    w: [2]f32 = {p.x - f32(i.x), p.y - f32(i.y)}
    a: [4]f32 = pixels[i.y * ENVIRONMENT_WIDTH + x0 + i.x]
    b: [4]f32 = pixels[i.y * ENVIRONMENT_WIDTH + x0 + j.x]
    c: [4]f32 = pixels[j.y * ENVIRONMENT_WIDTH + x0 + i.x]
    d: [4]f32 = pixels[j.y * ENVIRONMENT_WIDTH + x0 + j.x]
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
    xi: [2]f32 = {f32(i) / ENVIRONMENT_SAMPLES, radicalInverse(i)}
    a2: f32 = alpha * alpha
    phi: f32 = 2 * math.PI * xi.x
    cos_theta: f32 = math.sqrt((1 - xi.y) / (1 + (a2 - 1) * xi.y))
    sin_theta: f32 = math.sqrt(max(1 - cos_theta * cos_theta, 0))
    return {sin_theta * math.cos(phi), sin_theta * math.sin(phi), cos_theta}
}

// prefilter.glsl for one level, reading level 0 (V = N, Karis). The light directions of the lobe around +z are found once and turned
// to each texel's normal.
@(private="file")
prefilterLevel :: proc(pixels: [][4]f32, level: int, roughness: f32) {
    lobe: [ENVIRONMENT_SAMPLES][4]f32
    count: int = 0
    alpha: f32 = roughness * roughness
    for i in 0 ..< u32(ENVIRONMENT_SAMPLES) {
        h: Vec3 = ggxHalfVector(i, alpha)
        l: Vec3 = 2 * h.z * h - Vec3{0, 0, 1}
        if l.z > 0 {
            lobe[count] = {l.x, l.y, l.z, l.z}
            count += 1
        }
    }
    size: int = ENVIRONMENT_SIZE >> uint(level)
    x0: int = ENVIRONMENT_WIDTH - 2 * size
    for y in 0 ..< size {
        for x in 0 ..< size {
            n: Vec3 = OctaDecode({(f32(x) + 0.5) / f32(size), (f32(y) + 0.5) / f32(size)})
            up: Vec3 = abs(n.z) < 0.999 ? {0, 0, 1} : {1, 0, 0}
            tangent: Vec3 = normalize(cross(up, n))
            bitangent: Vec3 = cross(n, tangent)
            sum: Vec3
            total: f32 = 0
            for s in lobe[:count] {
                l: Vec3 = tangent * s.x + bitangent * s.y + n * s.z
                sum += EnvironmentLevelSample(pixels, 0, l) * s.w
                total += s.w
            }
            c: Vec3 = sum / max(total, 1e-4)
            pixels[y * ENVIRONMENT_WIDTH + x0 + x] = {c.x, c.y, c.z, 1}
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
ShBasis :: proc "contextless" (d: Vec3) -> [9]f32 {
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
ShProject :: proc(radiance: proc(dir: Vec3, data: rawptr) -> Vec3, data: rawptr) -> (coef: [9]Vec3) {
    N :: ENVIRONMENT_SH_SAMPLES_PER_FACE
    pix: f32 = 2.0 / f32(N)
    for face in CUBE_FACES {
        for row in 0 ..< N {
            for col in 0 ..< N {
                u: f32 = (f32(col) + 0.5) * pix - 1
                v: f32 = (f32(row) + 0.5) * pix - 1
                dir: Vec3 = normalize(face[2] + u * face[0] + v * face[1])
                d2: f32 = u * u + v * v + 1
                dw: f32 = 4 / (math.sqrt(d2 * d2 * d2) * f32(N) * f32(N))
                l: Vec3 = radiance(dir, data)
                basis: [9]f32 = ShBasis(dir)
                for i in 0 ..< 9 { coef[i] += l * (basis[i] * dw) }
            }
        }
    }
    SCALE :: [9]f32{math.PI, math.PI * 2 / 3, math.PI * 2 / 3, math.PI * 2 / 3, math.PI / 4, math.PI / 4, math.PI / 4, math.PI / 4, math.PI / 4}
    scale: [9]f32 = SCALE
    for i in 0 ..< 9 { coef[i] *= scale[i] }
    return
}

ShIrradiance :: proc "contextless" (coef: [9]Vec3, n: Vec3) -> (e: Vec3) {
    basis: [9]f32 = ShBasis(n)
    for i in 0 ..< 9 { e += coef[i] * basis[i] }
    return
}

// brdf_lut.glsl integrateBRDF: the scale (A) and bias (B) of F0 for (n_dot_v, roughness)
BrdfIntegrate :: proc "contextless" (n_dot_v, roughness: f32) -> [2]f32 {
    v: Vec3 = {math.sqrt(max(1 - n_dot_v * n_dot_v, 0)), 0, n_dot_v}
    alpha: f32 = roughness * roughness
    k: f32 = alpha * alpha * 0.5
    a, b: f32
    for i in 0 ..< u32(ENVIRONMENT_SAMPLES) {
        h: Vec3 = ggxHalfVector(i, alpha)
        l: Vec3 = 2 * dot(v, h) * h - v
        n_dot_l: f32 = max(l.z, 0)
        n_dot_h: f32 = max(h.z, 0)
        v_dot_h: f32 = max(dot(v, h), 0)
        if n_dot_l > 0 {
            g: f32 = (n_dot_v / (n_dot_v * (1 - k) + k)) * (n_dot_l / (n_dot_l * (1 - k) + k))
            g_vis: f32 = (g * v_dot_h) / max(n_dot_h * n_dot_v, 1e-5)
            fc: f32 = math.pow(max(0, 1 - v_dot_h), 5)
            a += (1 - fc) * g_vis
            b += fc * g_vis
        }
    }
    return {a, b} / ENVIRONMENT_SAMPLES
}

// The Burley diffuse of `brdf_evaluate` (Frostbite's renormalized form, without the 1 / pi) integrated over the hemisphere with cosine
// weighted light directions (Lagarde and de Rousiers 2014, the DFG table): what a sky of one radiance gives against Lambert's 1, for
// (n_dot_v, perceptual roughness). Over 1 for rough surfaces seen at a grazing angle, under 1 for smooth ones.
BurleyIntegrate :: proc "contextless" (n_dot_v, roughness: f32) -> f32 {
    v: Vec3 = {math.sqrt(max(1 - n_dot_v * n_dot_v, 0)), 0, n_dot_v}
    energy_bias: f32 = 0.5 * roughness
    energy_factor: f32 = 1 + (1 / 1.51 - 1) * roughness
    view_scatter_pow: f32 = math.pow(1 - n_dot_v, 5)
    sum: f32
    for i in 0 ..< u32(ENVIRONMENT_SAMPLES) {
        xi: [2]f32 = {f32(i) / ENVIRONMENT_SAMPLES, radicalInverse(i)}
        phi: f32 = 2 * math.PI * xi.x
        sin_theta: f32 = math.sqrt(xi.y)
        l: Vec3 = {sin_theta * math.cos(phi), sin_theta * math.sin(phi), math.sqrt(max(1 - xi.y, 0))}
        n_dot_l: f32 = l.z
        if n_dot_l <= 0 { continue }
        h: Vec3 = normalize(v + l)
        l_dot_h: f32 = max(dot(l, h), 0)
        fd90: f32 = energy_bias + 2 * l_dot_h * l_dot_h * roughness
        light_scatter: f32 = 1 + (fd90 - 1) * math.pow(1 - n_dot_l, 5)
        view_scatter: f32 = 1 + (fd90 - 1) * view_scatter_pow
        sum += light_scatter * view_scatter * energy_factor
    }
    return sum / ENVIRONMENT_SAMPLES
}

// The table depends on nothing the bake is given (about 33 ms of the bake when it was made each time, optimized), so it is made at the
// first bake and copied after
@(private="file")
brdf_table: [ENVIRONMENT_LUT_SIZE * ENVIRONMENT_LUT_SIZE][4]f32
@(private="file")
brdf_table_once: sync.Once

@(private="file")
brdfTableMake :: proc() {
    for y in 0 ..< ENVIRONMENT_LUT_SIZE {
        for x in 0 ..< ENVIRONMENT_LUT_SIZE {
            n_dot_v: f32 = max((f32(x) + 0.5) / ENVIRONMENT_LUT_SIZE, 1e-3)
            roughness: f32 = max((f32(y) + 0.5) / ENVIRONMENT_LUT_SIZE, 1e-3)
            ab: [2]f32 = BrdfIntegrate(n_dot_v, roughness)
            brdf_table[y * ENVIRONMENT_LUT_SIZE + x] = {ab.x, ab.y, BurleyIntegrate(n_dot_v, roughness), 0}
        }
    }
}

@(private="file")
brdfTable :: proc(pixels: [][4]f32) {
    sync.once_do(&brdf_table_once, brdfTableMake)
    for y in 0 ..< ENVIRONMENT_LUT_SIZE {
        copy(pixels[(ENVIRONMENT_LUT_ROW + y) * ENVIRONMENT_WIDTH:][:ENVIRONMENT_LUT_SIZE], brdf_table[y * ENVIRONMENT_LUT_SIZE:][:ENVIRONMENT_LUT_SIZE])
    }
}

// common/preetham.glsl (the CPU mirror of ibl.c): linear sRGB radiance of the Preetham sky, scaled and faded as preethamSkyScaled.
// Y is up (the samples here are all Y up).
PreethamSkyScaled :: proc "contextless" (view_dir, sun_dir: Vec3, turbidity, fade: f32) -> Vec3 {
    perez :: proc "contextless" (cos_theta, cos_gamma, gamma, A, B, C, D, E: f32) -> f32 {
        return (1 + A * math.exp(B / max(cos_theta, 0.01))) * (1 + C * math.exp(D * gamma) + E * cos_gamma * cos_gamma)
    }
    sun_y: f32 = clamp(sun_dir.y, 0, 1)
    vc: Vec3 = normalize({view_dir.x, max(view_dir.y, 0) + 0.01, view_dir.z})
    cos_theta: f32 = max(vc.y, 0)
    cos_gamma: f32 = clamp(dot(sun_dir, vc), -1, 1)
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
