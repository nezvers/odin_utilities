package mux

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// `display-menu`, after `menu.c` and `cmd-display-menu.c` of tmux 3.6: a box of commands over the screen of one client, chosen with their keys, the arrows or
// the mouse. Names and commands are formats that are expanded when the menu opens. Also `respawn-pane` and `respawn-window`, which the default menus have.
// `<` and `>` open the window menu and the pane menu, as the right button does on a window's name and on a pane. tmux's items about the word and the link
// under the mouse are not in them.

MENU_ITEMS_MAX :: 24
MENU_NAME_MAX :: 96
MENU_COMMAND_MAX :: 192

MenuItem :: struct {
    name: [MENU_NAME_MAX]u8,                             // starts with `-`: shown dim and cannot be chosen
    name_length: int,                                    // 0: a line between items
    command: [MENU_COMMAND_MAX]u8,
    command_length: int,
    key: tui.Key,
    has_key: bool,
}

Menu :: struct {
    open: bool,
    items: [MENU_ITEMS_MAX]MenuItem,
    count: int,
    title: [MENU_NAME_MAX]u8,
    title_length: int,
    width: int,                                          // of the widest name with its key, the box is 4 wider
    x, y: int,                                           // the top left corner on the screen
    choice: int,                                         // -1: nothing is marked
    mouse: bool,                                         // opened with a button: letting it go over an item chooses it
    pane: int,                                           // the active pane when it opened, which the commands are meant for
}

WINDOW_MENU :: ` -T "#[align=centre]#{window_index}:#{window_name}" ` +
    `"#{?#{>:#{session_windows},1},,-}Swap Left" l { swap-window -t :-1 } "#{?#{>:#{session_windows},1},,-}Swap Right" r { swap-window -t :+1 } ` +
    `"#{?pane_marked_set,,-}Swap Marked" s { swap-window } '' Kill X { kill-window } Respawn R { respawn-window -k } ` +
    `"#{?pane_marked,Unmark,Mark}" m { select-pane -m } Rename n { command-prompt -I "#W" "rename-window -- '%%'" } '' ` +
    `"New After" w { new-window -a } "New At End" W { new-window }`

PANE_MENU :: ` -T "#[align=centre]#{pane_index} (#{pane_id})" ` +
    `"#{?pane_in_mode,Go To Top,}" < { send-keys -X history-top } "#{?pane_in_mode,Go To Bottom,}" > { send-keys -X history-bottom } '' ` +
    `"Horizontal Split" h { split-window -h } "Vertical Split" v { split-window -v } '' ` +
    `"#{?#{>:#{window_panes},1},,-}Swap Up" u { swap-pane -U } "#{?#{>:#{window_panes},1},,-}Swap Down" d { swap-pane -D } ` +
    `"#{?pane_marked_set,,-}Swap Marked" s { swap-pane } '' Kill X { kill-pane } Respawn R { respawn-pane -k } ` +
    `"#{?pane_marked,Unmark,Mark}" m { select-pane -m } "#{?#{>:#{window_panes},1},,-}#{?window_zoomed_flag,Unzoom,Zoom}" z { resize-pane -Z }`

@(private)
MenuName :: proc(item: ^MenuItem) -> string {
    return string(item.name[:item.name_length])
}

@(private)
MenuEnabled :: proc(m: ^Menu, i: int) -> bool {
    return i >= 0 && i < m.count && m.items[i].name_length > 0 && m.items[i].name[0] != '-'
}

// The text of a name without its styles.
@(private)
Plain :: proc(text: string) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for segment in StyleSegments(text, {}) {
        strings.write_string(&out, segment.text)
    }
    return strings.to_string(out)
}

// A place of `-x` (`horizontal`) or `-y`: a number, `C` the centre, `P` the pane, `W` the window's name in the status line, `S` the status line, `M` the
// mouse, nothing: the centre. As in tmux a `y` is the line under the menu, except for `C` and `M`.
@(private)
MenuPlace :: proc(c: ^CommandContext, text: string, horizontal: bool, size: int, screen: int) -> int {
    s: ^Session = c.home
    w: ^Window = s.current
    top: int = StatusRows(s) if StatusTop(s) else 0
    r: tui.Rect = WindowRect(w, WindowActive(w))
    off_x, off_y := WindowOffset(w, c.columns, c.rows - StatusRows(s))
    r.x -= off_x
    r.y -= off_y
    // the status line is under the menu, or over it
    status: int = top + size if StatusTop(s) else screen - StatusRows(s)
    at: int
    switch text {
    case "P":
        at = r.x if horizontal else top + r.y + r.height
    case "R":
        at = r.x + r.width - size if horizontal else top + r.y + r.height
    case "W":
        if !horizontal {
            at = status
            break
        }
        for part in StatusParts(s, c.columns if c.columns > 0 else s.columns) {
            if part.window == w {
                at = part.from
            }
        }
    case "S":
        at = 0 if horizontal else status
    case "M":
        return c.mouse.x - off_x if horizontal else c.mouse.y - off_y + top
    case "", "C":                                        // tmux's rounding, which is not the same for the two directions
        return max((screen - 1) / 2 - size / 2, 0) if horizontal else max(min((screen - 1) / 2 + size / 2, screen) - size, 0)
    case:
        number, _ := strconv.parse_int(text)
        at = number
    }
    return max(at, 0) if horizontal else max(at - size, 0)
}

// `display-menu [-MO] [-C choice] [-T title] [-t target] [-x place] [-y place] name key command ...` (a name "" alone is a line).
@(private)
CmdDisplayMenu :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("b:C:c:H:MOs:S:t:T:x:y:", args)
    if !ok {
        c.message = reason
        return false
    }
    if !c.attached || c.home == nil {
        c.message = "no current client"
        return false
    }
    if c.menu.open {
        return true
    }
    index: int = TargetPane(c, &a) or_return
    ctx: FormatContext = {c.session, c.window, index}
    m: ^Menu = &c.menu
    m^ = {choice = -1, mouse = a.present['M']}
    m.title_length = copy(m.title[:], Plain(FormatExpand(ctx, a.value['T'])))
    m.width = tui.TuiTextWidth(string(m.title[:m.title_length]))
    for i := 0; i < len(a.positional); {
        name: string = a.positional[i]
        i += 1
        item: MenuItem
        if name != "" {
            if len(a.positional) - i < 2 {
                c.message = "display-menu: not enough arguments"
                return false
            }
            key_name: string = a.positional[i]
            command: string = FormatExpand(ctx, a.positional[i + 1])
            i += 2
            name = FormatExpand(ctx, name)
            if name == "" {
                continue                                 // a format that left nothing: no item
            }
            item.key, item.has_key = KeyFromName(key_name)
            width: int = tui.TuiTextWidth(Plain(name))
            if name[0] == '-' {
                width -= 1
            } else if item.has_key {
                width += tui.TuiTextWidth(KeyString(item.key)) + 3
            }
            if len(name) > MENU_NAME_MAX || len(command) > MENU_COMMAND_MAX {
                c.message = "display-menu: an item is too long"
                return false
            }
            item.name_length = copy(item.name[:], name)
            item.command_length = copy(item.command[:], command)
            m.width = max(m.width, width)
        } else if m.count == 0 || m.items[m.count - 1].name_length == 0 {
            continue                                     // no line at the top, nor two together
        }
        if m.count == MENU_ITEMS_MAX {
            c.message = "display-menu: too many items"
            return false
        }
        m.items[m.count] = item
        m.count += 1
    }
    if m.count == 0 {
        return true
    }
    columns: int = c.columns if c.columns > 0 else c.home.columns
    rows: int = c.rows if c.rows > 0 else c.home.rows + StatusRows(c.home)
    if columns < m.width + 4 || rows < m.count + 2 {
        return true                                      // tmux does not open a menu that has no room
    }
    m.x = min(MenuPlace(c, a.value['x'], true, m.width + 4, columns), columns - m.width - 4)
    m.y = min(MenuPlace(c, a.value['y'], false, m.count + 2, rows), rows - m.count - 2)
    if !m.mouse {
        // a menu opened by a key has its first usable item marked, or the one of `-C` ("-": none)
        start: int
        if a.present['C'] {
            number, _ := strconv.parse_int(a.value['C'])
            start = -1 if a.value['C'] == "-" else number
        }
        switch {
        case start >= m.count:
            m.choice = MenuStep(m, -1, -1)
        case start >= 0:
            m.choice = start if MenuEnabled(m, start) else MenuStep(m, start, 1)
        }
    }
    m.pane = PromptActivePane(c)
    m.open = true
    return true
}

@(private)
MenuChoose :: proc(c: ^CommandContext, i: int) {
    m: ^Menu = &c.menu
    m.open = false
    if !MenuEnabled(m, i) {
        return
    }
    if m.pane != PromptActivePane(c) {
        c.message = "cancelled: the active pane changed"
        return
    }
    CommandRunText(c, strings.clone(string(m.items[i].command[:m.items[i].command_length]), context.temp_allocator))
}

// The next item that can be chosen from `from` in the direction `step`, round the ends.
@(private)
MenuStep :: proc(m: ^Menu, from: int, step: int) -> int {
    at: int = from
    for _ in 0 ..< m.count {
        at = (at + step + m.count) % m.count if at >= 0 else (0 if step > 0 else m.count - 1)
        if MenuEnabled(m, at) {
            return at
        }
    }
    return from
}

// A key while the menu is open.
MenuKey :: proc(c: ^CommandContext, key: tui.Key) {
    m: ^Menu = &c.menu
    for &item, i in m.items[:m.count] {
        if item.has_key && MenuEnabled(m, i) && KeyEqual(key, item.key) {
            MenuChoose(c, i)
            return
        }
    }
    switch {
    case TreeIs(key, "Up") || TreeIs(key, "k") || TreeIs(key, "BTab"):
        m.choice = MenuStep(m, m.choice, -1)
    case TreeIs(key, "Down") || TreeIs(key, "j"):
        m.choice = MenuStep(m, m.choice, 1)
    case TreeIs(key, "g") || TreeIs(key, "Home") || TreeIs(key, "PPage"):
        m.choice = MenuStep(m, -1, 1)
    case TreeIs(key, "G") || TreeIs(key, "End") || TreeIs(key, "NPage"):
        m.choice = MenuStep(m, -1, -1)
    case TreeIs(key, "Enter"):
        if m.choice >= 0 {
            MenuChoose(c, m.choice)
        } else {
            m.open = false
        }
    case TreeIs(key, "q") || TreeIs(key, "Escape") || TreeIs(key, "C-c") || TreeIs(key, "C-g"):
        m.open = false
    }
}

// The mouse while the menu is open, `x` and `y` on the screen. A menu that a key opened leaves the left button alone.
MenuMouse :: proc(c: ^CommandContext, mouse: tui.Mouse) {
    m: ^Menu = &c.menu
    if !m.mouse {
        if mouse.kind == .PRESS && mouse.button != .LEFT {
            m.open = false
        }
        return
    }
    over: int = mouse.y - m.y - 1
    inside: bool = mouse.x >= m.x && mouse.x < m.x + m.width + 4 && over >= 0 && over < m.count
    m.choice = over if inside && MenuEnabled(m, over) else -1
    if mouse.kind == .RELEASE {
        if inside {
            MenuChoose(c, over)
        } else {
            m.open = false
        }
    }
}

// The box on the screen.
MenuDraw :: proc(m: ^Menu, s: ^Session, t: ^tui.Tui) {
    if !m.open {
        return
    }
    options: ^Options = &s.current.options
    ctx: FormatContext = {s, s.current, -1}
    style: tui.Style = StyleOption(options, ctx, "menu-style", {})
    border: tui.Style = StyleOption(options, ctx, "menu-border-style", style)
    selected: tui.Style = StyleOption(options, ctx, "menu-selected-style", style)
    right: int = m.x + m.width + 3
    // corners (top, bottom), across, up, the ends of a separator: in the order of the choices of `menu-border-lines`
    BORDERS := [PopupLines][9]rune{
        .SINGLE = {'┌', '┐', '└', '┘', '─', '│', '├', '┤', '─'},
        .DOUBLE = {'╔', '╗', '╚', '╝', '═', '║', '╠', '╣', '═'},
        .HEAVY = {'┏', '┓', '┗', '┛', '━', '┃', '┣', '┫', '━'},
        .SIMPLE = {'+', '+', '+', '+', '-', '|', '+', '+', '-'},
        .ROUNDED = {'╭', '╮', '╰', '╯', '─', '│', '├', '┤', '─'},
        .PADDED = {' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', '─'},   // a separator stays visible inside an empty frame
        .NONE = {' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', '─'},
    }
    lines: PopupLines = PopupLines(clamp(OptionNumber(options, "menu-border-lines"), 0, int(max(PopupLines))))
    glyphs: [9]rune = BORDERS[lines]
    if lines == .NONE {
        border = style
    }
    Line :: proc(t: ^tui.Tui, x: int, right: int, y: int, first: rune, across: rune, last: rune, style: tui.Style) {
        tui.TuiPut(t, x, y, first, style)
        for i in x + 1 ..< right {
            tui.TuiPut(t, i, y, across, style)
        }
        tui.TuiPut(t, right, y, last, style)
    }
    Line(t, m.x, right, m.y, glyphs[0], glyphs[4], glyphs[1], border)
    title: string = string(m.title[:m.title_length])
    if title != "" {
        tui.TuiText(t, m.x + 1 + (m.width + 2 - tui.TuiTextWidth(title) + 1) / 2, m.y, title, border)
    }
    for &item, i in m.items[:m.count] {
        y: int = m.y + 1 + i
        if item.name_length == 0 {
            Line(t, m.x, right, y, glyphs[6], glyphs[8], glyphs[7], border)
            continue
        }
        tui.TuiPut(t, m.x, y, glyphs[5], border)
        tui.TuiPut(t, right, y, glyphs[5], border)
        row: tui.Style = selected if i == m.choice else style
        for x in m.x + 1 ..< right {
            tui.TuiPut(t, x, y, ' ', row)
        }
        name: string = MenuName(&item)
        disabled: bool = name[0] == '-'
        if disabled {
            name = name[1:]
            row.attrs += {.DIM}
        }
        x: int = m.x + 2
        for segment in StyleSegments(name, row) {
            tui.TuiText(t, x, y, segment.text, segment.style)
            x += tui.TuiTextWidth(segment.text)
        }
        if !disabled && item.has_key {
            key: string = fmt.tprintf("(%s)", KeyString(item.key))
            tui.TuiText(t, right - 1 - tui.TuiTextWidth(key), y, key, row)
        }
    }
    Line(t, m.x, right, m.y + 1 + m.count, glyphs[2], glyphs[4], glyphs[3], border)
}

// ---- respawn ---------------------------------------------------------------------------------------------------------------------------------------------

// A new program in the pane's place; the pane keeps its number and size.
@(private)
PaneRespawn :: proc(c: ^CommandContext, a: ^Arguments, index: int) -> bool {
    w: ^Window = c.window
    old: ^Pane = w.panes[index]
    pane: ^Pane = new(Pane, w.allocator)
    start: PaneStart = PaneStartFor(c, a, c.session, w)
    PaneDefaults(&start, &w.options)
    if !PaneOpen(pane, old.id, w.command, old.vt.columns, old.vt.rows, w.history_lines, w.allocator, start) {
        free(pane, w.allocator)
        c.message = "respawn failed"
        return false
    }
    pane.active_point = old.active_point
    pane.options, old.options = old.options, pane.options    // the pane stays the same one to `set-option -p`
    w.panes[index] = pane
    PaneClose(old)
    free(old, w.allocator)
    return true
}

// `respawn-pane [-k] [-c folder] [-e NAME=value] [-t target] [command]` and `respawn-window`, which leaves the window one pane.
@(private)
CmdRespawn :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    a, reason, ok := ArgsParse("c:e:kt:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int = TargetPane(c, &a) or_return
    w: ^Window = c.window
    whole: bool = name == "respawn-window" || name == "respawnw"
    if !a.present['k'] {
        for pane, i in w.panes[:w.count] {
            if (whole || i == index) && pane.active && !pane.exited {
                c.message = fmt.tprintf("%s %d still active", "window" if whole else "pane", WindowNumber(c.session, w) if whole else i)
                return false
            }
        }
    }
    if whole {
        WindowUnzoom(w)
        for w.count > 1 {
            CommandRunText(c, fmt.tprintf("kill-pane -t %%%d", w.panes[w.count - 1].id))
        }
        index = 0
    }
    return PaneRespawn(c, &a, index)
}

// `default-command` is the program of a pane nothing was named for, run by the shell.
@(test)
DefaultCommandTest :: proc(t: ^testing.T) {
    sv: Server
    ServerInit(&sv, context.allocator)
    when ODIN_OS == .Windows {
        sv.command, sv.history_lines = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}, 10
        line: string = "ping -n 30 127.0.0.1 >nul"
        first: string = "ping"
    } else {
        sv.command, sv.history_lines = {"/bin/sh", "-c", "sleep 30"}, 10
        line: string = "sleep 30"
        first: string = "sleep"
    }
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -s a"), c.message)
    testing.expect(t, CommandRunText(&c, fmt.tprintf("set -g default-command '%s'", line)), c.message)
    testing.expect(t, CommandRunText(&c, "split-window"), c.message)
    testing.expect(t, CommandRunText(&c, "new-window"), c.message)
    s: ^Session = sv.sessions[0]
    testing.expect_value(t, s.windows[0].panes[1].name, first)
    testing.expect_value(t, s.windows[1].panes[0].name, first)
}

// The menus as tmux 3.6 draws them, their keys and the mouse.
@(test)
MenuTest :: proc(t: ^testing.T) {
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
    testing.expect(t, CommandRunText(&c, "new-session -d -x 80 -y 29 -s alpha -n sleep"), c.message)
    testing.expect(t, CommandRunText(&c, "split-window -h"), c.message)
    c.home = sv.sessions[0]

    Press :: proc(c: ^CommandContext, names: ..string) {
        for name in names {
            key, ok := KeyFromName(name)
            assert(ok, name)
            ClientKey(c, key)
        }
    }
    Screen :: proc(c: ^CommandContext) -> string {
        backend: tui.MemoryBackend
        tui.MemoryBackendInit(&backend, 80, 30, context.temp_allocator)
        screen: tui.Tui
        cells: []tui.Cell = make([]tui.Cell, 80 * 30 * 2, context.temp_allocator)
        output: [8192]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        MenuDraw(&c.menu, c.home, &screen)
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        row: [512]byte
        for y in 0 ..< 30 {
            text: string = strings.trim_space(tui.TuiRowText(&screen, y, row[:]))
            if text != "" {
                fmt.sbprintfln(&out, "%d %s", y, text)
            }
        }
        return strings.to_string(out)
    }

    // the pane menu at the right pane, over the status line
    Press(&c, "C-b", ">")
    testing.expect_value(t, Screen(&c),
        "16 ┌────────1 (%1)────────┐\n17 │ Horizontal Split (h) │\n18 │ Vertical Split   (v) │\n19 ├──────────────────────┤\n" +
        "20 │ Swap Up          (u) │\n21 │ Swap Down        (d) │\n22 │ Swap Marked          │\n23 ├──────────────────────┤\n" +
        "24 │ Kill             (X) │\n25 │ Respawn          (R) │\n26 │ Mark             (m) │\n27 │ Zoom             (z) │\n28 └──────────────────────┘\n")
    testing.expect_value(t, c.menu.x, 41)

    // the arrows go over lines and dim items, an item's key runs it
    testing.expect_value(t, MenuName(&c.menu.items[c.menu.choice]), "Horizontal Split")
    Press(&c, "Down", "Down")
    testing.expect_value(t, MenuName(&c.menu.items[c.menu.choice]), "Swap Up")
    Press(&c, "Down", "Down")
    testing.expect_value(t, MenuName(&c.menu.items[c.menu.choice]), "Kill")
    Press(&c, "m")
    testing.expect(t, !c.menu.open)
    testing.expect(t, sv.marked > 0)

    // the window menu stands at the window's name; one window cannot be swapped
    // the border of a marked pane is in reverse video
    Reversed :: proc(c: ^CommandContext) -> (cells: int) {
        backend: tui.MemoryBackend
        tui.MemoryBackendInit(&backend, 80, 30, context.temp_allocator)
        screen: tui.Tui
        buffer: []tui.Cell = make([]tui.Cell, 80 * 30 * 2, context.temp_allocator)
        output: [8192]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = buffer, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        w: ^Window = c.home.current
        BordersDraw(c.home, w, &screen, 0, 0, {}, {})
        for cell in screen.back {
            cells += 1 if .REVERSE in cell.style.attrs else 0
        }
        return
    }
    testing.expect(t, Reversed(&c) > 0)

    Press(&c, "C-b", "M")
    testing.expect_value(t, Reversed(&c), 0)
    Press(&c, "C-b", "<")
    screen: string = Screen(&c)
    testing.expect(t, strings.has_prefix(screen, "16 ┌────1:sleep") || strings.has_prefix(screen, "16 ┌─────0:sleep────┐\n"), screen)
    testing.expect(t, strings.contains(screen, "│ Swap Left      │") && strings.contains(screen, "│ New At End (W) │"), screen)
    testing.expect_value(t, c.menu.x, 8)
    Press(&c, "w")
    testing.expect_value(t, c.home.count, 2)

    // with two windows "Swap Left" and "Swap Right" work, round the ends as the targets do
    before: ^Window = c.home.current
    Press(&c, "C-b", "<", "l")
    testing.expect(t, c.home.windows[0] == before, c.message)
    Press(&c, "C-b", "<", "r")
    testing.expect(t, c.home.windows[1] == before, c.message)

    // the right button on a pane: hold, move to an item, let go
    testing.expect(t, CommandRunText(&c, "set -g mouse on"), c.message)
    ClientMouse(&c, {kind = .PRESS, button = .RIGHT, x = 10, y = 3})
    testing.expect(t, c.menu.open && c.menu.mouse)
    ClientMouse(&c, {kind = .DRAG, button = .RIGHT, x = c.menu.x + 3, y = c.menu.y + 1})
    testing.expect_value(t, c.menu.choice, 0)
    ClientMouse(&c, {kind = .RELEASE, button = .RIGHT, x = c.menu.x + 3, y = c.menu.y + 1})
    testing.expect(t, !c.menu.open)
    testing.expect_value(t, c.home.current.count, 2)

    // a respawned pane keeps its number
    id: int = WindowActive(c.home.current).id
    testing.expect(t, !CommandRunText(&c, "respawn-pane"))
    testing.expect(t, CommandRunText(&c, "respawn-pane -k"), c.message)
    testing.expect_value(t, WindowActive(c.home.current).id, id)
    testing.expect(t, CommandRunText(&c, "respawn-window -k"), c.message)
    testing.expect_value(t, c.home.current.count, 1)
}

// `menu-border-lines` picks the characters of a menu's frame.
@(test)
MenuBorderTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"sleep", "30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 40 -y 10 -s work"), c.message)
    s: ^Session = sv.sessions[0]
    c.session, c.home, c.window, c.columns, c.rows, c.attached = s, s, s.current, 40, 11, true

    backend: tui.MemoryBackend
    tui.MemoryBackendInit(&backend, 40, 11, context.temp_allocator)
    screen: tui.Tui
    cells: []tui.Cell = make([]tui.Cell, 40 * 11 * 2, context.temp_allocator)
    output: []byte = make([]byte, 8192, context.temp_allocator)
    events: []tui.Event = make([]tui.Event, 8, context.temp_allocator)
    paste: []byte = make([]byte, 64, context.temp_allocator)
    _, opened := tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output, events = events, paste = paste})
    testing.expect(t, opened)
    defer tui.TuiClose(&screen)

    testing.expect(t, CommandRunText(&c, "display-menu -x 0 -y 0 one a kill-pane '' two b kill-pane"), c.message)
    Corner :: proc(c: ^CommandContext, screen: ^tui.Tui) -> [2]rune {
        tui.TuiClear(screen)
        MenuDraw(&c.menu, c.home, screen)
        return {tui.TuiCellAt(screen, c.menu.x, c.menu.y).character, tui.TuiCellAt(screen, c.menu.x, c.menu.y + 2).character}
    }
    testing.expect_value(t, Corner(&c, &screen), [2]rune{'┌', '├'})
    testing.expect(t, CommandRunText(&c, "set -g menu-border-lines double"), c.message)
    testing.expect_value(t, Corner(&c, &screen), [2]rune{'╔', '╠'})
    testing.expect(t, CommandRunText(&c, "set -g menu-border-lines rounded"), c.message)
    testing.expect_value(t, Corner(&c, &screen), [2]rune{'╭', '├'})
}
