package render_scene

// A few local lights (point and spot) for the forward shaders: up to LIGHTS_MAX in the frame, no shadows from them. Each is shaded by the same
// brdf as the sun with glTF's KHR_lights_punctual falloff (inverse square, windowed to `range`, a spot's cone smoothed between its two angles).
// More lights would go tiled or clustered forward (decided 2026-12-29). The drawers write the frame's lights into a row of the sky atlas
// (LIGHTS_ROW, `LightTexels`), the shaders read them with texel fetches (rendering/shaders `r_local_lights`).

import "core:math"

LIGHTS_MAX :: 64   // 1 + 3 * 64 texels fit the 256 texel wide row
LIGHTS_ROW :: SKY_HEIGHT - 1
LIGHTS_TEXELS :: 1 + 3 * LIGHTS_MAX
#assert(LIGHTS_TEXELS <= SKY_WIDTH)

Light :: struct {
    position:  Vec3,
    range:     f32,        // world units, the light reaches nothing beyond (0: unlimited, plain inverse square)
    color:     Vec3,       // linear radiance scale: colour times intensity
    direction: Vec3,       // a spot's axis, from the light toward where it shines (normalized by `LightTexels`)
    inner:     f32,        // spot cone half angles in radians: full inside `inner`, none beyond `outer`; outer 0: a point light
    outer:     f32,
}

// Adds a light to the frame; false when LIGHTS_MAX are there
FrameLightAdd :: proc(frame: ^Frame, light: Light) -> bool {
    if frame.light_count >= LIGHTS_MAX { return false }
    frame.lights[frame.light_count] = light
    frame.light_count += 1
    return true
}

// The texels of LIGHTS_ROW: texel 0 holds the count, then three texels a light:
//   (position, range)  (color, spot angle scale)  (direction, spot angle offset, 0 for a point light: scale 0 and offset 1)
LightTexels :: proc "contextless" (frame: Frame) -> (texels: [LIGHTS_TEXELS][4]f32) {
    texels[0] = {f32(frame.light_count), 0, 0, 0}
    for i in 0 ..< frame.light_count {
        l: Light = frame.lights[i]
        scale: f32 = 0
        offset: f32 = 1
        dir: Vec3 = {0, -1, 0}
        if l.outer > 0 {
            cos_outer: f32 = math.cos(l.outer)
            scale = 1 / max(math.cos(l.inner) - cos_outer, 0.001)
            offset = -cos_outer * scale
            length: f32 = math.sqrt(l.direction.x * l.direction.x + l.direction.y * l.direction.y + l.direction.z * l.direction.z)
            if length > 1e-6 { dir = l.direction / length }
        }
        texels[1 + 3 * i] = {l.position.x, l.position.y, l.position.z, l.range}
        texels[2 + 3 * i] = {l.color.x, l.color.y, l.color.z, scale}
        texels[3 + 3 * i] = {dir.x, dir.y, dir.z, offset}
    }
    return
}
