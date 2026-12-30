package render_scene

// Sun shadows of the scene, in three modes:
//   OFF       no shadow map, nothing drawn or read
//   SIMPLE    the fastest that still looks right: one map fitted to the near part of the view, one 2x2 compare per fragment (one hardware compare)
//   CASCADED  the official samples' shadows (gfx/shadow.c, shaders/common/shadow_*.glsl): four cascades with PSSM splits, texel snapped so
//             edges do not crawl, normal offset lookups, the 7x7 kernel of 16 bilinear compare taps, a blend between cascades
// The official renderer keeps depth in a depth texture array; here it is one depth texture with the cascades in its four quadrants (an array
// and a texture per cascade were measured slower on a Steam Deck, TODO.md), read with a comparison sampler. The fit (splits, slice spheres,
// texel snap, rows, biases) is rendering/lighting's; this file holds the modes, distances and sizes and the atlas row the shaders read.

import rlight "../lighting"

ShadowMode :: enum u8 { OFF, SIMPLE, CASCADED }

SHADOW_CASCADES :: 4                 // SHADOW_CASCADE_COUNT
SHADOW_CASCADE_SIZE :: 2048          // texels of one cascade (four quadrants of a 4096 depth map)
SHADOW_SIMPLE_SIZE :: 2048
SHADOW_SPLIT_NEAR :: 10.0            // SHADOW_SPLIT_NEAR, view distances
SHADOW_SPLIT_FAR :: 50.0             // SHADOW_SPLIT_FAR
SHADOW_SIMPLE_FAR :: 30.0            // the one map of SIMPLE covers the view up to here
SHADOW_LAMBDA :: rlight.SHADOW_SPLIT_LAMBDA
// The row of the sky atlas (sky.odin) the shaders read the shadow values from, and its texels:
//   0 .. 11  cascade c: its three matrix rows at 3c .. 3c + 2
//   12       far view distance of each cascade   13  one texel in world units   14  depth bias in light depth units
//   15       (mode, cascade count, cascade size in texels, map size in texels)   16  the camera's viewing direction
SHADOW_ROW :: rlight.ENVIRONMENT_HEIGHT
SHADOW_TEXELS :: 17

Shadow :: struct {
    mode:     ShadowMode,
    count:    int,                    // cascades drawn: 0, 1 or 4
    size:     int,                    // texels of one cascade
    map_size: int,                    // texels of the depth map (4 cascades: 2 x 2 quadrants)
    fits:     [SHADOW_CASCADES]rlight.ShadowFit,
}

// The settings of a mode (count 0: none)
ShadowSettingsOf :: proc "contextless" (frame: Frame, mode: ShadowMode) -> rlight.ShadowSettings {
    switch mode {
    case .OFF:
        return {}
    case .SIMPLE:
        return {cascades = 1, size = SHADOW_SIMPLE_SIZE, near = frame.near, far = SHADOW_SIMPLE_FAR}
    case .CASCADED:
        return {cascades = SHADOW_CASCADES, size = SHADOW_CASCADE_SIZE, near = SHADOW_SPLIT_NEAR, far = SHADOW_SPLIT_FAR, lambda = SHADOW_LAMBDA}
    }
    return {}
}

// The fits of the mode for the frame (`aspect` of the picture)
ShadowFit :: proc "contextless" (frame: Frame, aspect: f32, mode: ShadowMode) -> (s: Shadow) {
    s.mode = mode
    settings: rlight.ShadowSettings = ShadowSettingsOf(frame, mode)
    view: rlight.ShadowView = {eye = frame.eye, look = frame.look, right = frame.right, up = frame.up, tan_half_fov = frame.tan_half_fov, aspect = aspect}
    s.fits, s.count = rlight.ShadowFitCascades(view, frame.sun_dir, settings)
    s.size = settings.size
    s.map_size = s.count > 1 ? 2 * settings.size : settings.size
    return
}

// The texels of SHADOW_ROW
ShadowTexels :: proc "contextless" (s: Shadow, frame: Frame) -> (texels: [SHADOW_TEXELS][4]f32) {
    for c in 0 ..< SHADOW_CASCADES {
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
