#+private file
package demo_common

// The same tree on the CPU (left) and as GLSL on the graphics card (right). Without a GPU adapter only the CPU side is drawn.

import "core:fmt"
import "core:time"
import kit "../../demo_kit"
import ".."

@(private="package")
demo_gpu: kit.Demo = {
    name = "gpu",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

SIZE :: 256
LEFT :: kit.Rect{20, 20, 600, 600}
RIGHT :: kit.Rect{660, 20, 600, 600}

nodes: [32]noise.Node
tree: noise.Noise
options: Options
preset: int
dropdown_open: bool
source: [65536]u8
cpu, gpu: [SIZE * SIZE]f32
pixels: [SIZE * SIZE * 4]u8
cpu_texture, gpu_texture: kit.Texture
cpu_ms, gpu_ms, difference: f32
has_gpu: bool
has_draw: bool    // the adapter draws the shader itself (no read back)
gpu_text: string
value_range: noise.MinMax
note: string
dirty: bool

init :: proc(ctx: ^kit.Context) {
    noise.NoiseInit(&tree, nodes[:])
    options = DEFAULT_OPTIONS
    preset = 6
    dirty = true
    cpu_texture, gpu_texture = {}, {}
}

finit :: proc(ctx: ^kit.Context) {
    if cpu_texture != {} { kit.TextureUnload(ctx, cpu_texture) }
    if gpu_texture != {} { kit.TextureUnload(ctx, gpu_texture) }
    cpu_texture, gpu_texture = {}, {}
}

toTexture :: proc(ctx: ^kit.Context, texture: ^kit.Texture, image: []f32) {
    for i in 0 ..< SIZE * SIZE {
        shade: u8 = u8(clamp((image[i] - value_range.min) / max(value_range.max - value_range.min, 0.000001), 0, 1) * 255)
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = shade, shade, shade, 255
    }
    if texture^ != {} { kit.TextureUnload(ctx, texture^) }
    texture^ = kit.TextureFromPixels(ctx, SIZE, SIZE, pixels[:])
}

render :: proc(ctx: ^kit.Context) {
    root: i32 = PresetBuild(&tree, preset, options)
    started: time.Tick = time.tick_now()
    value_range = noise.NoiseGrid2D(&tree, root, cpu[:], 0, 0, SIZE, SIZE, 0.5, 0.5, 1337)
    cpu_ms = f32(time.duration_milliseconds(time.tick_since(started)))
    toTexture(ctx, &cpu_texture, cpu[:])
    has_gpu, has_draw, note = false, false, "no GPU adapter"
    difference = 0
    text, ok := noise.NoiseGlsl(&tree, root, 2, source[:], GpuFlavor)
    if !ok {
        note = "this tree has a node without GLSL"
    } else if GpuDraw != nil {
        gpu_text, has_draw = text, true
    } else if GpuRender != nil {
        started = time.tick_now()
        has_gpu = GpuRender(text, SIZE, SIZE, {0, 0}, {0.5, 0.5}, 1337, gpu[:], {0, 0})
        gpu_ms = f32(time.duration_milliseconds(time.tick_since(started)))
        if has_gpu {
            for i in 0 ..< SIZE * SIZE { difference = max(difference, abs(cpu[i] - gpu[i])) }
            toTexture(ctx, &gpu_texture, gpu[:])
        } else {
            note = "the shader did not compile"
        }
    }
    dirty = false
}

update :: proc(ctx: ^kit.Context) {
    if dirty { render(ctx) }
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawTexture(ctx, cpu_texture, LEFT)
    if has_draw {
        step: f32 = 0.5 * f32(SIZE) / RIGHT.z
        has_draw = GpuDraw(gpu_text, {RIGHT.x, RIGHT.y, RIGHT.z, RIGHT.w}, {0, 0}, {step, step}, 1337, {0, 0}, {value_range.min, value_range.max})
        if !has_draw { note = "the shader did not compile" }
    }
    if has_gpu { kit.DrawTexture(ctx, gpu_texture, RIGHT) } else if !has_draw { kit.DrawText(ctx, note, {RIGHT.x + 20, RIGHT.y + 20}, 20, kit.BLACK) }
    kit.DrawRectOutline(ctx, LEFT, 1, kit.DARK_GRAY)
    kit.DrawRectOutline(ctx, RIGHT, 1, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("CPU %.2f ms", cpu_ms), {20, 628}, 18, kit.BLACK)
    if has_draw { kit.DrawText(ctx, "GPU: drawn by the shader (no read back)", {660, 628}, 18, kit.BLACK) }
    if has_gpu { kit.DrawText(ctx, fmt.tprintf("GPU %.2f ms (with the read back), largest difference %g", gpu_ms, difference), {660, 628}, 18, kit.BLACK) }
    changed: bool
    changed |= kit.Slider(ctx, {400, 680, 400, 26}, "scale", &options.scale, 8, 120)
    if changed { dirty = true }
    if kit.Dropdown(ctx, {20, 676, 340, 28}, PRESET_NAMES, &preset, &dropdown_open) { dirty = true }
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return cpu_texture != {} }, "the CPU image is drawn"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !has_gpu || difference < 0.01 }, "the GPU agrees with the CPU"),
    // a shader that Karl2D (a window or a page) could not compile sets has_draw back to false when it is drawn
    kit.Check(proc(ctx: ^kit.Context) -> bool { return GpuDraw == nil || has_draw }, "the shader compiled and draws"),
}
