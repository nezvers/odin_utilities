package widgets

import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"
import tui ".."

// Key bindings by action name, with chords ("g g", "Ctrl+K Ctrl+S"), rebinding and a list for a help page.
//
//   bindings: [32]KeymapBound
//   actions: [16]KeymapAction
//   km: Keymap
//   KeymapInit(&km, bindings[:], actions[:])
//   KeymapLoad(&km, {{"Ctrl+S", "save", "Save the file"}, {"q", "quit", "Quit"}})
//   ...
//   fired: KeymapFired
//   KeymapActions(&ui, &km, &fired)                  // after the widgets: typing into a field sets nothing off
//   for action in fired.names[:fired.count] { switch action { case "save": ... } }
//
// Memory is yours: the two slices bound the number of key chords and of actions (`KeymapAdd` returns false when one is full). The strings of
// the bindings are not copied, so they must outlive the keymap.

KEYMAP_CHORD_MAX :: 4                                    // the most keys in one chord
KEYMAP_FIRED_MAX :: 32                                   // the actions one frame can set off
KEYMAP_TIMEOUT :: time.Second                            // how long a chord waits for its next key

// One row of a key table. `keys` is a key or, separated by spaces, the keys of a chord ("Ctrl+S", "g g", "Ctrl+K Ctrl+S"; see KeymapParseKey);
// `action` is the name the program gets back, `desc` what a help page says. An action may have several rows. A row with neither keys nor an
// action is a heading of the help page.
KeymapBinding :: struct {
    keys, action, desc: string,
}

KeymapChord :: struct {
    keys: [KEYMAP_CHORD_MAX]tui.Key,
    count: int,
}

KeymapAction :: struct {
    name, desc: string,                                  // a heading has no name
}

KeymapBound :: struct {
    chord: KeymapChord,
    action: int,                                         // index in the actions
}

Keymap :: struct {
    bound: []KeymapBound,                                // storage of the caller
    bound_count: int,
    actions: []KeymapAction,                             // storage of the caller: actions and headings in help page order
    action_count: int,
    pending: KeymapChord,                                // typed so far, the beginning of some chord
    at: time.Tick,                                       // of its last key
    timeout: time.Duration,                              // 0: KEYMAP_TIMEOUT, below 0: never
}

// The actions one frame set off, in order.
KeymapFired :: struct {
    names: [KEYMAP_FIRED_MAX]string,
    count: int,
}

KeymapHint :: struct {
    keys: string,                                        // "Ctrl+S, F2"; empty for a heading
    desc: string,
}

KeymapInit :: proc(km: ^Keymap, bound: []KeymapBound, actions: []KeymapAction) {
    km^ = {bound = bound, actions = actions}
}

// Binds a table. Returns the index of the first row whose keys could not be read or that did not fit, or -1; the others are bound.
KeymapLoad :: proc(km: ^Keymap, bindings: []KeymapBinding) -> (bad: int) {
    bad = -1
    for binding, index in bindings {
        if binding.keys == "" && binding.action == "" {
            if km.action_count < len(km.actions) {
                km.actions[km.action_count] = {desc = binding.desc}
                km.action_count += 1
            } else if bad < 0 {
                bad = index
            }
        } else if !KeymapAdd(km, binding) && bad < 0 {
            bad = index
        }
    }
    return
}

// Adds a binding next to the ones its action has. Keys bound to another action move to this one. An action without keys is only listed, for
// `KeymapRebind` later. False when the keys cannot be read or the storage is full.
KeymapAdd :: proc(km: ^Keymap, binding: KeymapBinding) -> bool {
    chord: KeymapChord
    if binding.keys != "" {
        chord = KeymapParseChord(binding.keys) or_return
    }
    if binding.action == "" {
        return false
    }
    action: int = KeymapFind(km, binding.action)
    if action < 0 && km.action_count >= len(km.actions) {
        return false
    }
    if chord.count > 0 && km.bound_count >= len(km.bound) && !KeymapIsBound(km, chord) {
        return false
    }
    if action < 0 {
        action = km.action_count
        km.actions[action] = {name = binding.action}
        km.action_count += 1
    }
    if binding.desc != "" {
        km.actions[action].desc = binding.desc
    }
    if chord.count > 0 {
        KeymapRemoveChord(km, chord)
        km.bound[km.bound_count] = {chord, action}
        km.bound_count += 1
    }
    km.pending = {}
    return true
}

// Takes `keys` away from whatever they are bound to. False if that is nothing (or they cannot be read).
KeymapUnbind :: proc(km: ^Keymap, keys: string) -> bool {
    chord := KeymapParseChord(keys) or_return
    km.pending = {}
    return KeymapRemoveChord(km, chord)
}

// Replaces every binding of `action` with `keys`. False, and nothing changes, when there is no such action or the keys cannot be read.
KeymapRebind :: proc(km: ^Keymap, action: string, keys: string) -> bool {
    index: int = KeymapFind(km, action)
    if index < 0 {
        return false
    }
    chord := KeymapParseChord(keys) or_return
    for at := km.bound_count - 1; at >= 0; at -= 1 {
        if km.bound[at].action == index {
            KeymapRemoveAt(km, at)
        }
    }
    KeymapRemoveChord(km, chord)
    km.bound[km.bound_count] = {chord, index}              // there is room: this action had a binding or the chord did
    km.bound_count += 1
    km.pending = {}
    return true
}

// The action `keys` are bound to, "" if none.
KeymapLookup :: proc(km: ^Keymap, keys: string) -> string {
    chord, ok := KeymapParseChord(keys)
    if !ok {
        return ""
    }
    index, _ := KeymapMatch(km, chord)
    return km.actions[index].name if index >= 0 else ""
}

// Every chord bound to `action` joined by ", " ("Ctrl+S, F2"), written into `into` (cut when it is too short).
KeymapKeys :: proc(km: ^Keymap, action: string, into: []u8) -> string {
    index: int = KeymapFind(km, action)
    length: int
    for bound in km.bound[:km.bound_count] {
        if index < 0 || bound.action != index {
            continue
        }
        if length > 0 {
            length += KeymapWrite(into[length:], ", ")
        }
        length += KeymapChordName(bound.chord, into[length:])
    }
    return string(into[:length])
}

// The hints of a help page (see the key hints widget): headings and actions in the order they were bound, with the keys they have now.
// Actions without keys or without a description are left out. `into` takes the hints, `text` the key names they point into; a hint that does not
// fit is left out.
KeymapHints :: proc(km: ^Keymap, into: []KeymapHint, text: []u8) -> []KeymapHint {
    count: int
    used: int
    for action in km.actions[:km.action_count] {
        if count >= len(into) {
            break
        }
        if action.name == "" {
            into[count] = {"", action.desc}
            count += 1
            continue
        }
        keys: string = KeymapKeys(km, action.name, text[used:])
        if keys == "" || action.desc == "" {
            continue
        }
        into[count] = {keys, action.desc}
        used += len(keys)
        count += 1
    }
    return into[:count]
}

// Handles one key at `now` and adds the names of the actions it sets off to `fired`. False when the key is not part of any binding.
//
// A key that begins a longer chord waits for the rest. When what follows does not fit, the keys so far count on their own if they are bound
// and are dropped otherwise; then the new key is looked at afresh. Esc only gives up the chord.
KeymapFeed :: proc(km: ^Keymap, key: tui.Key, now: time.Tick, fired: ^KeymapFired) -> bool {
    KeymapExpire(km, now, fired)
    normal: tui.Key = KeymapNormalizeKey(key)
    for {
        chord: KeymapChord = km.pending
        chord.keys[chord.count] = normal                 // a pending chord always has room
        chord.count += 1
        action, longer := KeymapMatch(km, chord)
        if longer && chord.count < KEYMAP_CHORD_MAX {
            km.pending = chord
            km.at = now
            return true
        }
        waiting: bool = km.pending.count > 0
        if action >= 0 {
            km.pending = {}
            KeymapFire(fired, km.actions[action].name)
            return true
        }
        if !waiting {
            return false
        }
        KeymapGiveUp(km, fired)
        if key.code == .ESCAPE && key.modifiers == {} {
            return true
        }
    }
}

// Ends a chord that waited longer than the timeout: keys that are bound on their own ("g" next to "g g") set their action off now.
KeymapExpire :: proc(km: ^Keymap, now: time.Tick, fired: ^KeymapFired) {
    if left, waiting := KeymapWaiting(km, now); waiting && left <= 0 {
        KeymapGiveUp(km, fired)
    }
}

// How long until the chord being typed times out; false when there is none or it never does.
KeymapWaiting :: proc(km: ^Keymap, now: time.Tick) -> (left: time.Duration, ok: bool) {
    if km.pending.count == 0 || km.timeout < 0 {
        return 0, false
    }
    timeout: time.Duration = km.timeout if km.timeout > 0 else KEYMAP_TIMEOUT
    return timeout - time.tick_diff(km.at, now), true
}

// How long to wait for input so that a chord being typed times out on time: `wait_ms` when there is none, otherwise at most that (-1: no limit).
KeymapTimeout :: proc(km: ^Keymap, now: time.Tick, wait_ms: int) -> int {
    left, waiting := KeymapWaiting(km, now)
    if !waiting {
        return wait_ms
    }
    ms: int = max(int(time.duration_milliseconds(left)), 0) + 1
    return ms if wait_ms < 0 else min(ms, wait_ms)
}

// The keys of the chord being typed, for a status bar; "" when none.
KeymapPending :: proc(km: ^Keymap, into: []u8) -> string {
    return string(into[:KeymapChordName(km.pending, into)])
}

// The names of the actions this frame's keys set off, in order, and the keys are consumed. Only keys no widget used count, so call it after the
// widgets and typing into a field sets nothing off. Called before them the keymap goes first, which suits chords whose keys a widget uses
// too ("g g" over a list).
KeymapActions :: proc(ui: ^Ui, km: ^Keymap, fired: ^KeymapFired) {
    fired.count = 0
    KeymapExpire(km, ui.now, fired)
    for event, index in ui.events {
        if ui.handled[index] {
            continue
        }
        key, is_key := event.(tui.Key)
        if is_key && KeymapFeed(km, key, ui.now, fired) {
            UiConsume(ui, index)
        }
    }
}

// ---- keys as text ---------------------------------------------------------------------------------------------------------------------------------------------------

@(private, rodata)
KEYMAP_NAMES := [tui.KeyCode]string {
    .NONE = "",
    .CHARACTER = "",
    .ENTER = "Enter",
    .TAB = "Tab",
    .BACKSPACE = "Backspace",
    .ESCAPE = "Esc",
    .UP = "Up",
    .DOWN = "Down",
    .LEFT = "Left",
    .RIGHT = "Right",
    .HOME = "Home",
    .END = "End",
    .PAGE_UP = "PgUp",
    .PAGE_DOWN = "PgDn",
    .INSERT = "Insert",
    .DELETE = "Delete",
    .F1 = "F1",
    .F2 = "F2",
    .F3 = "F3",
    .F4 = "F4",
    .F5 = "F5",
    .F6 = "F6",
    .F7 = "F7",
    .F8 = "F8",
    .F9 = "F9",
    .F10 = "F10",
    .F11 = "F11",
    .F12 = "F12",
}

// The one form of a key that terminals report in several: Ctrl+letter has the lowercase letter, a character with Shift is the shifted
// character itself (an uppercase letter) without it, named keys have no character.
KeymapNormalizeKey :: proc(key: tui.Key) -> tui.Key {
    result: tui.Key = key
    if key.code != .CHARACTER {
        result.character = 0
    } else if .CTRL in key.modifiers {
        result.character = unicode.to_lower(key.character)
    } else if .SHIFT in key.modifiers {
        result.character = unicode.to_upper(key.character)
        result.modifiers -= {.SHIFT}
    }
    return result
}

// Reads one key: modifiers (Ctrl, Alt, Shift, Super) and then a character or the name of a key, joined by '+': "q", "G", "Ctrl+S", "Alt+Enter",
// "Shift+Tab", "F5", "PgUp", "Space", "Ctrl++". Names and modifiers are read in any case, but "g" and "G" are different keys. The result is
// what the keyboard reports for it (see KeymapNormalizeKey).
KeymapParseKey :: proc(text: string) -> (key: tui.Key, ok: bool) {
    rest: string = text
    for {
        plus: int = strings.index_byte(rest, '+')
        if plus <= 0 {
            break                                        // a '+' at the start is the key itself
        }
        modifier: tui.Modifier
        name: string = rest[:plus]
        switch {
        case strings.equal_fold(name, "ctrl"):
            modifier = .CTRL
        case strings.equal_fold(name, "alt"):
            modifier = .ALT
        case strings.equal_fold(name, "shift"):
            modifier = .SHIFT
        case strings.equal_fold(name, "super"):
            modifier = .SUPER
        case:
            return {}, false
        }
        if modifier in key.modifiers {
            return {}, false
        }
        key.modifiers += {modifier}
        rest = rest[plus + 1:]
    }
    character, size := utf8.decode_rune_in_string(rest)
    switch {
    case rest == "":
        return {}, false
    case size == len(rest):
        if character == utf8.RUNE_ERROR || character <= ' ' || character == 0x7f {
            return {}, false
        }
        key.code, key.character = .CHARACTER, character
    case strings.equal_fold(rest, "space"):
        key.code, key.character = .CHARACTER, ' '
    case:
        for name, code in KEYMAP_NAMES {
            if name != "" && strings.equal_fold(rest, name) {
                key.code = code
            }
        }
        if key.code == .NONE {
            return {}, false
        }
    }
    return KeymapNormalizeKey(key), true
}

// The text KeymapParseKey reads back as `key`, written into `into`; returns the bytes written (cut when it is too short).
KeymapKeyName :: proc(key: tui.Key, into: []u8) -> int {
    normal: tui.Key = KeymapNormalizeKey(key)
    length: int
    if .CTRL in normal.modifiers {
        length += KeymapWrite(into[length:], "Ctrl+")
    }
    if .ALT in normal.modifiers {
        length += KeymapWrite(into[length:], "Alt+")
    }
    if .SUPER in normal.modifiers {
        length += KeymapWrite(into[length:], "Super+")
    }
    if .SHIFT in normal.modifiers {
        length += KeymapWrite(into[length:], "Shift+")
    }
    switch {
    case normal.code != .CHARACTER:
        length += KeymapWrite(into[length:], KEYMAP_NAMES[normal.code])
    case normal.character == ' ':
        length += KeymapWrite(into[length:], "Space")
    case:
        character: rune = unicode.to_upper(normal.character) if .CTRL in normal.modifiers else normal.character
        encoded, size := utf8.encode_rune(character)
        length += KeymapWrite(into[length:], string(encoded[:size]))
    }
    return length
}

// Keys separated by spaces: at least one, at most KEYMAP_CHORD_MAX.
KeymapParseChord :: proc(text: string) -> (chord: KeymapChord, ok: bool) {
    rest: string = text
    for word in strings.fields_iterator(&rest) {
        if chord.count == KEYMAP_CHORD_MAX {
            return {}, false
        }
        chord.keys[chord.count] = KeymapParseKey(word) or_return
        chord.count += 1
    }
    return chord, chord.count > 0
}

@(private)
KeymapChordName :: proc(chord_in: KeymapChord, into: []u8) -> int {
    chord: KeymapChord = chord_in                        // slicing needs something addressable
    length: int
    for key, index in chord.keys[:chord.count] {
        if index > 0 {
            length += KeymapWrite(into[length:], " ")
        }
        length += KeymapKeyName(key, into[length:])
    }
    return length
}

@(private)
KeymapWrite :: proc(into: []u8, text: string) -> int {
    return copy(into, text)
}

// ---- lookups ---------------------------------------------------------------------------------------------------------------------------------------------------------

@(private)
KeymapFire :: proc(fired: ^KeymapFired, name: string) {
    if fired.count < KEYMAP_FIRED_MAX {
        fired.names[fired.count] = name
        fired.count += 1
    }
}

@(private)
KeymapGiveUp :: proc(km: ^Keymap, fired: ^KeymapFired) {
    if index, _ := KeymapMatch(km, km.pending); index >= 0 {
        KeymapFire(fired, km.actions[index].name)
    }
    km.pending = {}
}

// The action `chord` is bound to (-1: none), and whether a longer chord starts with it.
@(private)
KeymapMatch :: proc(km: ^Keymap, chord: KeymapChord) -> (action: int, longer: bool) {
    action = -1
    for bound in km.bound[:km.bound_count] {
        if bound.chord == chord {
            action = bound.action
        } else if bound.chord.count > chord.count {
            head: KeymapChord = bound.chord
            for &key in head.keys[chord.count:] {
                key = {}
            }
            head.count = chord.count
            longer ||= head == chord
        }
    }
    return
}

@(private)
KeymapBoundIndex :: proc(km: ^Keymap, chord: KeymapChord) -> int {
    for bound, index in km.bound[:km.bound_count] {
        if bound.chord == chord {
            return index
        }
    }
    return -1
}

@(private)
KeymapIsBound :: proc(km: ^Keymap, chord: KeymapChord) -> bool {
    return KeymapBoundIndex(km, chord) >= 0
}

@(private)
KeymapRemoveAt :: proc(km: ^Keymap, index: int) {
    copy(km.bound[index:km.bound_count - 1], km.bound[index + 1:km.bound_count])
    km.bound_count -= 1
}

@(private)
KeymapRemoveChord :: proc(km: ^Keymap, chord: KeymapChord) -> bool {
    index: int = KeymapBoundIndex(km, chord)
    if index < 0 {
        return false
    }
    KeymapRemoveAt(km, index)
    return true
}

@(private)
KeymapFind :: proc(km: ^Keymap, name: string) -> int {
    if name == "" {
        return -1
    }
    for action, index in km.actions[:km.action_count] {
        if action.name == name {
            return index
        }
    }
    return -1
}

@(test)
KeymapTest :: proc(t: ^testing.T) {
    bound: [16]KeymapBound
    actions: [8]KeymapAction
    km: Keymap
    KeymapInit(&km, bound[:], actions[:])
    bad: int = KeymapLoad(&km, {
        {desc = "File"},
        {"Ctrl+S", "save", "Save the file"},
        {"F2", "save", ""},
        {"g g", "top", "Go to the top"},
        {"g", "single", "One g"},
        {"q", "quit", "Quit"},
        {"Ctrl+Nope", "bad", "never"},
        {"Shift+Tab", "back", "Back"},
    })
    testing.expect_value(t, bad, 6)

    // parsing and naming
    key, ok := KeymapParseKey("ctrl+Z")
    testing.expect(t, ok && key == tui.Key{code = .CHARACTER, character = 'z', modifiers = {.CTRL}})
    key, ok = KeymapParseKey("Shift+g")
    testing.expect(t, ok && key == tui.Key{code = .CHARACTER, character = 'G'})
    key, ok = KeymapParseKey("Ctrl++")
    testing.expect(t, ok && key.character == '+')
    _, ok = KeymapParseKey("Ctrl+")
    testing.expect(t, !ok)
    text: [64]u8
    testing.expect_value(t, string(text[:KeymapKeyName(tui.Key{code = .PAGE_UP, modifiers = {.ALT}}, text[:])]), "Alt+PgUp")
    testing.expect_value(t, string(text[:KeymapKeyName(tui.Key{code = .CHARACTER, character = 's', modifiers = {.CTRL}}, text[:])]), "Ctrl+S")
    testing.expect_value(t, KeymapKeys(&km, "save", text[:]), "Ctrl+S, F2")
    testing.expect_value(t, KeymapLookup(&km, "q"), "quit")
    testing.expect_value(t, KeymapLookup(&km, "x"), "")

    // a plain key, a chord, a chord that waits and expires into the single key
    now: time.Tick = time.tick_now()
    fired: KeymapFired
    testing.expect(t, KeymapFeed(&km, {code = .CHARACTER, character = 's', modifiers = {.CTRL}}, now, &fired))
    testing.expect_value(t, fired.names[0], "save")
    testing.expect(t, !KeymapFeed(&km, {code = .CHARACTER, character = 'x'}, now, &fired))
    fired = {}
    testing.expect(t, KeymapFeed(&km, {code = .CHARACTER, character = 'g'}, now, &fired))
    testing.expect_value(t, fired.count, 0)
    pending: [16]u8
    testing.expect_value(t, KeymapPending(&km, pending[:]), "g")
    testing.expect(t, KeymapFeed(&km, {code = .CHARACTER, character = 'g'}, now, &fired))
    testing.expect_value(t, fired.names[0], "top")
    KeymapFeed(&km, {code = .CHARACTER, character = 'g'}, now, &fired)
    testing.expect_value(t, KeymapTimeout(&km, now, 100), 100)
    later: time.Tick = {_nsec = now._nsec + i64(2 * time.Second)}
    KeymapExpire(&km, later, &fired)
    testing.expect_value(t, fired.names[1], "single")
    testing.expect_value(t, fired.count, 2)
    // a key that does not continue the chord: the single one counts, then the new key is looked at afresh
    fired = {}
    KeymapFeed(&km, {code = .CHARACTER, character = 'g'}, now, &fired)
    KeymapFeed(&km, {code = .CHARACTER, character = 'q'}, now, &fired)
    testing.expect_value(t, fired.count, 2)
    testing.expect_value(t, fired.names[0], "single")
    testing.expect_value(t, fired.names[1], "quit")
    // Esc only gives up
    fired = {}
    KeymapFeed(&km, {code = .CHARACTER, character = 'g'}, now, &fired)
    KeymapFeed(&km, {code = .ESCAPE}, now, &fired)
    testing.expect_value(t, fired.names[0], "single")
    testing.expect_value(t, fired.count, 1)

    // rebinding
    testing.expect(t, KeymapRebind(&km, "save", "Ctrl+W"))
    testing.expect_value(t, KeymapLookup(&km, "Ctrl+S"), "")
    testing.expect_value(t, KeymapLookup(&km, "Ctrl+W"), "save")
    testing.expect(t, !KeymapRebind(&km, "nothing", "x"))
    testing.expect(t, KeymapUnbind(&km, "q"))
    testing.expect(t, !KeymapUnbind(&km, "q"))

    // the help page list
    hints: [8]KeymapHint
    keys_text: [128]u8
    list: []KeymapHint = KeymapHints(&km, hints[:], keys_text[:])
    testing.expect_value(t, len(list), 5)
    testing.expect_value(t, list[0], KeymapHint{"", "File"})
    testing.expect_value(t, list[1], KeymapHint{"Ctrl+W", "Save the file"})
    testing.expect_value(t, list[2], KeymapHint{"g g", "Go to the top"})

    // full storage
    small_bound: [1]KeymapBound
    small_actions: [1]KeymapAction
    small: Keymap
    KeymapInit(&small, small_bound[:], small_actions[:])
    testing.expect(t, KeymapAdd(&small, {"a", "one", ""}))
    testing.expect(t, !KeymapAdd(&small, {"b", "two", ""}))
    testing.expect(t, !KeymapAdd(&small, {"b", "one", ""}))
    testing.expect(t, KeymapAdd(&small, {"a", "one", "again"}))
}

@(test)
KeymapActionsTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 3)
    defer UiRigDestroy(rig)
    bound: [8]KeymapBound
    actions: [4]KeymapAction
    km: Keymap
    KeymapInit(&km, bound[:], actions[:])
    KeymapLoad(&km, {{"Ctrl+S", "save", ""}, {"x", "ex", ""}})

    // a field that has the focus takes the typed x, so the keymap (called after it) does not see it
    buffer: [16]u8
    field: TextInputState
    TextInputInit(&field, buffer[:])
    UiFocus(&rig.ui, &field)
    UiRigKey(rig, .CHARACTER, 'x')
    UiRigKey(rig, .CHARACTER, 's', {.CTRL})
    UiRigBegin(rig)
    TextInput(&rig.ui, {0, 0, 10, 1}, &field)
    fired: KeymapFired
    KeymapActions(&rig.ui, &km, &fired)
    UiRigEnd(rig)
    testing.expect_value(t, TextInputText(&field), "x")
    testing.expect_value(t, fired.count, 1)
    testing.expect_value(t, fired.names[0], "save")
    it: EventIter
    _, left := UiUnhandled(&rig.ui, &it)
    testing.expect(t, !left)

    // without the focus in a field the same key sets its action off
    UiFocus(&rig.ui, nil)
    UiRigKey(rig, .CHARACTER, 'x')
    UiRigBegin(rig)
    TextInput(&rig.ui, {0, 0, 10, 1}, &field)
    KeymapActions(&rig.ui, &km, &fired)
    UiRigEnd(rig)
    testing.expect_value(t, fired.count, 1)
    testing.expect_value(t, fired.names[0], "ex")
}
