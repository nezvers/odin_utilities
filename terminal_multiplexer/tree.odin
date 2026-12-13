package mux

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

// `choose-tree`, after `mode-tree.c` and `window-tree.c` of tmux 3.6: the sessions, windows and panes as a tree with a preview under it. In tmux it is a mode of
// a pane (the default keys zoom it, `-Z`); here every client has its own over the whole window area. Only what is expanded, where the cursor is and the settings
// are kept (by ids): the lines are made from the server each time, so nothing in them can be of a window that is gone.

TREE_TOGGLED_MAX :: 256
TREE_TEXT_MAX :: 512
TREE_TAGGED_MAX :: 64

TreeKind :: enum u8 {
    SESSION,
    WINDOW,
    PANE,
    BUFFER,                                              // `choose-buffer`: `pane` is the buffer's number
    CLIENT,                                              // `choose-client`: `pane` is the client's slot
    HEADING,                                             // `customize-mode` (see `customize.odin`): `session` is the part of the list
    OPTION,                                              // `window` is the option, `pane` 1 + the key of an array item
    BINDING,                                             // `session` is the table, `window` the key, `pane` 1 command, 2 note, 3 repeat
}

// What the list is of.
TreeMode :: enum u8 {
    WINDOWS,
    BUFFERS,
    CLIENTS,
    CUSTOMIZE,
}

// One thing of the tree by its ids; the ones its kind has no use for are 0.
TreeItem :: struct {
    kind: TreeKind,
    session, window, pane: int,
}

TreePreview :: enum u8 {
    NORMAL,
    OFF,
    BIG,
}

TreeSort :: enum u8 {
    INDEX,
    NAME,
}

Tree :: struct {
    open: bool,
    mode: TreeMode,
    home: int,                                           // the id of the client's session when the list opened
    tagged: [TREE_TAGGED_MAX]TreeItem,                   // `t`: what `X`, `D` and `P` work on
    tagged_count: int,
    asking_tagged: bool,                                 // the question is about the tagged lines (`X`)
    start: TreeKind,                                     // what is selected first and what is expanded: `-s` sessions, `-w` windows, neither panes
    toggled: [TREE_TOGGLED_MAX]TreeItem,                 // the items that are not expanded the way `start` says
    toggled_count: int,
    current: TreeItem,
    line: int,                                           // where it was, for when it is gone
    offset: int,                                         // the first line shown
    scroll: int,                                         // `<` and `>`: the preview shows other windows or panes
    preview: TreePreview,
    sort: TreeSort,
    reversed: bool,
    asking: bool,                                        // "Kill ...? " is on the status line
    pressed: time.Tick,                                  // the last press of the mouse on a line, for the double click
    pressed_line: int,
    template, format, filter: [TREE_TEXT_MAX]u8,         // "": tmux's own
    template_length, format_length, filter_length: int,
    no_matches: bool,                                    // the filter passes nothing: everything is shown
    search: PromptText,                                  // what `/` asked for, "": nothing yet
    find: PromptText,                                    // `find-window`: only panes with this in their name, title or screen
    open_all: bool,                                      // a search walks everything
    bindings: ^Bindings,                                 // `customize-mode`: the keys it lists
    editing: TreeItem,                                   // and what its prompt asks about
    editing_scope: CustomizeScope,
    ask: CustomizeAsk,                                   // what `y` will do
}

// A line of the tree as it is now.
@(private)
TreeLine :: struct {
    item: TreeItem,
    session: ^Session,
    window: ^Window,                                     // nil for a session
    pane: int,                                           // the place of the pane in its window, -1: not a pane
    depth: int,
    children, expanded, last: bool,
    parent: int,                                         // its line, -1: a session
    name: string,
    option: string,                                      // of an OPTION line, without an array key
    binding: ^Binding,                                   // of a BINDING line
}

// `choose-tree [-NrswZ] [-F format] [-f filter] [-O index|name] [-t target] [template]`
@(private)
CmdChooseTree :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("F:f:GNO:rst:wyZ", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.home == nil {
        c.message = "no client"
        return false
    }
    if a.present['t'] {
        if _, found := TargetSession(c, a.value['t']); !found {
            return false
        }
    }
    t: ^Tree = &c.tree
    t^ = {open = true, pressed_line = -1}
    t.start = .SESSION if a.present['s'] else .WINDOW if a.present['w'] else .PANE
    t.preview = .OFF if a.present['N'] else .NORMAL
    t.sort = .NAME if a.value['O'] == "name" else .INDEX
    t.reversed = a.present['r']
    t.template_length = copy(t.template[:], a.positional[0] if len(a.positional) > 0 else "")
    t.format_length = copy(t.format[:], a.value['F'])
    t.filter_length = copy(t.filter[:], a.value['f'])

    s: ^Session = c.home
    w: ^Window = s.current
    t.current = {kind = .SESSION, session = s.id}
    if t.start != .SESSION {
        t.current = {kind = .WINDOW, session = s.id, window = w.id}
        if t.start == .PANE && w.count > 1 {
            t.current = {kind = .PANE, session = s.id, window = w.id, pane = WindowActive(w).id}
        }
    }
    lines: []TreeLine = TreeLines(t, s.server)
    t.line = max(TreeFind(t, lines), 0)
    return true
}

@(private)
TreeExpanded :: proc(t: ^Tree, item: TreeItem) -> bool {
    expanded: bool = item.kind == .PANE || (item.kind == .SESSION && t.start != .SESSION) || (item.kind == .WINDOW && t.start == .PANE)
    if t.open_all {
        return true
    }
    if slice.contains(t.toggled[:t.toggled_count], item) {
        return !expanded
    }
    return expanded
}

@(private)
TreeSetExpanded :: proc(t: ^Tree, item: TreeItem, expanded: bool) {
    if TreeExpanded(t, item) == expanded {
        return
    }
    if i, found := slice.linear_search(t.toggled[:t.toggled_count], item); found {
        t.toggled_count -= 1
        t.toggled[i] = t.toggled[t.toggled_count]
    } else if t.toggled_count < TREE_TOGGLED_MAX {
        t.toggled[t.toggled_count] = item
        t.toggled_count += 1
    }
}

// True when the pane passes `-f`.
@(private)
TreeFiltered :: proc(filter: string, s: ^Session, w: ^Window, pane: int) -> bool {
    return filter == "" || FormatTrue(FormatExpand({s, w, pane}, filter))
}

// True when the pane has what `find-window` looks for, or nothing is looked for.
@(private)
TreeHasFound :: proc(t: ^Tree, w: ^Window, pane: int) -> bool {
    text: string = PromptTextGet(&t.find)
    p: ^Pane = w.panes[pane]
    if text == "" || strings.contains(FormatExpand({window = w, pane = -1}, "#{window_name}"), text) || strings.contains(vt_lib.VtTitle(&p.vt), text) {
        return true
    }
    for row in 0 ..< p.vt.rows {
        b: strings.Builder = strings.builder_make(context.temp_allocator)
        for cell in vt_lib.VtRow(&p.vt, row) {
            if cell.part != .TAIL {
                strings.write_rune(&b, ' ' if cell.character == 0 else cell.character)
            }
        }
        if strings.contains(strings.to_string(b), text) {
            return true
        }
    }
    return false
}

// `find-window [-t target] match`: the tree with only what has `match` in it.
@(private)
CmdFindWindow :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("CNTiZrt:", args)
    if !ok {
        c.message = reason
        return false
    }
    if len(a.positional) != 1 {
        c.message = "find-window: usage: find-window match"
        return false
    }
    CmdChooseTree(c, nil) or_return
    if !PromptTextSet(&c.tree.find, a.positional[0]) {
        c.tree.open = false
        c.message = "find-window: too long"
        return false
    }
    // nothing found: the tree does not open
    if len(TreeLines(&c.tree, c.home.server)) == 0 {
        c.tree.open = false
    }
    return true
}

// The lines of the tree, in temp memory. A filter that nothing passes shows everything, as in tmux.
@(private)
TreeLines :: proc(t: ^Tree, sv: ^Server) -> []TreeLine {
    lines: [dynamic]TreeLine = make([dynamic]TreeLine, context.temp_allocator)
    sessions: [SERVER_SESSIONS_MAX]^Session
    count: int = copy(sessions[:], sv.sessions[:sv.count])               // by name
    if t.sort == .INDEX {
        slice.sort_by(sessions[:count], proc(a, b: ^Session) -> bool {return a.id < b.id})
    }
    if t.reversed {
        slice.reverse(sessions[:count])
    }
    if t.mode == .CUSTOMIZE {
        CustomizeLines(t, sv, &lines)
        return lines[:]
    }
    if t.mode != .WINDOWS {
        ChooserLines(t, sv, &lines)
        return lines[:]
    }
    filter: string = string(t.filter[:t.filter_length])
    t.no_matches = false
    for {
        for s in sessions[:count] {
            TreeSessionLines(t, &lines, s, filter)
        }
        if len(lines) > 0 || filter == "" {
            break
        }
        filter = ""
        t.no_matches = true
    }
    // the last session
    #reverse for &line in lines {
        if line.depth == 0 {
            line.last = true
            break
        }
    }
    return lines[:]
}

@(private)
TreeSessionLines :: proc(t: ^Tree, lines: ^[dynamic]TreeLine, s: ^Session, filter: string) {
    windows: [SESSION_WINDOWS_MAX]^Window
    count: int
    for w in s.windows[:s.count] {                       // by number
        for p in 0 ..< w.count {
            if TreeFiltered(filter, s, w, p) && TreeHasFound(t, w, p) {
                windows[count] = w
                count += 1
                break
            }
        }
    }
    if count == 0 {
        return
    }
    if t.sort == .NAME {
        // a window without a name is called after its program, as in the status line
        slice.sort_by(windows[:count], proc(a, b: ^Window) -> bool {
            return FormatExpand({window = a, pane = -1}, "#{window_name}") < FormatExpand({window = b, pane = -1}, "#{window_name}")
        })
    }
    if t.reversed {
        slice.reverse(windows[:count])
    }
    item: TreeItem = {kind = .SESSION, session = s.id}
    own: int = len(lines)
    append(lines, TreeLine{item = item, session = s, pane = -1, children = true, expanded = TreeExpanded(t, item), parent = -1, name = s.name})
    if !lines[own].expanded {
        return
    }
    for w, i in windows[:count] {
        TreeWindowLines(t, lines, s, w, own, i == count - 1, filter)
    }
}

@(private)
TreeWindowLines :: proc(t: ^Tree, lines: ^[dynamic]TreeLine, s: ^Session, w: ^Window, parent: int, last: bool, filter: string) {
    item: TreeItem = {kind = .WINDOW, session = s.id, window = w.id}
    own: int = len(lines)
    append(lines, TreeLine{
        item = item, session = s, window = w, pane = -1, depth = 1, children = true, expanded = TreeExpanded(t, item), last = last, parent = parent,
        name = fmt.tprintf("%d", WindowNumber(s, w)),
    })
    if !lines[own].expanded {
        return
    }
    base: int = OptionNumber(&w.options, "pane-base-index")
    for p in 0 ..< w.count {
        if TreeFiltered(filter, s, w, p) && TreeHasFound(t, w, p) {
            append(lines, TreeLine{
                item = {kind = .PANE, session = s.id, window = w.id, pane = w.panes[p].id}, session = s, window = w, pane = p, depth = 2, parent = own,
                name = fmt.tprintf("%d", p + base),
            })
        }
    }
    if len(lines) > own + 1 {
        lines[len(lines) - 1].last = true
    }
}

// The line of the current item, -1 when it is gone or hidden.
@(private)
TreeFind :: proc(t: ^Tree, lines: []TreeLine) -> int {
    for line, i in lines {
        if line.item == t.current {
            return i
        }
    }
    return -1
}

@(private)
TreeMove :: proc(t: ^Tree, lines: []TreeLine, to: int) {
    t.line = clamp(to, 0, len(lines) - 1)
    if t.current != lines[t.line].item {
        t.current, t.scroll = lines[t.line].item, 0
    }
}

// The lines on the screen and the current one among them, which is the one the cursor was on, or what is at its place now.
@(private)
TreeNow :: proc(t: ^Tree, sv: ^Server) -> (lines: []TreeLine, at: int) {
    lines = TreeLines(t, sv)
    if len(lines) == 0 {
        t.open = false
        return
    }
    found: int = TreeFind(t, lines)
    TreeMove(t, lines, found if found >= 0 else t.line)
    return lines, t.line
}

// The rows of the list when the tree and its preview have `rows` (tmux's `mode_tree_set_height`).
@(private)
TreeHeight :: proc(preview: TreePreview, rows: int, lines: int) -> int {
    height: int = rows
    switch preview {
    case .NORMAL:
        height = rows / 3 * 2
        if height > lines {
            height = rows / 2
        }
        if height < 10 {
            height = rows
        }
    case .BIG:
        height = max(min(rows / 4, lines), 2)
    case .OFF:
    }
    return rows if rows - height < 2 else height
}

@(private)
TreeIs :: proc(key: tui.Key, name: string) -> bool {
    other, _ := KeyFromName(name)
    return KeyEqual(key, other)
}

// What names a line for `template`: tmux's targets without the `=`.
@(private)
TreeTarget :: proc(line: TreeLine) -> string {
    switch line.item.kind {
    case .SESSION:
        return fmt.tprintf("%s:", line.session.name)
    case .WINDOW:
        return fmt.tprintf("%s:%d", line.session.name, WindowNumber(line.session, line.window))
    case .PANE:
        return fmt.tprintf("%%%d", line.item.pane)
    case .BUFFER, .CLIENT, .HEADING, .OPTION, .BINDING:
        return line.name
    }
    return ""
}

// Enter on a line: the tree closes and the client goes there, or `template` runs with the target.
@(private)
TreeChoose :: proc(c: ^CommandContext, line: TreeLine) {
    t: ^Tree = &c.tree
    if t.mode == .CUSTOMIZE {
        CustomizeEdit(c, line, .HERE)
        return
    }
    t.open = false
    if t.template_length > 0 {
        template: string = strings.clone(string(t.template[:t.template_length]), context.temp_allocator)
        CommandRunText(c, TemplateReplace(template, TreeTarget(line), 1))
        return
    }
    if t.mode != .WINDOWS {
        CommandRunText(c, fmt.tprintf("%s %s", "paste-buffer -p -b" if t.mode == .BUFFERS else "detach-client -t", line.name))
        return
    }
    CommandRunText(c, fmt.tprintf("switch-client -t '$%d'", line.item.session))
    if line.window == nil || c.home == nil || c.home.id != line.item.session {
        return
    }
    SessionSetCurrent(c.home, line.window)
    if line.pane >= 0 {
        WindowSetActive(line.window, line.pane)
    }
}

// `x` and then `y`. The last pane of a window takes the window with it, the last window the session.
@(private)
TreeKill :: proc(c: ^CommandContext, line: TreeLine) {
    kind: TreeKind = line.item.kind
    if kind == .PANE && line.window.count == 1 {
        kind = .WINDOW
    }
    if kind == .WINDOW && line.session.count == 1 {
        kind = .SESSION
    }
    switch kind {
    case .SESSION:
        CommandRunText(c, fmt.tprintf("kill-session -t '$%d'", line.item.session))
    case .WINDOW:
        CommandRunText(c, fmt.tprintf("kill-window -t '$%d:%d'", line.item.session, WindowNumber(line.session, line.window)))
    case .PANE:
        CommandRunText(c, fmt.tprintf("kill-pane -t %%%d", line.item.pane))
    case .BUFFER, .CLIENT, .HEADING, .OPTION, .BINDING:
    }
}

// The question on the status line while one is open.
TreeQuestion :: proc(t: ^Tree, sv: ^Server) -> string {
    if !t.open || !t.asking {
        return ""
    }
    lines, at := TreeNow(t, sv)
    if len(lines) == 0 {
        return ""
    }
    if t.asking_tagged && t.mode != .CUSTOMIZE {
        return fmt.tprintf("Kill %d tagged? ", t.tagged_count)
    }
    line: TreeLine = lines[at]
    if t.mode == .CUSTOMIZE {
        return CustomizeQuestion(t, line)
    }
    switch line.item.kind {
    case .SESSION:
        return fmt.tprintf("Kill session %s? ", line.name)
    case .WINDOW:
        return fmt.tprintf("Kill window %s? ", line.name)
    case .PANE:
        return fmt.tprintf("Kill pane %s? ", line.name)
    case .BUFFER, .CLIENT, .HEADING, .OPTION, .BINDING:
    }
    return ""
}

// Runs `action` for every tagged line that is still there; the tags go.
@(private)
TreeEachTagged :: proc(c: ^CommandContext, action: proc(c: ^CommandContext, line: TreeLine)) {
    t: ^Tree = &c.tree
    tagged: [TREE_TAGGED_MAX]TreeItem = t.tagged
    count: int = t.tagged_count
    t.tagged_count = 0
    for item in tagged[:count] {
        // the lines are made again each time: what one action took may have been others too
        for line in TreeLines(t, c.home.server) {
            if line.item == item {
                action(c, line)
                break
            }
        }
    }
}

// A key while the tree is open (after the prefix key keys do what they always do).
TreeKey :: proc(c: ^CommandContext, key: tui.Key) {
    t: ^Tree = &c.tree
    lines, at := TreeNow(t, c.home.server)
    if len(lines) == 0 {
        return
    }
    line: TreeLine = lines[at]
    if t.asking {
        t.asking = false
        if TreeIs(key, "y") || TreeIs(key, "Y") {
            if t.mode == .CUSTOMIZE {
                CustomizeYes(c, line)
            } else if t.asking_tagged {
                TreeEachTagged(c, TreeKill)
            } else {
                TreeKill(c, line)
            }
        }
        t.asking_tagged = false
        return
    }
    // the digits and then M-a to M-z choose a line
    chosen: int = -1
    if key.code == .CHARACTER && key.modifiers == {} && key.character >= '0' && key.character <= '9' {
        chosen = int(key.character - '0')
    } else if key.code == .CHARACTER && key.modifiers == {.ALT} && key.character >= 'a' && key.character <= 'z' {
        chosen = 10 + int(key.character - 'a')
    }
    if chosen >= 0 {
        if chosen < len(lines) {
            TreeChoose(c, lines[chosen])
        }
        return
    }
    rows: int = (c.rows if c.rows > 0 else c.home.rows + StatusRows(c.home)) - StatusRows(c.home)
    page: int = TreeHeight(t.preview, rows, len(lines))
    if ChooserKey(c, line, key) || CustomizeKey(c, line, key) {
        return
    }
    switch {
    case TreeIs(key, "q") || TreeIs(key, "Escape") || TreeIs(key, "C-g"):
        t.open = false
    case TreeIs(key, "Enter"):
        TreeChoose(c, line)
    case TreeIs(key, "Up") || TreeIs(key, "k") || TreeIs(key, "C-p"):
        TreeMove(t, lines, at - 1 if at > 0 else len(lines) - 1)
    case TreeIs(key, "Down") || TreeIs(key, "j") || TreeIs(key, "C-n"):
        TreeMove(t, lines, (at + 1) % len(lines))
    case TreeIs(key, "PPage") || TreeIs(key, "C-b"):
        TreeMove(t, lines, at - page)
    case TreeIs(key, "NPage") || TreeIs(key, "C-f"):
        TreeMove(t, lines, at + page)
    case TreeIs(key, "g") || TreeIs(key, "Home"):
        TreeMove(t, lines, 0)
    case TreeIs(key, "G") || TreeIs(key, "End"):
        TreeMove(t, lines, len(lines) - 1)
    case TreeIs(key, "Left") || TreeIs(key, "h") || TreeIs(key, "-"):
        // an item with nothing to hide goes to the one it is in
        to: int = at if line.children && line.expanded else line.parent
        if to < 0 {
            TreeMove(t, lines, max(at - 1, 0))
        } else {
            TreeSetExpanded(t, lines[to].item, false)
            TreeMove(t, lines, to)
        }
    case TreeIs(key, "Right") || TreeIs(key, "l") || TreeIs(key, "+"):
        if !line.children || line.expanded {
            TreeMove(t, lines, min(at + 1, len(lines) - 1))
        } else {
            TreeSetExpanded(t, line.item, true)
        }
    case TreeIs(key, "M--") || TreeIs(key, "M-+"):
        for other in lines {
            if other.item.kind == .SESSION || other.item.kind == .HEADING {
                TreeSetExpanded(t, other.item, TreeIs(key, "M-+"))
            }
        }
        // the cursor goes to its session when what it was on is hidden
        if line.item.kind != .SESSION && line.item.kind != .HEADING && TreeIs(key, "M--") {
            t.current = {kind = .HEADING if t.mode == .CUSTOMIZE else .SESSION, session = line.item.session}
        }
    case TreeIs(key, "/") || TreeIs(key, "?") || TreeIs(key, "C-s"):
        PromptSearch(c)
    case TreeIs(key, "n"):
        TreeSearch(c, 1)
    case TreeIs(key, "N"):
        TreeSearch(c, -1)
    case TreeIs(key, "t"):
        if i, tagged := slice.linear_search(t.tagged[:t.tagged_count], line.item); tagged {
            t.tagged_count -= 1
            t.tagged[i] = t.tagged[t.tagged_count]
        } else if t.tagged_count < TREE_TAGGED_MAX {
            t.tagged[t.tagged_count] = line.item
            t.tagged_count += 1
        }
        TreeMove(t, lines, min(at + 1, len(lines) - 1))
    case TreeIs(key, "T"):
        t.tagged_count = 0
    case TreeIs(key, "C-t"):
        t.tagged_count = 0
        for other in lines {
            if other.depth == 0 && t.tagged_count < TREE_TAGGED_MAX {
                t.tagged[t.tagged_count] = other.item
                t.tagged_count += 1
            }
        }
    case TreeIs(key, "f") && t.mode == .WINDOWS:
        PromptFilter(c)
    case TreeIs(key, "X") && t.mode == .WINDOWS && t.tagged_count > 0:
        t.asking, t.asking_tagged = true, true
    case TreeIs(key, "x") && t.mode == .WINDOWS:
        t.asking = true
    case TreeIs(key, "v"):
        switch t.preview {
        case .OFF:
            t.preview = .BIG
        case .NORMAL:
            t.preview = .OFF
        case .BIG:
            t.preview = .NORMAL
        }
    case TreeIs(key, "O"):
        t.sort = .NAME if t.sort == .INDEX else .INDEX
    case TreeIs(key, "r"):
        t.reversed = !t.reversed
    case TreeIs(key, "<"):
        t.scroll -= 1
    case TreeIs(key, ">"):
        t.scroll += 1
    }
}

// Goes to the next line (`step` 1) or the one before (-1) that has the searched text, as tmux's `mode_tree_search_forward` and `_backward`: through the whole tree,
// also what is hidden, round the ends, and opens what the line found is in. A session is looked for by its name, a window by its name, a pane by its program.
// A search without capitals takes both cases.
@(private)
TreeSearch :: proc(c: ^CommandContext, step: int) {
    t: ^Tree = &c.tree
    text: string = PromptTextGet(&t.search)
    if text == "" {
        return
    }
    whole: Tree = t^
    whole.start, whole.toggled_count = .PANE, 0           // everything open
    whole.open_all = true
    lines: []TreeLine = TreeLines(&whole, c.home.server)
    at: int = TreeFind(&whole, lines)
    if at < 0 {
        return
    }
    lower: bool = strings.to_lower(text, context.temp_allocator) == text
    for i := 1; i < len(lines); i += 1 {
        line: TreeLine = lines[(at + i * step + len(lines)) % len(lines)]
        name: string
        switch line.item.kind {
        case .SESSION:
            name = line.session.name
        case .WINDOW:
            name = FormatExpand({line.session, line.window, -1}, "#{window_name}")
        case .PANE:
            name = FormatExpand({line.session, line.window, line.pane}, "#{pane_current_command}")
        case .BUFFER:
            name = ChooserBuffer(line)
        case .CLIENT, .HEADING, .OPTION, .BINDING:
            name = line.name
        }
        if lower {
            name = strings.to_lower(name, context.temp_allocator)
        }
        if !strings.contains(name, text) {
            continue
        }
        if line.item.kind == .WINDOW || line.item.kind == .PANE {
            TreeSetExpanded(t, {kind = .SESSION, session = line.item.session}, true)
        }
        if line.item.kind == .PANE {
            TreeSetExpanded(t, {kind = .WINDOW, session = line.item.session, window = line.item.window}, true)
        }
        if t.mode == .CUSTOMIZE {
            for up := line.parent; up >= 0; up = lines[up].parent {
                TreeSetExpanded(t, lines[up].item, true)
            }
        }
        t.current, t.scroll = line.item, 0
        t.line = max(TreeFind(t, TreeLines(t, c.home.server)), 0)
        return
    }
}

// The answer to `(search)`; none (also by leaving the prompt) forgets what was searched.
@(private)
TreeSearchFor :: proc(c: ^CommandContext, text: string) {
    if !c.tree.open || !PromptTextSet(&c.tree.search, text) {
        c.tree.search.length = 0
        return
    }
    TreeSearch(c, 1)
}

// The mouse while the tree is open, `y` counted from the top of the tree: the wheel moves, a click selects a line, a second one chooses it.
TreeMouse :: proc(c: ^CommandContext, mouse: tui.Mouse) {
    t: ^Tree = &c.tree
    lines, at := TreeNow(t, c.home.server)
    if len(lines) == 0 || t.asking {
        return
    }
    #partial switch mouse.kind {
    case .WHEEL_UP:
        TreeMove(t, lines, at - 1)
    case .WHEEL_DOWN:
        TreeMove(t, lines, at + 1)
    case .PRESS:
        rows: int = (c.rows if c.rows > 0 else c.home.rows + StatusRows(c.home)) - StatusRows(c.home)
        i: int = t.offset + mouse.y
        if mouse.button != .LEFT || mouse.y < 0 || mouse.y >= TreeHeight(t.preview, rows, len(lines)) || i >= len(lines) {
            return
        }
        now: time.Tick = time.tick_now()
        again: bool = i == t.pressed_line && time.tick_diff(t.pressed, now) < MOUSE_DOUBLE_CLICK
        TreeMove(t, lines, i)
        t.pressed, t.pressed_line = now, i
        if again {
            TreeChoose(c, lines[i])
        }
    }
}

// What follows the name on a line.
@(private)
TreeText :: proc(t: ^Tree, line: TreeLine) -> string {
    if t.mode == .CUSTOMIZE {
        return CustomizeText(t, line)
    }
    if t.mode != .WINDOWS {
        return ChooserText(line)
    }
    format: string = string(t.format[:t.format_length])
    if format == "" {
        switch line.item.kind {
        case .SESSION:
            format = "#{session_windows} windows#{?session_grouped, (group #{session_group}: #{session_group_list}),}#{?session_attached, (attached),}"
        case .WINDOW:
            format = "#{window_name}#{window_flags}" +
                "#{?#{&&:#{==:#{window_panes},1},#{&&:#{pane_title},#{!=:#{pane_title},#{host_short}}}},: \"#{pane_title}\",}"
        case .PANE:
            format = "#{pane_current_command}#{?pane_active,*,}#{?#{&&:#{pane_title},#{!=:#{pane_title},#{host_short}}},: \"#{pane_title}\",}"
        case .BUFFER, .CLIENT, .HEADING, .OPTION, .BINDING:
        }
    }
    w: ^Window = line.window if line.window != nil else line.session.current
    return FormatExpand({line.session, w, line.pane}, format)
}

// The tree on the rows from `y`, `rows` of them, over the whole width.
TreeDraw :: proc(tree: ^Tree, sv: ^Server, t: ^tui.Tui, y: int, rows: int) {
    lines, at := TreeNow(tree, sv)
    if len(lines) == 0 || rows <= 0 {
        return
    }
    width: int = t.columns
    height: int = TreeHeight(tree.preview, rows, len(lines))
    tree.offset = clamp(tree.offset, max(at - height + 1, 0), at)
    s: ^Session = lines[at].session
    selected: tui.Style = StyleOption(&s.current.options, {s, s.current, -1}, "mode-style", {})

    // the keys of the lines are as wide as the widest one, the names of windows and panes end in one column
    key_width: int = 4 if len(lines) <= 10 else 6
    names: [3]int
    for line in lines {
        if line.depth > 0 && tree.mode != .CUSTOMIZE {
            names[line.depth] = max(names[line.depth], len(line.name))
        }
    }
    for row in 0 ..< height {
        i: int = tree.offset + row
        if i >= len(lines) {
            break
        }
        line: TreeLine = lines[i]
        b: strings.Builder = strings.builder_make(context.temp_allocator)
        if i < 10 {
            fmt.sbprintf(&b, "(%d)", i)
        } else if i < 36 {
            fmt.sbprintf(&b, "(M-%c)", rune('a' + i - 10))
        }
        for strings.builder_len(b) < key_width {
            strings.write_byte(&b, ' ')
        }
        customize: bool = tree.mode == .CUSTOMIZE
        symbol: string = ("  " if customize && line.depth == 1 else "") if !line.children else "- " if line.expanded else "+ "     // only panes have nothing under them
        if line.depth > 0 {
            for _ in 1 ..< line.depth {
                strings.write_string(&b, "    " if lines[line.parent].last else "│   ")
            }
            strings.write_string(&b, "└─> " if line.last else "├─> ")
        }
        strings.write_string(&b, symbol)
        for _ in len(line.name) ..< names[line.depth] {
            strings.write_byte(&b, ' ')
        }
        strings.write_string(&b, line.name)
        if slice.contains(tree.tagged[:tree.tagged_count], line.item) {
            strings.write_byte(&b, '*')
        }
        text: string = TreeText(tree, line)
        if !customize || text != "" {
            strings.write_string(&b, ": ")
        }

        style: tui.Style = selected if i == at else tui.Style{}
        if i == at {
            for x in 0 ..< width {
                tui.TuiPut(t, x, y + row, ' ', style)
            }
        }
        x: int = tui.TuiTextWidth(strings.to_string(b))
        tui.TuiText(t, 0, y + row, strings.to_string(b), style)
        for segment in StyleSegments(text, style) {
            tui.TuiText(t, x, y + row, segment.text, segment.style)
            x += tui.TuiTextWidth(segment.text)
        }
    }
    tui.TuiCursor(t, 0, y + at - tree.offset, false)

    if tree.preview == .OFF || rows <= 4 || height < 2 || rows - height <= 4 || width <= 4 {
        return
    }
    top: int = y + height
    tui.TuiBox(t, tui.TuiRect(0, top, width, rows - height), .SINGLE, {})
    if tree.mode == .CUSTOMIZE {
        name: string = fmt.tprintf(" %s ", lines[at].name)
        if width - 2 >= tui.TuiTextWidth(name) - 1 {
            tui.TuiText(t, 1, top, name, {})
        }
        CustomizeDraw(tree, t, lines[at], tui.TuiRect(2, top + 1, width - 4, rows - height - 2))
        return
    }
    sorting: string = "name" if tree.sort == .NAME || tree.mode == .CLIENTS else "index" if tree.mode == .WINDOWS else "time"
    filtered: string = "" if tree.filter_length == 0 && PromptTextGet(&tree.find) == "" else " (filter: no matches)" if tree.no_matches else " (filter: active)"
    title: string = fmt.tprintf(" %s (sort: %s%s)%s ", lines[at].name, sorting, ", reversed" if tree.reversed else "", filtered)
    if width - 2 >= tui.TuiTextWidth(title) - 1 {
        tui.TuiText(t, 1, top, title, {})
    }
    TreePreviewDraw(tree, t, lines[at], tui.TuiRect(2, top + 1, width - 4, rows - height - 2))
}

// The screen of a pane in `area`, around its cursor (tmux's `screen_write_preview`).
@(private)
PreviewPane :: proc(t: ^tui.Tui, p: ^Pane, area: tui.Rect) {
    from_x, from_y: int
    if .CURSOR_VISIBLE in p.vt.modes {
        from_x = 0 if p.vt.cursor.x < area.width / 3 else p.vt.cursor.x - area.width / 3
        from_y = 0 if p.vt.cursor.y < area.height / 3 else p.vt.cursor.y - area.height / 3
        from_x = clamp(from_x, 0, max(p.vt.columns - area.width, 0))
        from_y = clamp(from_y, 0, max(p.vt.rows - area.height, 0))
    }
    for row in 0 ..< min(area.height, p.vt.rows - from_y) {
        cells: []tui.Cell = vt_lib.VtRow(&p.vt, from_y + row)
        vt_lib.VtDrawRow(&p.vt, t, cells[from_x:min(from_x + area.width, len(cells))], area.x, area.y + row)
    }
}

@(private)
PreviewLabel :: proc(t: ^tui.Tui, area: tui.Rect, label: string, style: tui.Style) {
    length: int = tui.TuiTextWidth(label)
    if area.width == 0 || area.height == 1 || length > area.width {
        return
    }
    x: int = (area.width - length + 1) / 2
    y: int = (area.height + 1) / 2
    if x > 1 && x + length < area.width - 1 && area.height >= 3 {
        box: tui.Rect = tui.TuiRect(area.x + x - 1, area.y + y - 1, length + 2, 3)
        tui.TuiFill(t, box, ' ', {})
        tui.TuiBox(t, box, .SINGLE, {})
    }
    tui.TuiText(t, area.x + x, area.y + y, label, style)
}

// A pane alone; the windows of a session or the panes of a window side by side, as many as are 24 wide, around the current one.
@(private)
TreePreviewDraw :: proc(tree: ^Tree, t: ^tui.Tui, line: TreeLine, area: tui.Rect) {
    if area.width <= 0 || area.height <= 0 {
        return
    }
    if line.item.kind == .BUFFER {
        ChooserBufferPreview(line, t, area)
        return
    }
    if line.item.kind == .CLIENT {
        PreviewPane(t, WindowActive(line.session.current), area)
        return
    }
    if line.pane >= 0 {
        PreviewPane(t, line.window.panes[line.pane], area)
        return
    }
    s: ^Session = line.session
    w: ^Window = line.window
    total, current: int
    if w == nil {
        total = s.count
        for other, i in s.windows[:s.count] {
            if other == s.current {
                current = i
            }
        }
    } else {
        total, current = w.count, w.active
    }
    visible: int = max(area.width / 24, 1) if area.width / total < 24 else total
    start: int = 0 if current < visible else total - visible if current >= total - visible else current - visible / 2
    tree.scroll = clamp(tree.scroll, -start, total - start - visible)
    start += tree.scroll
    left, right: bool = start != 0, start + visible != total
    arrows: int = (3 if left else 0) + (3 if right else 0)
    if arrows > 0 && area.width <= arrows {
        left, right, arrows = false, false, 0
    }
    each: int = (area.width - arrows) / visible
    remaining: int = area.width - arrows - visible * each
    if each == 0 {
        return
    }
    Divider :: proc(t: ^tui.Tui, x: int, area: tui.Rect) {
        for y in 0 ..< area.height {
            tui.TuiPut(t, x, area.y + y, '│', {})
        }
    }
    if left {
        Divider(t, area.x + 2, area)
        tui.TuiPut(t, area.x, area.y + area.height / 2, '<', {})
    }
    if right {
        Divider(t, area.x + area.width - 3, area)
        tui.TuiPut(t, area.x + area.width - 1, area.y + area.height / 2, '>', {})
    }
    for i in 0 ..< visible {
        place: int = start + i
        width: int = each + remaining if i == visible - 1 else each - 1
        part: tui.Rect = tui.TuiRect(area.x + (3 if left else 0) + i * each, area.y, width, area.height)
        style: tui.Style = {fg = PaneColour(s, place == current)}
        label: string
        if w == nil {
            window: ^Window = s.windows[place]
            PreviewPane(t, WindowActive(window), part)
            label = fmt.tprintf(" %d:%s ", WindowNumber(s, window), FormatExpand({s, window, -1}, "#{window_name}"))
            if tui.TuiTextWidth(label) > width {
                label = fmt.tprintf(" %d ", WindowNumber(s, window))
            }
        } else {
            PreviewPane(t, w.panes[place], part)
            label = fmt.tprintf(" %d ", place + OptionNumber(&w.options, "pane-base-index"))
        }
        PreviewLabel(t, part, label, style)
        if i != visible - 1 {
            Divider(t, part.x + width, area)
        }
    }
}

// The tree as tmux 3.6 shows it for the same sessions, and what the keys do in it.
@(test)
ChooseTreeTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    for text in ([]string{
        "new-session -d -x 80 -y 24 -s alpha -n edit", "split-window -h -t alpha:", "new-window -d -n logs -t alpha:",
        "new-session -d -x 80 -y 24 -s beta -n sh", "switch-client -t alpha",
    }) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }

    // the tree as lines of text, without what follows the names
    Shown :: proc(c: ^CommandContext) -> string {
        backend: tui.MemoryBackend
        tui.MemoryBackendInit(&backend, 80, 24, context.temp_allocator)
        screen: tui.Tui
        cells: []tui.Cell = make([]tui.Cell, 80 * 24 * 2, context.temp_allocator)
        output: [4096]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        TreeDraw(&c.tree, c.server, &screen, 0, 23)
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        row: [512]byte
        for y in 0 ..< 23 {
            text: string = tui.TuiRowText(&screen, y, row[:])
            if !strings.has_prefix(text, "(") && !strings.has_prefix(text, "┌") {
                continue
            }
            if colon := strings.index(text, ": "); colon >= 0 && text[0] == '(' {
                text = text[:colon]
            }
            fmt.sbprintfln(&out, "%d %s", y, strings.trim_right(text, " ─┐"))
        }
        return strings.to_string(out)
    }
    Press :: proc(c: ^CommandContext, name: string) {
        key, _ := KeyFromName(name)
        ClientKey(c, key)
    }

    testing.expect(t, CommandRunText(&c, "choose-tree -Zw"), c.message)
    testing.expect_value(t, Shown(&c), "0 (0) - alpha\n1 (1) ├─> + 0\n2 (2) └─> + 1\n3 (3) - beta\n4 (4) └─> + 0\n11 ┌ 0 (sort: index)\n")
    Press(&c, "Right")
    testing.expect_value(t, Shown(&c),
        "0 (0) - alpha\n1 (1) ├─> - 0\n2 (2) │   ├─> 0\n3 (3) │   └─> 1\n4 (4) └─> + 1\n5 (5) - beta\n6 (6) └─> + 0\n11 ┌ 0 (sort: index)\n")
    Press(&c, "v")
    testing.expect(t, !strings.contains(Shown(&c), "┌"))
    Press(&c, "Left")
    testing.expect_value(t, Shown(&c), "0 (0) - alpha\n1 (1) ├─> + 0\n2 (2) └─> + 1\n3 (3) - beta\n4 (4) └─> + 0\n")
    Press(&c, "Left")                                    // from a window that shows nothing to its session
    testing.expect_value(t, Shown(&c), "0 (0) + alpha\n1 (1) - beta\n2 (2) └─> + 0\n")

    // a digit chooses a line
    Press(&c, "2")
    testing.expect(t, !c.tree.open)
    testing.expect_value(t, c.home.name, "beta")

    testing.expect(t, CommandRunText(&c, "choose-tree -Zs"), c.message)
    testing.expect_value(t, Shown(&c), "0 (0) + alpha\n1 (1) + beta\n11 ┌ beta (sort: index)\n")
    Press(&c, "k")
    Press(&c, "Right")
    Press(&c, "j")
    Press(&c, "j")                                       // alpha:1
    Press(&c, "Enter")
    testing.expect_value(t, c.home.name, "alpha")
    testing.expect_value(t, WindowNumber(c.home, c.home.current), 1)

    // a click selects a line, a second one on it chooses it
    testing.expect(t, CommandRunText(&c, "set -g mouse on"), c.message)
    testing.expect(t, CommandRunText(&c, "choose-tree -Zs"), c.message)
    click: tui.Mouse = {kind = .PRESS, button = .LEFT, x = 3, y = 1}
    ClientMouse(&c, click)
    testing.expect(t, c.tree.open && c.tree.current.session != c.home.id)
    ClientMouse(&c, click)
    testing.expect(t, !c.tree.open)
    testing.expect_value(t, c.home.name, "beta")
    testing.expect(t, CommandRunText(&c, "switch-client -t alpha"), c.message)

    // only "y" kills; a session whose only window goes with it
    testing.expect(t, CommandRunText(&c, "choose-tree -Zw"), c.message)
    Press(&c, "G")
    Press(&c, "x")
    testing.expect_value(t, TreeQuestion(&c.tree, &sv), "Kill window 0? ")
    Press(&c, "n")
    testing.expect_value(t, sv.count, 2)
    Press(&c, "x")
    Press(&c, "y")
    testing.expect_value(t, sv.count, 1)
    testing.expect(t, c.tree.open && !c.quit)
    testing.expect_value(t, Shown(&c), "0 (0) - alpha\n1 (1) ├─> + 0\n2 (2) └─> + 1\n11 ┌ 1 (sort: index)\n")

    // a pane of a window, and the window when it was the last one
    Press(&c, "k")
    Press(&c, "Right")
    Press(&c, "j")
    Press(&c, "x")
    testing.expect_value(t, TreeQuestion(&c.tree, &sv), "Kill pane 0? ")
    Press(&c, "y")
    testing.expect_value(t, c.home.windows[0].count, 1)
    Press(&c, "Escape")
    testing.expect(t, !c.tree.open)

    // the only window of a session takes the session with it, from anywhere; `new-window -k` can replace it
    testing.expect(t, CommandRunText(&c, "new-session -d -s gone"), c.message)
    testing.expect(t, CommandRunText(&c, "kill-window -t gone:0"), c.message)
    testing.expect(t, sv.count == 1 && !c.quit)
    testing.expect(t, CommandRunText(&c, "new-session -d -s gone"), c.message)
    testing.expect(t, CommandRunText(&c, "kill-pane -t gone:0.0"), c.message)
    testing.expect(t, sv.count == 1 && !c.quit)
    testing.expect(t, CommandRunText(&c, "new-session -d -s kept"), c.message)
    testing.expect(t, CommandRunText(&c, "new-window -d -k -t kept:0 -n again"), c.message)
    testing.expect(t, sv.count == 2 && !c.quit)
    kept: ^Session = ServerFindName(&sv, "kept")
    testing.expect(t, kept != nil && kept.count == 1 && kept.current != nil && kept.current.name == "again")
    testing.expect(t, CommandRunText(&c, "kill-session -t kept"), c.message)

    // the filter leaves the others out, a template gets the target
    testing.expect(t, CommandRunText(&c, "choose-tree -f '#{==:#{window_name},edit}' \"rename-window -t '%%' picked\""), c.message)
    testing.expect_value(t, Shown(&c), "0 (0) - alpha\n1 (1) └─> - 0\n2 (2)     └─> 0\n11 ┌ alpha (sort: index) (filter: active)\n")
    Press(&c, "1")
    testing.expect_value(t, c.home.windows[0].name, "picked")
}

// The lines tmux 3.6 went to for the same searches.
@(test)
ChooseTreeSearchTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
        shell, other, run: string = "cmd", "ping", "ping -n 30 127.0.0.1"
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
        shell, other, run: string = "sh", "cat", "cat"
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    for text in ([]string{
        "new-session -d -x 80 -y 24 -s alpha -n edit", fmt.tprintf("split-window -h -t alpha: '%s'", run), "new-window -d -n Logs -t alpha:",
        "new-session -d -x 80 -y 24 -s beta -n work", "switch-client -t alpha", "choose-tree -s",
    }) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    Type :: proc(c: ^CommandContext, text: string) {
        for r in text {
            key: tui.Key = {code = .CHARACTER, character = r}
            if r == '\r' {
                key = {code = .ENTER}
            } else if r == '\e' {
                key = {code = .ESCAPE}
            }
            ClientKey(c, key)
        }
    }
    // the cursor as `session`, `session:window` or `session:window.pane`
    At :: proc(c: ^CommandContext) -> string {
        lines: []TreeLine = TreeLines(&c.tree, c.server)
        line: TreeLine = lines[c.tree.line]
        switch line.item.kind {
        case .SESSION:
            return line.name
        case .WINDOW:
            return fmt.tprintf("%s:%s", line.session.name, line.name)
        case .PANE:
            return fmt.tprintf("%s:%d.%s", line.session.name, WindowNumber(line.session, line.window), line.name)
        case .BUFFER, .CLIENT, .HEADING, .OPTION, .BINDING:
        }
        return ""
    }
    testing.expect_value(t, At(&c), "alpha")

    // a window that is hidden is found, and a search without capitals takes both cases
    Type(&c, "/")
    testing.expect_value(t, PromptLabel(&c.prompt), "(search) ")
    Type(&c, "logs\r")
    testing.expect_value(t, At(&c), "alpha:1")
    Type(&c, "n")
    testing.expect_value(t, At(&c), "alpha:1")
    Type(&c, "/LOGS\r")
    testing.expect_value(t, At(&c), "alpha:1")

    // a pane is found by its program; `n` goes on round the end, `N` back
    Type(&c, fmt.tprintf("?%s\r", other))
    testing.expect_value(t, At(&c), "alpha:0.1")
    Type(&c, fmt.tprintf("/%s\r", shell))
    testing.expect_value(t, At(&c), "alpha:1.0")
    Type(&c, "n")
    testing.expect_value(t, At(&c), "beta:0.0")
    Type(&c, "NN")
    testing.expect_value(t, At(&c), "alpha:0.0")
    Type(&c, "/alpha\r")
    testing.expect_value(t, At(&c), "alpha")

    // nothing found, nothing asked for and a prompt that was left stay where they are
    Type(&c, "/zzz\rn")
    testing.expect_value(t, At(&c), "alpha")
    Type(&c, fmt.tprintf("/%s\r/\rn", shell))
    testing.expect_value(t, At(&c), "alpha:0.0")
    Type(&c, fmt.tprintf("/%s\e", other))
    testing.expect_value(t, c.prompt.kind, PromptKind.NONE)
    testing.expect(t, c.tree.open)
    Type(&c, "n")
    testing.expect_value(t, At(&c), "alpha:0.0")
}
