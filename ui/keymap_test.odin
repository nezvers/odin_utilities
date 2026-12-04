#+build !js
package ui

import "core:testing"

// A pretend frame: the inputs that went down are a list
@(private = "file")
Down :: struct {
    keys: [8]u16,
    count: int,
    pad: [4]u16,
    pad_count: int,
    mouse: [2]u16,
    mouse_count: int,
}

@(private = "file")
probe :: proc(user: rawptr, device: InputDevice, code: u16) -> bool {
    down: ^Down = cast(^Down)user
    switch device {
    case .KEYBOARD:
        for i in 0 ..< down.count { if down.keys[i] == code { return true } }
    case .GAMEPAD:
        for i in 0 ..< down.pad_count { if down.pad[i] == code { return true } }
    case .MOUSE:
        for i in 0 ..< down.mouse_count { if down.mouse[i] == code { return true } }
    case .NONE:
    }
    return false
}

@(test)
test_a_key_map_turns_what_went_down_into_actions_by_its_modifiers :: proc(t: ^testing.T) {
    KEY_TAB, KEY_C, KEY_A :: 9, 67, 65
    table: KeyMap
    KeyMapSet(&table, .FOCUS_NEXT, 0, {device = .KEYBOARD, code = KEY_TAB, shift = .NO})
    KeyMapSet(&table, .FOCUS_PREV, 0, {device = .KEYBOARD, code = KEY_TAB, shift = .YES})
    KeyMapSet(&table, .COPY, 0, {device = .KEYBOARD, code = KEY_C, ctrl = .YES})
    KeyMapSet(&table, .ACCEPT, 0, {device = .KEYBOARD, code = KEY_A})
    KeyMapSet(&table, .ACCEPT, 1, {device = .GAMEPAD, code = 7})
    KeyMapSet(&table, .CANCEL, 2, {device = .MOUSE, code = 1})                // a slot that is not the first
    down: Down = {keys = {0 = KEY_TAB}, count = 1}
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {}), Actions{.FOCUS_NEXT})
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {.SHIFT}), Actions{.FOCUS_PREV})
    down = {keys = {0 = KEY_C}, count = 1}
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {}), Actions{})
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {.CTRL}), Actions{.COPY})
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {.CTRL, .ALT, .SHIFT}), Actions{.COPY})     // ANY modifiers do not matter
    // any one of the bindings of an action does it, from any device; two keys together are two actions
    down = {pad = {0 = 7}, pad_count = 1}
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {}), Actions{.ACCEPT})
    down = {keys = {0 = KEY_A, 1 = KEY_C}, count = 2, pad = {0 = 7}, pad_count = 1, mouse = {0 = 1}, mouse_count = 1}
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {.CTRL}), Actions{.ACCEPT, .COPY, .CANCEL})
    // an empty slot never matches, whatever the probe says
    down = {keys = {0 = 0}, count = 1}
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {}), Actions{})
    // clear and set
    KeyMapClear(&table, .ACCEPT)
    down = {keys = {0 = KEY_A}, count = 1}
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {}), Actions{})
    KeyMapSet(&table, .ACCEPT, 9, {device = .KEYBOARD, code = KEY_A})               // a slot that is not there: nothing happens
    testing.expect_value(t, KeyMapActions(&table, probe, &down, {}), Actions{})
    testing.expect_value(t, KeyMapFreeSlot(&table, .ACCEPT), 0)
    KeyMapSet(&table, .ACCEPT, 0, {device = .KEYBOARD, code = KEY_A})
    testing.expect_value(t, KeyMapFreeSlot(&table, .ACCEPT), 1)
    // conflicts: the same binding on another action
    other, found := KeyMapConflict(&table, {device = .KEYBOARD, code = KEY_A}, .CANCEL)
    testing.expect(t, found && other == .ACCEPT)
    _, found = KeyMapConflict(&table, {device = .KEYBOARD, code = KEY_A}, .ACCEPT)
    testing.expect(t, !found, "not with itself")
    _, found = KeyMapConflict(&table, {device = .KEYBOARD, code = KEY_C}, .CANCEL)
    testing.expect(t, !found, "a binding with other modifiers is another binding")
    _, found = KeyMapConflict(&table, {}, .CANCEL)
    testing.expect(t, !found, "an empty binding conflicts with nothing")
}

@(test)
test_the_default_table_is_made_from_the_key_numbers_of_a_framework :: proc(t: ^testing.T) {
    keys: DefaultKeys = {
        enter = 10, keypad_enter = 11, space = 12, escape = 13, tab = 14, up = 20, down = 21, left = 22, right = 23, page_up = 24, page_down = 25, home = 26, end = 27,
        f2 = 30, c = 31, x = 32, v = 33, a = 34, d = 35, z = 36, y = 37, i = 38, r = 39, backspace = 40, delete = 41,
    }
    table: KeyMap = KeyMapFromCodes(keys, {present = true, up = 0, down = 1, left = 2, right = 3, accept = 4, cancel = 5, previous = 6, next = 7})
    down: Down
    actions :: proc(table: ^KeyMap, down: ^Down, modifiers: Modifiers = {}) -> Actions {
        return KeyMapActions(table, probe, down, modifiers)
    }
    down = {keys = {0 = 11}, count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.ACCEPT})                               // the keypad enter
    down = {keys = {0 = 12}, count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.ACCEPT, .SELECT})
    down = {pad = {0 = 4}, pad_count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.ACCEPT, .SELECT})                      // A of a pad is both
    down = {pad = {0 = 0}, pad_count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.UP})                                   // pad button 0 is a real button
    down = {pad = {0 = 6}, pad_count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.FOCUS_PREV})
    down = {keys = {0 = 22}, count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.LEFT, .TEXT_LEFT})                      // the caret of a text field walks with it
    testing.expect_value(t, actions(&table, &down, {.SHIFT}), Actions{.LEFT, .TEXT_LEFT})            // Shift extends a selection: the same move
    testing.expect_value(t, actions(&table, &down, {.CTRL}), Actions{.LEFT, .TEXT_WORD_LEFT})
    testing.expect_value(t, actions(&table, &down, {.ALT}), Actions{.ROTATE_LEFT})                   // Alt turns, it is no arrow
    testing.expect_value(t, actions(&table, &down, {.ALT, .CTRL}), Actions{.LEFT})
    down = {keys = {0 = 40}, count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.TEXT_BACKSPACE})
    testing.expect_value(t, actions(&table, &down, {.CTRL}), Actions{.TEXT_BACKSPACE_WORD})
    down = {keys = {0 = 41}, count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.TEXT_DELETE})
    // a program rebinds a text editing key like any other: Backspace of the field on key 50
    KeyMapClear(&table, .TEXT_BACKSPACE)
    KeyMapSet(&table, .TEXT_BACKSPACE, 0, {device = .KEYBOARD, code = 50, ctrl = .NO})
    down = {keys = {0 = 40}, count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{})
    down = {keys = {0 = 50}, count = 1}
    testing.expect_value(t, actions(&table, &down), Actions{.TEXT_BACKSPACE})
    down = {keys = {0 = 36}, count = 1}
    testing.expect_value(t, actions(&table, &down, {.CTRL}), Actions{.UNDO})
    testing.expect_value(t, actions(&table, &down, {.CTRL, .SHIFT}), Actions{.REDO})
    down = {keys = {0 = 35}, count = 1}
    testing.expect_value(t, actions(&table, &down, {.ALT}), Actions{.REPEAT})
    testing.expect_value(t, actions(&table, &down, {.CTRL}), Actions{.DUPLICATE})
    // no keypad enter and no pad: those bindings are left out, and key 0 never matches
    keys.keypad_enter = 0
    plain: KeyMap = KeyMapFromCodes(keys)
    down = {keys = {0 = 0}, count = 1, pad = {0 = 4}, pad_count = 1}
    testing.expect_value(t, actions(&plain, &down), Actions{})
    testing.expect_value(t, KeyMapFreeSlot(&plain, .ACCEPT), 2)                                     // enter and space only
    testing.expect_value(t, KeyMapFreeSlot(&table, .ACCEPT), -1)                                    // the four slots of a table with everything are used
}

@(test)
test_the_key_map_goes_to_the_shortcut_editor_and_back :: proc(t: ^testing.T) {
    table: KeyMap = KeyMapFromCodes({left = 22, right = 23, home = 26, end = 27, backspace = 40, delete = 41})
    defaults: KeyMap = table
    testing.expect_value(t, KeyMapChord(&table, .TEXT_LEFT), Chord{key = 22})
    testing.expect_value(t, KeyMapChord(&table, .TEXT_WORD_LEFT), Chord{modifiers = {.CTRL}, key = 22})
    actions: [2]Action = {.TEXT_WORD_LEFT, .TEXT_BACKSPACE}
    commands: [2]ShortcutCommand
    KeyMapShortcuts(&table, &defaults, actions[:], {"Word left", "Backspace"}, commands[:])
    testing.expect_value(t, commands[1].chord, Chord{key = 40})
    testing.expect_value(t, commands[1].default, Chord{key = 40})
    // the editor sets Backspace to Ctrl + K: the binding is rewritten, the shift stays "any" for a text action
    commands[1].chord = {modifiers = {.CTRL}, key = 50}
    KeyMapApplyShortcuts(&table, actions[:], commands[:])
    testing.expect_value(t, table.slots[.TEXT_BACKSPACE][0], Binding{device = .KEYBOARD, code = 50, ctrl = .YES, alt = .NO, shift = .ANY})
    testing.expect_value(t, KeyMapChord(&table, .TEXT_BACKSPACE), Chord{modifiers = {.CTRL}, key = 50})
    // a pad button in another slot is left alone, and a chord with no key takes the keyboard binding away
    table.slots[.TEXT_DELETE][1] = {device = .GAMEPAD, code = 3}
    KeyMapSetChord(&table, .TEXT_DELETE, {})
    testing.expect_value(t, table.slots[.TEXT_DELETE][0], Binding{})
    testing.expect_value(t, table.slots[.TEXT_DELETE][1], Binding{device = .GAMEPAD, code = 3})
    // a command that is no text action has Shift "must not be down"
    KeyMapSetChord(&table, .UNDO, {modifiers = {.CTRL}, key = 36})
    testing.expect_value(t, table.slots[.UNDO][0].shift, Tri.NO)
}
