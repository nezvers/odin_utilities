#+private file
package demo_common

// Containers that fade as one picture (`BoxStyle.opacity`): a card at three opacities over colored bars. A white box lies over a red one in each, and however faint the card is no red is seen
// through the white. In the second row a card that fades in one that does, and one that is cut off by a scroll area.

import ui ".."
import kit "../../demo_kit"

@(private="package")
demo_fade: kit.Demo = {
    name = "fade",
    init = init,
    draw = draw,
    script = script,
}

State :: struct {
    app: UiDemo,
    opacity: f32,
    looks: [8][2]ui.BoxStyle,       // of the cards of this frame: a style has to live until the frame is drawn
    look_count: int,
}

state: State

RED :: ui.Color{200, 30, 30, 255}
WHITE :: ui.Color{255, 255, 255, 255}
DARK :: ui.Color{20, 20, 30, 255}
GREEN :: ui.Color{30, 140, 60, 255}

@(rodata) PAGE := ui.BoxStyle{width = {kind = .GROW}, height = {kind = .GROW}, padding = {40, 40, 40, 40}, gap = 30}
@(rodata) ROW := ui.BoxStyle{direction = .HORIZONTAL, gap = 40}
@(rodata) CARD := ui.BoxStyle{width = {kind = .FIXED, min = 300, max = 300}, height = {kind = .FIXED, min = 200, max = 200}, padding = {20, 20, 20, 20}, fill = {color = GREEN}, border = {color = WHITE}, border_width = 4, radius = 12, shadow = 1}
@(rodata) UNDER := ui.BoxStyle{width = {kind = .FIXED, min = 160, max = 160}, height = {kind = .FIXED, min = 80, max = 80}, fill = {color = RED}, zero = {.RADIUS}}
@(rodata) OVER := ui.BoxStyle{place = .OVER, anchor = .CENTER_CENTER, width = {kind = .FIXED, min = 180, max = 180}, height = {kind = .FIXED, min = 90, max = 90}, padding = {10, 10, 10, 10}, fill = {color = WHITE}, zero = {.RADIUS}}
@(rodata) WORDS := ui.TextStyle{ink = {color = DARK}}

init :: proc(ctx: ^kit.Context) {
    state = {opacity = 0.6}
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme (ui_default.THEME_DARK)
}

card :: proc(c: ^ui.Context, name: string, opacity: f32, inner: f32 = 0) {
    looks: ^[2]ui.BoxStyle = &state.looks[state.look_count]
    state.look_count += 1
    looks^ = {{opacity = opacity, zero = {.OPACITY} if opacity == 0 else {}}, {opacity = inner}}
    if ui.UiContainer(c, name, &looks[0], &CARD) {
        if ui.UiContainer(c, "under", &UNDER) {}
        if ui.UiContainer(c, "over", &looks[1], &OVER) { ui.UiText(c, "words", name, &WORDS) }
    }
}

draw :: proc(ctx: ^kit.Context) {
    BARS := [4]kit.Color{{40, 90, 200, 255}, {230, 180, 40, 255}, {17, 19, 21, 255}, {150, 60, 170, 255}}
    for x in 0 ..< 32 { kit.DrawRect(ctx, {f32(x) * 40, 80, 40, 600}, BARS[x % len(BARS)]) }
    state.look_count = 0
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if ui.UiContainer(c, "page", &PAGE) {
        _ = ui.UiSlider(c, "Opacity", &state.opacity, size = {ui.Fixed(300), {}})
        if ui.UiContainer(c, "first", &ROW) {
            card(c, "As it is", 1)
            card(c, "Faint", state.opacity)
            card(c, "Fainter", state.opacity * 0.5)
        }
        if ui.UiContainer(c, "second", &ROW) {
            card(c, "One in another", state.opacity, 0.5)
            if ui.UiScroll(c, "cut", {ui.Fixed(300), ui.Fixed(120)}) { card(c, "Cut off", state.opacity) }
        }
    }
    ui_demo_end(&state.app)
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Capture("fade"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&state.app.ctx) == {} }, "the frames had no problems"),
}
