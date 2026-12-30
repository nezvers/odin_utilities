package ui_shortcut

import ui "../.."
// The key map seen as a page of shortcuts: `UiShortcutEditor` edits `ShortcutCommand`s (one chord for a command), the key map keeps up to KEYMAP_SLOTS bindings for an action. These
// procs carry the first keyboard binding of an action to a chord and back, so a program shows the hotkeys of the ui (the text editing ones, for example) in the editor and
// stores what was set. Other slots (a pad button, a second key) are left alone.
//
//     actions: [2]ui.Action = {.TEXT_WORD_LEFT, .TEXT_BACKSPACE}
//     commands: [2]ui.ShortcutCommand
//     ui.KeyMapShortcuts(table, defaults, actions[:], {"Word left", "Backspace"}, commands[:])
//     if changed, _ := ui.UiShortcutEditor(...); changed >= 0 { ui.KeyMapApplyShortcuts(table, actions[:], commands[:]) }
//
// Limits: the chord has the modifiers that must be down; a modifier that is not in it is "must not be down" (Ctrl, Alt), and Shift is "any" for the text editing actions
//     (Shift extends the selection there) and "must not be down" for the others

// The chord of the first keyboard binding of the action (key 0: it has none)
KeyMapChord :: proc(table: ^ui.KeyMap, action: ui.Action) -> (chord: ui.Chord) {
    for binding in table.slots[action] {
        if binding.device != .KEYBOARD { continue }
        chord.key = binding.code
        if binding.ctrl == .YES { chord.modifiers += {.CTRL} }
        if binding.alt == .YES { chord.modifiers += {.ALT} }
        if binding.shift == .YES { chord.modifiers += {.SHIFT} }
        return
    }
    return
}

// Gives the first keyboard binding of the action that chord (key 0 takes it away). The slot is that binding's, else the first free one; none free: nothing changes.
KeyMapSetChord :: proc(table: ^ui.KeyMap, action: ui.Action, chord: ui.Chord) {
    slot: int = -1
    for binding, i in table.slots[action] {
        if binding.device == .KEYBOARD { slot = i; break }
    }
    if slot < 0 { slot = ui.KeyMapFreeSlot(table, action) }
    if slot < 0 { return }
    if chord.key == 0 {
        table.slots[action][slot] = {}
        return
    }
    is_text: bool = action >= .TEXT_LEFT && action <= .TEXT_DELETE_WORD
    shift: ui.Tri = .YES if .SHIFT in chord.modifiers else (.ANY if is_text else .NO)
    table.slots[action][slot] = {
        device = .KEYBOARD, code = chord.key,
        ctrl = .YES if .CTRL in chord.modifiers else .NO,
        alt = .YES if .ALT in chord.modifiers else .NO,
        shift = shift,
    }
}

// Fills `commands` (one per action, as many as the shortest of the three slices) with the names, the chords of `table` and, as the default, those of `defaults`
KeyMapShortcuts :: proc(table: ^ui.KeyMap, defaults: ^ui.KeyMap, actions: []ui.Action, names: []string, commands: []ShortcutCommand) {
    count: int = min(len(actions), len(names), len(commands))
    for i in 0 ..< count {
        commands[i] = {name = names[i], chord = KeyMapChord(table, actions[i]), default = KeyMapChord(defaults, actions[i])}
    }
}

// Writes the chords of `commands` back (call it when `UiShortcutEditor` says one changed)
KeyMapApplyShortcuts :: proc(table: ^ui.KeyMap, actions: []ui.Action, commands: []ShortcutCommand) {
    count: int = min(len(actions), len(commands))
    for i in 0 ..< count { KeyMapSetChord(table, actions[i], commands[i].chord) }
}
