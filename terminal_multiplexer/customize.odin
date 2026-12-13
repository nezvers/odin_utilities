package mux

import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// `customize-mode`, after `window-customize.c` of tmux 3.6: the options and the key bindings as a mode of the tree of `tree.odin`, with what an option is for
// under it. Nothing is changed here: each change runs the `set-option`, `bind-key` or `unbind-key` a person would type, so it has the same effects and errors.
//
// Keys: `Enter` or `s` sets where the client is (a flag or a choice goes to its next value, else the value is asked for), `S` sets the global value, `w` the
// window's (not the pane's), `u` unsets, `d` goes back to the default, `U` and `D` do so for the tagged lines. On a key: `Enter` on the key or its command asks
// for another command, on the note for a note, on the repeat flag switches it.
//
// Not as in tmux: no hooks, environment, `a` (rename an array key) or `e` (an editor), no `-F` or `-f`.

// The parts of the list; the key tables follow, `CUSTOMIZE_TABLES + int(table)`.
CUSTOMIZE_SERVER :: 0
CUSTOMIZE_SESSION :: 1
CUSTOMIZE_WINDOW :: 2
CUSTOMIZE_TABLES :: 3

// Set beside the hash of a user option's name, where the options of the table have their place in it.
@(private = "file")
CUSTOMIZE_USER :: 1 << 32

@(private)
CustomizeScope :: enum u8 {
    HERE,                                                // where the client is: the session, the pane or the window
    GLOBAL,
    WINDOW,
}

// What `y` answers.
@(private)
CustomizeAsk :: enum u8 {
    NONE, RESET, UNSET, RESET_TAGGED, UNSET_TAGGED,
}

// Where the value of an option comes from.
@(private = "file")
Origin :: enum u8 {
    GLOBAL, SESSION, WINDOW, PANE,
}

// `customize-mode [-NrZ] [-F format] [-f filter] [-O order] [-t target] [template]`: only `-N` (no description) does something.
@(private)
CmdCustomize :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("F:f:NO:rt:yZ", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.home == nil || c.bindings == nil {
        c.message = "no client"
        return false
    }
    t: ^Tree = &c.tree
    t^ = {open = true, pressed_line = -1, mode = .CUSTOMIZE, home = c.home.id, bindings = c.bindings}
    t.preview = .OFF if a.present['N'] else .NORMAL
    t.current = {kind = .HEADING, session = CUSTOMIZE_SERVER}
    return true
}

@(private = "file")
CustomizeHome :: proc(t: ^Tree, sv: ^Server) -> ^Session {
    for s in sv.sessions[:sv.count] {
        if s.id == t.home {
            return s
        }
    }
    return sv.sessions[0] if sv.count > 0 else nil
}

@(private = "file")
PaneSet :: proc(s: ^Session) -> ^Options {
    return PaneOptions(s.current, WindowActive(s.current))
}

@(private = "file")
OriginOf :: proc(s: ^Session, section: int, name: string) -> Origin {
    switch section {
    case CUSTOMIZE_SESSION:
        if OptionIsSet(&s.options, name) {
            return .SESSION
        }
    case CUSTOMIZE_WINDOW:
        if OptionIsSet(PaneSet(s), name) {
            return .PANE
        }
        if OptionIsSet(&s.current.options, name) {
            return .WINDOW
        }
    }
    return .GLOBAL
}

// The set the value of a section's option is read from: the most local one, which looks in its parents.
@(private = "file")
ReadSet :: proc(s: ^Session, section: int) -> ^Options {
    switch section {
    case CUSTOMIZE_SERVER:
        return &s.server.global
    case CUSTOMIZE_SESSION:
        return &s.options
    }
    return PaneSet(s)
}

@(private = "file")
ValueText :: proc(set: ^Options, name: string) -> string {
    text, _ := OptionShow(set, name)
    return text
}

// The names of a section, sorted: the options of the table and the user options that are set there.
@(private = "file")
SectionNames :: proc(s: ^Session, section: int) -> []string {
    names: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for info in OPTION_TABLE[:OPTION_HOOKS_FIRST] {
        here: int = CUSTOMIZE_SERVER if info.scope == .SERVER else CUSTOMIZE_SESSION if info.scope == .SESSION else CUSTOMIZE_WINDOW
        if here == section {
            append(&names, info.name)
        }
    }
    sets: [2]^Options
    switch section {
    case CUSTOMIZE_SESSION:
        sets = {s.global, &s.options}
    case CUSTOMIZE_WINDOW:
        sets = {&s.current.options, PaneSet(s)}
    }
    for set in sets {
        if set == nil {
            continue
        }
        for user in set.users[:set.user_count] {
            if !slice.contains(names[:], user.name) {
                append(&names, user.name)
            }
        }
    }
    slice.sort(names[:])
    return names[:]
}

@(private = "file")
NameId :: proc(name: string) -> int {
    index: int = OptionFind(name)
    return index if index >= 0 else CUSTOMIZE_USER | int(hash.fnv32a(transmute([]u8)name))
}

@(private)
CustomizeLines :: proc(t: ^Tree, sv: ^Server, lines: ^[dynamic]TreeLine) {
    s: ^Session = CustomizeHome(t, sv)
    if s == nil || t.bindings == nil {
        return
    }
    titles: [CUSTOMIZE_TABLES]string = {"Server Options", "Session Options", "Window & Pane Options"}
    for title, section in titles {
        item: TreeItem = {kind = .HEADING, session = section}
        own: int = len(lines)
        append(lines, TreeLine{item = item, session = s, pane = -1, children = true, expanded = TreeExpanded(t, item), parent = -1, name = title})
        if !lines[own].expanded {
            continue
        }
        for name in SectionNames(s, section) {
            index: int = OptionFind(name)
            array: bool = index >= 0 && OPTION_TABLE[index].array
            option: TreeItem = {kind = .OPTION, session = section, window = NameId(name)}
            at: int = len(lines)
            line: TreeLine = {item = option, session = s, pane = -1, depth = 1, parent = own, name = name, option = name}
            if array {
                line.children = ValueText(ReadSet(s, section), name) != ""
                line.expanded = line.children && TreeExpanded(t, option)
            }
            append(lines, line)
            if !line.expanded {
                continue
            }
            rest: string = ValueText(ReadSet(s, section), name)
            for i := 0; rest != ""; i += 1 {
                value: string
                value, _, rest = strings.partition(rest, ARRAY_SEPARATOR)
                if value == "" {
                    continue
                }
                append(lines, TreeLine{
                    item = {kind = .OPTION, session = section, window = option.window, pane = i + 1}, session = s, pane = -1, depth = 2, parent = at,
                    name = fmt.tprintf("%s[%d]", name, i), option = name,
                })
            }
            if len(lines) > at + 1 {
                lines[len(lines) - 1].last = true
            }
        }
        lines[len(lines) - 1].last = lines[len(lines) - 1].depth > 0
    }

    // the tables that have bindings, by name
    b: ^Bindings = t.bindings
    all: []^Binding = BindingsSorted(b, nil, nil)
    own: int = -1
    table: KeyTable = KEY_TABLE_NONE
    hidden: bool
    for binding in all {
        section: int = CUSTOMIZE_TABLES + int(binding.table)
        if binding.table != table {
            table = binding.table
            item: TreeItem = {kind = .HEADING, session = section}
            own = len(lines)
            append(lines, TreeLine{
                item = item, session = s, pane = -1, children = true, expanded = TreeExpanded(t, item), parent = -1,
                name = fmt.tprintf("Key Table - %s", KeyTableName(b, table)),
            })
            hidden = !lines[own].expanded
        }
        if hidden {
            continue
        }
        key: string = KeyString(binding.key)
        id: int = int(hash.fnv32a(transmute([]u8)key))
        item: TreeItem = {kind = .BINDING, session = section, window = id}
        at: int = len(lines)
        append(lines, TreeLine{item = item, session = s, pane = -1, depth = 1, children = true, expanded = TreeExpanded(t, item), parent = own, name = key, binding = binding})
        if lines[at].expanded {
            for part, i in ([]string{"Command", "Note", "Repeat"}) {
                append(lines, TreeLine{item = {kind = .BINDING, session = section, window = id, pane = i + 1}, session = s, pane = -1, depth = 2, parent = at, name = part, binding = binding})
            }
            lines[len(lines) - 1].last = true
        }
    }
    // the last of each table
    last: [dynamic]int = make([dynamic]int, context.temp_allocator)
    for line, i in lines {
        if line.depth == 1 && line.item.session >= CUSTOMIZE_TABLES {
            if len(last) > 0 && lines[last[len(last) - 1]].parent == line.parent {
                last[len(last) - 1] = i
            } else {
                append(&last, i)
            }
        }
    }
    for i in last {
        lines[i].last = true
    }
}

// What follows the name on a line; `#` of a value is not a style.
@(private)
CustomizeText :: proc(t: ^Tree, line: TreeLine) -> string {
    plain :: proc(text: string) -> string {
        flat, _ := strings.replace_all(text, "\n", " ", context.temp_allocator)
        escaped, _ := strings.replace_all(flat, "#", "##", context.temp_allocator)
        return escaped
    }
    s: ^Session = line.session
    if line.item.kind == .BINDING {
        switch line.item.pane {
        case 1:
            return plain(BindingLine(line.binding))
        case 2:
            return plain(BindingNote(line.binding))
        case 3:
            return "on" if line.binding.repeat else "off"
        }
        return ""
    }
    if line.item.kind != .OPTION {
        return ""
    }
    index: int = OptionFind(line.option)
    if line.item.pane > 0 {
        return plain(ArrayValue(ValueText(ReadSet(s, line.item.session), line.option), line.item.pane - 1))
    }
    if index >= 0 && OPTION_TABLE[index].array {
        return ""
    }
    scope: string
    switch OriginOf(s, line.item.session, line.option) {
    case .GLOBAL:
    case .SESSION:
        scope = fmt.tprintf("session %s", s.name)
    case .WINDOW:
        scope = fmt.tprintf("window %d", WindowNumber(s, s.current))
    case .PANE:
        scope = "pane"
    }
    mark: string = fmt.tprintf("#[reverse](%s)#[default] ", plain(scope)) if scope != "" else ""
    unit: string = OPTION_HELP[index].unit if index >= 0 else ""
    return fmt.tprintf("%s%s%s%s", mark, plain(ValueText(ReadSet(s, line.item.session), line.option)), " " if unit != "" else "", unit)
}

@(private = "file")
ArrayValue :: proc(text: string, item: int) -> string {
    rest: string = text
    value: string
    for _ in 0 ..= item {
        value, _, rest = strings.partition(rest, ARRAY_SEPARATOR)
    }
    return value
}

// The flags of `set-option` and `set-option -u` for an option of a section.
@(private = "file")
Flags :: proc(section: int, name: string, scope: CustomizeScope) -> string {
    switch section {
    case CUSTOMIZE_SERVER:
        return "-s"
    case CUSTOMIZE_SESSION:
        return "-g" if scope == .GLOBAL else ""
    }
    switch scope {
    case .GLOBAL:
        return "-gw"
    case .WINDOW:
        return "-w"
    case .HERE:
    }
    return "-p" if slice.contains(PANE_OPTIONS[:], name) else "-w"
}

@(private = "file")
OriginFlags :: proc(section: int, origin: Origin) -> string {
    switch origin {
    case .PANE:
        return "-p"
    case .WINDOW:
        return "-w"
    case .SESSION:
        return ""
    case .GLOBAL:
    }
    return "-s" if section == CUSTOMIZE_SERVER else "-gw" if section == CUSTOMIZE_WINDOW else "-g"
}

// The set that `set-option` with `Flags` writes to.
@(private = "file")
WriteSet :: proc(s: ^Session, section: int, name: string, scope: CustomizeScope) -> ^Options {
    switch {
    case section == CUSTOMIZE_SERVER:
        return &s.server.global
    case scope == .GLOBAL:
        return s.global
    case section == CUSTOMIZE_SESSION:
        return &s.options
    case scope == .HERE && slice.contains(PANE_OPTIONS[:], name):
        return PaneSet(s)
    }
    return &s.current.options
}

@(private = "file")
Run :: proc(c: ^CommandContext, words: ..string) {
    b: strings.Builder = strings.builder_make(context.temp_allocator)
    for word, i in words {
        if word == "" {
            continue                                     // no flags
        }
        if i > 0 {
            strings.write_byte(&b, ' ')
        }
        strings.write_string(&b, word if i < 2 else QuoteWord(word))
    }
    CommandRunText(c, strings.to_string(b))
}

// Asks for a value on the status line, with what there is to edit.
@(private = "file")
Ask :: proc(c: ^CommandContext, line: TreeLine, scope: CustomizeScope, label: string, value: string) {
    p: ^Prompt = &c.prompt
    if strings.rune_count(value) > len(p.input) {
        c.message = "customize-mode: too long to edit here"
        return
    }
    c.tree.editing, c.tree.editing_scope = line.item, scope
    p^ = {kind = .CUSTOMIZE, literal = true, space = true, fields = 1, pane = WindowActive(c.home.current).id}
    PromptTextSet(&p.labels, label)
    PromptSetInput(p, value)
}

// `Enter`, `s`, `S` and `w`.
@(private)
CustomizeEdit :: proc(c: ^CommandContext, line: TreeLine, scope: CustomizeScope) {
    s: ^Session = line.session
    #partial switch line.item.kind {
    case .BINDING:
        switch line.item.pane {
        case 0, 1:
            Ask(c, line, scope, fmt.tprintf("(%s)", KeyString(line.binding.key)), BindingLine(line.binding))
        case 2:
            Ask(c, line, scope, fmt.tprintf("(%s note)", KeyString(line.binding.key)), BindingNote(line.binding))
        case 3:
            Bind(c, line.binding, BindingLine(line.binding), BindingNote(line.binding), !line.binding.repeat)
        }
    case .OPTION:
        section: int = line.item.session
        name: string = line.option
        index: int = OptionFind(name)
        flags: string = Flags(section, name, scope)
        if index >= 0 && !OPTION_TABLE[index].array {
            info: OptionInfo = OPTION_TABLE[index]
            current: int = OptionNumber(WriteSet(s, section, name, scope), name)
            if info.kind == .FLAG {
                Run(c, "set-option", flags, name, "off" if current != 0 else "on")
                return
            }
            if info.kind == .CHOICE {
                Run(c, "set-option", flags, name, info.choices[(current + 1) % len(info.choices)])
                return
            }
        }
        target: string = name
        value: string = ValueText(WriteSet(s, section, name, scope), name)
        if index >= 0 && OPTION_TABLE[index].array {
            if line.item.pane > 0 {
                target = line.name
                value = ArrayValue(ValueText(ReadSet(s, section), name), line.item.pane - 1)
            } else {
                target, value = fmt.tprintf("%s[+]", name), ""
            }
        }
        where_: string = ", global" if section != CUSTOMIZE_SERVER && scope == .GLOBAL else ""
        Ask(c, line, scope, fmt.tprintf("(%s%s)", target, where_), value)
    case:
    }
}

// `bind-key` of the key of `b` again with another command, note or repeat flag.
@(private = "file")
Bind :: proc(c: ^CommandContext, b: ^Binding, command: string, note: string, repeat: bool) {
    // copies: the binding is written over while the command runs
    table: string = strings.clone(KeyTableName(c.bindings, b.table), context.temp_allocator)
    key: string = strings.clone(KeyString(b.key), context.temp_allocator)
    text: string = strings.clone(command, context.temp_allocator)
    kept: string = strings.clone(note, context.temp_allocator)
    line: strings.Builder = strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&line, "bind-key -T %s", QuoteWord(table))
    if repeat {
        strings.write_string(&line, " -r")
    }
    if kept != "" {
        fmt.sbprintf(&line, " -N %s", QuoteWord(kept))
    }
    fmt.sbprintf(&line, " -- %s %s", QuoteWord(key), QuoteWord(text))
    CommandRunText(c, strings.to_string(line))
}

// The line of an item, to act on what was asked about after the prompt closed.
@(private = "file")
LineOf :: proc(c: ^CommandContext, item: TreeItem) -> (line: TreeLine, found: bool) {
    for other in TreeLines(&c.tree, c.home.server) {
        if other.item == item {
            return other, true
        }
    }
    return {}, false
}

// What was typed at the prompt; nothing changes nothing (but removes a note).
@(private)
CustomizeAnswer :: proc(c: ^CommandContext, answer: string) {
    t: ^Tree = &c.tree
    if !t.open || t.mode != .CUSTOMIZE {
        return
    }
    line, found := LineOf(c, t.editing)
    if !found {
        return
    }
    if line.item.kind == .BINDING {
        if line.item.pane == 2 {
            Bind(c, line.binding, BindingLine(line.binding), answer, line.binding.repeat)
        } else if answer != "" {
            Bind(c, line.binding, answer, BindingNote(line.binding), line.binding.repeat)
        }
        return
    }
    if answer == "" {
        return
    }
    index: int = OptionFind(line.option)
    flags: string = Flags(line.item.session, line.option, t.editing_scope)
    if index >= 0 && OPTION_TABLE[index].array && line.item.pane == 0 {
        Run(c, "set-option", flags, "-a", "--", line.option, answer)
    } else {
        Run(c, "set-option", flags, "--", line.name, answer)
    }
}

// The command of `DEFAULT_BINDINGS` for a key of a table: its note, repeat flag and text.
@(private = "file")
Default :: proc(table: string, key: tui.Key) -> (command: string, note: string, repeat: bool, found: bool) {
    words: []string = make([]string, COMMAND_WORDS_MAX, context.temp_allocator)
    bytes: []byte = make([]byte, COMMAND_BYTES_MAX, context.temp_allocator)
    p: Parser
    ParserInit(&p, DEFAULT_BINDINGS)
    for {
        n, _, _ := ParserNext(&p, words, bytes)
        if n == 0 || p.reason != "" {
            return
        }
        if words[0] != "bind-key" {
            continue
        }
        a, _, ok := ArgsParse("nrN:T:", words[1:n])
        if !ok || len(a.positional) < 2 {
            continue
        }
        in_table: string = a.value['T'] if a.present['T'] else "root" if a.present['n'] else "prefix"
        other, known := KeyFromName(a.positional[0])
        if !known || in_table != table || !KeyEqual(other, key) {
            continue
        }
        text: string = a.positional[1]
        if len(a.positional) > 2 {
            quoted: []string = make([]string, len(a.positional) - 1, context.temp_allocator)
            for word, i in a.positional[1:] {
                quoted[i] = QuoteWord(word)
            }
            text = strings.join(quoted, " ", context.temp_allocator)
        }
        return strings.clone(strings.trim_space(text), context.temp_allocator), strings.clone(a.value['N'], context.temp_allocator), a.present['r'], true
    }
}

@(private = "file")
Unbind :: proc(c: ^CommandContext, b: ^Binding) {
    table: string = strings.clone(KeyTableName(c.bindings, b.table), context.temp_allocator)
    Run(c, "unbind-key", "-T", table, "--", KeyString(b.key))
}

// `u`: the value goes where it came from, a key is no longer bound.
@(private = "file")
Unset :: proc(c: ^CommandContext, line: TreeLine) {
    #partial switch line.item.kind {
    case .BINDING:
        Unbind(c, line.binding)
    case .OPTION:
        flags: string = OriginFlags(line.item.session, OriginOf(line.session, line.item.session, line.option))
        Run(c, "set-option", flags, "-u", "--", line.name)
    case:
    }
}

// `d`: an option is unset everywhere, a key gets its default command (none: it is unbound).
@(private = "file")
Reset :: proc(c: ^CommandContext, line: TreeLine) {
    #partial switch line.item.kind {
    case .BINDING:
        command, note, repeat, found := Default(KeyTableName(c.bindings, line.binding.table), line.binding.key)
        if found {
            Bind(c, line.binding, command, note, repeat)
        } else {
            Unbind(c, line.binding)
        }
    case .OPTION:
        if line.item.pane > 0 {
            return
        }
        s: ^Session = line.session
        name: string = line.option
        for origin in ([]Origin{.PANE, .WINDOW, .SESSION}) {
            if OriginOf(s, line.item.session, name) == origin {
                Run(c, "set-option", OriginFlags(line.item.session, origin), "-u", "--", name)
            }
        }
        Run(c, "set-option", OriginFlags(line.item.session, .GLOBAL), "-u", "--", name)
    case:
    }
}

// The keys only this list has.
@(private)
CustomizeKey :: proc(c: ^CommandContext, line: TreeLine, key: tui.Key) -> bool {
    t: ^Tree = &c.tree
    if t.mode != .CUSTOMIZE {
        return false
    }
    changeable: bool = line.item.kind == .OPTION || line.item.kind == .BINDING
    switch {
    case TreeIs(key, "Enter") || TreeIs(key, "s"):
        CustomizeEdit(c, line, .HERE)
    case TreeIs(key, "S"):
        CustomizeEdit(c, line, .GLOBAL)
    case TreeIs(key, "w"):
        CustomizeEdit(c, line, .WINDOW)
    case TreeIs(key, "u") && changeable:
        t.asking, t.ask = true, .UNSET
    case TreeIs(key, "d") && changeable && !(line.item.kind == .OPTION && line.item.pane > 0):
        t.asking, t.ask = true, .RESET
    case TreeIs(key, "U") && t.tagged_count > 0:
        t.asking, t.ask = true, .UNSET_TAGGED
    case TreeIs(key, "D") && t.tagged_count > 0:
        t.asking, t.ask = true, .RESET_TAGGED
    case TreeIs(key, "x") || TreeIs(key, "X") || TreeIs(key, "f"):
    case:
        return false
    }
    return true
}

// `y` to the question on the status line.
@(private)
CustomizeYes :: proc(c: ^CommandContext, line: TreeLine) {
    switch c.tree.ask {
    case .RESET:
        Reset(c, line)
    case .UNSET:
        Unset(c, line)
    case .RESET_TAGGED:
        TreeEachTagged(c, Reset)
    case .UNSET_TAGGED:
        TreeEachTagged(c, Unset)
    case .NONE:
    }
}

@(private)
CustomizeQuestion :: proc(t: ^Tree, line: TreeLine) -> string {
    switch t.ask {
    case .RESET:
        return fmt.tprintf("Reset %s to default? ", line.name)
    case .UNSET:
        return fmt.tprintf("Unset %s? ", line.name)
    case .RESET_TAGGED:
        return fmt.tprintf("Reset %d tagged to default? ", t.tagged_count)
    case .UNSET_TAGGED:
        return fmt.tprintf("Unset %d tagged? ", t.tagged_count)
    case .NONE:
    }
    return ""
}

// What is under the list: the description of the current line, word wrapped.
@(private)
CustomizeDescription :: proc(t: ^Tree, line: TreeLine) -> string {
    b: strings.Builder = strings.builder_make(context.temp_allocator)
    s: ^Session = line.session
    #partial switch line.item.kind {
    case .BINDING:
        note: string = BindingNote(line.binding)
        if note == "" {
            note = "There is no note for this key."
        }
        fmt.sbprintf(&b, "%s%s\n\n", note, "" if strings.has_suffix(note, ".") else ".")
        table: string = KeyTableName(t.bindings, line.binding.table)
        fmt.sbprintf(&b, "This key is in the %s table.\nRepeat: %s\n\nCommand: %s\n", table, "on" if line.binding.repeat else "off", BindingLine(line.binding))
        if command, _, _, found := Default(table, line.binding.key); found && command != BindingLine(line.binding) {
            fmt.sbprintf(&b, "The default is: %s\n", command)
        }
    case .OPTION:
        section: int = line.item.session
        name: string = line.option
        index: int = OptionFind(name)
        help: OptionHelp = OPTION_HELP[index] if index >= 0 else {}
        fmt.sbprintf(&b, "%s\n\n", help.text if help.text != "" else "This option doesn't have a description.")
        scope: string = "user"
        array: bool
        if index >= 0 {
            info: OptionInfo = OPTION_TABLE[index]
            array = info.array
            scope = "server" if info.scope == .SERVER else "session" if info.scope == .SESSION else "window"
            if info.scope == .PANE || slice.contains(PANE_OPTIONS[:], name) {
                scope = "window and pane"
            }
        }
        if array {
            if line.item.pane == 0 {
                strings.write_string(&b, "This is an array option.\n")
                return strings.to_string(b)
            }
            fmt.sbprintf(&b, "This is an array option, key %d.\n", line.item.pane - 1)
        } else {
            fmt.sbprintf(&b, "This is a %s option.\n", scope)
        }
        unit: string = fmt.tprintf(" %s", help.unit) if help.unit != "" else ""
        value: string = ValueText(ReadSet(s, section), name)
        if array {
            value = ArrayValue(value, line.item.pane - 1)
        }
        fmt.sbprintf(&b, "\nOption value: %s%s\n", value, unit)
        if index < 0 || OPTION_TABLE[index].kind == .STRING {
            if expanded := FormatExpand({s, s.current, -1}, value); expanded != value {
                fmt.sbprintf(&b, "This expands to: %s\n", expanded)
            }
        }
        if index >= 0 && OPTION_TABLE[index].kind == .CHOICE {
            fmt.sbprintf(&b, "Available values are: %s\n", strings.join(OPTION_TABLE[index].choices, ", ", context.temp_allocator))
        }
        if index >= 0 && !array {
            none: Options
            if standard := ValueText(&none, name); standard != value {
                fmt.sbprintf(&b, "The default is: %s%s\n", standard, unit)
            }
            if OriginOf(s, section, name) != .GLOBAL {
                fmt.sbprintf(&b, "\nGlobal value: %s%s\n", ValueText(s.global, name), unit)
            }
        }
    case:
    }
    return strings.to_string(b)
}

// The description under the list, word wrapped, and an example in the colour or style of an option that is one.
@(private)
CustomizeDraw :: proc(tree: ^Tree, t: ^tui.Tui, line: TreeLine, area: tui.Rect) {
    row: int
    rest: string = CustomizeDescription(tree, line)
    for row < area.height && rest != "" {
        paragraph: string
        paragraph, _, rest = strings.partition(rest, "\n")
        for {
            fits: int
            space: int = -1
            width: int
            for r, i in paragraph {
                width += tui.TuiTextWidth(fmt.tprintf("%r", r))
                if width > area.width {
                    break
                }
                if r == ' ' {
                    space = i
                }
                fits = i + len(fmt.tprintf("%r", r))
            }
            cut: int = fits if fits == len(paragraph) || space <= 0 else space
            tui.TuiText(t, area.x, area.y + row, paragraph[:cut], {})
            row += 1
            paragraph = strings.trim_left_space(paragraph[cut:])
            if paragraph == "" || row >= area.height || cut == 0 {
                break
            }
        }
    }
    colour: bool = strings.contains(line.option, "colour")
    if line.item.kind != .OPTION || row >= area.height || !(colour || strings.has_suffix(line.option, "-style")) {
        return
    }
    value: string = ValueText(ReadSet(line.session, line.item.session), line.option)
    label: string = fmt.tprintf("This is a %s option: ", "colour" if colour else "style")
    tui.TuiText(t, area.x, area.y + row, label, {})
    expanded: string = FormatExpand({line.session, line.session.current, -1}, value)
    for segment in StyleSegments(fmt.tprintf("#[%s%s]EXAMPLE", "fg=" if colour else "", expanded), {}) {
        tui.TuiText(t, area.x + len(label), area.y + row, segment.text, segment.style)
    }
}

// The list, the changes through its keys and the prompt, the questions.
@(test)
CustomizeTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    bindings: ^Bindings = new(Bindings)
    defer free(bindings)
    c: ^CommandContext = new(CommandContext)
    defer free(c)
    c^ = {server = &sv, bindings = bindings, attached = true}
    testing.expect(t, CommandRunDefaults(c), c.message)
    testing.expect(t, CommandRunText(c, "new-session -d -x 90 -y 30 -s k"), c.message)
    testing.expect(t, CommandRunText(c, "set-option -g @mine hello"), c.message)
    c.home = sv.sessions[0]
    s: ^Session = c.home

    Press :: proc(c: ^CommandContext, names: ..string) {
        for name in names {
            key, ok := KeyFromName(name)
            assert(ok, name)
            ClientKey(c, key)
        }
    }
    Type :: proc(c: ^CommandContext, text: string) {
        Press(c, "C-u")
        for r in text {
            ClientKey(c, {code = .CHARACTER, character = r})
        }
        Press(c, "Enter")
    }
    // the cursor goes to the line with this name under this section, opening what holds it
    Go :: proc(c: ^CommandContext, section: int, name: string, part: int = 0) -> (found: TreeLine) {
        TreeSetExpanded(&c.tree, {kind = .HEADING, session = section}, true)
        for line in TreeLines(&c.tree, c.server) {
            if line.item.session == section && line.name == name {
                found = line
            }
        }
        c.tree.current = found.item
        if part > 0 {
            TreeSetExpanded(&c.tree, found.item, true)
            c.tree.current.pane = part
        }
        return
    }
    Screen :: proc(c: ^CommandContext) -> string {
        backend: tui.MemoryBackend
        tui.MemoryBackendInit(&backend, 90, 30, context.temp_allocator)
        screen: tui.Tui
        cells: []tui.Cell = make([]tui.Cell, 90 * 30 * 2, context.temp_allocator)
        output: [4096]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        TreeDraw(&c.tree, c.server, &screen, 0, 30)
        b: strings.Builder = strings.builder_make(context.temp_allocator)
        row: [512]byte
        for y in 0 ..< 30 {
            strings.write_string(&b, tui.TuiRowText(&screen, y, row[:]))
            strings.write_byte(&b, '\n')
        }
        return strings.to_string(b)
    }

    Press(c, "C-b", "C")
    testing.expect(t, c.tree.open && c.tree.mode == .CUSTOMIZE, c.message)
    shown: string = Screen(c)
    for text in ([]string{"(0) + Server Options", "+ Session Options", "+ Window & Pane Options", "+ Key Table - copy-mode", "+ Key Table - prefix"}) {
        testing.expectf(t, strings.contains(shown, text), "%s in\n%s", text, shown)
    }

    // an option with its description; a number is asked for, `S` sets it for all sessions
    Go(c, CUSTOMIZE_SESSION, "history-limit")
    shown = Screen(c)
    testing.expectf(t, strings.contains(shown, "history-limit: 2000 lines") && strings.contains(shown, "Maximum number of lines"), "%s", shown)
    Press(c, "Enter")
    testing.expect(t, c.prompt.kind == .CUSTOMIZE, c.message)
    Type(c, "500")
    testing.expect(t, OptionIsSet(&s.options, "history-limit") && OptionNumber(&s.options, "history-limit") == 500, c.message)
    c.tree.preview = .BIG                                                                    // the list gets small, the description has room
    shown = Screen(c)
    testing.expectf(t, strings.contains(shown, "(session k) 500 lines") && strings.contains(shown, "The default is: 2000 lines") && strings.contains(shown, "Global value: 2000"), "%s", shown)
    Press(c, "S")
    Type(c, "700")
    testing.expect_value(t, OptionNumber(s.global, "history-limit"), 700)
    testing.expect_value(t, OptionNumber(&s.options, "history-limit"), 500)
    Press(c, "u")
    testing.expect_value(t, TreeQuestion(&c.tree, &sv), "Unset history-limit? ")
    Press(c, "y")
    testing.expect(t, !OptionIsSet(&s.options, "history-limit") && OptionNumber(s.global, "history-limit") == 700, c.message)
    Press(c, "d", "y")
    testing.expect_value(t, OptionNumber(&s.options, "history-limit"), 2000)

    // flags and choices go to the next value
    Go(c, CUSTOMIZE_SESSION, "mouse")
    Press(c, "Enter")
    testing.expect_value(t, OptionNumber(&s.options, "mouse"), 1)
    Press(c, "s")
    testing.expect_value(t, OptionNumber(&s.options, "mouse"), 0)
    Go(c, CUSTOMIZE_WINDOW, "mode-keys")
    Press(c, "w")
    testing.expect_value(t, ValueText(&s.current.options, "mode-keys"), "vi")

    // a user option and an item of an array; text with what a command would read into
    Go(c, CUSTOMIZE_SESSION, "@mine")
    Press(c, "S")
    Type(c, "a; b #{x} 'c'")
    testing.expect_value(t, OptionText(s.global, "@mine"), "a; b #{x} 'c'")
    Go(c, CUSTOMIZE_SERVER, "command-alias")
    Press(c, "Enter")
    Type(c, "zz=list-keys")
    testing.expect(t, strings.has_suffix(OptionText(&sv.global, "command-alias"), "zz=list-keys"), c.message)

    // a key: its command, note and repeat flag, then back to the default, then gone
    d_key, _ := KeyFromName("d")
    Go(c, CUSTOMIZE_TABLES + int(KeyTable.PREFIX), "d", 1)
    shown = Screen(c)
    testing.expectf(t, strings.contains(shown, "Command: detach-client") && strings.contains(shown, "This key is in the prefix table."), "%s", shown)
    Press(c, "Enter")
    Type(c, "display-message 'x y'")
    testing.expect_value(t, BindingFind(bindings, d_key), "display-message 'x y'")
    testing.expectf(t, strings.contains(Screen(c), "The default is: detach-client"), "%s", Screen(c))
    c.tree.current.pane = 2
    Press(c, "Enter")
    Type(c, "Say \"it\"")
    testing.expect_value(t, BindingNote(BindingGet(bindings, d_key)), "Say \"it\"")
    c.tree.current.pane = 3
    Press(c, "Enter")
    testing.expect(t, BindingGet(bindings, d_key).repeat, c.message)
    Press(c, "d", "y")
    testing.expect_value(t, BindingFind(bindings, d_key), "detach-client")
    testing.expect(t, !BindingGet(bindings, d_key).repeat)
    Go(c, CUSTOMIZE_TABLES + int(KeyTable.PREFIX), "d")
    Press(c, "u", "y")
    testing.expect(t, BindingGet(bindings, d_key) == nil, c.message)

    // tagged lines; a search opens what holds the line it finds
    Go(c, CUSTOMIZE_SESSION, "mouse")
    Press(c, "Enter")
    Press(c, "t")
    Go(c, CUSTOMIZE_SESSION, "@mine")
    Press(c, "t", "D")
    testing.expect_value(t, TreeQuestion(&c.tree, &sv), "Reset 2 tagged to default? ")
    Press(c, "y")
    testing.expect(t, !OptionIsSet(&s.options, "mouse") && OptionText(s.global, "@mine") == "", c.message)
    c.tree.toggled_count = 0
    c.tree.current = {kind = .HEADING, session = CUSTOMIZE_SERVER}
    Press(c, "C-s")
    Type(c, "status-left-length")
    testing.expectf(t, strings.contains(Screen(c), "status-left-length: 10"), "%s", Screen(c))
    Press(c, "q")
    testing.expect(t, !c.tree.open)
}
