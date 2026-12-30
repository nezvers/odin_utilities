#+private file
package demo_common

// The keys of text editing are hotkeys of the key map (ui.Action TEXT_*), so a program rebinds them like any other: the page is a UiShortcutEditor over the key map
// (ui_shortcut.KeyMapShortcuts / KeyMapApplyShortcuts), and the field above it is edited with whatever is bound now. The script rebinds Backspace of the field to F8 and shows
// that F8 deletes and Backspace does not; finit puts the table back so no other demo sees the change.

import "core:fmt"
import "core:reflect"
import ui ".."
import ui_shortcut "../widgets/shortcut"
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

ACTIONS :: [?]ui.Action{.TEXT_LEFT, .TEXT_RIGHT, .TEXT_WORD_LEFT, .TEXT_WORD_RIGHT, .TEXT_LINE_START, .TEXT_LINE_END, .TEXT_START, .TEXT_END, .TEXT_BACKSPACE, .TEXT_DELETE, .TEXT_BACKSPACE_WORD, .TEXT_DELETE_WORD}
NAMES :: [?]string{"Left", "Right", "Word left", "Word right", "Line start", "Line end", "Text start", "Text end", "Backspace", "Delete", "Backspace word", "Delete word"}
BACKSPACE_ROW :: 8

State :: struct {
    app: UiDemo,
    text: [64]u8,
    length: int,
    filter: [32]u8,
    filter_length: int,
    commands: [len(ACTIONS)]ui_shortcut.ShortcutCommand,
    saved: ui.KeyMap,
    listening: bool,
}

state: State
target: [2]f32

init :: proc(ctx: ^kit.Context) {
    state = {}
    state.saved = ui_kit.KeyMapOf()^
    names: [len(NAMES)]string = NAMES
    actions: [len(ACTIONS)]ui.Action = ACTIONS
    ui_shortcut.KeyMapShortcuts(ui_kit.KeyMapOf(), &state.saved, actions[:], names[:], state.commands[:])
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}
}

finit :: proc(ctx: ^kit.Context) {
    ui_kit.KeyMapOf()^ = state.saved
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    pressed: ui.Chord = {modifiers = c.input.modifiers}
    for key in kit.Key {
        if key == .None || (key >= .LEFT_SHIFT && key <= .RIGHT_ALT) || key not_in ctx.input.keys_pressed { continue }
        pressed.key = u16(key)
        break
    }
    if ui.UiPanel(c, "text keys demo", {size = {ui.Fixed(440), ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(10), gap = 8}) {
        ui.UiTextField(c, "Type here", state.text[:], &state.length, {ui.Fixed(420), {}})
        changed, listening := ui_shortcut.UiShortcutEditor(c, "Keys", state.commands[:], pressed, proc(key: u16) -> string { return reflect.enum_string(kit.Key(key)) }, state.filter[:], &state.filter_length, {ui.Fixed(420), ui.Fixed(470)})
        if changed >= 0 {
            actions: [len(ACTIONS)]ui.Action = ACTIONS
            ui_shortcut.KeyMapApplyShortcuts(ui_kit.KeyMapOf(), actions[:], state.commands[:])
        }
        state.listening = listening
    }
    ui_demo_end(&state.app)
}

field_target :: proc(row: int) -> bool {
    rect, found := ui.UiElementRect(&state.app.ctx, ui.UiIdPath("text keys demo", "Keys", "##list", fmt.tprintf("##chord%d", row)))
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return field_target(BACKSPACE_ROW) }, "the Backspace row"),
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
    kit.Click({700, 600}),          // the focus leaves the field: no caret in the picture
    kit.Wait(3),
    kit.Capture("textkeys_rebound"),
    kit.Wait(2),
}
