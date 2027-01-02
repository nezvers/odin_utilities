#+private file
package demo_common

// A finger on the ui (touch.odin): a list of buttons in a scroll area and a slider. The script plays a finger (`kit.Finger`): a tap clicks a row, a drag over the rows scrolls the
// list and clicks nothing, a drag on the slider moves the slider and leaves the list, a drag on the scroll bar moves its thumb, a held finger is a right press. What is tapped has the size
// of a finger from the first frame (`touch_size`). On a phone the same happens with a real finger.

import ui ".."
import kit "../../demo_kit"

@(private="package")
demo_touch: kit.Demo = {
    name = "touch",
    init = init,
    draw = draw,
    script = script,
}

ROWS :: 30
LIST_HEIGHT :: 260

// Two solid squares for a check that looks at the picture (cross_platform_development/android_touch.odin finds them by these exact colors): one is the fourth row of the list and
// scrolls with it, the other stands above the list
SCROLL_MARK :: ui.Color{200, 0, 200, 255}
STAND_MARK :: ui.Color{255, 160, 0, 255}
// a square beside the text field at the bottom of the page: the phone check taps the field next to it and looks for the square above the on-screen keyboard
FIELD_MARK :: ui.Color{0, 200, 255, 255}

State :: struct {
    app: UiDemo,
    clicks: int,
    last_row: int,
    volume: f32,
    right: int,
    list: ui.Id,
    row_ids: [ROWS]ui.Id,
    slider: ui.Id,
    field: ui.Id,
    text: [48]u8,
    text_length: int,
    target: kit.Vec2,
    dragged: f32,
}

state: State

init :: proc(ctx: ^kit.Context) {
    state = {volume = 0.2, last_row = -1}
    ui_demo_init(&state.app)
    ui.UiSettings(&state.app.ctx).touch_size = .ALWAYS
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme (ui_default.THEME_DARK)
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if c.input.right_pressed { state.right += 1 }
    if ui.UiWindow(c, "Touch", {40, 40}, {ui.Fixed(320), {}}) {
        ui.UiLabelf(c, "clicked: %d (row %d), pressed long: %d", state.clicks, state.last_row, state.right)
        ui.ElementOpen(c, {id = ui.UiId(c, "stand"), layout = {size = {ui.Fixed(40), ui.Fixed(24)}}, draw = {kind = .FILL, color = STAND_MARK}})
        ui.ElementClose(c)
        state.list = ui.UiId(c, "rows")
        if ui.UiScroll(c, "rows", {ui.Grow(), ui.Fixed(LIST_HEIGHT)}) {
            for i in 0 ..< ROWS {
                if i == 3 {
                    ui.ElementOpen(c, {id = ui.UiId(c, "mark"), layout = {size = {ui.Fixed(60), ui.Fixed(40)}}, draw = {kind = .FILL, color = SCROLL_MARK}})
                    ui.ElementClose(c)
                }
                name: string = ui.UiFormat(c, "Row %d", i + 1)
                state.row_ids[i] = ui.UiId(c, name)
                if ui.UiButton(c, name, {ui.Grow(), {}}) { state.clicks, state.last_row = state.clicks + 1, i }
            }
        }
        state.slider = ui.UiId(c, "Volume")
        ui.UiSlider(c, "Volume", &state.volume, 0, 1, {ui.Grow(), {}})
    }
    // at the bottom of the page: the on-screen keyboard (UiKeyboardWanted) must not cover it, the window moves up above the keyboard
    if ui.UiWindow(c, "Name", {40, max(c.screen.y - 190, 40)}, {ui.Fixed(320), {}}) {
        if ui.UiRow(c) {
            ui.ElementOpen(c, {id = ui.UiId(c, "field mark"), layout = {size = {ui.Fixed(24), ui.Fixed(24)}}, draw = {kind = .FILL, color = FIELD_MARK}})
            ui.ElementClose(c)
            state.field = ui.UiId(c, "name")
            ui.UiTextField(c, "name", state.text[:], &state.text_length, {ui.Fixed(270), {}})
        }
    }
    ui_demo_end(&state.app)
}

aimAt :: proc(id: ui.Id, at_x: f32 = 0.5) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, id)
    state.target = {rect.x + rect.z * at_x, rect.y + rect.w * 0.5}
    return found && rect.z > 0
}

aimAtThumb :: proc() -> bool {
    c: ^ui.Context = &state.app.ctx
    for command in ui.UiCommands(c) {
        if command.kind != .DRAW || command.info.kind != .SCROLLBAR || command.info.id != state.list { continue }
        track: ui.Rect = command.info.rect
        thumb: f32 = max(track.w * command.info.ratio, track.z * 2)
        state.target = {track.x + track.z * 0.5, track.y + (track.w - thumb) * command.info.value + thumb * 0.5}
        return true
    }
    return false
}

script: []kit.Step = {
    kit.Finger(),
    kit.Wait(4),
    // a tap on a row clicks it and the list stays
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimAt(state.row_ids[1]) }, "the second row"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for id in ([]ui.Id{state.row_ids[1], state.slider, state.field}) {
            rect, found := ui.UiElementRect(&state.app.ctx, id)
            if !found || rect.w < ui.TOUCH_HEIGHT { return false }
        }
        return true
    }, "a row, the slider and the field are as high as a finger needs"),
    kit.Capture("touch"),
    kit.Wait(1),
    kit.ClickAt(&state.target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.clicks == 1 && state.last_row == 1 }, "a tap clicked the row"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiScrollGet(&state.app.ctx, state.list) == 0 }, "and the list did not move"),
    // a drag over the rows scrolls: the content follows the finger up, nothing is clicked
    kit.Drag({150, 200}, {150, 100}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiScrollGet(&state.app.ctx, state.list) > 60 }, "a drag over the rows scrolled the list"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.clicks == 1 }, "and clicked nothing"),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiScrollGet(&state.app.ctx, state.list) > 100 }, "the fling went on"),
    // the thumb of the scroll bar takes the finger
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimAtThumb() }, "the thumb of the scroll bar"),
    kit.MoveAt(&state.target),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.dragged = ui.UiScrollGet(&state.app.ctx, state.list); state.target.y += 60; return true }, "further down"),
    kit.MoveAt(&state.target),
    kit.Wait(3),
    kit.MouseUpStep(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiScrollGet(&state.app.ctx, state.list) > state.dragged + 300 && state.clicks == 1 }, "the thumb followed the finger and the list moved on"),
    // the slider takes the finger
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimAt(state.slider, 0.1) }, "the slider"),
    kit.MoveAt(&state.target),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimAt(state.slider, 0.9) }, "the right end of the slider"),
    kit.MoveAt(&state.target),
    kit.Wait(3),
    kit.MouseUpStep(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.volume > 0.7 }, "the slider followed the finger"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiScrollGet(&state.app.ctx, state.list) > 100 }, "and the list stayed"),
    // a finger held still is a right press and no click
    kit.MoveTo({150, 150}),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(40),
    kit.MouseUpStep(),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.right == 1 }, "a held finger is a right press"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.clicks == 1 }, "and no click"),
    // a finger on the text field asks for the on-screen keyboard
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimAt(state.field, 0.5) }, "the text field"),
    kit.ClickAt(&state.target),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { wanted, _ := ui.UiKeyboardWanted(&state.app.ctx); return wanted }, "a tap on a text field wants the keyboard"),
    // a long press on a word of the text selects it, and the ends of the selection get a handle each
    kit.Type("one two three"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return aimAt(state.field, 0.3) }, "a word of the text"),
    kit.MoveAt(&state.target),
    kit.Wait(2),
    kit.MouseDownStep(),
    kit.Wait(40),
    kit.MouseUpStep(),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { g: ^ui.TouchGrips = &state.app.ctx.grips; return g.handle_shown[0] && g.handle_shown[1] }, "the selected word has a handle at each end"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&state.app.ctx) == {} }, "the frames had no problems"),
}
