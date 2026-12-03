#+private file
package demo_common

// The keys of text editing are hotkeys of the key map (ui.Action TEXT_*), so a program rebinds them like any other: the rows are the key map's own first slot of each action,
// and the field above them is edited with whatever is bound now. The script rebinds Backspace of the field to F8 and shows that F8 deletes and Backspace does not;
// finit puts the table back so no other demo sees the change.

import ui ".."
import kit "../../demo_kit"
import ui_kit "../kit"

@(private="package")
demo_textkeys: kit.Demo = {
    name = "text keys",
    init = init,
    finit = finit,
    draw = draw,
    script = script,
}

ROWS :: [?]ui.Action{.TEXT_WORD_LEFT, .TEXT_WORD_RIGHT, .TEXT_LINE_START, .TEXT_LINE_END, .TEXT_BACKSPACE, .TEXT_DELETE, .TEXT_BACKSPACE_WORD, .TEXT_DELETE_WORD}
NAMES :: [?]string{"Word left", "Word right", "Line start", "Line end", "Backspace", "Delete", "Backspace word", "Delete word"}

State :: struct {
    app: UiDemo,
    text: [64]u8,
    length: int,
    ids: [len(ROWS)]ui.Id,
    saved: ui.KeyMap,
    listening: bool,
}

state: State
target: [2]f32

init :: proc(ctx: ^kit.Context) {
    state = {}
    state.saved = ui_kit.KeyMapOf()^
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}
}

finit :: proc(ctx: ^kit.Context) {
    ui_kit.KeyMapOf()^ = state.saved
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    pressed: ui.Binding = ui_kit.BindingPressed(&ctx.input)
    if pressed.device == .MOUSE { pressed = {} }
    listening: bool
    if ui.UiPanel(c, "text keys demo", {size = {ui.Fixed(300), ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(10), gap = 8}) {
        ui.UiTextField(c, "Type here", state.text[:], &state.length, {ui.Fixed(280), {}})
        ui.UiLabelDim(c, "Click a key and press the one that should do it. Escape lets go, Backspace takes it away.", .WORDS)
        rows: [len(ROWS)]ui.Action = ROWS
        names: [len(NAMES)]string = NAMES
        for action, i in rows {
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}, direction = .LEFT_TO_RIGHT, gap = 8, align = {y = .CENTER}}})
            ui.UiLabel(c, names[i])
            ui.ElementOpen(c, {layout = {size = {ui.Grow(), ui.Fit()}}})
            ui.ElementClose(c)
            field: string = ui.UiFormat(c, "##text key %d", i)
            state.ids[i] = ui.UiId(c, field)
            table: ^ui.KeyMap = ui_kit.KeyMapOf()
            changed, here := ui.UiBindingField(c, field, &table.slots[action][0], pressed, ui_kit.GlyphOf, nil, {ui.Fixed(150), {}})
            listening ||= here
            _ = changed
            ui.ElementClose(c)
        }
    }
    state.listening = listening
    ui_demo_end(&state.app)
}

field_target :: proc(row: int) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, state.ids[row])
    target = {rect.x + rect.z * 0.5, rect.y + rect.w * 0.5}
    return found && rect.z > 0
}

text :: proc() -> string {
    return string(state.text[:state.length])
}

script: []kit.Step = {
    kit.Wait(4),
    kit.Click({60, 24}),
    kit.Wait(2),
    kit.Type("abc def"),
    kit.Wait(2),
    kit.Tap(.BACKSPACE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text() == "abc de" }, "Backspace deletes with the default table"),
    // Backspace of the field goes to F8
    kit.Check(proc(ctx: ^kit.Context) -> bool { return field_target(4) }, "the Backspace row"),
    kit.ClickAt(&target),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.listening }, "the row listens"),
    kit.Tap(.F8),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui_kit.KeyMapOf().slots[.TEXT_BACKSPACE][0].code == u16(kit.Key.F8) }, "F8 is bound"),
    kit.Click({60, 24}),
    kit.Wait(2),
    kit.Tap(.END),
    kit.Wait(2),
    kit.Tap(.BACKSPACE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text() == "abc de" }, "Backspace no longer deletes"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ctx.ui_focus }, "the field has the focus"),
    kit.Tap(.F8),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return text() == "abc d" }, "F8 deletes"),
    kit.Click({400, 500}),          // the focus leaves the field: no caret in the picture
    kit.Wait(3),
    kit.Capture("textkeys_rebound"),
    kit.Wait(2),
}
