#+private file
package demo_common

// A terrain from a 3D noise grid: `NoiseGrid3D` fills a slice of the volume (the third axis is the morph slider), the heights are drawn as shaded quads from the back to the front. Nothing here knows
// more of the noise than "a tree and a grid".

import "core:fmt"
import "core:math"
import kit "../../demo_kit"
import ".."

@(private="package")
demo_terrain: kit.Demo = {
    name = "terrain",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

N :: 64
TERRAIN_NAMES: []string = {"Hills", "Mountains", "Mesas"}

nodes: [16]noise.Node
tree: noise.Noise
heights: [N * N]f32
range: noise.MinMax
vertices: [(N - 1) * (N - 1) * 6]kit.Vertex
preset: int
dropdown_open: bool
scale: f32
height: f32
yaw: f32
morph: f32
water: f32
dirty: bool
placed_count: int

init :: proc(ctx: ^kit.Context) {
    noise.NoiseInit(&tree, nodes[:])
    preset, scale, height, yaw, morph, water = 0, 40, 14, 0.6, 0, 0.3
    dirty = true
    dropdown_open = false
}

build :: proc() -> i32 {
    noise.NoiseClear(&tree)
    options: Options = DEFAULT_OPTIONS
    options.scale = scale
    options.octaves = 5
    switch preset {
    case 0: return fractal(&tree, .FractalFBm, base(&tree, .Simplex, scale), options)
    case 1: return fractal(&tree, .FractalRidged, base(&tree, .Simplex, scale), options)
    }
    terrace: i32 = noise.NoiseNew(&tree, .Terrace)
    setLookup(&tree, terrace, "Source", fractal(&tree, .FractalFBm, base(&tree, .Simplex, scale), options))
    setFloat(&tree, terrace, "Step Count", 5)
    setHybrid(&tree, terrace, "Smoothness", 0.15)
    return terrace
}

update :: proc(ctx: ^kit.Context) {
    if !dirty { return }
    root: i32 = build()
    placed_count = tree.count
    // a slice of the volume: one layer of the third axis, at the morph position
    range = noise.NoiseGrid3D(&tree, root, heights[:], 0, 0, morph, N, N, 1, 1, 1, 1, 1337)
    dirty = false
}

terrainColor :: proc(h: f32, shade: f32) -> kit.Color {
    palette: [5]kit.Color = {{40, 90, 170, 255}, {214, 200, 140, 255}, {80, 150, 70, 255}, {120, 110, 100, 255}, {245, 245, 250, 255}}
    index: int = 0
    switch {
    case h < water: index = 0
    case h < water + 0.05: index = 1
    case h < 0.6: index = 2
    case h < 0.82: index = 3
    case: index = 4
    }
    c: kit.Color = palette[index]
    s: f32 = clamp(shade, 0.5, 1.4)
    return {u8(clamp(f32(c.r) * s, 0, 255)), u8(clamp(f32(c.g) * s, 0, 255)), u8(clamp(f32(c.b) * s, 0, 255)), 255}
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, {200, 220, 240, 255})
    span: f32 = max(range.max - range.min, 0.000001)
    sin_yaw, cos_yaw := math.sin(yaw), math.cos(yaw)
    unit: f32 = 9
    normalized :: proc(i, j: int, low, span: f32) -> f32 {
        return (heights[j * N + i] - low) / span
    }
    // the screen position of a grid point: turned by the yaw, the depth squashed, the height up
    project :: proc(i, j: int, h: f32, sin_yaw, cos_yaw, unit, height: f32) -> kit.Vec2 {
        x, y: f32 = f32(i - N / 2), f32(j - N / 2)
        rx: f32 = x * cos_yaw - y * sin_yaw
        ry: f32 = x * sin_yaw + y * cos_yaw
        return {640 + rx * unit, 400 + ry * unit * 0.45 - h * height * unit}
    }
    // from the far side to the near: the far side has the smaller depth y * cos + x * sin
    i_ascending: bool = sin_yaw > 0
    j_ascending: bool = cos_yaw > 0
    count: int
    for a in 0 ..< N - 1 {
        i: int = a if i_ascending else N - 2 - a
        for b in 0 ..< N - 1 {
            j: int = b if j_ascending else N - 2 - b
            h: [4]f32 = {normalized(i, j, range.min, span), normalized(i + 1, j, range.min, span), normalized(i + 1, j + 1, range.min, span), normalized(i, j + 1, range.min, span)}
            // water is flat at its level
            for k in 0 ..< 4 { h[k] = max(h[k], water) }
            p: [4]kit.Vec2 = {
                project(i, j, h[0], sin_yaw, cos_yaw, unit, height),
                project(i + 1, j, h[1], sin_yaw, cos_yaw, unit, height),
                project(i + 1, j + 1, h[2], sin_yaw, cos_yaw, unit, height),
                project(i, j + 1, h[3], sin_yaw, cos_yaw, unit, height),
            }
            // light from the upper left: the slope along x lights, the slope along y darkens
            shade: f32 = 1 + (h[0] - h[1]) * 6 + (h[0] - h[3]) * 3
            color: kit.Color = terrainColor((h[0] + h[1] + h[2] + h[3]) * 0.25, shade)
            vertices[count + 0], vertices[count + 1], vertices[count + 2] = {p[0], color}, {p[1], color}, {p[2], color}
            vertices[count + 3], vertices[count + 4], vertices[count + 5] = {p[0], color}, {p[2], color}, {p[3], color}
            count += 6
        }
        // one call per row: the order of drawing is the order of the rows
        kit.DrawTriangles(ctx, vertices[count - (N - 1) * 6:count])
    }
    x: f32 = 20
    kit.DrawText(ctx, fmt.tprintf("terrain from a 3D noise grid, %d x %d samples at z = %.2f, values %.2f .. %.2f", N, N, morph, range.min, range.max), {20, 12}, 18, kit.BLACK)
    changed: bool
    changed |= kit.Slider(ctx, {x, 620, 360, 24}, "scale", &scale, 10, 120)
    changed |= kit.Slider(ctx, {x, 650, 360, 24}, "morph (z)", &morph, 0, 20)
    if changed { dirty = true }
    kit.Slider(ctx, {420, 620, 360, 24}, "height", &height, 2, 30)
    kit.Slider(ctx, {420, 650, 360, 24}, "turn", &yaw, 0, 6.28)
    if kit.Slider(ctx, {820, 620, 300, 24}, "water", &water, 0, 0.6) { }
    if kit.Dropdown(ctx, {820, 650, 300, 26}, TERRAIN_NAMES, &preset, &dropdown_open) { dirty = true }
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return placed_count <= len(nodes) }, "the tree fits its buffer"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return range.min <= range.max }, "the range is ordered"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return range.max > range.min }, "the terrain has heights"),
    kit.Drag({200, 632}, {60, 632}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return scale < 40 }, "the scale slider changes the terrain"),
    kit.Wait(2),
    kit.Capture("terrain"),
}
