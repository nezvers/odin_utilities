#+build !js

package ui_shortcut

import "core:testing"
import ui "../.."

@(test)
test_the_key_map_goes_to_the_shortcut_editor_and_back :: proc(t: ^testing.T) {
    table: ui.KeyMap = ui.KeyMapFromCodes({left = 22, right = 23, home = 26, end = 27, backspace = 40, delete = 41})
    defaults: ui.KeyMap = table
    testing.expect_value(t, KeyMapChord(&table, .TEXT_LEFT), ui.Chord{key = 22})
    testing.expect_value(t, KeyMapChord(&table, .TEXT_WORD_LEFT), ui.Chord{modifiers = {.CTRL}, key = 22})
    actions: [2]ui.Action = {.TEXT_WORD_LEFT, .TEXT_BACKSPACE}
    commands: [2]ShortcutCommand
    KeyMapShortcuts(&table, &defaults, actions[:], {"Word left", "Backspace"}, commands[:])
    testing.expect_value(t, commands[1].chord, ui.Chord{key = 40})
    testing.expect_value(t, commands[1].default, ui.Chord{key = 40})
    // the editor sets Backspace to Ctrl + K: the binding is rewritten, the shift stays "any" for a text action
    commands[1].chord = {modifiers = {.CTRL}, key = 50}
    KeyMapApplyShortcuts(&table, actions[:], commands[:])
    testing.expect_value(t, table.slots[.TEXT_BACKSPACE][0], ui.Binding{device = .KEYBOARD, code = 50, ctrl = .YES, alt = .NO, shift = .ANY})
    testing.expect_value(t, KeyMapChord(&table, .TEXT_BACKSPACE), ui.Chord{modifiers = {.CTRL}, key = 50})
    // a pad button in another slot is left alone, and a chord with no key takes the keyboard binding away
    table.slots[.TEXT_DELETE][1] = {device = .GAMEPAD, code = 3}
    KeyMapSetChord(&table, .TEXT_DELETE, {})
    testing.expect_value(t, table.slots[.TEXT_DELETE][0], ui.Binding{})
    testing.expect_value(t, table.slots[.TEXT_DELETE][1], ui.Binding{device = .GAMEPAD, code = 3})
    // a command that is no text action has Shift "must not be down"
    KeyMapSetChord(&table, .UNDO, {modifiers = {.CTRL}, key = 36})
    testing.expect_value(t, table.slots[.UNDO][0].shift, ui.Tri.NO)
}
