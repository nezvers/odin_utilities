package render_shaders

// The arithmetic of half.glsl / half.hlsl in Odin, for the tests and for CPU references.

// Depths within this share of a pixel's depth are one surface to the half pass (a 2 x 2 block of a slanted ground spans about 1.5 % at a grazing view)
HALF_SAME :: f32(0.03)

// The depth test of the half pass, which has no depth buffer of the scene at its size: a fragment at view depth `depth` is behind the scene
// when it lies past `scene_depth`, the NEAREST depth of its 2 x 2 block, by more than HALF_SAME of it (the bias keeps a decal on a
// slanted ground). Only for what a soft fade does not hide (ground facing particles, every draw at softness 0).
HalfHidden :: proc(scene_depth: f32, depth: f32) -> bool {
    return depth > scene_depth * (1 + HALF_SAME)
}

// The composite of the half pass at a full pixel of view depth `depth`: `depths` and `colours` are the four half pixels around it (x0 y0,
// x1 y0, x0 y1, x1 y1), `f` the bilinear weights between them. Where all four are the pixel's surface the colours are mixed bilinearly,
// at an edge only those of the surface nearest to the pixel's depth (nearest depth upsampling: the smoke behind a crate does not bleed onto
// the crate; one half pixel alone showed thin sparks as 2 x 2 blocks along the ground's far edge).
HalfUpsample :: proc(depth: f32, depths: [4]f32, colours: [4][4]f32, f: [2]f32) -> [4]f32 {
    diff: [4]f32 = {abs(depths[0] - depth), abs(depths[1] - depth), abs(depths[2] - depth), abs(depths[3] - depth)}
    most: f32 = max(max(diff[0], diff[1]), max(diff[2], diff[3]))
    if most <= HALF_SAME * depth {
        top: [4]f32 = colours[0] + (colours[1] - colours[0]) * f.x
        bottom: [4]f32 = colours[2] + (colours[3] - colours[2]) * f.x
        return top + (bottom - top) * f.y
    }
    least: f32 = min(min(diff[0], diff[1]), min(diff[2], diff[3]))
    bilinear: [4]f32 = {(1 - f.x) * (1 - f.y), f.x * (1 - f.y), (1 - f.x) * f.y, f.x * f.y}
    sum: [4]f32
    total: f32 = 0
    for d, i in diff {
        if d > least + HALF_SAME * depth { continue }
        sum += colours[i] * bilinear[i]
        total += bilinear[i]
    }
    return sum / max(total, 1e-6)
}
