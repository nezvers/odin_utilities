package mux

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// `list-keys`, after `cmd-list-keys.c` of tmux 3.6. The command of a binding is printed as it was bound, not rewritten the way tmux does.

// The name of a key as tmux writes it, what `KeyFromName` reads back. Temp memory.
KeyString :: proc(key: tui.Key) -> string {
    name: string
    #partial switch key.code {
    case .CHARACTER:
        name = "Space" if key.character == ' ' else fmt.tprintf("%c", key.character)
    case .ENTER:
        name = "Enter"
    case .TAB:
        name = "Tab"
    case .BACKSPACE:
        name = "BSpace"
    case .ESCAPE:
        name = "Escape"
    case .UP:
        name = "Up"
    case .DOWN:
        name = "Down"
    case .LEFT:
        name = "Left"
    case .RIGHT:
        name = "Right"
    case .HOME:
        name = "Home"
    case .END:
        name = "End"
    case .PAGE_UP:
        name = "PPage"
    case .PAGE_DOWN:
        name = "NPage"
    case .INSERT:
        name = "IC"
    case .DELETE:
        name = "DC"
    case .F1 ..= .F12:
        name = fmt.tprintf("F%d", int(key.code) - int(tui.KeyCode.F1) + 1)
    }
    return strings.concatenate({
        "C-" if .CTRL in key.modifiers else "", "M-" if .ALT in key.modifiers else "", "S-" if .SHIFT in key.modifiers else "", name,
    }, context.temp_allocator)
}

// The order tmux lists keys in (that of its key codes): by the modifiers, then characters by their number before the keys with names.
@(private)
KeyOrder :: proc(key: tui.Key) -> int {
    base: int
    #partial switch key.code {
    case .CHARACTER:
        base = int(key.character)
    case .TAB:
        base = '\t'
    case .ENTER:
        base = '\r'
    case .ESCAPE:
        base = 27
    case .BACKSPACE:
        base = 127
    case:
        named := [?]tui.KeyCode{.F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .INSERT, .DELETE, .HOME, .END, .PAGE_DOWN, .PAGE_UP, .UP, .DOWN, .LEFT, .RIGHT}
        place, _ := slice.linear_search(named[:], key.code)
        base = 0x200000 + place
    }
    modifiers: int = (1 if .ALT in key.modifiers else 0) | (2 if .CTRL in key.modifiers else 0) | (4 if .SHIFT in key.modifiers else 0)
    return modifiers << 24 + base
}

// A word as `list-keys` writes a key that a command line could not take as it is.
@(private)
KeyEscape :: proc(name: string) -> string {
    quote: string
    if strings.contains_any(name, " #';${}%") {
        quote = "\""
    } else if strings.contains_any(name, " \"") {
        quote = "'"
    }
    if len(name) == 1 && (quote != "" || name == "~") {
        return fmt.tprintf("\\%s", name)
    }
    return strings.concatenate({quote, name, quote}, context.temp_allocator)
}

@(private)
BindingNote :: proc(b: ^Binding) -> string {
    return string(b.note[:b.note_length])
}

// The command of a binding on one line.
@(private)
BindingLine :: proc(b: ^Binding) -> string {
    text: string = strings.trim_space(BindingText(b))
    line, _ := strings.replace_all(text, "\n", " ; ", context.temp_allocator)
    return line
}

// The bindings of a table (all of them without one) in tmux's order: by the name of the table, then by key. `only`: just the ones of that key. Temp memory.
@(private)
BindingsSorted :: proc(b: ^Bindings, table: Maybe(KeyTable), only: Maybe(tui.Key)) -> []^Binding {
    list: [dynamic]^Binding = make([dynamic]^Binding, context.temp_allocator)
    for i in 0 ..< b.count {
        if key, one := only.?; one && !KeyEqual(b.list[i].key, key) {
            continue
        }
        if wanted, one := table.?; one && wanted != b.list[i].table {
            continue
        }
        append(&list, &b.list[i])
    }
    // by the name of the table, then by key
    context.user_ptr = b
    slice.sort_by(list[:], proc(x, y: ^Binding) -> bool {
        b: ^Bindings = (^Bindings)(context.user_ptr)
        if x.table != y.table {
            return KeyTableName(b, x.table) < KeyTableName(b, y.table)
        }
        return KeyOrder(x.key) < KeyOrder(y.key)
    })
    return list[:]
}

// `list-keys [-1aN] [-P prefix] [-T table] [key]`
@(private)
CmdListKeys :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("1aNP:T:", args)
    if !ok {
        c.message = reason
        return false
    }
    only: Maybe(tui.Key)
    if len(a.positional) > 0 {
        key, known := KeyFromName(a.positional[0])
        if !known {
            c.message = fmt.tprintf("invalid key: %s", a.positional[0])
            return false
        }
        only = key
    }
    table: Maybe(KeyTable)
    if a.present['T'] {
        found, known := KeyTableFind(c.bindings, a.value['T'])
        if !known {
            c.message = fmt.tprintf("table %s doesn't exist", a.value['T'])
            return false
        }
        table = found
    }
    if c.bindings == nil {
        return true
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    if a.present['N'] {
        ListNotes(c, &a, table, only, &out)
    } else {
        list: []^Binding = BindingsSorted(c.bindings, table, only)
        table_width, key_width: int
        repeats: bool
        for b in list {
            repeats ||= b.repeat
            table_width = max(table_width, len(KeyTableName(c.bindings, b.table)))
            key_width = max(key_width, tui.TuiTextWidth(KeyEscape(KeyString(b.key))))
        }
        for b in list {
            // a column for `-r` when one of them has it
            fmt.sbprintf(&out, "bind-key %s-T ", "" if !repeats else "-r " if b.repeat else "   ")
            Padded(&out, KeyTableName(c.bindings, b.table), table_width)
            strings.write_byte(&out, ' ')
            Padded(&out, KeyEscape(KeyString(b.key)), key_width)
            fmt.sbprintfln(&out, " %s", BindingLine(b))
            if a.present['1'] {
                break
            }
        }
    }
    text: string = strings.trim_right(strings.to_string(out), "\n")
    if text == "" && only != nil {
        c.message = fmt.tprintf("unknown key: %s", a.positional[0])
        return false
    }
    c.message = text
    return true
}

@(private)
Padded :: proc(out: ^strings.Builder, text: string, width: int) {
    strings.write_string(out, text)
    for _ in tui.TuiTextWidth(text) ..< width {
        strings.write_byte(out, ' ')
    }
}

// `-N`: key and note, of the keys without a prefix and then those after it (`-T`: of one table). Without `-a` only what has a note.
@(private)
ListNotes :: proc(c: ^CommandContext, a: ^Arguments, table: Maybe(KeyTable), only: Maybe(tui.Key), out: ^strings.Builder) {
    // the widest key of the bindings with a note
    Width :: proc(list: []^Binding) -> (width: int) {
        for b in list {
            if b.note_length > 0 {
                width = max(width, tui.TuiTextWidth(KeyString(b.key)))
            }
        }
        return
    }
    Print :: proc(list: []^Binding, a: ^Arguments, width: int, before: string, out: ^strings.Builder) {
        for b in list {
            if b.note_length == 0 && !a.present['a'] {
                continue
            }
            strings.write_string(out, before)
            Padded(out, KeyString(b.key), width + 1)
            fmt.sbprintln(out, BindingNote(b) if b.note_length > 0 else BindingLine(b))
            if a.present['1'] {
                break
            }
        }
    }
    if wanted, one := table.?; one {
        list: []^Binding = BindingsSorted(c.bindings, wanted, only)
        Print(list, a, Width(list), a.value['P'], out)
        return
    }
    before: string = a.value['P']
    if !a.present['P'] {
        name: string = "C-b"
        if c.home != nil && OptionIsSet(c.home.global, "prefix") {
            name = OptionText(c.home.global, "prefix")
        }
        before = fmt.tprintf("%s ", name)
    }
    root: []^Binding = BindingsSorted(c.bindings, .ROOT, only)
    prefixed: []^Binding = BindingsSorted(c.bindings, .PREFIX, only)
    width: int = Width(root)
    prefix_width: int = Width(prefixed)
    width = max(width, prefix_width)
    Print(root, a, width, strings.repeat(" ", tui.TuiTextWidth(before), context.temp_allocator), out)
    if prefix_width > 0 {
        Print(prefixed, a, width, before, out)
    }
}

// The lines are tmux 3.6's for the same bindings.
@(test)
ListKeysTest :: proc(t: ^testing.T) {
    for name in ([]string{"Space", "C-o", "M-1", "PPage", "C-Up", "F5", "S-Left", "C-M-x", "DC", "BSpace", "%", "'"}) {
        key, ok := KeyFromName(name)
        testing.expect(t, ok, name)
        testing.expect_value(t, KeyString(key), name)
    }
    testing.expect_value(t, KeyEscape("\""), `\"`)
    testing.expect_value(t, KeyEscape("#"), `\#`)
    testing.expect_value(t, KeyEscape(";"), `\;`)
    testing.expect_value(t, KeyEscape("C-b"), "C-b")

    bindings: ^Bindings = new(Bindings)
    defer free(bindings)
    c: CommandContext = {bindings = bindings}
    Run :: proc(c: ^CommandContext, args: ..string) -> bool {
        c.message = ""
        return CmdListKeys(c, args)
    }
    Bind :: proc(b: ^Bindings, name: string, command: string, note: string = "", table: KeyTable = .PREFIX) {
        key, _ := KeyFromName(name)
        BindingSet(b, key, command, table, note)
    }
    Bind(bindings, "M-1", "select-layout even-horizontal", "Set the even-horizontal layout")
    Bind(bindings, "C-o", "rotate-window", "Rotate through the panes")
    Bind(bindings, "PPage", "copy-mode -u", "Enter copy mode and scroll up")
    Bind(bindings, "!", "break-pane", "Break pane to a new window")
    Bind(bindings, "Space", "next-layout", "Select next layout")
    Bind(bindings, "J", "display hi", "my note")
    Bind(bindings, "K", "display -p x")
    Bind(bindings, "F5", "split-window -h", "", .ROOT)
    Bind(bindings, "#", "list-keys")

    testing.expect(t, Run(&c, "-N"), c.message)
    testing.expect_value(t, c.message, "C-b Space Select next layout\nC-b !     Break pane to a new window\nC-b J     my note\n" +
        "C-b PPage Enter copy mode and scroll up\nC-b M-1   Set the even-horizontal layout\nC-b C-o   Rotate through the panes")
    testing.expect(t, Run(&c, "-N", "-P", "XX ", "!"), c.message)
    testing.expect_value(t, c.message, "XX ! Break pane to a new window")
    testing.expect(t, Run(&c), c.message)
    testing.expect_value(t, c.message,
        "bind-key -T prefix Space next-layout\n" +
        "bind-key -T prefix !     break-pane\n" +
        "bind-key -T prefix \\#    list-keys\n" +
        "bind-key -T prefix J     display hi\n" +
        "bind-key -T prefix K     display -p x\n" +
        "bind-key -T prefix PPage copy-mode -u\n" +
        "bind-key -T prefix M-1   select-layout even-horizontal\n" +
        "bind-key -T prefix C-o   rotate-window\n" +
        "bind-key -T root   F5    split-window -h")
    testing.expect(t, Run(&c, "-T", "root"), c.message)
    testing.expect_value(t, c.message, "bind-key -T root F5 split-window -h")
    key_h, _ := KeyFromName("H")
    BindingSet(bindings, key_h, "resize-pane -L 5", .PREFIX, "", true)
    testing.expect(t, Run(&c, "H"), c.message)
    testing.expect_value(t, c.message, "bind-key -r -T prefix H resize-pane -L 5")
    testing.expect(t, Run(&c, "-T", "prefix"), c.message)
    testing.expect(t, strings.has_prefix(c.message, "bind-key    -T prefix Space next-layout"))

    testing.expect(t, !Run(&c, "Q"))
    testing.expect_value(t, c.message, "unknown key: Q")
    testing.expect(t, !Run(&c, "-T", "none"))
}
