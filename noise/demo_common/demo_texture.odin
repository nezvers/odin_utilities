#+private file
package demo_common

// A noise image: pick a tree, change its numbers, see it. The image is drawn from the grid the library fills, scaled to the output range found (`MinMax`).

import "core:fmt"
import "core:time"
import kit "../../demo_kit"
import ".."

@(private="package")
demo_texture: kit.Demo = {
    name = "texture",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

SIZE :: 256
VIEW :: Rect{20, 20, 640, 640}

Rect :: kit.Rect

nodes: [32]noise.Node
tree: noise.Noise
root: i32
options: Options
preset: int
dropdown_open: bool
seed: f32
offset_x, offset_y: f32
image: [SIZE * SIZE]f32
pixels: [SIZE * SIZE * 4]u8
texture: kit.Texture
range: noise.MinMax
milliseconds: f32
dirty: bool = true
// the values the rule holds against: sliders are drawn after update, so a rule reads these
placed_octaves: i32

init :: proc(ctx: ^kit.Context) {
    noise.NoiseInit(&tree, nodes[:])
    options = DEFAULT_OPTIONS
    preset = 0
    seed = 1337
    offset_x, offset_y = 0, 0
    dirty = true
    dropdown_open = false
    texture = {}
    placed_octaves = i32(options.octaves)
    range = {}
}

finit :: proc(ctx: ^kit.Context) {
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = {}
}

render :: proc(ctx: ^kit.Context) {
    root = PresetBuild(&tree, preset, options)
    placed_octaves = i32(options.octaves)
    started: time.Tick = time.tick_now()
    range = noise.NoiseGrid2D(&tree, root, image[:], offset_x, offset_y, SIZE, SIZE, 1, 1, i32(seed))
    milliseconds = f32(time.duration_milliseconds(time.tick_since(started)))
    span: f32 = max(range.max - range.min, 0.000001)
    for i in 0 ..< SIZE * SIZE {
        value: u8 = u8(clamp((image[i] - range.min) / span, 0, 1) * 255)
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = value, value, value, 255
    }
    if texture != {} { kit.TextureUnload(ctx, texture) }
    texture = kit.TextureFromPixels(ctx, SIZE, SIZE, pixels[:])
    dirty = false
}

update :: proc(ctx: ^kit.Context) {
    if dirty { render(ctx) }
    // dragging the picture pans the noise
    if kit.MouseDown(&ctx.input) && !kit.MousePressed(&ctx.input) && !ctx.ui_hover && kit.PointInRect(ctx.input.mouse_position, VIEW) {
        delta: kit.Vec2 = ctx.input.mouse_delta
        if delta != {} {
            offset_x -= delta.x * f32(SIZE) / VIEW.z
            offset_y -= delta.y * f32(SIZE) / VIEW.w
            dirty = true
        }
    }
}

draw :: proc(ctx: ^kit.Context) {
    if texture != {} { kit.DrawTexture(ctx, texture, VIEW) }
    kit.DrawRectOutline(ctx, VIEW, 1, kit.DARK_GRAY)
    x: f32 = 690
    kit.DrawText(ctx, fmt.tprintf("%d x %d samples in %.2f ms, values %.3f .. %.3f", SIZE, SIZE, milliseconds, range.min, range.max), {x, 24}, 18, kit.BLACK)
    y: f32 = 100
    row :: 36
    changed: bool
    changed |= kit.Slider(ctx, {x, y, 540, 26}, "scale", &options.scale, 4, 200)
    y += row
    changed |= kit.Slider(ctx, {x, y, 540, 26}, "octaves", &options.octaves, 1, 8)
    y += row
    changed |= kit.Slider(ctx, {x, y, 540, 26}, "gain", &options.gain, 0, 1)
    y += row
    changed |= kit.Slider(ctx, {x, y, 540, 26}, "lacunarity", &options.lacunarity, 1, 4)
    y += row
    changed |= kit.Slider(ctx, {x, y, 540, 26}, "warp", &options.warp, 0, 3)
    y += row
    changed |= kit.Slider(ctx, {x, y, 540, 26}, "seed", &seed, 0, 9999)
    if changed { dirty = true }
    // the list opens over the sliders: drawn last
    if kit.Dropdown(ctx, {x, 56, 540, 28}, PRESET_NAMES, &preset, &dropdown_open) { dirty = true }
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return placed_octaves >= 1 && placed_octaves <= 8 }, "octaves stay in range"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return range.min <= range.max }, "the range is ordered"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return range.max > range.min }, "the image has a range"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return range.min >= -1.05 && range.max <= 1.05 }, "Perlin stays inside -1 .. 1"),
    kit.Drag({300, 300}, {200, 260}, 6),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return offset_x > 0 }, "dragging pans the noise"),
}
