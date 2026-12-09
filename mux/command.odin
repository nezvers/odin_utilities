package mux

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import tui "../tui"

// The command language of tmux: command lines are cut into words (quotes, backslashes, `;` between commands, `#` comments), the flags of a command are read the
// way tmux's `args_parse` does (`-hb`, `-l 10`, `-l10`, `--`), and the commands run on a window. The words and commands live in buffers the caller gives:
// nothing here allocates except the temp allocator for messages.

COMMAND_WORDS_MAX :: 64
COMMANDS_MAX :: 16

// One command of a line: the word at `first` is its name, the next `count - 1` are its arguments.
CommandRange :: struct {
    first, count: int,
}

// Cuts a command line (several lines are allowed) into commands. `words` and `bytes` are the storage: a word is a slice of `bytes`. False with the reason on
// an open quote or too many words.
CommandSplit :: proc(text: string, words: []string, bytes: []byte, commands: []CommandRange) -> (count: int, words_used: int, reason: string, ok: bool) {
    used: int
    started: bool                                        // a word is being read (an empty quoted word is a word)
    word_start: int
    first: int
    quote: u8
    end_word :: proc(words: []string, bytes: []byte, used_bytes: ^int, started: ^bool, word_start: int, words_used: ^int) -> bool {
        if !started^ {
            return true
        }
        if words_used^ >= len(words) {
            return false
        }
        words[words_used^] = string(bytes[word_start:used_bytes^])
        words_used^ += 1
        started^ = false
        return true
    }
    end_command :: proc(commands: []CommandRange, count: ^int, first: ^int, words_used: int) -> bool {
        if words_used > first^ {
            if count^ >= len(commands) {
                return false
            }
            commands[count^] = {first^, words_used - first^}
            count^ += 1
        }
        first^ = words_used
        return true
    }
    put :: proc(bytes: []byte, used: ^int, c: u8) -> bool {
        if used^ >= len(bytes) {
            return false
        }
        bytes[used^] = c
        used^ += 1
        return true
    }
    full: string = "too many words or commands"
    index: int
    for index < len(text) {
        c: u8 = text[index]
        index += 1
        switch {
        case quote != 0:
            switch {
            case c == quote:
                quote = 0
            case c == '\\' && quote == '"' && index < len(text) && (text[index] == '"' || text[index] == '\\' || text[index] == '$'):
                if !put(bytes, &used, text[index]) {
                    return 0, 0, full, false
                }
                index += 1
            case:
                if !put(bytes, &used, c) {
                    return 0, 0, full, false
                }
            }
        case c == '\'' || c == '"':
            if !started {
                started, word_start = true, used
            }
            quote = c
        case c == '\\' && index < len(text):
            if !started {
                started, word_start = true, used
            }
            if !put(bytes, &used, text[index]) {
                return 0, 0, full, false
            }
            index += 1
        case c == ' ' || c == '\t' || c == '\r':
            if !end_word(words, bytes, &used, &started, word_start, &words_used) {
                return 0, 0, full, false
            }
        case c == '\n' || c == ';':
            if !end_word(words, bytes, &used, &started, word_start, &words_used) || !end_command(commands, &count, &first, words_used) {
                return 0, 0, full, false
            }
        case c == '#' && !started:
            for index < len(text) && text[index] != '\n' {
                index += 1
            }
        case:
            if !started {
                started, word_start = true, used
            }
            if !put(bytes, &used, c) {
                return 0, 0, full, false
            }
        }
    }
    if quote != 0 {
        return 0, 0, "unterminated quote", false
    }
    if !end_word(words, bytes, &used, &started, word_start, &words_used) || !end_command(commands, &count, &first, words_used) {
        return 0, 0, full, false
    }
    return count, words_used, "", true
}

// The flags of a command. `spec` lists the letters, a letter followed by `:` takes a value (tmux's `args_parse` template).
Arguments :: struct {
    present: [128]bool,
    value: [128]string,
    count: [128]u8,                                      // how often a flag was given (`-vv`)
    positional: []string,
}

ArgsParse :: proc(spec: string, args: []string) -> (a: Arguments, reason: string, ok: bool) {
    index: int
    for index < len(args) {
        word: string = args[index]
        if len(word) < 2 || word[0] != '-' {
            break
        }
        index += 1
        if word == "--" {
            break
        }
        for position := 1; position < len(word); position += 1 {
            letter: u8 = word[position]
            at: int = strings.index_byte(spec, letter)
            if letter >= 128 || at < 0 || letter == ':' {
                return {}, fmt.tprintf("unknown flag -%c", letter), false
            }
            a.present[letter] = true
            a.count[letter] += 1
            if at + 1 < len(spec) && spec[at + 1] == ':' {
                switch {
                case position + 1 < len(word):
                    a.value[letter] = word[position + 1:]
                case index < len(args):
                    a.value[letter] = args[index]
                    index += 1
                case:
                    return {}, fmt.tprintf("-%c expects an argument", letter), false
                }
                break
            }
        }
    }
    a.positional = args[index:]
    return a, "", true
}

// A size as a command line says it: `10` cells or `30%` of `of`. False when it is neither.
ParseSize :: proc(text: string, of: int) -> (size: int, ok: bool) {
    if strings.has_suffix(text, "%") {
        percent, valid := strconv.parse_int(text[:len(text) - 1])
        return of * percent / 100, valid && percent >= 0 && percent <= 100
    }
    size, ok = strconv.parse_int(text)
    return size, ok && size >= 0
}

KeyName :: struct {
    name: string,
    code: tui.KeyCode,
}

// The key a name stands for: `x`, `C-b`, `M-x`, `Up`, `F5`, `Space` ... (tmux's key names). False for an unknown name.
KeyFromName :: proc(name: string) -> (key: tui.Key, ok: bool) {
    rest: string = name
    for len(rest) > 2 && rest[1] == '-' {
        switch rest[0] {
        case 'C':
            key.modifiers += {.CTRL}
        case 'M':
            key.modifiers += {.ALT}
        case 'S':
            key.modifiers += {.SHIFT}
        case:
            return {}, false
        }
        rest = rest[2:]
    }
    names := [?]KeyName{
        {"Up", .UP}, {"Down", .DOWN}, {"Left", .LEFT}, {"Right", .RIGHT}, {"Home", .HOME}, {"End", .END}, {"PageUp", .PAGE_UP}, {"PgUp", .PAGE_UP},
        {"PPage", .PAGE_UP}, {"PageDown", .PAGE_DOWN}, {"PgDn", .PAGE_DOWN}, {"NPage", .PAGE_DOWN}, {"IC", .INSERT}, {"Insert", .INSERT}, {"DC", .DELETE},
        {"Delete", .DELETE}, {"Enter", .ENTER}, {"Tab", .TAB}, {"Escape", .ESCAPE}, {"BSpace", .BACKSPACE}, {"F1", .F1}, {"F2", .F2}, {"F3", .F3},
        {"F4", .F4}, {"F5", .F5}, {"F6", .F6}, {"F7", .F7}, {"F8", .F8}, {"F9", .F9}, {"F10", .F10}, {"F11", .F11}, {"F12", .F12},
    }
    for entry in names {
        if entry.name == rest {
            key.code = entry.code
            return key, true
        }
    }
    switch {
    case rest == "Space":
        key.code, key.character = .CHARACTER, ' '
    case rest == "BTab":
        key.code, key.modifiers = .TAB, key.modifiers + {.SHIFT}
    case strings.rune_count(rest) == 1:
        for character in rest {
            key.code, key.character = .CHARACTER, character
        }
    case:
        return {}, false
    }
    return key, true
}

// Two keys are the same key: a letter with Shift is the capital letter, so Shift is not compared for characters.
KeyEqual :: proc(a: tui.Key, b: tui.Key) -> bool {
    if a.code != b.code || a.character != b.character {
        return false
    }
    if a.code == .CHARACTER {
        return a.modifiers - {.SHIFT} == b.modifiers - {.SHIFT}
    }
    return a.modifiers == b.modifiers
}

BINDINGS_MAX :: 128
BINDING_TEXT_MAX :: 160

Binding :: struct {
    key: tui.Key,
    text: [BINDING_TEXT_MAX]u8,
    length: int,
}

// The keys after the prefix and the commands they run (tmux's `prefix` key table).
Bindings :: struct {
    list: [BINDINGS_MAX]Binding,
    count: int,
}

BindingSet :: proc(b: ^Bindings, key: tui.Key, text: string) -> bool {
    for i in 0 ..< b.count {
        if KeyEqual(b.list[i].key, key) {
            b.list[i].length = copy(b.list[i].text[:], text)
            return true
        }
    }
    if b.count == BINDINGS_MAX {
        return false
    }
    b.list[b.count].key = key
    b.list[b.count].length = copy(b.list[b.count].text[:], text)
    b.count += 1
    return true
}

BindingRemove :: proc(b: ^Bindings, key: tui.Key) {
    for i in 0 ..< b.count {
        if KeyEqual(b.list[i].key, key) {
            b.list[i] = b.list[b.count - 1]
            b.count -= 1
            return
        }
    }
}

BindingFind :: proc(b: ^Bindings, key: tui.Key) -> string {
    for i in 0 ..< b.count {
        if KeyEqual(b.list[i].key, key) {
            return string(b.list[i].text[:b.list[i].length])
        }
    }
    return ""
}

// What the commands work on, and what they report.
CommandContext :: struct {
    window: ^Window,
    bindings: ^Bindings,
    quit: bool,                                          // detach-client or kill-server ran
    message: string,                                     // the last error or answer, in temp memory
}

// tmux's default `prefix` table (the part of it that exists here), as the text tmux has in `key-bindings.c`.
DEFAULT_BINDINGS :: `
bind-key % split-window -h
bind-key '"' split-window -v
bind-key x kill-pane
bind-key o select-pane -t +
bind-key Up select-pane -U
bind-key Down select-pane -D
bind-key Left select-pane -L
bind-key Right select-pane -R
bind-key C-Up resize-pane -U
bind-key C-Down resize-pane -D
bind-key C-Left resize-pane -L
bind-key C-Right resize-pane -R
bind-key d detach-client
`

// Runs the commands of a text (one or several lines). Stops at the first that fails; `message` says why.
CommandRunText :: proc(c: ^CommandContext, text: string) -> bool {
    words: [COMMAND_WORDS_MAX]string
    bytes: [1024]byte
    commands: [COMMANDS_MAX]CommandRange
    count, _, reason, ok := CommandSplit(text, words[:], bytes[:], commands[:])
    if !ok {
        c.message = reason
        return false
    }
    for i in 0 ..< count {
        range: CommandRange = commands[i]
        if !CommandRun(c, words[range.first:range.first + range.count]) {
            return false
        }
    }
    return true
}

// Runs one command (`words[0]` is its name, aliases of tmux work).
CommandRun :: proc(c: ^CommandContext, words: []string) -> bool {
    name: string = words[0]
    args: []string = words[1:]
    switch name {
    case "split-window", "splitw":
        return CmdSplitWindow(c, args)
    case "kill-pane", "killp":
        return CmdKillPane(c, args)
    case "select-pane", "selectp":
        return CmdSelectPane(c, args)
    case "resize-pane", "resizep":
        return CmdResizePane(c, args)
    case "bind-key", "bind":
        return CmdBindKey(c, args)
    case "unbind-key", "unbind":
        return CmdUnbindKey(c, args)
    case "detach-client", "detach", "kill-server":
        c.quit = true
        return true
    }
    c.message = fmt.tprintf("unknown command: %s", name)
    return false
}

// The pane a `-t` target names (the active pane without one): `%3` is the pane with that number, `2` the third pane in the list, `+` and `-` (with a count) the
// next and previous, `{next}`, `{previous}`, `{top}`... of tmux are not here. A `session:window.` prefix is ignored (there is one window).
ResolvePane :: proc(w: ^Window, target: string) -> (index: int, ok: bool) {
    text: string = target
    if dot := strings.last_index_byte(text, '.'); dot >= 0 {
        text = text[dot + 1:]
    } else if colon := strings.last_index_byte(text, ':'); colon >= 0 {
        text = text[colon + 1:]
        if len(text) > 0 && text[0] != '%' && text[0] != '+' && text[0] != '-' {
            return w.active, true                        // a window name or number: the one window, its active pane
        }
    }
    switch {
    case text == "" || text == "{active}":
        return w.active, true
    case text[0] == '%':
        id, valid := strconv.parse_int(text[1:])
        for i in 0 ..< w.count {
            if valid && w.panes[i].id == id {
                return i, true
            }
        }
        return 0, false
    case text[0] == '+' || text[0] == '-':
        step: int = 1
        valid: bool = true
        if len(text) > 1 {
            step, valid = strconv.parse_int(text[1:])
        }
        if !valid {
            return 0, false
        }
        if text[0] == '-' {
            step = -step
        }
        return ((w.active + step) % w.count + w.count) % w.count, true
    case text == "{next}":
        return (w.active + 1) % w.count, true
    case text == "{previous}":
        return (w.active + w.count - 1) % w.count, true
    }
    number, valid := strconv.parse_int(text)
    if valid && number >= 0 && number < w.count {
        return number, true
    }
    return 0, false
}

@(private)
TargetPane :: proc(c: ^CommandContext, a: ^Arguments) -> (index: int, ok: bool) {
    index, ok = ResolvePane(c.window, a.value['t'])
    if !ok {
        c.message = fmt.tprintf("can't find pane: %s", a.value['t'])
    }
    return
}

@(private)
CmdSplitWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("bdfhvl:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    w: ^Window = c.window
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    kind: LayoutKind = .LEFT_RIGHT if a.present['h'] else .TOP_BOTTOM
    size: int = -1
    if a.present['l'] {
        of: int
        switch {
        case a.present['f']:
            of = w.layout.sx if kind == .LEFT_RIGHT else w.layout.sy
        case:
            r: tui.Rect = WindowRect(w, w.panes[index])
            of = r.width if kind == .LEFT_RIGHT else r.height
        }
        size, ok = ParseSize(a.value['l'], of)
        if !ok {
            c.message = fmt.tprintf("size %s: not a size", a.value['l'])
            return false
        }
    }
    if !WindowSplitWith(w, index, kind, size, a.present['b'], a.present['f'], !a.present['d']) {
        c.message = "no space for a new pane"
        return false
    }
    return true
}

@(private)
CmdKillPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("at:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    w: ^Window = c.window
    if a.present['a'] {
        // in the order of the pane list, as tmux does: which pane ends up active depends on it
        keep: int = w.panes[index].id
        i: int
        for i < w.count {
            if w.panes[i].id != keep {
                WindowClosePane(w, i)
            } else {
                i += 1
            }
        }
        return true
    }
    if !WindowClosePane(w, index) {
        c.quit = true                                    // the last pane: the window ends
    }
    return true
}

@(private)
CmdSelectPane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("DLRUt:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    w: ^Window = c.window
    // the direction is looked for from the target pane; with no neighbour nothing is selected (not even the target)
    found: int = index
    switch {
    case a.present['L']:
        found = WindowPaneFind(w, index, -1, 0)
    case a.present['R']:
        found = WindowPaneFind(w, index, 1, 0)
    case a.present['U']:
        found = WindowPaneFind(w, index, 0, -1)
    case a.present['D']:
        found = WindowPaneFind(w, index, 0, 1)
    }
    if found >= 0 {
        WindowSetActive(w, found)
    }
    return true
}

@(private)
CmdResizePane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("DLRUt:x:y:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int
    index, ok = TargetPane(c, &a)
    if !ok {
        return false
    }
    w: ^Window = c.window
    pane: ^Pane = w.panes[index]
    if a.present['x'] || a.present['y'] {
        if a.present['x'] {
            size, valid := ParseSize(a.value['x'], w.layout.sx)
            if !valid || size < 1 {
                c.message = fmt.tprintf("width %s: not a size", a.value['x'])
                return false
            }
            LayoutResizePaneTo(&w.layout, pane.id, .LEFT_RIGHT, size)
        }
        if a.present['y'] {
            size, valid := ParseSize(a.value['y'], w.layout.sy)
            if !valid || size < 1 {
                c.message = fmt.tprintf("height %s: not a size", a.value['y'])
                return false
            }
            LayoutResizePaneTo(&w.layout, pane.id, .TOP_BOTTOM, size)
        }
        WindowFit(w)
        return true
    }
    adjust: int = 1
    if len(a.positional) > 0 {
        valid: bool
        adjust, valid = strconv.parse_int(a.positional[0])
        if !valid || adjust < 1 {
            c.message = fmt.tprintf("adjustment %s: not a number", a.positional[0])
            return false
        }
    }
    switch {
    case a.present['L']:
        LayoutResizePane(&w.layout, pane.id, .LEFT_RIGHT, -adjust, true)
    case a.present['R']:
        LayoutResizePane(&w.layout, pane.id, .LEFT_RIGHT, adjust, true)
    case a.present['U']:
        LayoutResizePane(&w.layout, pane.id, .TOP_BOTTOM, -adjust, true)
    case a.present['D']:
        LayoutResizePane(&w.layout, pane.id, .TOP_BOTTOM, adjust, true)
    }
    WindowFit(w)
    return true
}

@(private)
CmdBindKey :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("nrT:", args)
    if !ok {
        c.message = reason
        return false
    }
    if len(a.positional) < 2 {
        c.message = "bind-key: usage: bind-key key command [arguments]"
        return false
    }
    key: tui.Key
    key, ok = KeyFromName(a.positional[0])
    if !ok {
        c.message = fmt.tprintf("unknown key: %s", a.positional[0])
        return false
    }
    // the command is kept as text again, words quoted so that it reads back the same
    builder: strings.Builder = strings.builder_make(context.temp_allocator)
    for word, i in a.positional[1:] {
        if i > 0 {
            strings.write_byte(&builder, ' ')
        }
        if word == "" || strings.contains_any(word, " \t\"';#\\") {
            strings.write_byte(&builder, '\'')
            for ch in transmute([]u8)word {
                if ch == '\'' {
                    strings.write_string(&builder, `'\''`)
                } else {
                    strings.write_byte(&builder, ch)
                }
            }
            strings.write_byte(&builder, '\'')
        } else {
            strings.write_string(&builder, word)
        }
    }
    if !BindingSet(c.bindings, key, strings.to_string(builder)) {
        c.message = "too many key bindings"
        return false
    }
    return true
}

@(private)
CmdUnbindKey :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("anT:", args)
    if !ok || len(a.positional) < 1 {
        c.message = reason if !ok else "unbind-key: usage: unbind-key key"
        return false
    }
    key: tui.Key
    key, ok = KeyFromName(a.positional[0])
    if !ok {
        c.message = fmt.tprintf("unknown key: %s", a.positional[0])
        return false
    }
    BindingRemove(c.bindings, key)
    return true
}

@(test)
CommandSplitTest :: proc(t: ^testing.T) {
    words: [32]string
    bytes: [256]byte
    commands: [8]CommandRange
    count, used, _, ok := CommandSplit(`split-window -h -l "30 %" ; select-pane -t 'a b'\ c # comment
kill-pane`, words[:], bytes[:], commands[:])
    testing.expect(t, ok)
    testing.expect_value(t, count, 3)
    testing.expect_value(t, used, 8)
    testing.expect_value(t, words[commands[0].first + 2], "-l")
    testing.expect_value(t, words[commands[0].first + 3], "30 %")
    testing.expect_value(t, words[commands[1].first + 2], "a b c")
    testing.expect_value(t, words[commands[2].first], "kill-pane")
    _, _, reason, valid := CommandSplit(`display "open`, words[:], bytes[:], commands[:])
    testing.expect(t, !valid)
    testing.expect_value(t, reason, "unterminated quote")
    count, _, _, ok = CommandSplit(`a ''`, words[:], bytes[:], commands[:])       // an empty quoted word is a word
    testing.expect(t, ok && commands[0].count == 2 && words[1] == "")
}

@(test)
ArgsParseTest :: proc(t: ^testing.T) {
    a, reason, ok := ArgsParse("bfhvl:t:", {"-hb", "-l", "10", "-t%2", "rest", "-x"})
    testing.expect(t, ok, reason)
    testing.expect(t, a.present['h'] && a.present['b'] && !a.present['v'])
    testing.expect_value(t, a.value['l'], "10")
    testing.expect_value(t, a.value['t'], "%2")
    testing.expect_value(t, len(a.positional), 2)            // after the first word that is no flag everything is positional
    _, reason, ok = ArgsParse("h", {"-z"})
    testing.expect(t, !ok)
    _, reason, ok = ArgsParse("l:", {"-l"})
    testing.expect(t, !ok)
    size, valid := ParseSize("25%", 80)
    testing.expect(t, valid && size == 20)
    key, known := KeyFromName("C-Left")
    testing.expect(t, known && key.code == .LEFT && key.modifiers == {.CTRL})
    key, known = KeyFromName("M-x")
    testing.expect(t, known && key.character == 'x' && key.modifiers == {.ALT})
    _, known = KeyFromName("Nonsense")
    testing.expect(t, !known)
}

@(test)
CommandRunTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    w: Window
    testing.expect(t, WindowInit(&w, 80, 24, command, 50, context.allocator))
    bindings: Bindings
    c: CommandContext = {window = &w, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, DEFAULT_BINDINGS), c.message)
    testing.expect_value(t, bindings.count, 13)
    // same strings as tmux 3.6 gives for these commands (see tool/layoutdiff)
    testing.expect(t, CommandRunText(&c, "split-window -h; split-window -v"), c.message)
    testing.expect_value(t, LayoutDump(&w.layout), "d67e,80x24,0,0{40x24,0,0,0,39x24,41,0[39x12,41,0,1,39x11,41,13,2]}")
    testing.expect(t, CommandRunText(&c, "select-pane -t %0"))
    testing.expect_value(t, w.active, 0)
    testing.expect(t, CommandRunText(&c, "resize-pane -R 5"))
    testing.expect_value(t, WindowRect(&w, w.panes[0]).width, 45)
    testing.expect(t, CommandRunText(&c, "kill-pane -t 1"))
    testing.expect_value(t, w.count, 2)
    testing.expect(t, !CommandRunText(&c, "no-such-command"))
    testing.expect(t, !CommandRunText(&c, "split-window -Z"))
    testing.expect(t, !CommandRunText(&c, "select-pane -t %9"))
    testing.expect(t, CommandRunText(&c, "bind-key C-x split-window -h -l '30%'"))
    key, _ := KeyFromName("C-x")
    testing.expect_value(t, BindingFind(&bindings, key), "split-window -h -l 30%")
    testing.expect(t, CommandRunText(&c, "kill-pane -a"))
    testing.expect_value(t, w.count, 1)
    WindowDestroy(&w)
}

// The layouts tmux 3.6 printed for the same commands (new-session -x 80 -y 24).
@(test)
CommandTmuxTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    w: Window
    testing.expect(t, WindowInit(&w, 80, 24, command, 50, context.allocator))
    bindings: Bindings
    c: CommandContext = {window = &w, bindings = &bindings}
    Step :: struct {
        text: string,
        layout: string,
    }
    steps := [?]Step{
        {"split-window -t %0 -h -l 30%", "b855,80x24,0,0{55x24,0,0,0,24x24,56,0,1}"},
        {"split-window -t %1 -v -l 25%", "44fe,80x24,0,0{55x24,0,0,0,24x24,56,0[24x17,56,0,1,24x6,56,18,2]}"},
        {"split-window -t %0 -v -b -f -l 4", "1601,80x24,0,0[80x4,0,0,3,80x19,0,5{55x19,0,5,0,24x19,56,5[24x13,56,5,1,24x5,56,19,2]}]"},
        {"resize-pane -t %1 -x 20 -y 3", "3190,80x24,0,0[80x4,0,0,3,80x19,0,5{59x19,0,5,0,20x19,60,5[20x3,60,5,1,20x15,60,9,2]}]"},
        {"resize-pane -t %0 -L 3", "d83f,80x24,0,0[80x4,0,0,3,80x19,0,5{56x19,0,5,0,23x19,57,5[23x3,57,5,1,23x15,57,9,2]}]"},
        {"kill-pane -t %2", "68de,80x24,0,0[80x4,0,0,3,80x19,0,5{56x19,0,5,0,23x19,57,5,1}]"},
        {"kill-pane -a -t %1", "b25e,80x24,0,0,1"},
    }
    for step in steps {
        testing.expect(t, CommandRunText(&c, step.text), c.message)
        testing.expect_value(t, LayoutDump(&w.layout), step.layout)
    }
    WindowDestroy(&w)
}

// The pane tmux 3.6 had active after each command (80x24, panes %0 | %1 over %2): the neighbour search from any pane, the most recently active of several
// neighbours, the wrap at the window's edge, the pane that takes over when the active one is killed.
@(test)
CommandSelectTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/k"}
    } else {
        command: []string = {"/bin/sh"}
    }
    w: Window
    testing.expect(t, WindowInit(&w, 80, 24, command, 50, context.allocator))
    bindings: Bindings
    c: CommandContext = {window = &w, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "split-window -t %0 -h; split-window -t %1 -v"), c.message)
    Step :: struct {
        text: string,
        active: int,
    }
    steps := [?]Step{
        {"select-pane -t %0 -R", 2},                     // %1 and %2 are both on the right: %2 was active last
        {"select-pane -t %0 -D", 2},                     // below %0 wraps to the top row of the window: nothing is there, nothing changes
        {"select-pane -t %2 -D", 1},                     // below the bottom pane is the top one
        {"select-pane -t %1 -U", 2},
        {"select-pane -t %0 -L", 2},                     // left of the left edge wraps to the right edge: %1 and %2 again, %2 was active more recently
        {"select-pane -t %1 -R", 0},
        {"kill-pane -t %1", 0},
    }
    for step in steps {
        testing.expect(t, CommandRunText(&c, step.text), c.message)
        testing.expect_value(t, w.panes[w.active].id, step.active)
    }
    WindowDestroy(&w)
}
