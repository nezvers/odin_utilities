#+build !js

package ui_color

import "core:testing"
import th "../../harness"
import ui "../.."

@(test)
test_color_conversions_round_trip_and_hex_is_parsed_and_written :: proc(t: ^testing.T) {
    for color in ([?][3]f32{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {0.2, 0.6, 0.9}, {0.9, 0.5, 0.1}, {0.5, 0.5, 0.5}, {1, 1, 1}}) {
        h, s, v := ColorRgbToHsv(color)
        back: [3]f32 = ColorHsvToRgb(h, s, v)
        testing.expect(t, th.near(back.r, color.r) && th.near(back.g, color.g) && th.near(back.b, color.b), "hsv and back")
    }
    h, s, v := ColorRgbToHsv({0, 1, 0})
    testing.expect(t, th.near(h, 1.0 / 3) && th.near(s, 1) && th.near(v, 1))
    testing.expect_value(t, ColorHsvToRgb(1.25, 1, 1), ColorHsvToRgb(0.25, 1, 1))             // the hue wraps
    buffer: [9]u8
    testing.expect_value(t, ColorToHex({1, 0.5, 0}, 1, buffer[:]), "#ff8000")
    testing.expect_value(t, ColorToHex({0, 0, 1}, 0.2, buffer[:], true), "#0000ff33")
    rgb, alpha, ok := ColorFromHex("#336699")
    testing.expect(t, ok && th.near(rgb.r, 0.2) && th.near(rgb.g, 0.4) && th.near(rgb.b, 0.6) && th.near(alpha, 1))
    rgb, alpha, ok = ColorFromHex("F00")
    testing.expect(t, ok && th.near(rgb.r, 1) && th.near(rgb.g, 0) && th.near(alpha, 1))
    rgb, alpha, ok = ColorFromHex("#00000080")
    testing.expect(t, ok && th.near(alpha, 128.0 / 255))
    _, _, ok = ColorFromHex("#12345")
    testing.expect(t, !ok)
    _, _, ok = ColorFromHex("#gggggg")
    testing.expect(t, !ok)
}

@(test)
test_the_color_picker_is_dragged_and_keeps_the_hue_of_a_gray :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    color: [3]f32 = {1, 0, 0}
    alpha: f32 = 1
    picker :: proc(harness: ^th.Harness, color: ^[3]f32, alpha: ^f32, input: ui.Input) -> bool {
        th.frame(harness, input)
        changed: bool = UiColorPicker(&harness.ctx, "Tint", color, alpha, 100)
        ui.UiEnd(&harness.ctx)
        return changed
    }
    for _ in 0 ..< 3 { picker(harness, &color, &alpha, th.pointerAt({-50, -50})) }
    field, _ := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Tint", "field"))
    testing.expect_value(t, field.z, 100)
    // the corner at the top left is white (no saturation, full value), the bottom edge is black
    inside :: proc(field: ui.Rect, x: f32, y: f32) -> ui.Vec2 { return {field.x + field.z * clamp(x, 0.005, 0.995), field.y + field.w * clamp(y, 0.005, 0.995)} }
    start: ui.Vec2 = inside(field, 1, 0.1)
    picker(harness, &color, &alpha, th.pointerAt(start))
    picker(harness, &color, &alpha, th.pointerAt(start, true, true))
    testing.expect(t, color.r > 0.85 && color.g < 0.05, "the red edge stays red")
    testing.expect(t, picker(harness, &color, &alpha, th.pointerAt(inside(field, 0, 0), true)), "a drag tells it changed")
    testing.expect(t, color.r > 0.97 && color.g > 0.97 && color.b > 0.97, "no saturation at full value is white")
    picker(harness, &color, &alpha, th.pointerAt(inside(field, 1, 1), true))
    testing.expect(t, color.r < 0.03 && color.g < 0.03 && color.b < 0.03, "the bottom is black")
    picker(harness, &color, &alpha, th.pointerAt(inside(field, 1, 0), true, false))
    testing.expect(t, color.r > 0.97 && color.g < 0.03, "back to the corner: the hue was kept through the black")
    picker(harness, &color, &alpha, th.pointerAt(inside(field, 1, 0), false, false, true))
    // the hue bar: halfway down is cyan
    hue, _ := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Tint", "hue"))
    middle: ui.Vec2 = {hue.x + hue.z * 0.5, hue.y + hue.w * 0.5}
    picker(harness, &color, &alpha, th.pointerAt(middle))
    picker(harness, &color, &alpha, th.pointerAt(middle, true, true))
    testing.expect(t, color.r < 0.02 && color.g > 0.95 && color.b > 0.95, "a half turn of the hue from red is cyan")
    picker(harness, &color, &alpha, th.pointerAt(middle, false, false, true))
    // the alpha bar: the top is opaque, the bottom clear
    bar, _ := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Tint", "alpha"))
    bottom: ui.Vec2 = {bar.x + bar.z * 0.5, bar.y + bar.w - 1}
    picker(harness, &color, &alpha, th.pointerAt(bottom))
    picker(harness, &color, &alpha, th.pointerAt(bottom, true, true))
    testing.expect(t, alpha < 0.03, "the bottom of the bar is clear")
    picker(harness, &color, &alpha, th.pointerAt(bottom, false, false, true))
    // the program sets another color: the picker takes it
    color = {0, 0, 1}
    picker(harness, &color, &alpha, th.pointerAt({-50, -50}))
    state: ^ui.WidgetState = ui.stateFind(&harness.ctx, ui.UiIdPath("Tint"))
    testing.expect(t, th.near(state.hsv[0], 2.0 / 3) && th.near(state.hsv[1], 1) && th.near(state.hsv[2], 1))
    testing.expect_value(t, harness.ctx.problems, ui.Problems{})
}

@(test)
test_the_color_spaces_give_the_colors_back :: proc(t: ^testing.T) {
    colors: [6][3]f32 = {{0.9, 0.4, 0.1}, {0.1, 0.7, 0.3}, {0.2, 0.2, 0.9}, {0.5, 0.5, 0.5}, {1, 1, 1}, {0.05, 0.02, 0.4}}
    for color in colors {
        h, s, l := ColorRgbToHsl(color)
        back: [3]f32 = ColorHslToRgb(h, s, l)
        testing.expectf(t, abs(back.r - color.r) < 0.002 && abs(back.g - color.g) < 0.002 && abs(back.b - color.b) < 0.002, "HSL of %v gives %v", color, back)
        lightness, chroma, hue := ColorRgbToOklch(color)
        from: [3]f32 = ColorOklchToRgb(lightness, chroma, hue)
        testing.expectf(t, abs(from.r - color.r) < 0.01 && abs(from.g - color.g) < 0.01 && abs(from.b - color.b) < 0.01, "OKLCH of %v gives %v", color, from)
    }
    // black and white have no chroma; a chroma that sRGB cannot show gives a color of the same lightness
    lightness, chroma, _ := ColorRgbToOklch({1, 1, 1})
    testing.expect(t, abs(lightness - 1) < 0.01 && chroma < 0.01)
    vivid: [3]f32 = ColorOklchToRgb(0.5, 0.4, 150)
    testing.expect(t, vivid.r >= 0 && vivid.r <= 1 && vivid.g >= 0 && vivid.g <= 1 && vivid.b >= 0 && vivid.b <= 1)
    // the strips of a bar: the ends of the red channel of RGB, the hue of HSV going round
    testing.expect_value(t, ColorChannelColor(.RGB, 0, 0, {0.5, 0.2, 0.7}), [3]f32{0, 0.2, 0.7})
    testing.expect_value(t, ColorChannelColor(.RGB, 0, 1, {0.5, 0.2, 0.7}), [3]f32{1, 0.2, 0.7})
    cyan: [3]f32 = ColorChannelColor(.HSV, 0, 0.5, {0, 1, 1})
    testing.expect(t, cyan.r < 0.01 && cyan.g > 0.99 && cyan.b > 0.99)
}

@(test)
test_the_bar_modes_of_the_color_picker_set_one_channel_each :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    color: [3]f32 = {0.8, 0.4, 0.2}
    alpha: f32 = 1
    picker :: proc(harness: ^th.Harness, color: ^[3]f32, alpha: ^f32, input: ui.Input) -> bool {
        th.frame(harness, input)
        changed: bool = UiColorPicker(&harness.ctx, "Tint", color, alpha, 100)
        ui.UiEnd(&harness.ctx)
        return changed
    }
    for _ in 0 ..< 3 { picker(harness, &color, &alpha, th.pointerAt({-50, -50})) }
    state: ^ui.WidgetState = ui.stateFind(&harness.ctx, ui.UiIdPath("Tint"))
    testing.expect_value(t, ColorMode(state.mode), ColorMode.SQUARE)
    // the mode row: a click on RGB
    box, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Tint", "##mode"))
    testing.expect(t, found && box.z > 0, "the mode box")
    middle: ui.Vec2 = {box.x + box.z * 0.5, box.y + box.w * 0.5}
    picker(harness, &color, &alpha, th.pointerAt(middle))
    picker(harness, &color, &alpha, th.pointerAt(middle, true, true))
    picker(harness, &color, &alpha, th.pointerAt(middle, false, false, true))
    for _ in 0 ..< 2 { picker(harness, &color, &alpha, th.pointerAt({-50, -50})) }
    option, listed := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(u32(ColorMode.RGB), ui.IdFromString("popup", ui.UiIdPath("Tint", "##mode"))))
    testing.expect(t, listed && option.z > 0, "the list has RGB")
    middle = {option.x + option.z * 0.5, option.y + option.w * 0.5}
    picker(harness, &color, &alpha, th.pointerAt(middle))
    picker(harness, &color, &alpha, th.pointerAt(middle, true, true))
    picker(harness, &color, &alpha, th.pointerAt(middle, false, false, true))
    for _ in 0 ..< 2 { picker(harness, &color, &alpha, th.pointerAt({-50, -50})) }
    testing.expect_value(t, ColorMode(state.mode), ColorMode.RGB)
    // the green bar: the pointer at a quarter of its width sets green to a quarter and leaves the others
    bar, _ := ui.UiElementRect(&harness.ctx, ui.IdFromIndex(1, ui.UiIdPath("Tint", "hue")))
    testing.expect(t, bar.z > bar.w * 3, "a bar lies down")
    at: ui.Vec2 = {bar.x + bar.z * 0.25, bar.y + bar.w * 0.5}
    picker(harness, &color, &alpha, th.pointerAt(at))
    picker(harness, &color, &alpha, th.pointerAt(at, true, true))
    testing.expect(t, abs(color.g - 0.25) < 0.01 && abs(color.r - 0.8) < 0.01 && abs(color.b - 0.2) < 0.01, "the green bar sets green only")
    picker(harness, &color, &alpha, th.pointerAt(at, false, false, true))
    // the same color is the same in the other spaces: HSL keeps the hue of the one in HSV
    state.mode = int(ColorMode.OKLCH)
    for _ in 0 ..< 2 { picker(harness, &color, &alpha, th.pointerAt({-50, -50})) }
    lightness: ui.Rect
    lightness, _ = ui.UiElementRect(&harness.ctx, ui.IdFromIndex(0, ui.UiIdPath("Tint", "hue")))
    at = {lightness.x + lightness.z * 0.5, lightness.y + lightness.w * 0.5}
    picker(harness, &color, &alpha, th.pointerAt(at))
    picker(harness, &color, &alpha, th.pointerAt(at, true, true))
    l, _, _ := ColorRgbToOklch(color)
    testing.expect(t, abs(l - 0.5) < 0.03, "the lightness bar of OKLCH: the middle is a lightness of a half")
    picker(harness, &color, &alpha, th.pointerAt(at, false, false, true))
    // a drag to the end of the chroma bar and then to a gray lightness keeps the chosen hue and chroma in the state
    testing.expect(t, state.lch[2] >= 0 && state.lch[2] <= 360)
}

@(test)
test_the_arrow_keys_move_the_focused_parts_of_the_color_picker :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    defer free(harness)
    th.harnessInit(harness)
    color: [3]f32 = {0.5, 0.25, 0.25}
    alpha: f32 = 0.5
    picker :: proc(harness: ^th.Harness, color: ^[3]f32, alpha: ^f32, actions: ui.Actions = {}) {
        input: ui.Input = th.pointerAt({-50, -50})
        input.actions = actions
        th.frame(harness, input)
        UiColorPicker(&harness.ctx, "Tint", color, alpha, 100)
        ui.UiEnd(&harness.ctx)
    }
    for _ in 0 ..< 3 { picker(harness, &color, &alpha) }
    state: ^ui.WidgetState = ui.stateFind(&harness.ctx, ui.UiIdPath("Tint"))
    before: [3]f32 = state.hsv
    ui.UiFocus(&harness.ctx, ui.UiIdPath("Tint", "field"))
    picker(harness, &color, &alpha, {.RIGHT})
    testing.expect(t, th.near(state.hsv[1], before[1] + COLOR_PICKER_STEP), "right: more saturation")
    picker(harness, &color, &alpha, {.UP})
    testing.expect(t, th.near(state.hsv[2], before[2] + COLOR_PICKER_STEP), "up: brighter")
    testing.expect(t, th.near(state.hsv[0], before[0]), "the hue did not move")
    ui.UiFocus(&harness.ctx, ui.UiIdPath("Tint", "hue"))
    picker(harness, &color, &alpha, {.DOWN})
    testing.expect(t, th.near(state.hsv[0], before[0] + COLOR_PICKER_STEP), "down: further along the hue")
    ui.UiFocus(&harness.ctx, ui.UiIdPath("Tint", "alpha"))
    picker(harness, &color, &alpha, {.DOWN})
    testing.expect(t, th.near(alpha, 0.5 - COLOR_PICKER_STEP), "down: more transparent")
}
