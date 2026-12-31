package render_scene

// The settings and the per frame values of a scene: the sun, the tone curve, the sky light, ambient occlusion, the float scene target with
// MSAA. The look is the official Box3D samples' (InitRenderer of samples/gfx/renderer.c); a caller owns one `Settings` (a render panel edits
// it) and makes a `Frame` from it and its camera every frame.

import "core:math"
import rlight "../lighting"
import rshaders "../shaders"

Vec3 :: [3]f32

SUN_DIRECTION :: Vec3{0.5, 0.8, 0.4}
SUN_COLOR :: Vec3{8.0, 7.6, 6.8}
SUN_STRENGTH :: 0.8
EXPOSURE_EV :: -2.5
// 1.4 is the official samples' answer to AgX's desaturation; the GT curve (rendering's default) keeps the colours
SATURATION :: 1.4 when rshaders.R_TONE_CURVE == "agx" else 1.0
FLAT_AMBIENT :: 0.10            // sun.ambient: the flat ambient of the official shaders when the sky light is off
GRID_CELL :: 1.0                // the cell of the procedural ground grid
DEFAULT_METALLIC :: 0.0
DEFAULT_ROUGHNESS :: 0.5

// the samples per pixel of the float scene target with `Settings.msaa` (SCENE_SAMPLE_COUNT of the official scene_target.h)
SCENE_SAMPLES :: 4

// The resolution of the AO main and denoise passes: AUTO measures them and takes half when full costs more than rendering's
// GTAO_AUTO_BUDGET_MS (the caller's `rlight.GtaoAuto`, decided once per view size and quality)
AoResolution :: enum {
    AUTO,
    FULL,
    HALF,
}

// The render settings, read by `FrameMake` every frame. A new sun direction or turbidity bakes the sky light again (about 70 ms optimised).
Settings :: struct {
    sun_dir:      Vec3,     // toward the sun, any length
    sun_strength: f32,
    exposure:     f32,      // EV
    saturation:   f32,
    turbidity:    f32,
    ibl:          bool,     // false: the flat ambient FLAT_AMBIENT
    // ground truth ambient occlusion of the ambient light (rendering's GtaoSettings): a depth prepass of the opaque shapes and the passes,
    // the shading multiplies its ambient by the result
    ao:            bool,
    ao_quality:    rlight.GtaoQuality,
    ao_resolution: AoResolution,
    // the opaque and transparent shapes go into a float target and one pass tone maps it (the official order); false tone maps per fragment,
    // as where there is no float target (the raylib web build): kept for measuring what the target costs
    float_target: bool,
    // the float target is multisampled (SCENE_SAMPLES): spheres and capsules write their silhouette coverage as alpha to coverage, the
    // target is resolved before the tone map; false keeps the blended silhouettes (measuring)
    msaa:         bool,
    // the tone map pass dithers (rendering's r_dither, against bands in slow gradients); test pictures turn it off: dithered PNGs are about
    // four times larger
    dither:       bool,
    // a depth only pass of the rasterized opaque shapes (PREPASS_KINDS) into the multisampled target before they are shaded, so each sample
    // is shaded once. Steam Deck, box3d Large Pyramid, AO off / High: raylib 2.82 -> 2.50 / 6.37 -> 6.02 ms, Karl2D GL 2.83 -> 2.45 / 6.61
    // -> 6.27; a desktop GPU 0.03 to 0.05 ms
    msaa_prepass: bool,
    // true: the drawers write no tile masks for the local lights (lights.odin), every pixel loops over every light (for comparing the two)
    light_tiles_off: bool,
}

SETTINGS_DEFAULT :: Settings{sun_dir = SUN_DIRECTION, sun_strength = SUN_STRENGTH, exposure = EXPOSURE_EV, saturation = SATURATION, turbidity = rlight.SKY_TURBIDITY, ibl = true, ao = true, ao_quality = .High, float_target = true, msaa = true, dither = true, msaa_prepass = true}

// The direction toward the sun as a panel shows it: degrees from +x toward +z, degrees above the horizon
SunAngles :: proc "contextless" (sun_dir: Vec3) -> (azimuth, elevation: f32) {
    d: Vec3 = normalize(sun_dir)
    return math.atan2(d.z, d.x) * math.DEG_PER_RAD, math.asin(clamp(d.y, -1, 1)) * math.DEG_PER_RAD
}

SunDirection :: proc "contextless" (azimuth, elevation: f32) -> Vec3 {
    a: f32 = azimuth * math.RAD_PER_DEG
    e: f32 = elevation * math.RAD_PER_DEG
    return {math.cos(e) * math.cos(a), math.sin(e), math.cos(e) * math.sin(a)}
}

// The camera of a frame: an orthonormal basis, `back` pointing from the target toward the eye (the view's +z)
View :: struct {
    eye:              Vec3,
    right, up, back:  Vec3,
    fov:              f32,      // vertical, radians
    near, far:        f32,
}

// What the shaders take besides the instances
Frame :: struct {
    eye:          Vec3,
    target:       Vec3,
    up:           Vec3,
    fov_degrees:  f32,
    near, far:    f32,
    view:         matrix[4, 4]f32,      // world to view (the camera looks along -z), as rlgl and the Karl2D layer build it
    sun_dir:      Vec3,                 // toward the sun
    sun:          [4]f32,               // radiance rgb (colour * strength * pi, as DrawScene), a: 0 for the sky light, else the flat ambient
    sky:          [2]f32,               // Preetham turbidity, the below horizon fade
    ibl_version:  int,                  // of the sky atlas: a drawer uploads `Sky.pixels` when its copy is older
    right, look:  Vec3,                 // the camera's right and viewing direction, for SkyCorners
    tan_half_fov: f32,                  // vertical
    tone:         [2]f32,               // exposure EV, saturation
    grid_offset:  [4]f32,               // the grid's origin
    ao:           bool,                 // the drawer runs the ambient occlusion passes with `gtao`
    ao_resolution: AoResolution,        // AUTO: the drawer asks `AoResolve`
    float_target: bool,                 // `Settings.float_target`
    msaa:         bool,                 // `Settings.msaa`
    dither:       bool,                 // `Settings.dither`
    msaa_prepass: bool,                 // `Settings.msaa_prepass`
    gtao:         rlight.GtaoSettings,
    lights:       [LIGHTS_MAX]Light,    // local lights (lights.odin, `FrameLightAdd`)
    light_count:  int,
    light_tiles_off: bool,              // `Settings.light_tiles_off`
}

// The frame of `view` under `settings`; bakes the sky light into `sky` when the sun or the turbidity moved
FrameMake :: proc(view: View, settings: Settings, sky: ^Sky) -> (frame: Frame) {
    frame.eye = view.eye
    frame.target = view.eye - view.back
    frame.up = view.up
    frame.fov_degrees = view.fov * math.DEG_PER_RAD
    frame.near, frame.far = view.near, view.far
    r: Vec3 = view.right
    u: Vec3 = view.up
    f: Vec3 = view.back
    frame.view = {
        r.x, r.y, r.z, -dot(r, view.eye),
        u.x, u.y, u.z, -dot(u, view.eye),
        f.x, f.y, f.z, -dot(f, view.eye),
        0, 0, 0, 1,
    }
    frame.sun_dir = normalize(settings.sun_dir)
    radiance: Vec3 = SUN_COLOR * (settings.sun_strength * math.PI)
    frame.sun = {radiance.x, radiance.y, radiance.z, 0 if settings.ibl else FLAT_AMBIENT}
    frame.tone = {settings.exposure, settings.saturation}
    frame.ao = settings.ao
    frame.float_target = settings.float_target
    frame.msaa = settings.msaa
    frame.dither = settings.dither
    frame.msaa_prepass = settings.msaa_prepass
    frame.light_tiles_off = settings.light_tiles_off
    frame.gtao = rlight.GTAO_DEFAULT
    frame.gtao.quality = settings.ao_quality
    frame.ao_resolution = settings.ao_resolution
    frame.gtao.half_resolution = settings.ao_resolution == .HALF
    SkyUpdate(sky, frame.sun_dir, settings.turbidity)
    frame.sky = {settings.turbidity, rlight.SkyFade(frame.sun_dir)}
    frame.ibl_version = sky.environment.version
    frame.right = view.right
    frame.look = -view.back
    frame.tan_half_fov = math.tan(view.fov * 0.5)
    return
}

// For a drawer before its AO passes on a target of `width` x `height`: sets `frame.gtao.half_resolution` for AUTO, and answers whether this
// frame's passes are to be timed (between two GPU waits, then `AoTimed`)
AoResolve :: proc(frame: ^Frame, auto: ^rlight.GtaoAuto, width, height: int) -> (time_it: bool) {
    if frame.ao_resolution != .AUTO { return false }
    time_it = rlight.GtaoAutoBegin(auto, frame.gtao, width, height)
    frame.gtao.half_resolution = !time_it && rlight.GtaoAutoHalf(auto^)
    return
}

// The milliseconds of the AO passes on a frame `AoResolve` asked to time
AoTimed :: proc(auto: ^rlight.GtaoAuto, ms: f32) {
    rlight.GtaoAutoAdd(auto, ms)
}

// The sky is one triangle at infinity over the whole view (the full screen triangle of ndc (-1, -1), (3, -1), (-1, 3)): the world directions
// of its corners. A drawer projects them with w = 0 (on the screen whatever the backend's row order) and puts them on the far plane.
SkyCorners :: proc "contextless" (frame: Frame, aspect: f32) -> [3]Vec3 {
    x: Vec3 = frame.right * (frame.tan_half_fov * aspect)
    y: Vec3 = frame.up * frame.tan_half_fov
    return {frame.look - x - y, frame.look + 3 * x - y, frame.look - x + 3 * y}
}

// The unit cube the cubes and the impostor proxies are drawn with: corners at +-0.5, outward counter clockwise faces
CUBE_CORNERS :: [8][3]f32{{-0.5, -0.5, -0.5}, {0.5, -0.5, -0.5}, {-0.5, 0.5, -0.5}, {0.5, 0.5, -0.5}, {-0.5, -0.5, 0.5}, {0.5, -0.5, 0.5}, {-0.5, 0.5, 0.5}, {0.5, 0.5, 0.5}}
CUBE_INDICES :: [36]u16{
    0, 4, 6, 0, 6, 2,     // x-
    1, 3, 7, 1, 7, 5,     // x+
    0, 1, 5, 0, 5, 4,     // y-
    2, 6, 7, 2, 7, 3,     // y+
    0, 2, 3, 0, 3, 1,     // z-
    4, 5, 7, 4, 7, 6,     // z+
}
// A triangle instance's corners pick its rows by these weights
TRIANGLE_CORNERS :: [3][3]f32{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}

@(private)
dot :: proc "contextless" (a, b: Vec3) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}

@(private)
cross :: proc "contextless" (a, b: Vec3) -> Vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

@(private)
normalize :: proc "contextless" (v: Vec3) -> Vec3 {
    length: f32 = math.sqrt(dot(v, v))
    if length < 1e-12 { return {} }
    return v / length
}

// The light a soft puff of albedo 1 sends to the eye under the frame's sun and sky, for particles and other sprites that have no normal
// (a caller multiplies its blended colours by it; emissive ones stay as they are). The sun with wrap lighting, (n.l + 1) / 2 averaged over
// the puff's sphere (1/2: a puff is lit through, not only on its sunny side), faded under the horizon as the sky fades it; the sky by its
// irradiance averaged over every direction (the first SH coefficient), or the flat ambient when the sky light is off. No shadow: a puff in
// the shade of a shape is lit as one in the open.
FrameDiffuseLight :: proc(frame: Frame, sky: ^Sky) -> Vec3 {
    sun, ambient := FrameLambertLight(frame, sky)
    return sun * 0.5 + ambient
}

// The sun's share of `FrameDiffuseLight` (what a shadow takes away)
FrameSunDiffuse :: proc(frame: Frame) -> Vec3 {
    return frame.sun.xyz / math.PI * frame.sky.y * 0.5
}

// The two parts of the light a Lambert surface of albedo 1 sends to the eye under the frame's sun and sky, for drawings that light their
// own normals in a simpler shader than the shapes' (impostor cards): `sun` times max(n.l, 0) toward `frame.sun_dir` (faded under the
// horizon as the sky fades it), plus `ambient`, the sky's irradiance averaged over every direction (the first SH coefficient) or the flat
// ambient when the sky light is off. No shadow, no occlusion, and the sky's direction (brighter above) is left out.
FrameLambertLight :: proc(frame: Frame, sky: ^Sky) -> (sun: Vec3, ambient: Vec3) {
    sun = frame.sun.xyz / math.PI * frame.sky.y
    if frame.sun.w > 0 { return sun, frame.sun.w }
    sh0: Vec3 = sky.pixels[rlight.ENVIRONMENT_SH_ROW * rlight.ENVIRONMENT_WIDTH].xyz
    // ShIrradiance averaged over the sphere keeps only band 0 (Y00 = 0.282095), and a Lambert surface sends E / pi
    return sun, sh0 * 0.282095 / math.PI
}
