#+private file
package demo_common

// An escape time fractal explorer on the CPU, 320 x 180 pixels stretched over the window: the controls of the library's Fractal.
// The picture is made again only when something changed (or the palette or the seed moves), and the texture is replaced each time.

import "core:fmt"
import "core:math"
import fr ".."
import kit "../../demo_kit"

@(private="package")
demo_fractal: kit.Demo = {
    name = "fractal",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

WIDTH :: 320
HEIGHT :: 180

fractal: fr.Fractal
pixels: [WIDTH * HEIGHT * 4]u8
texture: kit.Texture
dirty: bool
orbit_seed: bool                 // the seed circles by itself
clock: f32
palettes: [4]fr.FractalPalette
palette_index: int
drag_from: kit.Vec2
dragging: bool

init :: proc(ctx: ^kit.Context) {
    ctx.background = kit.BLACK
    palettes = {fr.FRACTAL_PALETTE_FIRE, fr.FRACTAL_PALETTE_OCEAN, fr.FRACTAL_PALETTE_RAINBOW, fr.FRACTAL_PALETTE_GRAY}
    palette_index = 0
    fractal = fr.FractalDefaults()
    orbit_seed = false
    clock = 0
    dragging = false
    texture = kit.TEXTURE_NONE
    dirty = true
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, texture)
    texture = kit.TEXTURE_NONE
}

// the mouse in the pixels of the picture
picture_point :: proc(ctx: ^kit.Context, mouse: kit.Vec2) -> [2]f64 {
    return {f64(mouse.x) * WIDTH / f64(max(ctx.screen.x, 1)), f64(mouse.y) * HEIGHT / f64(max(ctx.screen.y, 1))}
}

next :: proc(value: $T) -> T {
    return T((int(value) + 1) % len(T))
}

update :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    clock += 1.0 / 60.0
    f: ^fr.Fractal = &fractal
    mouse: [2]f64 = picture_point(ctx, input.mouse_position)
    if input.mouse_wheel != 0 {
        // the point under the mouse stays under it
        fr.FractalZoomAt(f, mouse.x, mouse.y, WIDTH, HEIGHT, math.pow(0.8, f64(input.mouse_wheel)))
        f.iterations = fr.FractalIterationsFor(f.scale, 255)
        dirty = true
    }
    if kit.MousePressed(input, .LEFT) {
        dragging = true
        drag_from = input.mouse_position
    }
    if dragging && kit.MouseDown(input, .LEFT) {
        moved: [2]f64 = picture_point(ctx, input.mouse_position) - picture_point(ctx, drag_from)
        if moved != {0, 0} {
            fr.FractalPan(f, moved.x, moved.y, WIDTH, HEIGHT)
            drag_from = input.mouse_position
            dirty = true
        }
    } else {
        dragging = false
    }
    if kit.MouseDown(input, .RIGHT) && f.julia {
        // the seed is the place the mouse points at in the set's own view (the Mandelbrot set of the same settings)
        shown: fr.Fractal = fr.FractalDefaults()
        shown.centre, shown.scale = {-0.5, 0}, 3.5
        f.seed = fr.FractalView(shown, mouse.x, mouse.y, WIDTH, HEIGHT)
        dirty = true
    }
    if kit.KeyPressed(input, .J) { f.julia = !f.julia; dirty = true }
    if kit.KeyPressed(input, .K) { f.kind = next(f.kind); dirty = true }
    if kit.KeyPressed(input, .L) { f.leafs = !f.leafs; dirty = true }
    if kit.KeyPressed(input, .S) { f.symmetry = next(f.symmetry); dirty = true }
    if kit.KeyPressed(input, .M) { f.smoothing = next(f.smoothing); dirty = true }
    if kit.KeyPressed(input, .P) {
        palette_index = (palette_index + 1) % len(palettes)
        f.palette = palettes[palette_index]
        dirty = true
    }
    if kit.KeyPressed(input, .O) { f.outline = f.outline > 0 ? 0 : 2; dirty = true }
    if kit.KeyPressed(input, .A) { orbit_seed = !orbit_seed; dirty = true }
    if kit.KeyPressed(input, .R) {
        f^ = fr.FractalDefaults()
        f.palette = palettes[palette_index]
        dirty = true
    }
    for key, power in ([?]kit.Key{.N2, .N3, .N4, .N5, .N6, .N7, .N8, .N9}) {
        if kit.KeyPressed(input, key) { f.power = power + 2; dirty = true }
    }
    if kit.KeyPressed(input, .EQUAL) { f.iterations = min(f.iterations * 2, 4000); dirty = true }
    if kit.KeyPressed(input, .MINUS) { f.iterations = max(f.iterations / 2, 8); dirty = true }
    if kit.KeyDown(input, .Q) { f.angle += 0.02; dirty = true }
    if kit.KeyDown(input, .E) { f.angle -= 0.02; dirty = true }
    if kit.KeyDown(input, .LEFT) { f.leaf_angle -= 0.03; dirty = f.leafs }
    if kit.KeyDown(input, .RIGHT) { f.leaf_angle += 0.03; dirty = f.leafs }
    if orbit_seed {
        f.julia = true
        f.seed = fr.FractalSeedOrbit({0, 0}, 0.7885, 12, f64(clock))
        dirty = true
    }
    if dirty {
        when ODIN_OS == .JS {
            fr.FractalRender(f^, pixels[:], WIDTH, HEIGHT, clock)
        } else {
            fr.FractalRenderThreads(f^, pixels[:], WIDTH, HEIGHT, clock, 6)
        }
        kit.TextureUnload(ctx, texture)
        texture = kit.TextureFromPixels(ctx, WIDTH, HEIGHT, pixels[:])
        dirty = false
    }
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawTexture(ctx, texture, {0, 0, ctx.screen.x, ctx.screen.y})
    f: fr.Fractal = fractal
    line: string = fmt.tprintf("%v%s  power %d  iterations %d  scale %.3g  centre %.6f %.6f", f.kind, f.julia ? " julia" : "", f.power, f.iterations, f.scale, f.centre.x, f.centre.y)
    kit.DrawText(ctx, line, {11, 11}, 18, kit.BLACK)
    kit.DrawText(ctx, line, {10, 10}, 18, kit.WHITE)
    help: string = "drag: pan   wheel: zoom   J julia (right button picks the seed)   K family   2-9 power   S symmetry   M smoothing   L leafs (arrows turn)   P palette   O outline   A seed orbit   Q E turn   - = iterations   R reset"
    kit.DrawText(ctx, help, {10, ctx.screen.y - 26}, 14, kit.WHITE)
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.scale == 3.5 && texture != kit.TEXTURE_NONE }, "starts on the whole set, drawn"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the middle of the picture is the cardioid's neighbourhood: some pixels are the interior colour, the border is coloured
        inside: int
        for k in 0 ..< WIDTH * HEIGHT {
            if pixels[k * 4] == 0 && pixels[k * 4 + 1] == 0 && pixels[k * 4 + 2] == 0 { inside += 1 }
        }
        return inside > 2000 && inside < WIDTH * HEIGHT / 2
    }, "the set is black, a good part of the picture"),
    kit.MoveTo({640, 360}),
    kit.Scroll(2),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.scale < 3.5 * 0.7 && fractal.iterations > 255 }, "the wheel zooms in and asks for more iterations"),
    kit.Tap(.R),
    kit.Wait(1),
    kit.MoveTo({400, 300}),
    kit.MouseDownStep(.LEFT),
    kit.Wait(1),
    kit.MoveTo({500, 300}),
    kit.Wait(2),
    kit.MouseUpStep(.LEFT),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.centre.x < -0.5 }, "dragging to the right shows what was to the left"),
    kit.Tap(.R),
    kit.Tap(.J),
    kit.Tap(.N3),
    kit.Tap(.K),
    kit.Tap(.S),
    kit.Tap(.M),
    kit.Tap(.P),
    kit.Tap(.O),
    kit.Tap(.L),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.julia && fractal.power == 3 && fractal.kind == .BURNING_SHIP && fractal.symmetry == .X4 && fractal.leafs && fractal.outline > 0 }, "the keys switch the settings"),
    kit.Tap(.R),
    kit.Tap(.A),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.julia && fractal.seed != fr.FractalDefaults().seed }, "the seed circles by itself"),
    kit.Tap(.A),
    kit.Tap(.R),
    kit.Wait(2),
}
