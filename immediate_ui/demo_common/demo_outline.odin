#+private file
package demo_common

// Text drawn from the outlines of its fonts by the glue of a framework (`PainterUseVectorText`, `PainterUseVectorFonts`), with a fallback font for the characters Inter lacks and a font for titles. The demo kit
// has no such painter: demo_raylib and demo_karl2d give theirs in `outline_text` (demos.odin). Without it (headless, on a web page) the same page is drawn by the kit in the same fonts.

import ui ".."
import ui_default "../default_style"
import ui_kit "../kit"
import kit "../../demo_kit"

@(private="package")
demo_outline: kit.Demo = {
    name = "outline text",
    init = init,
    finit = finit,
    draw = draw,
    script = script,
}

// Inter has neither Thai nor Georgian, the first has both; the second has only latin letters, all equally wide
FALLBACK :: #load("../../assets/fonts/pixellocale-v-1-4.ttf")
TITLE :: #load("../../assets/fonts/FiraCode-Regular.ttf")

State :: struct {
    app: UiDemo,
    bytes: ui_default.SkinFontBytes,
    outline: bool,          // the painter of the framework draws
    scale: f32,
    volume: f32,
    on: bool,
    target: kit.Vec2,
    clicks: int,
}

state: State

init :: proc(ctx: ^kit.Context) {
    state = {scale = 1, volume = 0.4, on = true}
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}
    if outline_text.begin != nil { state.outline = outline_text.begin(&state.app.painter, FALLBACK, TITLE) }
    if !state.outline {
        ui_kit.PainterInit(&state.app.painter)
        state.bytes[.FALLBACK], state.bytes[.TITLE] = FALLBACK, TITLE
        ui_kit.UseSkinFonts(&state.bytes)
    }
}

finit :: proc(ctx: ^kit.Context) {
    if state.outline { outline_text.end() } else { ui_kit.UseSkinFonts(nil) }
}

draw :: proc(ctx: ^kit.Context) {
    state.app.painter.scale = state.scale
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if ui.UiPanel(c, "outline", {size = {ui.Fixed(440), ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(12), gap = 8}) {
        ui.UiTitle(c, "A title, ทดลอง, in two fonts", 1.6)
        ui.UiLabel(c, "Thai ทดลอง, Georgian ქართული, math ∑ → ✓")
        ui.UiLabelDim(c, "The small text stays in Inter: quick brown fox 0123456789", .WORDS)
        for tag in ([]string{"strong", "italic", "mono"}) { if ui.UiTagged(c, tag) { ui.UiLabel(c, tag) } }
        if ui.UiRow(c, {gap = 8}) {
            if ui.UiButton(c, "ქართული button", icon = ui_default.LucideIcon(.STAR)) { state.clicks += 1 }
            ui.UiToggle(c, "A toggle", &state.on)
        }
        ui.UiSlider(c, "Volume", &state.volume, 0, 1, {ui.Grow(), {}})
    }
    ui_demo_end(&state.app)
}

width :: proc(text: string, size: f32) -> f32 {
    return state.app.painter.measure_text(&state.app.painter, text, size).x
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.outline == (outline_text.begin != nil) }, "the painter of the framework draws the text"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        small: f32 = width("a ", 16) + width("ทดลอง", 16) + width(" b", 16)
        large: f32 = width("a ", 32) + width("ทดลอง", 32) + width(" b", 32)
        return abs(width("a ทดลอง b", 16) - small) < 0.05 && abs(width("a ทดลอง b", 32) - large) < 0.05
    }, "a text in two fonts is as wide as its parts"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // without a window every letter is equally wide
        return abs(width("iiii", 20) - width("WWWW", 20)) < 0.05 && (ctx.backend.headless || width("iiii", 19) < width("WWWW", 19) * 0.6)
    }, "a large text is in the title font, a small one is not"),
    kit.Capture("outline_text"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.scale = 2
        return true
    }, "twice as big"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, ui.UiIdPath("outline", "ქართული button"))
        state.target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} * 2
        return found
    }, "the button is there"),
    kit.Capture("outline_text_scaled"),
    kit.Wait(2),
    kit.ClickAt(&state.target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.clicks == 1 }, "the button is clicked where it is drawn"),
}
