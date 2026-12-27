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

// The size the main and denoise passes run at: the view, or depth level 1 with `half_resolution`; GtaoConstants takes it
GtaoPassSize :: proc(settings: GtaoSettings, width, height: int) -> (w: int, h: int) {
    return GtaoLevelSize(width, height, 1 if settings.half_resolution else 0)
}

// The number of denoise passes that run (1 ..= GTAO_MAX_DENOISE_PASSES)
GtaoDenoisePasses :: proc(settings: GtaoSettings) -> int {
    return clamp(settings.denoise_passes, 1, GTAO_MAX_DENOISE_PASSES)
}
