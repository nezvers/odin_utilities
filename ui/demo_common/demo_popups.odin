#+private file
package demo_common

// Popups stay on the screen: a long dropdown at the top is split into columns as high as the window (and scrolls sideways when the columns are wider than it), a short one
// at the bottom opens upwards because there is no room under it. The script opens both, checks where the popups are and stores a picture of each.

import "core:fmt"
import ui ".."
import kit "../../demo_kit"

@(private="package")
demo_popups: kit.Demo = {
    name = "popups",
    init = init,
    draw = draw,
    script = script,
}

LONG_COUNT :: 70

State :: struct {
    app: UiDemo,
    long_names: [LONG_COUNT][16]u8,
    long_options: [LONG_COUNT]string,
    long_choice: int,
    short_choice: int,
}

state: State
target: [2]f32

short_options: [5]string = {"Low", "Medium", "High", "Ultra", "Insane"}

init :: proc(ctx: ^kit.Context) {
    state = {}
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme (ui_default.THEME_DARK)
    for i in 0 ..< LONG_COUNT {
        // the strings live in the state: the dropdown keeps reading them while the popup is open
        state.long_options[i] = fmt.bprintf(state.long_names[i][:], "Option %d", i + 1)
    }
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if ui.UiColumn(c, {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(12), gap = 8}) {
        if ui.UiRow(c, {gap = 12}) {
            ui.UiLabel(c, "A long list at the top:")
            ui.UiDropdown(c, "Long", state.long_options[:], &state.long_choice, {ui.Fixed(160), {}})
        }
        ui.UiSpacer(c)
        if ui.UiRow(c, {gap = 12}) {
            ui.UiLabel(c, "A short list at the bottom:")
            ui.UiDropdown(c, "Quality", short_options[:], &state.short_choice, {ui.Fixed(160), {}})
        }
    }
    ui_demo_end(&state.app)
}

find :: proc(path: ..string) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, ui.UiIdPath(..path))
    if found { target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
    return found
}

// the rectangle of the open popup of the box `name`
popup :: proc(name: string) -> (ui.Rect, bool) {
    return ui.UiElementRect(&state.app.ctx, ui.IdFromString("popup", ui.UiIdPath(name)))
}

// the id of the option `index` of the open long list
longOption :: proc(index: int) -> ui.Id {
    return ui.IdFromIndex(u32(index), ui.IdFromString("popup", ui.UiIdPath("Long")))
}

inside :: proc(rect: ui.Rect) -> bool {
    screen: ui.Vec2 = state.app.ctx.screen
    return rect.x >= -0.01 && rect.y >= -0.01 && rect.x + rect.z <= screen.x + 0.01 && rect.y + rect.w <= screen.y + 0.01
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return find("Long") }, "the long dropdown"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := popup("Long")
        box, _ := ui.UiElementRect(&state.app.ctx, ui.UiIdPath("Long"))
        return found && inside(rect) && rect.z > box.z * 1.5
    }, "the long list is split into columns and inside of the window"),
    kit.Capture("popups_columns"),
    kit.Wait(2),
    // type-ahead: a key puts the focus on an option, then the letters make a prefix: "option 5" is Option 5, the "0" after it makes "option 50": the focus goes to
    // Option 50, in the second column, and the popup shows it
    kit.Tap(.DOWN),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.app.ctx.type_idle = 10; return true }, "a pause: a new prefix"),
    kit.Type("option 5"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiFocused(&state.app.ctx) == longOption(4) }, "the prefix option 5 focused Option 5"),
    kit.Type("0"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        item, found := ui.UiElementRect(&state.app.ctx, longOption(49))
        popup_rect, popup_found := popup("Long")
        return ui.UiFocused(&state.app.ctx) == longOption(49) && found && popup_found && inside(item) && item.x > popup_rect.x + 100
    }, "the prefix option 50 focused Option 50: in a later column, inside of the window"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { _, found := popup("Long"); return !found || ui.UiFocused(&state.app.ctx) == ui.UiIdPath("Long") }, "Escape closes it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return find("Quality") }, "the short dropdown"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := popup("Quality")
        box, _ := ui.UiElementRect(&state.app.ctx, ui.UiIdPath("Quality"))
        return found && inside(rect) && rect.y + rect.w <= box.y + 0.01
    }, "the short list opens upwards: there is no room under the box"),
    kit.Capture("popups_flipped"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&state.app.ctx) == {} }, "the frames had no problems"),
}
