#+private file
package demo_common

// An escape time fractal explorer on the CPU, 640 x 360 pixels stretched over the window. The properties of the library's Fractal are switched in a panel of the immediate_ui library
// (dropdowns, sliders, toggles, folds); the mouse pans (drag) and zooms (wheel, at the cursor) the picture where it is not over the panel. The picture is made again only when a property changed
// (or the seed orbits or the palette moves), on several threads, and the texture is replaced each time.

import "core:fmt"
import "core:math"
import fr ".."
import ui "../../immediate_ui"
import ui_color "../../immediate_ui/widgets/color"
import ui_default "../../immediate_ui/default_style"
import ui_kit "../../immediate_ui/kit"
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

WIDTH :: 640
HEIGHT :: 360
PANEL_WIDTH :: 330

fractal: fr.Fractal
drawn: fr.Fractal                // what the picture shows: a difference to `fractal` means a new render
pixels: [WIDTH * HEIGHT * 4]u8
texture: kit.Texture
orbit_seed: bool                 // the seed circles by itself
clock: f32
palettes: [4]fr.FractalPalette
palette_index: int
drag_from: kit.Vec2
dragging: bool

ui_storage: ui.Storage(512, 1024, 512, 8192)
ui_context: ui.Context
ui_painter: ui_default.Painter
ui_style: ui.Style
julia_id: ui.Id                  // stored while the panel is declared: the script finds the widgets by them
kind_id: ui.Id
open_sections: bool

KIND_NAMES: []string = {"Mandelbrot", "Burning Ship", "Tricorn", "Celtic", "Newton"}
SMOOTHING_NAMES: []string = {"None", "Linear", "Double exponential", "Continuous"}
SYMMETRY_NAMES: []string = {"None", "x4", "x8"}
PALETTE_NAMES: []string = {"Fire", "Ocean", "Rainbow", "Gray"}

init :: proc(ctx: ^kit.Context) {
    ctx.background = kit.BLACK
    palettes = {fr.FRACTAL_PALETTE_FIRE, fr.FRACTAL_PALETTE_OCEAN, fr.FRACTAL_PALETTE_RAINBOW, fr.FRACTAL_PALETTE_GRAY}
    palette_index = 0
    fractal = fr.FractalDefaults()
    orbit_seed = false
    clock = 0
    dragging = false
    texture = kit.TEXTURE_NONE
    drawn = {}                    // not what `fractal` is: the first frame renders
    ui_kit.PainterInit(&ui_painter)
    ui_style = ui_default.StyleMake()
    ui_storage = {}
    ui.UiInit(&ui_context, &ui_storage, ui_default.Measure, &ui_painter)
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, texture)
    texture = kit.TEXTURE_NONE
}

// the mouse in the pixels of the picture
picture_point :: proc(ctx: ^kit.Context, mouse: kit.Vec2) -> [2]f64 {
    return {f64(mouse.x) * WIDTH / f64(max(ctx.screen.x, 1)), f64(mouse.y) * HEIGHT / f64(max(ctx.screen.y, 1))}
}

update :: proc(ctx: ^kit.Context) {
    input: ^kit.Input = &ctx.input
    clock += 1.0 / 60.0
    f: ^fr.Fractal = &fractal
    mouse: [2]f64 = picture_point(ctx, input.mouse_position)
    over_panel: bool = ui.UiPointerOverUi(&ui_context)
    if input.mouse_wheel != 0 && !over_panel {
        // the point under the mouse stays under it
        fr.FractalZoomAt(f, mouse.x, mouse.y, WIDTH, HEIGHT, math.pow(0.8, f64(input.mouse_wheel)))
        f.iterations = fr.FractalIterationsFor(f.scale, 255)
    }
    if kit.MousePressed(input, .LEFT) && !over_panel {
        dragging = true
        drag_from = input.mouse_position
    }
    if dragging && kit.MouseDown(input, .LEFT) {
        moved: [2]f64 = picture_point(ctx, input.mouse_position) - picture_point(ctx, drag_from)
        if moved != {0, 0} {
            fr.FractalPan(f, moved.x, moved.y, WIDTH, HEIGHT)
            drag_from = input.mouse_position
        }
    } else {
        dragging = false
    }
    if orbit_seed {
        f.julia = true
        f.seed = fr.FractalSeedOrbit({0, 0}, 0.7885, 12, f64(clock))
    }
    // the palette and the shade move with the clock: a picture that animates is made every frame
    if f.colour_speed != 0 { drawn = {} }
    if fractal != drawn {
        when ODIN_OS == .JS {
            fr.FractalRender(f^, pixels[:], WIDTH, HEIGHT, clock)
        } else {
            fr.FractalRenderThreads(f^, pixels[:], WIDTH, HEIGHT, clock, 6)
        }
        kit.TextureUnload(ctx, texture)
        texture = kit.TextureFromPixels(ctx, WIDTH, HEIGHT, pixels[:])
        drawn = fractal
    }
}

// A slider on a number that is kept in f64: written back only when the slider moved it (a float slider would round a deep zoom's centre)
slider64 :: proc(c: ^ui.Context, name: string, value: ^f64, minimum, maximum: f32, format: string = "%.3f") -> bool {
    shown: f32 = clamp(f32(value^), minimum, maximum)
    if ui.UiSlider(c, name, &shown, minimum, maximum, {ui.Grow(), {}}, format) {
        value^ = f64(shown)
        return true
    }
    return false
}

slider32 :: proc(c: ^ui.Context, name: string, value: ^f32, minimum, maximum: f32, format: string = "%.2f") {
    ui.UiSlider(c, name, value, minimum, maximum, {ui.Grow(), {}}, format)
}

dropdown :: proc(c: ^ui.Context, name: string, options: []string, value: ^$E) -> bool {
    ui.UiLabelDim(c, name)
    index: int = int(value^)
    if ui.UiDropdown(c, name, options, &index, {ui.Grow(), {}}) {
        value^ = E(index)
        return true
    }
    return false
}

// the panel: folds of the properties of the Fractal, in the order of the struct
panel :: proc(ctx: ^kit.Context) {
    c: ^ui.Context = &ui_context
    f: ^fr.Fractal = &fractal
    position: ui.Vec2 = {ctx.screen.x - PANEL_WIDTH - 10, 10}
    if ui.UiWindow(c, "##fractal_panel", position, {ui.Fixed(PANEL_WIDTH), ui.Fixed(ctx.screen.y - 20)}, {direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(8), gap = 4}) {
        ui.UiLabel(c, fmt.tprintf("%d iterations, scale %.3g", f.iterations, f.scale))
        if ui.UiScroll(c, "##fractal_scroll", {ui.Grow(), ui.Grow()}, {direction = .TOP_TO_BOTTOM, gap = 4, padding = {0, 12, 0, 0}}) {
            if ui.UiCollapsing(c, "Family##family", true) {
                kind_id = ui.UiId(c, "Kind")
                if dropdown(c, "Kind", KIND_NAMES, &f.kind) {
                    // Newton lives around the origin, the others around the cardioid
                    if f.kind == .NEWTON { f.centre, f.scale, f.power, f.iterations = {0, 0}, 3, 3, 60 } else { f.centre, f.scale, f.iterations = {-0.5, 0}, 3.5, 255 }
                }
                julia_id = ui.UiId(c, "Julia set")
                if ui.UiToggle(c, "Julia set", &f.julia) { orbit_seed = false }
                if f.julia {
                    slider64(c, "Seed x", &f.seed.x, -2, 2)
                    slider64(c, "Seed y", &f.seed.y, -2, 2)
                    ui.UiToggle(c, "Seed orbit (animated)", &orbit_seed)
                } else {
                    slider64(c, "Start x", &f.start.x, -1, 1)
                    slider64(c, "Start y", &f.start.y, -1, 1)
                }
                ui.UiSliderInt(c, "Power", &f.power, 2, 16, {ui.Grow(), {}})
                if f.kind == .NEWTON { slider64(c, "Relaxation", &f.relax, 0.2, 2.5) }
                ui.UiToggle(c, "Leafs", &f.leafs)
                if f.leafs {
                    angle: f32 = f32(f.leaf_angle)
                    if ui.UiSliderAngle(c, "Leaf angle", &angle, -180, 180, {ui.Grow(), {}}) { f.leaf_angle = f64(angle) }
                }
            }
            if ui.UiCollapsing(c, "View##view", true) {
                zoom: f32 = f32(math.log10_f64(f.scale))
                if ui.UiSlider(c, "Scale (log10)", &zoom, -13, 1, {ui.Grow(), {}}, "%.1f") {
                    f.scale = math.pow(10, f64(zoom))
                    f.iterations = fr.FractalIterationsFor(f.scale, 255)
                }
                turn: f32 = f32(f.angle)
                if ui.UiSliderAngle(c, "Turn", &turn, -180, 180, {ui.Grow(), {}}) { f.angle = f64(turn) }
                ui.UiLabel(c, fmt.tprintf("centre %.10f %.10f", f.centre.x, f.centre.y))
                iterations: int = f.iterations
                if ui.UiSliderInt(c, "Iterations", &iterations, 8, 2000, {ui.Grow(), {}}) { f.iterations = iterations }
                slider64(c, "Escape radius", &f.escape_radius, 2, 40, "%.1f")
                if ui.UiButton(c, "Reset", {ui.Grow(), {}}) {
                    keep: fr.FractalPalette = f.palette
                    f^ = fr.FractalDefaults()
                    f.palette = keep
                    orbit_seed = false
                }
            }
            if ui.UiCollapsing(c, "Symmetry##symmetry") {
                dropdown(c, "Folds", SYMMETRY_NAMES, &f.symmetry)
                slider32(c, "Applied", &f.symmetry_mix, 0, 1)
            }
            if ui.UiCollapsing(c, "Colour##colour", true) {
                ui.UiLabelDim(c, "Palette")
                if ui.UiDropdown(c, "Palette", PALETTE_NAMES, &palette_index, {ui.Grow(), {}}) { f.palette = palettes[palette_index] }
                dropdown(c, "Smoothing", SMOOTHING_NAMES, &f.smoothing)
                slider32(c, "Repeat", &f.colour_repeat, 0, 20, "%.1f")
                slider32(c, "Speed", &f.colour_speed, -2, 2)
                slider32(c, "Shift", &f.colour_shift, 0, 1)
                slider32(c, "Shade", &f.shade_strength, 0, 1)
                ui.UiSliderAngle(c, "Shade turn", &f.shade_phase, -180, 180, {ui.Grow(), {}})
                slider32(c, "Outline (pixels)", &f.outline, 0, 6, "%.1f")
                rgb: [3]f32 = {f32(f.interior.r), f32(f.interior.g), f32(f.interior.b)} / 255
                if ui_color.UiColorPicker(c, "Inside", &rgb, nil, 140) { f.interior = {u8(rgb.r * 255 + 0.5), u8(rgb.g * 255 + 0.5), u8(rgb.b * 255 + 0.5)} }
            }
        }
    }
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawTexture(ctx, texture, {0, 0, ctx.screen.x, ctx.screen.y})
    ui_kit.Begin(&ui_context, &ui_painter, &ui_style, ctx)
    panel(ctx)
    ui.UiEnd(&ui_context)
    ui.UiRender(&ui_context)
    kit.DrawText(ctx, "drag: pan    wheel: zoom at the cursor", {10, ctx.screen.y - 26}, 16, kit.WHITE)
}

script: []kit.Step = {
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.scale == 3.5 && texture != kit.TEXTURE_NONE }, "starts on the whole set, drawn"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // some pixels are the interior colour, a good part of the picture
        inside: int
        for k in 0 ..< WIDTH * HEIGHT {
            if pixels[k * 4] == 0 && pixels[k * 4 + 1] == 0 && pixels[k * 4 + 2] == 0 { inside += 1 }
        }
        return inside > 2000 && inside < WIDTH * HEIGHT / 2
    }, "the set is black, a good part of the picture"),
    kit.Capture("fractal_panel"),
    kit.Wait(1),
    kit.MoveTo({400, 360}),
    kit.Scroll(2),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.scale < 3.5 * 0.7 && fractal.iterations > 255 }, "the wheel zooms in and asks for more iterations"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { fractal = fr.FractalDefaults(); return true }, "back to the start"),
    kit.Wait(2),
    kit.MoveTo({300, 300}),
    kit.MouseDownStep(.LEFT),
    kit.Wait(1),
    kit.MoveTo({400, 300}),
    kit.Wait(2),
    kit.MouseUpStep(.LEFT),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.centre.x < -0.5 }, "dragging to the right shows what was to the left"),
    // the panel: the julia toggle, then the family dropdown, found by the ids stored while the panel is declared
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&ui_context, julia_id)
        target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        return found
    }, "the julia toggle is on screen"),
    kit.MoveAt(&target),
    kit.Wait(2),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.julia }, "the toggle switches to a julia set"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the picture follows: it is made again and the seed sliders appeared
        return drawn == fractal && fractal.seed == fr.FractalDefaults().seed
    }, "the picture was made again"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&ui_context, kind_id)
        target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
        return found
    }, "the kind dropdown is on screen"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&ui_context) == {} }, "the frames had no problems"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // the other properties by code: the picture follows each
        f: ^fr.Fractal = &fractal
        f.julia, f.kind, f.power, f.symmetry, f.smoothing, f.leafs, f.outline = false, .BURNING_SHIP, 3, .X8, .LINEAR, true, 2
        f.palette = palettes[1]
        return true
    }, "set the rest"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn == fractal }, "every property reaches the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { orbit_seed = true; return true }, "start the seed orbit"),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fractal.julia && fractal.seed != fr.FractalDefaults().seed }, "the seed circles by itself"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { orbit_seed = false; fractal = fr.FractalDefaults(); return true }, "back to the start"),
    kit.Wait(2),
}

target: kit.Vec2        // where the script clicks
