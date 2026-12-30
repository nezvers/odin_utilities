#+private file
package demo_common

// A date picker and a menu with a submenu in the lower right corner of the window: both open towards the free side (up, and the submenu to the left of its menu)
// and stay inside of the window. The script opens them, checks where the popups are and stores a picture of each.

import ui ".."
import ui_date "../widgets/date"
import kit "../../demo_kit"

@(private="package")
demo_corners: kit.Demo = {
    name = "corners",
    init = init,
    draw = draw,
    script = script,
}

State :: struct {
    app: UiDemo,
    date: ui_date.Date,
    checked: bool,
    more: ui.Id,                // the submenu entry: its id depends on the menu it is in, so it is stored while declaring
}

state: State
target: [2]f32

init :: proc(ctx: ^kit.Context) {
    state = {}
    ui_demo_init(&state.app)
    state.date = {year = 2026, month = 11, day = 29}
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme (ui_default.THEME_DARK)
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if ui.UiColumn(c, {size = {ui.Grow(), ui.Grow()}, padding = ui.PaddingAll(12), gap = 8}) {
        ui.UiLabel(c, "The popups of the lower right corner stay inside of the window.")
        ui.UiSpacer(c)
        if ui.UiRow(c, {gap = 12, align = {x = .RIGHT}, size = {ui.Grow(), {}}}) {
            if ui.UiMenu(c, "Corner") {
                _ = ui.UiMenuItem(c, "Plain")
                _ = ui.UiMenuItem(c, "Checked", checked = &state.checked)
                state.more = ui.UiId(c, "More")
                if ui.UiMenu(c, "More") {
                    _ = ui.UiMenuItem(c, "First")
                    _ = ui.UiMenuItem(c, "Second")
                }
            }
            _ = ui_date.UiDateField(c, "Day", &state.date, {ui.Fixed(160), {}})
        }
    }
    ui_demo_end(&state.app)
}

find :: proc(path: ..string) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, ui.UiIdPath(..path))
    if found { target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
    return found
}

inside :: proc(rect: ui.Rect) -> bool {
    screen: ui.Vec2 = state.app.ctx.screen
    return rect.x >= -0.01 && rect.y >= -0.01 && rect.x + rect.z <= screen.x + 0.01 && rect.y + rect.w <= screen.y + 0.01
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return find("Day") }, "the date field"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        rect, found := ui.UiElementRect(&state.app.ctx, ui.IdFromString("popup", ui.UiIdPath("Day")))
        box, _ := ui.UiElementRect(&state.app.ctx, ui.UiIdPath("Day"))
        return found && inside(rect) && rect.y + rect.w <= box.y + 0.01
    }, "the month opens upwards, inside of the window"),
    kit.Capture("corners_date"),
    kit.Wait(2),
    kit.Tap(.ESCAPE),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return find("Corner") }, "the menu"),
    kit.ClickAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { rect, found := ui.UiElementRect(&state.app.ctx, state.more)
        if found { target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5} }
        return found }, "the submenu entry"),
    kit.MoveAt(&target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        menu, found := ui.UiElementRect(&state.app.ctx, ui.UiMenuPopupId(ui.UiIdPath("Corner")))
        sub, sub_found := ui.UiElementRect(&state.app.ctx, ui.UiMenuPopupId(state.more))
        return found && sub_found && inside(menu) && inside(sub) && sub.x + sub.z <= menu.x + menu.z
    }, "the menu is inside of the window and the submenu is beside it, inside too"),
    kit.Capture("corners_menu"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&state.app.ctx) == {} }, "the frames had no problems"),
}
