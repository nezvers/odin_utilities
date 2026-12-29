package box3d_odin

// The scene for a GPU drawer, recorded beside the software draw list: when a framework drawer is there (`GpuSceneEnable`), the solid draw
// procs of draw.odin record instances here instead of projected triangles, and the drawer of the framework (glue_raylib, glue_karl2d)
// draws them with a depth buffer and the shaders of the official samples (shaders/shapes.glsl). Lines, points and labels stay in the
// software list and are drawn over the picture. Every instance is six vec4, as the official instance structs: cubes, sphere and capsule
// impostors, and world space triangles (hulls, meshes, height fields, planes) in the place of the official geometry registry.

import "core:math"
import b3 "box3d"
import rlight "../rendering/lighting"
import rshaders "../rendering/shaders"

GPU_SHAPES_GLSL :: rshaders.LIGHTING_GLSL + #load("shaders/shapes.glsl", string)

GPU_SHAPE_CAPACITY :: 1 << 15
GPU_TRIANGLE_CAPACITY :: 1 << 18
GPU_OVERLAY_CAPACITY :: 1 << 14     // lines and points a drawer keeps in one buffer (more are drawn in runs)
GPU_EDGE_CAPACITY :: 1 << 15        // shape edges a drawer keeps in one buffer (more are drawn in runs or from memory)
GPU_TEXT_CAPACITY :: MAX_LABELS * LABEL_LENGTH  // glyphs of the labels of a frame at most (rendering projected world_text.odin)
GPU_HIGHLIGHT_CAPACITY :: 1 << 12           // instances of the selected body per kind (its outline), more are left out
GPU_HIGHLIGHT_TRIANGLE_CAPACITY :: 1 << 15  // its triangles (a mesh body)

// The official look (InitRenderer of box3d/samples/gfx/renderer.c): the sun, AgX exposure and saturation (the sky and its light:
// scene_ibl.odin)
GPU_SUN_DIRECTION :: Vec3{0.5, 0.8, 0.4}
GPU_SUN_COLOR :: Vec3{8.0, 7.6, 6.8}
GPU_SUN_STRENGTH :: 0.8
GPU_EXPOSURE_EV :: -2.5
// 1.4 is the official samples' answer to AgX's desaturation; the GT curve (rendering's default) keeps the colours
GPU_SATURATION :: 1.4 when rshaders.R_TONE_CURVE == "agx" else 1.0
GPU_GRID_CELL :: 1.0                 // BOX3D_GROUND_GRID_CELL_SIZE
GPU_FLAT_AMBIENT :: 0.10            // sun.ambient: the flat ambient of the official shaders when the IBL is off

// The Render Settings (the official samples' Render menu and the sun of InitRenderer): read by GpuFrameOf every frame, set by the host's
// panel. A new sun direction or turbidity bakes the IBL atlas again (GpuIblUpdate, about 70 ms optimised), so the sliders show it after a
// moment. Global, as in the official samples: a sample switch keeps them.
GpuRenderSettings :: struct {
    sun_dir:      Vec3,     // toward the sun, any length
    sun_strength: f32,
    exposure:     f32,      // AgX EV
    saturation:   f32,
    turbidity:    f32,
    ibl:          bool,     // false: the flat ambient GPU_FLAT_AMBIENT
    // ground truth ambient occlusion of the ambient light (gfx/gtao.c, rendering's GtaoSettings): drawers that have it make a depth prepass of
    // the opaque shapes and the passes of rendering, the shading multiplies its ambient by the result
    ao:           bool,
    ao_quality:   rlight.GtaoQuality,
    ao_resolution: GpuAoResolution,
    // the edge overlay (gfx/edges.c, the Render menu of the official samples): hull edges, mesh and height field edges coloured by
    // convexity instead of the flat grey, and a scale of their alpha
    hull_edges:     bool,
    edge_convexity: bool,
    edge_alpha:     f32,
    // the opaque and transparent shapes go into a float target and one pass tone maps it (the official order); false tone maps per
    // fragment, as where there is no float target (the web): kept for measuring what the target costs
    float_target:   bool,
    // the float target is multisampled (4 samples, the official SCENE_SAMPLE_COUNT): the spheres and capsules write their silhouette
    // coverage as alpha-to-coverage, the target is resolved before the tone map; false keeps the blended silhouettes (measuring)
    msaa:           bool,
    // the tone map pass dithers (rendering's r_dither, against bands in slow gradients); the capture script turns it off: dithered
    // PNGs of the stored pictures are about four times larger
    dither:         bool,
    // a depth only pass of the rasterized opaque shapes (GPU_PREPASS_KINDS) into the multisampled scene target before they are shaded,
    // so each sample is shaded once (the near to far sort leaves what an earlier draw could not hide). Steam Deck, Large Pyramid, AO off
    // / High: raylib 2.82 -> 2.50 / 6.37 -> 6.02 ms, Karl2D GL 2.83 -> 2.45 / 6.61 -> 6.27; a desktop GPU 0.03 to 0.05 ms
    msaa_prepass:   bool,
}

// the samples per pixel of the float scene target with `GpuRenderSettings.msaa` (SCENE_SAMPLE_COUNT of the official scene_target.h)
GPU_SCENE_SAMPLES :: 4

GPU_RENDER_DEFAULT :: GpuRenderSettings{sun_dir = GPU_SUN_DIRECTION, sun_strength = GPU_SUN_STRENGTH, exposure = GPU_EXPOSURE_EV, saturation = GPU_SATURATION, turbidity = GPU_TURBIDITY, ibl = true, ao = true, ao_quality = .High, hull_edges = true, edge_alpha = 1, float_target = true, msaa = true, dither = true, msaa_prepass = true}

gpu_render: GpuRenderSettings = GPU_RENDER_DEFAULT

// The direction toward the sun as the panel shows it: degrees from +x toward +z, degrees above the horizon
GpuSunAngles :: proc "contextless" (sun_dir: Vec3) -> (azimuth, elevation: f32) {
    d: Vec3 = Vec3Normalize(sun_dir)
    return math.atan2(d.z, d.x) * math.DEG_PER_RAD, math.asin(clamp(d.y, -1, 1)) * math.DEG_PER_RAD
}

GpuSunDirection :: proc "contextless" (azimuth, elevation: f32) -> Vec3 {
    a: f32 = azimuth * math.RAD_PER_DEG
    e: f32 = elevation * math.RAD_PER_DEG
    return {math.cos(e) * math.cos(a), math.sin(e), math.cos(e) * math.sin(a)}
}

GPU_DEFAULT_METALLIC :: 0.0
GPU_DEFAULT_ROUGHNESS :: 0.5

// Six vec4. Cube: rows = rotation * scale | position. Sphere: rows = rotation | centre, params.x = radius. Capsule: rows = rotation |
// centre, params.xy = half length (along the local x), radius. Triangle: rows = the three corners, params.xyz = the face normal.
// color = linear rgb, alpha; material = metallic, roughness, ground grid (1), grid cell.
GpuInstance :: struct {
    row0, row1, row2: [4]f32,
    color:            [4]f32,
    params:           [4]f32,
    material:         [4]f32,
}
#assert(size_of(GpuInstance) == 96)

GpuKind :: enum u8 { CUBE, SPHERE, CAPSULE, TRIANGLE }

// The kinds that go into the depth only pass of a multisampled target (`GpuRenderSettings.msaa_prepass`): the rasterized ones. Spheres and
// capsules write their depth in the shader, which turns early depth rejection off for them anyway, and their colour covers only the samples
// of their alpha to coverage: the prepass gave the rest their depth with no colour, so the sky failed there and their silhouettes kept the
// clear colour (16 of 26 raylib pictures)
GPU_PREPASS_KINDS :: bit_set[GpuKind]{.CUBE, .TRIANGLE}

// Opaque instances per kind, then the transparent ones (alpha under 0.99, as IsTransparent of the official renderer) per kind, each kind
// sorted far to near by `GpuSceneFinish` (the official renderer sorts across kinds)
GpuScene :: struct {
    enabled:     bool,
    storage:     [GpuKind][]GpuInstance,  // per kind: opaque from the front, transparent from the back
    opaque_count:  [GpuKind]int,
    clear_count: [GpuKind]int,
    dropped:     int,                   // instances past a capacity this frame
    highlight:   [GpuKind][]GpuInstance,  // copies of the instances of the selected body (`gpu_selected_body`), opaque and transparent
    highlight_count: [GpuKind]int,
}

// What the debug shape being drawn asks of the material (DrawShapeFcn of debug_draw.odin sets it, the solid procs read it)
GpuMaterial :: struct {
    metallic, roughness: f32,
    ground: bool,
    highlight: bool,    // a shape of the selected body: its instances are copied for the outline
}

gpu_scene: GpuScene
// The drawer sets it once its overlay program loaded: lines and points then go to GpuOverlays in world space (depth aware), not the screen list
gpu_overlays: bool
// The drawer sets it once its outline program loaded: the selected body is then ringed on the GPU, not boxed by its bounds
gpu_outline: bool
// The drawer sets it once its text program and atlas loaded: labels are then drawn in the scene with a halo (GpuTextList), not by the kit
gpu_text: bool
// The body the host selected, set before the debug draw so that its shapes are copied for the outline (null: none)
gpu_selected_body: b3.BodyId
gpu_material: GpuMaterial = {GPU_DEFAULT_METALLIC, GPU_DEFAULT_ROUGHNESS, false, false}

@(private="file")
gpu_cubes: [GPU_SHAPE_CAPACITY]GpuInstance
@(private="file")
gpu_spheres: [GPU_SHAPE_CAPACITY]GpuInstance
@(private="file")
gpu_capsules: [GPU_SHAPE_CAPACITY]GpuInstance
@(private="file")
gpu_triangles: [GPU_TRIANGLE_CAPACITY]GpuInstance
@(private="file")
gpu_keys: [GPU_TRIANGLE_CAPACITY]f32
@(private="file")
gpu_highlight_cubes: [GPU_HIGHLIGHT_CAPACITY]GpuInstance
@(private="file")
gpu_highlight_spheres: [GPU_HIGHLIGHT_CAPACITY]GpuInstance
@(private="file")
gpu_highlight_capsules: [GPU_HIGHLIGHT_CAPACITY]GpuInstance
@(private="file")
gpu_highlight_triangles: [GPU_HIGHLIGHT_TRIANGLE_CAPACITY]GpuInstance

// The drawer of a framework calls it once it can draw: from then on the solid shapes go to the GPU scene, not the software list
GpuSceneEnable :: proc(enabled: bool) {
    gpu_scene.enabled = enabled
    gpu_scene.storage = {.CUBE = gpu_cubes[:], .SPHERE = gpu_spheres[:], .CAPSULE = gpu_capsules[:], .TRIANGLE = gpu_triangles[:]}
    gpu_scene.highlight = {.CUBE = gpu_highlight_cubes[:], .SPHERE = gpu_highlight_spheres[:], .CAPSULE = gpu_highlight_capsules[:], .TRIANGLE = gpu_highlight_triangles[:]}
    GpuSceneClear()
}

GpuSceneClear :: proc() {
    gpu_scene.opaque_count = {}
    gpu_scene.clear_count = {}
    gpu_scene.highlight_count = {}
    gpu_scene.dropped = 0
}

// The instances of the selected body of a kind, for the drawer's outline (empty without a selection)
GpuHighlightInstances :: proc(kind: GpuKind) -> []GpuInstance {
    return gpu_scene.highlight[kind][:gpu_scene.highlight_count[kind]]
}

// Whether the frame has something to ring
GpuHighlightAny :: proc() -> bool {
    for kind in GpuKind {
        if gpu_scene.highlight_count[kind] > 0 { return true }
    }
    return false
}

// Every instance recorded since the last clear, opaque and transparent, of all kinds
GpuSceneCount :: proc() -> (count: int) {
    for kind in GpuKind { count += gpu_scene.opaque_count[kind] + gpu_scene.clear_count[kind] }
    return
}

// The opaque instances of a kind (from the front of its array) and the transparent ones (from the back, far to near after GpuSceneFinish)
GpuSceneInstances :: proc(kind: GpuKind) -> (opaque, transparent: []GpuInstance) {
    all: []GpuInstance = gpu_scene.storage[kind]
    return all[:gpu_scene.opaque_count[kind]], all[len(all) - gpu_scene.clear_count[kind]:]
}

// Colours of the draw procs are sRGB like the C++ hex colours; the official renderer shades in linear (SrgbToLinear of gfx/utility.h)
SrgbToLinear :: proc "contextless" (c: f32) -> f32 {
    return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
}

@(private="file")
linearColor :: proc "contextless" (color: Vec4) -> [4]f32 {
    return {SrgbToLinear(color.r), SrgbToLinear(color.g), SrgbToLinear(color.b), color.a}
}

@(private="file")
gpuAppend :: proc(kind: GpuKind, instance: GpuInstance) {
    if gpu_material.highlight && gpu_scene.highlight_count[kind] < len(gpu_scene.highlight[kind]) {
        gpu_scene.highlight[kind][gpu_scene.highlight_count[kind]] = instance
        gpu_scene.highlight_count[kind] += 1
    }
    all: []GpuInstance = gpu_scene.storage[kind]
    if gpu_scene.opaque_count[kind] + gpu_scene.clear_count[kind] >= len(all) {
        gpu_scene.dropped += 1
        return
    }
    if instance.color.a < 0.99 {
        gpu_scene.clear_count[kind] += 1
        all[len(all) - gpu_scene.clear_count[kind]] = instance
    } else {
        all[gpu_scene.opaque_count[kind]] = instance
        gpu_scene.opaque_count[kind] += 1
    }
}

@(private="file")
gpuMaterial :: proc() -> [4]f32 {
    return {gpu_material.metallic, gpu_material.roughness, 1 if gpu_material.ground else 0, GPU_GRID_CELL if gpu_material.ground else 0}
}

@(private="file")
rotationRows :: proc "contextless" (q: b3.Quat, scale: Vec3, p: Vec3) -> (row0, row1, row2: [4]f32) {
    x: Vec3 = b3.RotateVector(q, {1, 0, 0}) * scale.x
    y: Vec3 = b3.RotateVector(q, {0, 1, 0}) * scale.y
    z: Vec3 = b3.RotateVector(q, {0, 0, 1}) * scale.z
    return {x.x, y.x, z.x, p.x}, {x.y, y.y, z.y, p.y}, {x.z, y.z, z.z, p.z}
}

GpuAppendCube :: proc(transform: b3.Transform, scale: Vec3, color: Vec4) {
    r0, r1, r2 := rotationRows(transform.q, scale, transform.p)
    gpuAppend(.CUBE, {r0, r1, r2, linearColor(color), {}, gpuMaterial()})
}

GpuAppendSphere :: proc(center: Vec3, q: b3.Quat, radius: f32, color: Vec4) {
    r0, r1, r2 := rotationRows(q, {1, 1, 1}, center)
    gpuAppend(.SPHERE, {r0, r1, r2, linearColor(color), {radius, 0, 0, 0}, gpuMaterial()})
}

// A capsule along the local x axis of `q`, centred at `center`
GpuAppendCapsule :: proc(center: Vec3, q: b3.Quat, half_length, radius: f32, color: Vec4) {
    r0, r1, r2 := rotationRows(q, {1, 1, 1}, center)
    gpuAppend(.CAPSULE, {r0, r1, r2, linearColor(color), {half_length, radius, 0, 0}, gpuMaterial()})
}

// A world space triangle with its face normal (both sides are drawn, the shader turns the normal toward the eye)
GpuAppendTriangle :: proc(a, b, c: Vec3, color: Vec4) {
    n: Vec3 = Vec3Normalize(Vec3Cross(b - a, c - a))
    gpuAppend(.TRIANGLE, {{a.x, a.y, a.z, 1}, {b.x, b.y, b.z, 1}, {c.x, c.y, c.z, 1}, linearColor(color), {n.x, n.y, n.z, 0}, gpuMaterial()})
}

// The rotation that takes the local x axis to `axis` (unit)
GpuAxisRotation :: proc "contextless" (axis: Vec3) -> b3.Quat {
    d: f32 = axis.x
    if d < -0.9999 { return quaternion(w = 0, x = 0, y = 1, z = 0) }
    c: Vec3 = Vec3Cross({1, 0, 0}, axis)
    q: b3.Quat = quaternion(w = 1 + d, x = c.x, y = c.y, z = c.z)
    length: f32 = math.sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z)
    return quaternion(w = q.w / length, x = q.x / length, y = q.y / length, z = q.z / length)
}

// The centre of an instance, for the far to near order of the transparent ones
@(private="file")
instanceCenter :: proc "contextless" (kind: GpuKind, instance: ^GpuInstance) -> Vec3 {
    if kind == .TRIANGLE {
        return (instance.row0.xyz + instance.row1.xyz + instance.row2.xyz) / 3
    }
    return {instance.row0.w, instance.row1.w, instance.row2.w}
}

// End of the frame's recording: the transparent instances of each kind far to near from `eye` (insertion sort on the distances: a frame has
// few of them; larger runs keep their order)
GpuSceneFinish :: proc(eye: Vec3) {
    // Triangles keep the order they were drawn in: samples draw a hull over a hull in the same planes (Box Hull draws the
    // computed hull, then the box over it) and the later one must win, which a sort by the centre of each triangle breaks
    for kind in ([]GpuKind{.CUBE, .SPHERE, .CAPSULE}) {
        opaque, _ := GpuSceneInstances(kind)
        sortNearFirst(kind, opaque, eye)
    }
    for kind in GpuKind {
        _, clear := GpuSceneInstances(kind)
        if len(clear) < 2 || len(clear) > 4096 { continue }
        keys: []f32 = gpu_keys[:len(clear)]
        for &instance, i in clear {
            d: Vec3 = instanceCenter(kind, &instance) - eye
            keys[i] = Vec3Dot(d, d)
        }
        for i in 1 ..< len(clear) {
            key: f32 = keys[i]
            value: GpuInstance = clear[i]
            j: int = i - 1
            for j >= 0 && keys[j] < key {
                keys[j + 1] = keys[j]
                clear[j + 1] = clear[j]
                j -= 1
            }
            keys[j + 1] = key
            clear[j + 1] = value
        }
    }
}

// The opaque instances are drawn near to far, so the depth test of the GPU rejects the hidden fragments before they are shaded
// (Large Pyramid on a Steam Deck: 0.22 to 0.26 ms less per frame on Karl2D GL and raylib, the sort included)
@(private="file")
gpu_sort_pairs: [2][GPU_SHAPE_CAPACITY][2]u32       // distance key, index; back and forth between the passes
@(private="file")
gpu_sort_scratch: [GPU_SHAPE_CAPACITY]GpuInstance

// A stable radix sort on the top 16 bits of the squared distance (a positive float keeps its order as bits; 7 bits of mantissa are
// about 1 % of the distance, enough for an order of draws). Kinds with more instances than GPU_SHAPE_CAPACITY (mesh triangles) stay
// as they are; `GpuSceneFinish` sorts the cubes, spheres and capsules only.
@(private="file")
sortNearFirst :: proc(kind: GpuKind, opaque: []GpuInstance, eye: Vec3) {
    n: int = len(opaque)
    if n < 2 || n > GPU_SHAPE_CAPACITY { return }
    a: [][2]u32 = gpu_sort_pairs[0][:n]
    b: [][2]u32 = gpu_sort_pairs[1][:n]
    for &instance, i in opaque {
        d: Vec3 = instanceCenter(kind, &instance) - eye
        a[i] = {transmute(u32)Vec3Dot(d, d) >> 16, u32(i)}
    }
    for pass in 0 ..< 2 {
        shift: u32 = u32(pass * 8)
        counts: [257]int
        for p in a { counts[((p[0] >> shift) & 0xFF) + 1] += 1 }
        for k in 1 ..< 257 { counts[k] += counts[k - 1] }
        for p in a {
            k: u32 = (p[0] >> shift) & 0xFF
            b[counts[k]] = p
            counts[k] += 1
        }
        a, b = b, a
    }
    for p, i in a { gpu_sort_scratch[i] = opaque[p[1]] }
    copy(opaque, gpu_sort_scratch[:n])
}

// What the shaders take besides the instances
GpuFrame :: struct {
    eye:          Vec3,
    target:       Vec3,
    up:           Vec3,
    fov_degrees:  f32,
    near, far:    f32,
    view:         matrix[4, 4]f32,      // world to view (the camera looks along -z), as rlgl and the Karl2D layer build it
    sun_dir:      Vec3,                 // toward the sun
    sun:          [4]f32,               // radiance rgb (colour * strength * pi, as DrawScene), a: 0 for the IBL, else the flat ambient
    sky:          [2]f32,               // Preetham turbidity, the below horizon fade
    ibl_version:  int,                  // of the atlas in gpu_ibl: a drawer uploads GpuIblPixels when its copy is older
    right, look:  Vec3,                 // the camera's right and viewing direction, for GpuSkyCorners
    tan_half_fov: f32,                  // vertical
    tone:         [2]f32,               // AgX exposure EV, saturation
    grid_offset:  [4]f32,               // geom.glsl: the grid's origin (0 here: the draw origin of the samples is the world origin)
    ao:           bool,                 // the drawer runs the ambient occlusion passes with `gtao`
    ao_resolution: GpuAoResolution,     // AUTO: the drawer asks `GpuAoResolve`
    float_target: bool,                 // `GpuRenderSettings.float_target`
    msaa:         bool,                 // `GpuRenderSettings.msaa`
    dither:       bool,                 // `GpuRenderSettings.dither`
    msaa_prepass: bool,                 // `GpuRenderSettings.msaa_prepass`
    gtao:         rlight.GtaoSettings,
}

// The resolution of the AO main and denoise passes: AUTO (the default) measures them and takes half when full costs more than rendering's
// GTAO_AUTO_BUDGET_MS (`gpu_ao_auto`, decided once per view size and quality, kept across a reset of the settings)
GpuAoResolution :: enum {
    AUTO,
    FULL,
    HALF,
}

gpu_ao_auto: rlight.GtaoAuto

// For a drawer before its AO passes on a target of `width` x `height`: sets `frame.gtao.half_resolution` for AUTO, and answers whether
// this frame's passes are to be timed (between two GPU waits, then `GpuAoTimed`)
GpuAoResolve :: proc(frame: ^GpuFrame, width, height: int) -> (time_it: bool) {
    if frame.ao_resolution != .AUTO { return false }
    time_it = rlight.GtaoAutoBegin(&gpu_ao_auto, frame.gtao, width, height)
    frame.gtao.half_resolution = !time_it && rlight.GtaoAutoHalf(gpu_ao_auto)
    return
}

// The milliseconds of the AO passes on a frame `GpuAoResolve` asked to time
GpuAoTimed :: proc(ms: f32) {
    rlight.GtaoAutoAdd(&gpu_ao_auto, ms)
}

GpuFrameOf :: proc(camera: ^Camera) -> (frame: GpuFrame) {
    frame.eye = camera.eye
    frame.target = camera.eye - camera.forward
    frame.up = camera.up
    frame.fov_degrees = camera.fov * math.DEG_PER_RAD
    frame.near, frame.far = camera.near, camera.far
    r: Vec3 = camera.right
    u: Vec3 = camera.up
    f: Vec3 = camera.forward
    frame.view = {
        r.x, r.y, r.z, -Vec3Dot(r, camera.eye),
        u.x, u.y, u.z, -Vec3Dot(u, camera.eye),
        f.x, f.y, f.z, -Vec3Dot(f, camera.eye),
        0, 0, 0, 1,
    }
    settings: GpuRenderSettings = gpu_render
    frame.sun_dir = Vec3Normalize(settings.sun_dir)
    radiance: Vec3 = GPU_SUN_COLOR * (settings.sun_strength * math.PI)
    frame.sun = {radiance.x, radiance.y, radiance.z, 0 if settings.ibl else GPU_FLAT_AMBIENT}
    frame.tone = {settings.exposure, settings.saturation}
    frame.ao = settings.ao
    frame.float_target = settings.float_target
    frame.msaa = settings.msaa
    frame.dither = settings.dither
    frame.msaa_prepass = settings.msaa_prepass
    frame.gtao = rlight.GTAO_DEFAULT
    frame.gtao.quality = settings.ao_quality
    frame.ao_resolution = settings.ao_resolution
    frame.gtao.half_resolution = settings.ao_resolution == .HALF
    GpuIblUpdate(frame.sun_dir, settings.turbidity)
    frame.sky = {settings.turbidity, GpuSkyFade(frame.sun_dir)}
    frame.ibl_version = gpu_ibl.version
    frame.right = camera.right
    frame.look = -camera.forward
    frame.tan_half_fov = math.tan(camera.fov * 0.5)
    return
}

// The sky is one triangle at infinity over the whole view (sky.glsl draws the full screen triangle of ndc (-1, -1), (3, -1), (-1, 3)): the
// world directions of its corners. A drawer projects them with w = 0 (on the screen whatever the backend's row order) and puts them on
// the far plane.
GpuSkyCorners :: proc "contextless" (frame: GpuFrame, aspect: f32) -> [3]Vec3 {
    x: Vec3 = frame.right * (frame.tan_half_fov * aspect)
    y: Vec3 = frame.up * frame.tan_half_fov
    return {frame.look - x - y, frame.look + 3 * x - y, frame.look - x + 3 * y}
}

// The unit cube the cubes and the impostor proxies are drawn with: corners at +-0.5, outward counter clockwise faces
GPU_CUBE_CORNERS :: [8][3]f32{{-0.5, -0.5, -0.5}, {0.5, -0.5, -0.5}, {-0.5, 0.5, -0.5}, {0.5, 0.5, -0.5}, {-0.5, -0.5, 0.5}, {0.5, -0.5, 0.5}, {-0.5, 0.5, 0.5}, {0.5, 0.5, 0.5}}
GPU_CUBE_INDICES :: [36]u16{
    0, 4, 6, 0, 6, 2,     // x-
    1, 3, 7, 1, 7, 5,     // x+
    0, 1, 5, 0, 5, 4,     // y-
    2, 6, 7, 2, 7, 3,     // y+
    0, 2, 3, 0, 3, 1,     // z-
    4, 5, 7, 4, 7, 6,     // z+
}
// A triangle instance's corners pick its rows by these weights
GPU_TRIANGLE_CORNERS :: [3][3]f32{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}
