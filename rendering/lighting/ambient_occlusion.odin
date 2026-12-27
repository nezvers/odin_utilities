package render_lighting

// Ground truth ambient occlusion (XeGTAO, as the official Box3D samples port it: gfx/gtao.c and shaders/post/gtao_*.glsl), framework agnostic: the
// settings, the quality tiers and the constants every pass of rendering/shaders' `r_gtao_*` reads. The samples run compute shaders; GL 3.3, WebGL 2
// and the Karl2D layer have none, so a drawer runs the same arithmetic as full screen fragment passes:
//
//   1. its own depth prepass writes the positive linear view depth of the opaque surfaces (cleared to GTAO_SKY_DEPTH) into a float target,
//   2. GTAO_DEPTH_LEVELS - 1 passes make the smaller depth levels (`r_gtao_prefilter`, each half the size of the one before; level 0 is the prepass),
//   3. the main pass (`r_gtao_main`) writes the noisy visibility term and the packed edges,
//   4. `denoise_passes` passes of `r_gtao_denoise` blur along the edges, the last one scales by GTAO_OCCLUSION_SCALE.
//   5. with `half_resolution`, steps 3 and 4 run on a view half the size whose depth is level 1 (the levels shift by one, the main pass
//      reads up to level 3 of it: `R_GTAO_TOP_LEVEL 3`), and `r_gtao_upsample` brings the visibility back to the full view, weighted by depth.
//
// The shading multiplies only the ambient (image based) light by the result, read at the fragment's own pixel, as XeGTAO does.

import "core:math"

// What the prepass clears to: sky pixels are far away and stay defined in the depth arithmetic
GTAO_SKY_DEPTH :: f32(1.0e9)
// The depth levels of the main pass: the prepass and four smaller ones
GTAO_DEPTH_LEVELS :: 5
// The noisy term is stored divided by it (it can go over 1) and the final denoise multiplies it back
GTAO_OCCLUSION_SCALE :: f32(1.5)
GTAO_MAX_DENOISE_PASSES :: 5
// vec4 rows of the constants (`GtaoUniforms`)
GTAO_UNIFORM_ROWS :: 5

// Slices and steps per slice of the main pass: Medium 2 x 2, High 3 x 3 (the samples' default), Ultra 9 x 3 (XeGTAO's)
GtaoQuality :: enum u8 { Medium, High, Ultra }

GtaoSettings :: struct {
    radius:          f32,     // world units
    falloff:         f32,     // the part of the radius over which an occluder fades out
    radius_mul:      f32,
    final_power:     f32,
    blur_beta:       f32,     // the weight of the centre pixel in a denoise pass
    sample_power:    f32,     // how the steps crowd toward the centre
    thin_occluder:   f32,
    mip_offset:      f32,     // log2 of the step length in pixels where the depth levels start to be used
    quality:         GtaoQuality,
    denoise_passes:  int,
    half_resolution: bool,    // main and denoise passes on a quarter of the pixels, then a depth aware upsample
}

// The knobs of gfx/gtao.c (XeGTAO_Types.esh defaults, quality High)
GTAO_DEFAULT :: GtaoSettings{
    radius = 0.5, falloff = 0.615, radius_mul = 1.457, final_power = 2.2, blur_beta = 1.2, sample_power = 2.0, thin_occluder = 0.0,
    mip_offset = 3.30, quality = .High, denoise_passes = 3,
}

// The constants of every pass, as vec4 rows for a uniform array (`R_GTAO_U(i)` of the shaders):
//   0: pixel size x, y (1 / viewport), ndc to view mul x, y
//   1: ndc to view add x, y, mul times pixel size x, y
//   2: effect radius, falloff, radius mul, final power
//   3: sample power, thin occluder, mip offset, slices
//   4: steps per slice, blur beta, viewport width, height
GtaoUniforms :: [GTAO_UNIFORM_ROWS][4]f32

// How many main pass programs with the settings as constants a glue keeps (rendering/shaders `AmbientOcclusionSettingsHead`, 0.19 ms
// less a frame on a Steam Deck): one per setting in use, made at its first frame. A setting that finds the slots full draws with the program
// that reads the rows, so many settings (a `ModelDraw` radius per model) never compile again and again.
GTAO_BAKED_PROGRAMS :: 4

// What a main pass program with the settings as constants is made for: rows 2 and 3 (without the slice count) of the rows the pass gets,
// and whether it runs on the half view (its program reads one level less)
GtaoBakedKey :: struct {
    row2: [4]f32,
    row3: [4]f32,
    half: bool,
}

GtaoBakedKeyOf :: proc(rows: GtaoUniforms, half: bool) -> GtaoBakedKey {
    return {row2 = rows[2], row3 = {rows[3][0], rows[3][1], rows[3][2], 0}, half = half}
}

// The share of a model's bounding radius that the occlusion reaches in `ModelDraw` of the glues: across the model (the hole of a torus, the
// space between a figure's legs), so a model of any scale gets the same look; a quarter or a half of it left the demo's torus almost open
// (20 pixels darker at a half)
GTAO_MODEL_RADIUS_SHARE :: f32(1.0)

// The settings of the ambient occlusion of one model (`ModelDraw(..., ambient_occlusion = true)` of both glues): GTAO_DEFAULT with the radius
// scaled to the model's bounding sphere
GtaoModelSettings :: proc(model_radius: f32) -> GtaoSettings {
    settings: GtaoSettings = GTAO_DEFAULT
    settings.radius = max(model_radius * GTAO_MODEL_RADIUS_SHARE, 1e-4)
    return settings
}

GtaoSlices :: proc(quality: GtaoQuality) -> (slices: int, steps: int) {
    switch quality {
    case .Medium: return 2, 2
    case .Ultra: return 9, 3
    case .High: return 3, 3
    }
    return 3, 3
}

// The constants of a perspective view of `fov_y_degrees` (vertical) on a viewport of `width` x `height` pixels. Pixel row 0 is the top in the
// samples (and on D3D11); `rows_up` is for a target whose row 0 is the bottom (an OpenGL framebuffer), so the view positions come out as they
// are and not mirrored (the shaders turn the normals they rebuild from depth toward the eye, which the mirrored order of the rows flips).
GtaoConstants :: proc(settings: GtaoSettings, fov_y_degrees: f32, width, height: int, rows_up: bool = false) -> (u: GtaoUniforms) {
    assert(width > 0 && height > 0)
    tan_y: f32 = math.tan(fov_y_degrees * math.RAD_PER_DEG * 0.5)
    tan_x: f32 = tan_y * f32(width) / f32(height)
    pixel: [2]f32 = {1 / f32(width), 1 / f32(height)}
    mul: [2]f32 = {tan_x * 2, tan_y * (2 if rows_up else -2)}
    add: [2]f32 = {tan_x * -1, -tan_y if rows_up else tan_y}
    slices, steps := GtaoSlices(settings.quality)
    u[0] = {pixel.x, pixel.y, mul.x, mul.y}
    u[1] = {add.x, add.y, mul.x * pixel.x, mul.y * pixel.y}
    u[2] = {settings.radius, settings.falloff, settings.radius_mul, settings.final_power}
    u[3] = {settings.sample_power, settings.thin_occluder, settings.mip_offset, f32(slices)}
    u[4] = {f32(steps), settings.blur_beta, f32(width), f32(height)}
    return
}

// The size of depth level `level` of a `width` x `height` prepass (as a mip chain: halved, at least 1)
GtaoLevelSize :: proc(width, height, level: int) -> (w: int, h: int) {
    return max(width >> uint(level), 1), max(height >> uint(level), 1)
}

// Half resolution chosen by measuring (`GtaoAuto*`): the full resolution passes are timed on a few frames, and when their median costs more
// than the budget the AO runs at half resolution. A GPU that is fast enough keeps the sharper term; a Steam Deck (about 4 ms at High) and a
// browser drawing WebGL on the CPU get half. Measured again when the view size or the quality changes, never while it runs otherwise.
GTAO_AUTO_BUDGET_MS :: 1.5      // a tenth of a 60 Hz frame; a desktop GPU needs about 0.5 ms at High on 1280 x 720
GTAO_AUTO_WARM :: 30            // frames before the timing: shaders compiled, targets made, the GPU clocked up
GTAO_AUTO_SAMPLES :: 9

// How a drawer picks `half_resolution`: Auto measures (`GtaoAuto*`, full until decided), Full and Half force it
GtaoResolution :: enum u8 { Auto, Full, Half }

GtaoAuto :: struct {
    width, height: int,         // what the decision is for
    quality: GtaoQuality,
    frames: int,
    count: int,
    samples: [GTAO_AUTO_SAMPLES]f32,
    decided: bool,
    half: bool,
}

// Called once a frame before the passes: true when this frame's passes are to be timed (at full resolution) and given to `GtaoAutoAdd`
GtaoAutoBegin :: proc(a: ^GtaoAuto, settings: GtaoSettings, width, height: int) -> (time_it: bool) {
    if a.width != width || a.height != height || a.quality != settings.quality {
        a^ = {width = width, height = height, quality = settings.quality}
    }
    if a.decided { return false }
    a.frames += 1
    return a.frames > GTAO_AUTO_WARM
}

// The milliseconds the full resolution passes took on a frame that `GtaoAutoBegin` asked to time
GtaoAutoAdd :: proc(a: ^GtaoAuto, ms: f32) {
    if a.decided || a.count >= GTAO_AUTO_SAMPLES { return }
    a.samples[a.count] = ms
    a.count += 1
    if a.count < GTAO_AUTO_SAMPLES { return }
    // the median: a frame the system interrupted must not decide
    a.half = GtaoAutoMedian(a^) > GTAO_AUTO_BUDGET_MS
    a.decided = true
}

// The median of the timed frames in milliseconds (0 before all were timed)
GtaoAutoMedian :: proc(a: GtaoAuto) -> f32 {
    if a.count < GTAO_AUTO_SAMPLES { return 0 }
    sorted: [GTAO_AUTO_SAMPLES]f32 = a.samples
    for i in 1 ..< GTAO_AUTO_SAMPLES {
        for j := i; j > 0 && sorted[j] < sorted[j - 1]; j -= 1 { sorted[j], sorted[j - 1] = sorted[j - 1], sorted[j] }
    }
    return sorted[GTAO_AUTO_SAMPLES / 2]
}

// Whether the passes run at half resolution now (full until decided)
GtaoAutoHalf :: proc(a: GtaoAuto) -> bool {
    return a.decided && a.half
}

// `half_resolution` of `settings` from a resolution choice, for a frame of `width` x `height`; true when the caller times this frame's passes
// (between two GPU waits) and gives the milliseconds to `GtaoAutoAdd`. Auto runs at full resolution until it decided.
GtaoResolve :: proc(a: ^GtaoAuto, resolution: GtaoResolution, settings: ^GtaoSettings, width, height: int) -> (time_it: bool) {
    switch resolution {
    case .Full: settings.half_resolution = false
    case .Half: settings.half_resolution = true
    case .Auto:
        time_it = GtaoAutoBegin(a, settings^, width, height)
        settings.half_resolution = GtaoAutoHalf(a^)
    }
    return
}

// The size the main and denoise passes run at: the view, or depth level 1 with `half_resolution`; GtaoConstants takes it
GtaoPassSize :: proc(settings: GtaoSettings, width, height: int) -> (w: int, h: int) {
    return GtaoLevelSize(width, height, 1 if settings.half_resolution else 0)
}

// The number of denoise passes that run (1 ..= GTAO_MAX_DENOISE_PASSES)
GtaoDenoisePasses :: proc(settings: GtaoSettings) -> int {
    return clamp(settings.denoise_passes, 1, GTAO_MAX_DENOISE_PASSES)
}
