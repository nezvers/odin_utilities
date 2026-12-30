#+build !js

package ui_shortcut

import "core:testing"
import th "../../harness"
import ui "../.."

@(private = "file")
ShortcutTest :: struct {
    commands: [3]ShortcutCommand,
    filter: [16]u8,
    filter_length: int,
    changed: int,
    listening: bool,
}

@(private = "file")
shortcutFrame :: proc(harness: ^th.Harness, input: ui.Input, s: ^ShortcutTest, pressed: ui.Chord = {}) {
    th.frame(harness, input, {700, 500})
    changed: int
    changed, s.listening = UiShortcutEditor(&harness.ctx, "Keys", s.commands[:], pressed, proc(key: u16) -> string { return "K" }, s.filter[:], &s.filter_length, {ui.Fixed(420), ui.Fixed(200)})
    if changed >= 0 { s.changed = changed }
    ui.UiEnd(&harness.ctx)
    ui.UiRender(&harness.ctx)
}

@(test)
test_shortcut_editor_sets_resets_filters_and_flags_conflicts :: proc(t: ^testing.T) {
    harness: ^th.Harness = new(th.Harness)
    s: ^ShortcutTest = new(ShortcutTest)
    defer { free(harness); free(s) }
    th.harnessInit(harness)
    s.commands = {{"Save", {{.CTRL}, 19}, {{.CTRL}, 19}}, {"Open", {{.CTRL}, 15}, {{.CTRL}, 15}}, {"Close", {}, {{.CTRL}, 23}}}
    s.changed = -1
    testing.expect_value(t, ShortcutConflict(s.commands[:], 0), -1)
    for _ in 0 ..< 3 { shortcutFrame(harness, th.pointerAt({-100, -100}), s) }
    // a click on the field of Open makes it listen, the next key is the new chord (the same as Save: a conflict)
    field, found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Keys", "##list", "##chord1"))
    testing.expect(t, found)
    at: ui.Vec2 = {field.x + field.z * 0.5, field.y + field.w * 0.5}
    shortcutFrame(harness, th.pointerAt(at), s)
    shortcutFrame(harness, th.pointerAt(at, down = true, pressed = true), s)
    shortcutFrame(harness, th.pointerAt(at, released = true), s)
    shortcutFrame(harness, th.pointerAt(at), s)
    testing.expect(t, s.listening)
    shortcutFrame(harness, th.pointerAt(at), s, {{.CTRL}, 19})
    testing.expect_value(t, s.changed, 1)
    testing.expect_value(t, s.commands[1].chord, ui.Chord{{.CTRL}, 19})
    testing.expect_value(t, ShortcutConflict(s.commands[:], 0), 1)
    testing.expect_value(t, ShortcutConflict(s.commands[:], 1), 0)
    testing.expect_value(t, ShortcutConflict(s.commands[:], 2), -1)
    // Reset puts the default back
    s.changed = -1
    for _ in 0 ..< 30 { shortcutFrame(harness, th.pointerAt({-100, -100}), s) }
    reset, found_reset := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Keys", "##list", "Reset##reset1"))
    testing.expect(t, found_reset)
    at = {reset.x + reset.z * 0.5, reset.y + reset.w * 0.5}
    shortcutFrame(harness, th.pointerAt(at), s)
    shortcutFrame(harness, th.pointerAt(at, down = true, pressed = true), s)
    shortcutFrame(harness, th.pointerAt(at, released = true), s)
    testing.expect_value(t, s.changed, 1)
    testing.expect_value(t, s.commands[1].chord, ui.Chord{{.CTRL}, 15})
    // the filter narrows the list: "clo" shows only Close
    s.filter_length = copy(s.filter[:], "clo")
    for _ in 0 ..< 3 { shortcutFrame(harness, th.pointerAt({-100, -100}), s) }
    _, save_found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Keys", "##list", "##chord0"))
    _, close_found := ui.UiElementRect(&harness.ctx, ui.UiIdPath("Keys", "##list", "##chord2"))
    testing.expect(t, !save_found && close_found)
    testing.expect_value(t, ui.UiProblems(&harness.ctx), ui.Problems{})
}
