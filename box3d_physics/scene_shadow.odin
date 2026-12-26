package box3d_odin

// Sun shadows of the GPU scene, in three modes:
//   OFF       no shadow map, nothing drawn or read
//   SIMPLE    the fastest that still looks right: one map fitted to the near part of the view, one 2x2 compare per fragment (one hardware compare)
//   CASCADED  the official samples' shadows (gfx/shadow.c, shaders/common/shadow_*.glsl): four cascades with PSSM splits, texel snapped
//             so edges do not crawl, normal offset lookups, the 7x7 kernel of 16 bilinear compare taps, a blend between cascades
// The official renderer keeps depth in a depth texture array read with a comparison sampler. Here it is one depth texture with the
// cascades in its four quadrants, read with a comparison sampler too (one hardware compare per tap, `B3_SHADOW_TAP` of
// shaders/shapes.glsl): on raylib the `ShadowMap` of rendering/glue_raylib, on Karl2D the layer's sun shadow with these splits. The light matrices map a world point to (x, y) in [-1, 1] of the cascade and its depth from the sun's side in [0, 1]
// (orthographic: three rows). The fit itself (splits, slice spheres, texel snap, rows, biases) is rendering's (`rendering/lighting`, the same
// as the Karl2D layer's); this file keeps box3d's choices of mode, distances and sizes and the atlas row the shaders read.

import rlight "../rendering/lighting"

GpuShadowMode :: enum u8 { OFF, SIMPLE, CASCADED }

GPU_SHADOW_CASCADES :: 4                 // SHADOW_CASCADE_COUNT
GPU_SHADOW_CASCADE_SIZE :: 2048          // texels of one cascade (the official 4096 in a depth array; here four quadrants of a 4096 depth map)
GPU_SHADOW_SIMPLE_SIZE :: 2048
GPU_SHADOW_SPLIT_NEAR :: 10.0            // SHADOW_SPLIT_NEAR, view distances
GPU_SHADOW_SPLIT_FAR :: 50.0             // SHADOW_SPLIT_FAR
GPU_SHADOW_SIMPLE_FAR :: 30.0            // the one map of SIMPLE covers the view up to here
GPU_SHADOW_LAMBDA :: rlight.SHADOW_SPLIT_LAMBDA
// The row of the scene data texture (the IBL atlas, scene_ibl.odin) the shaders read the shadow values from, and its texels:
//   0 .. 11  cascade c: its three matrix rows at 3c .. 3c + 2
//   12       far view distance of each cascade   13  one texel in world units   14  depth bias in light depth units
//   15       (mode, cascade count, cascade size in texels, map size in texels)   16  the camera's viewing direction
GPU_SHADOW_ROW :: GPU_IBL_HEIGHT - 1
GPU_SHADOW_TEXELS :: 17

// `-define:B3_SHADOW=off|simple|cascaded` picks the start mode; else a browser page gets SIMPLE (it draws on whatever GPU it gets, and the
// test pages run on the CPU), everything else CASCADED as the official samples
B3_SHADOW :: #config(B3_SHADOW, "")

when B3_SHADOW == "off" {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.OFF
} else when B3_SHADOW == "simple" {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.SIMPLE
} else when B3_SHADOW == "cascaded" {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.CASCADED
} else when ODIN_OS == .JS {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.SIMPLE
} else {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.CASCADED
}

gpu_shadow_mode: GpuShadowMode = GPU_SHADOW_DEFAULT

GpuShadow :: struct {
    mode:     GpuShadowMode,
    count:    int,                    // cascades drawn: 0, 1 or 4
    size:     int,                    // texels of one cascade
    map_size: int,                    // texels of the depth map (4 cascades: 2 x 2 quadrants)
    fits:     [GPU_SHADOW_CASCADES]rlight.ShadowFit,
}

// The settings of a mode (count 0: none)
GpuShadowSettings :: proc "contextless" (frame: GpuFrame, mode: GpuShadowMode) -> rlight.ShadowSettings {
    switch mode {
    case .OFF:
        return {}
    case .SIMPLE:
        return {cascades = 1, size = GPU_SHADOW_SIMPLE_SIZE, near = frame.near, far = GPU_SHADOW_SIMPLE_FAR}
    case .CASCADED:
        return {cascades = GPU_SHADOW_CASCADES, size = GPU_SHADOW_CASCADE_SIZE, near = GPU_SHADOW_SPLIT_NEAR, far = GPU_SHADOW_SPLIT_FAR, lambda = GPU_SHADOW_LAMBDA}
    }
    return {}
}

// FitShadows for the mode in use (`aspect` of the picture)
GpuShadowFit :: proc "contextless" (frame: GpuFrame, aspect: f32, mode: GpuShadowMode) -> (s: GpuShadow) {
    s.mode = mode
    settings: rlight.ShadowSettings = GpuShadowSettings(frame, mode)
    view: rlight.ShadowView = {eye = frame.eye, look = frame.look, right = frame.right, up = frame.up, tan_half_fov = frame.tan_half_fov, aspect = aspect}
    s.fits, s.count = rlight.ShadowFitCascades(view, frame.sun_dir, settings)
    s.size = settings.size
    s.map_size = s.count > 1 ? 2 * settings.size : settings.size
    return
}

// The texels of GPU_SHADOW_ROW
GpuShadowTexels :: proc "contextless" (s: GpuShadow, frame: GpuFrame) -> (texels: [GPU_SHADOW_TEXELS][4]f32) {
    for c in 0 ..< GPU_SHADOW_CASCADES {
        f: rlight.ShadowFit = s.fits[c]
        for k in 0 ..< 3 { texels[3 * c + k] = f.rows[k] }
        texels[12][c] = f.far
        texels[13][c] = f.texel_world
        texels[14][c] = f.depth_bias
    }
    texels[15] = {f32(s.mode), f32(s.count), f32(s.size), f32(s.map_size)}
    texels[16] = {frame.look.x, frame.look.y, frame.look.z, 0}
    return
}
