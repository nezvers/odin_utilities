package mux

import vt_lib "../virtual_terminal"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import tui "../terminal_ui"

// What a client does with a key and sees on its screen, the same for a single process (`tool/mux1`) and for the server (`daemon.odin`).

// The table the next key of the client is looked up in.
KeyTableCurrent :: proc(c: ^CommandContext) -> string {
    if c.key_table_length > 0 {
        return string(c.key_table[:c.key_table_length])
    }
    return OptionText(&c.home.options, "key-table") if c.home != nil else "root"
}

KeyTableSet :: proc(c: ^CommandContext, name: string) {
    default_name: string = OptionText(&c.home.options, "key-table") if c.home != nil else "root"
    c.key_table_length = 0 if name == default_name else copy(c.key_table[:], name)
    c.key_table_set = time.tick_now()
}

@(private)
KeyTableReset :: proc(c: ^CommandContext) {
    c.key_table_length = 0
    c.repeat_until = {}
}

// Ends the wait for a repeated key when its time is up. True then: what shows the client's table is out of date.
ClientTick :: proc(c: ^CommandContext) -> bool {
    if c.repeat_until == {} || time.tick_diff(time.tick_now(), c.repeat_until) > 0 {
        return false
    }
    KeyTableReset(c)
    return true
}

// What `client_key_table` and `client_prefix` of a format say: call before drawing for this client, or running its commands.
ClientSeen :: proc(c: ^CommandContext) {
    if c.home != nil && c.home.server != nil {
        c.home.server.client_table_length = copy(c.home.server.client_table[:], KeyTableCurrent(c))
        c.home.server.client_prefix = c.key_table_length > 0
        rows: int = c.rows - StatusRows(c.home)
        w: ^Window = c.home.current
        c.home.server.client_bigger = c.columns > 0 && (c.columns < w.layout.sx || rows < w.layout.sy)
        c.home.server.client_size = {c.columns, c.rows}
        c.home.server.client_offset.x, c.home.server.client_offset.y = WindowOffset(w, c.columns, rows)
        c.home.server.client_seen = c.slot + 1 if c.attached else 0
    }
}

// A key typed at the client, after `server_client_key_callback` of tmux: keys go to the active pane of the client's session; the prefix key (`set -g prefix`,
// C-b) switches to the prefix table, whose next key runs what is bound to it. True when the client should leave.
ClientKey :: proc(c: ^CommandContext, key: tui.Key) -> bool {
    if c.home == nil {
        return c.quit
    }
    ClientSeen(c)                                        // for the formats of what the key runs
    // what is drawn over the panes takes no key of a read-only client (tmux leaves its overlays and prompt out): only bindings are looked at
    if !c.read_only {
        if c.popup.pane != nil {
            PopupKey(c, key)
            return c.quit
        }
        // an answered `command-prompt -N` leaves the key to be handled
        if c.prompt.kind != .NONE && !PromptKey(c, key) {
            return c.quit
        }
        if c.menu.open {
            MenuKey(c, key)
            return c.quit
        }
        if PaneNumbersKey(c, key) {
            return c.quit
        }
    }
    ClientTick(c)
    pane: ^Pane = WindowActive(c.home.current)
    // a pane in a mode has its own table in place of the default one
    first: KeyTable
    table: KeyTable
    in_mode: bool = c.key_table_length == 0 && pane.copy != nil
    if in_mode {
        keys, _ := OptionShow(&c.home.current.options, "mode-keys")
        table = .COPY_VI if keys == "vi" else .COPY
    } else {
        table, _ = KeyTableFind(c.bindings, KeyTableCurrent(c))
    }
    first = table
    was_repeating: bool = c.repeat_until != {}
    for {
        // the prefix switches to its table from every other one
        name: string = KeyTableCurrent(c)
        if name != "prefix" && (PrefixIs(c, "prefix", key) || PrefixIs(c, "prefix2", key)) {
            KeyTableSet(c, "prefix")
            return false
        }
        // an open tree takes the keys that are not for another table, and any key ends a clock
        if c.key_table_length == 0 && c.tree.open && !c.read_only {
            TreeKey(c, key)
            return c.quit
        }
        if c.key_table_length == 0 && pane.clock && !c.read_only {
            pane.clock = false
            return c.quit
        }
        binding: ^Binding = BindingGet(c.bindings, key, table) if c.bindings != nil else nil
        timeout: int = OptionNumber(&c.home.server.global, "prefix-timeout")
        if timeout > 0 && name == "prefix" && time.tick_since(c.key_table_set) > time.Duration(timeout) * time.Millisecond {
            if binding == nil || c.repeat_until == {} || !binding.repeat {
                KeyTableReset(c)
                table, _ = KeyTableFind(c.bindings, KeyTableCurrent(c))
                first = table
                continue
            }
        }
        if binding != nil {
            // a key that does not repeat ends the repeating and is a key like every other
            if c.repeat_until != {} && !binding.repeat {
                KeyTableReset(c)
                table, _ = KeyTableFind(c.bindings, KeyTableCurrent(c))
                first = table
                continue
            }
            BoundRun(c, binding)
            return c.quit
        }
        // not bound here: the default table is asked
        if c.key_table_length > 0 || in_mode || c.repeat_until != {} {
            repeating: bool = c.repeat_until != {}
            KeyTableReset(c)
            in_mode = false
            table, _ = KeyTableFind(c.bindings, KeyTableCurrent(c))
            if repeating {
                first = table
            }
            continue
        }
        break
    }
    // a key that another table did not know is dropped, not given to the program
    if first != table && !was_repeating {
        return c.quit
    }
    if pane.copy == nil && !c.read_only {
        WindowKey(c.home.current, pane, key)
    }
    return c.quit
}

@(private)
PrefixIs :: proc(c: ^CommandContext, option: string, key: tui.Key) -> bool {
    prefix, named := KeyFromName(OptionText(&c.home.options, option))
    return named && KeyEqual(key, prefix)
}

// Runs what a key is bound to, after the table went back to the default; after a `-r` binding it stays for a while (tmux's `server_client_repeat_time`).
@(private)
BoundRun :: proc(c: ^CommandContext, binding: ^Binding) {
    wait: int
    if binding.repeat {
        wait = OptionNumber(&c.home.options, "repeat-time")
        initial: int = OptionNumber(&c.home.options, "initial-repeat-time")
        if wait > 0 && initial > 0 && (c.repeat_until == {} || !KeyEqual(binding.key, c.repeat_key)) {
            wait = initial
        }
    }
    if wait > 0 {
        c.repeat_until = time.tick_add(time.tick_now(), time.Duration(wait) * time.Millisecond)
        c.repeat_key = binding.key
    } else {
        KeyTableReset(c)
    }
    ClientSeen(c)
    // a copy: the command may bind its own key anew
    text: string = strings.clone(BindingText(binding), context.temp_allocator)
    if ReadOnlyAllows(c, text) {
        CommandRunText(c, text)
    }
}

// A notice of one line is for the status line (it is returned). What a command printed (`printed`), and anything longer, is shown over the active pane
// (`CopyViewAdd`) and "" is returned.
ClientShow :: proc(c: ^CommandContext, message: string) -> string {
    text: string = strings.trim_right(message, "\n")
    printed: bool = c.printed
    c.printed = false
    if c.home == nil || text == "" || (!printed && strings.index_byte(text, '\n') < 0) {
        return text
    }
    CopyViewAdd(WindowActive(c.home.current), text)
    return ""
}

// Text pasted at the client: into the open prompt, else to the active pane.
ClientPaste :: proc(c: ^CommandContext, text: string) {
    if c.home == nil || c.read_only {
        return
    }
    if c.popup.pane != nil {
        if !c.popup.pane.exited {
            PanePaste(c.popup.pane, text)
        }
        return
    }
    if c.prompt.kind != .NONE {
        PromptPaste(&c.prompt, text)
        return
    }
    if c.tree.open || c.menu.open {
        return
    }
    WindowPaste(c.home.current, WindowActive(c.home.current), text)
}

// The lines the status takes (`set -g status off`: none).
StatusRows :: proc(s: ^Session) -> int {
    return OptionNumber(&s.options, "status")           // the choices are off, on, 2, 3, 4, 5: the place is the number
}

// Where the window is drawn and where the status line: `status-position top` puts it over the window.
StatusTop :: proc(s: ^Session) -> bool {
    return StatusRows(s) > 0 && OptionNumber(&s.options, "status-position") == 0
}

// A style option of tmux (it may hold formats) on top of `base`. "default" and "" change nothing.
@(private)
StyleOption :: proc(options: ^Options, ctx: FormatContext, name: string, base: tui.Style) -> tui.Style {
    style: tui.Style = base
    StyleApply(&style, base, FormatExpand(ctx, strings.concatenate({"#{E:", name, "}"}, context.temp_allocator)))
    return style
}

// The colours of the status line: `status-style`, and the older `status-fg` and `status-bg` over it.
@(private)
StatusStyle :: proc(s: ^Session) -> tui.Style {
    style: tui.Style = StyleOption(&s.options, {s, s.current, -1}, "status-style", {})
    if color, ok := ColorFromName(OptionText(&s.options, "status-fg")); ok && color != tui.COLOR_DEFAULT {
        style.fg = color
    }
    if color, ok := ColorFromName(OptionText(&s.options, "status-bg")); ok && color != tui.COLOR_DEFAULT {
        style.bg = color
    }
    return style
}

// A window in the list: its format in the style tmux's `status-format` gives it.
@(private)
StatusWindow :: proc(s: ^Session, w: ^Window, base: tui.Style) -> []Segment {
    ctx: FormatContext = {s, w, -1}
    current: bool = w == s.current
    style: tui.Style = StyleOption(&w.options, ctx, "window-status-style", base)
    if current {
        if value: string = FormatExpand(ctx, "#{E:window-status-current-style}"); value != "default" {
            style = base
            StyleApply(&style, base, value)
        }
    }
    if s.last_count > 0 && s.last[0] == w {
        StyleApply(&style, base, FormatExpand(ctx, "#{?#{!=:#{E:window-status-last-style},default},#{E:window-status-last-style},}"))
    }
    if .BELL in w.alerts {
        StyleApply(&style, base, FormatExpand(ctx, "#{E:window-status-bell-style}"))
    } else if w.alerts != {} {
        StyleApply(&style, base, FormatExpand(ctx, "#{E:window-status-activity-style}"))
    }
    return StyleSegments(FormatExpand(ctx, "#{T:window-status-current-format}" if current else "#{T:window-status-format}"), style)
}

// A part of the status line and where it is. Cells from `from` to `to`; the text starts at `x` (it may be cut at `to`).
@(private)
StatusPart :: struct {
    from, to, x: int,
    segments: []Segment,
    window: ^Window,                                     // nil: not a window of the list
}

// The status line on `columns` cells: `status-left`, the window list as `status-justify` says, `status-right` at the right edge. Temp memory.
@(private)
StatusParts :: proc(s: ^Session, columns: int) -> []StatusPart {
    ctx: FormatContext = {s, s.current, -1}
    base: tui.Style = StatusStyle(s)
    left: []Segment = StyleSegments(FormatExpand(ctx, "#{T:status-left}"), StyleOption(&s.options, ctx, "status-left-style", base))
    right: []Segment = StyleSegments(FormatExpand(ctx, "#{T:status-right}"), StyleOption(&s.options, ctx, "status-right-style", base))
    left_end: int = min(SegmentsWidth(left), OptionNumber(&s.options, "status-left-length"), columns)
    right_at: int = max(columns - min(SegmentsWidth(right), OptionNumber(&s.options, "status-right-length")), left_end)

    parts: [dynamic]StatusPart = make([dynamic]StatusPart, context.temp_allocator)
    append(&parts, StatusPart{0, left_end, 0, left, nil})
    separator: []Segment = StyleSegments(FormatExpand(ctx, "#{E:window-status-separator}"), base)
    separator_width: int = SegmentsWidth(separator)
    total: int
    windows: [SESSION_WINDOWS_MAX][]Segment
    for w, i in s.windows[:s.count] {
        windows[i] = StatusWindow(s, w, base)
        total += SegmentsWidth(windows[i]) + (separator_width if i > 0 else 0)
    }
    x: int = left_end
    switch OptionNumber(&s.options, "status-justify") {
    case 1:
        x = left_end + max(right_at - left_end - total, 0) / 2
    case 2:
        x = max(right_at - total, left_end)
    case 3:
        x = clamp((columns - total) / 2, left_end, max(right_at - total, left_end))
    }
    for w, i in s.windows[:s.count] {
        if i > 0 {
            append(&parts, StatusPart{min(x, right_at), min(x + separator_width, right_at), x, separator, nil})
            x += separator_width
        }
        width: int = SegmentsWidth(windows[i])
        append(&parts, StatusPart{min(x, right_at), min(x + width, right_at), x, windows[i], w})
        x += width
    }
    append(&parts, StatusPart{right_at, columns, right_at, right, nil})
    return parts[:]
}

// The cursor of the active pane: the shape its program asked for (DECSCUSR), else `cursor-style`; `cursor-colour` when set.
@(private)
CursorLook :: proc(w: ^Window, t: ^tui.Tui) {
    shape: int = w.panes[w.active].vt.cursor_shape
    if shape == 0 {
        shape = OptionNumber(PaneOptions(w, w.panes[w.active]), "cursor-style")  // default, blinking-block, block, blinking-underline, underline, blinking-bar, bar
    }
    CursorSet(t, shape, OptionText(PaneOptions(w, w.panes[w.active]), "cursor-colour"))
}

// `shape` is a DECSCUSR code, which is also the place in the choice list of `cursor-style` and `prompt-cursor-style`.
@(private)
CursorSet :: proc(t: ^tui.Tui, shape: int, colour: string) {
    kind: tui.CursorShape = .DEFAULT
    switch shape {
    case 1, 2:
        kind = .BLOCK
    case 3, 4:
        kind = .UNDERLINE
    case 5, 6:
        kind = .BAR
    }
    tui.TuiCursorShape(t, kind, blink = shape % 2 == 1)
    tui.TuiCursorColour(t, colour)
}

// The session on the screen: the current window and under it the status line as tmux's formats and styles say. An open prompt, else `message`, takes the
// status line's place, in `message-style`.
SessionDraw :: proc(s: ^Session, t: ^tui.Tui, message: string, prompt: ^Prompt = nil, tree: ^Tree = nil, numbers: ^PaneNumbers = nil, menu: ^Menu = nil, popup: ^Popup = nil) {
    message := message
    question: string
    if tree != nil && tree.open {
        TreeDraw(tree, s.server, t, StatusRows(s) if StatusTop(s) else 0, t.rows - StatusRows(s))
        question = TreeQuestion(tree, s.server)
    } else {
        // the part of the window that this screen shows
        area: tui.Rect = {0, StatusRows(s) if StatusTop(s) else 0, t.columns, t.rows - StatusRows(s)}
        off_x, off_y := WindowOffset(s.current, area.width, area.height)
        origin_x, origin_y: int = -off_x, area.y - off_y
        tui.TuiClip(t, area)
        WindowDraw(s, s.current, t, origin_x, origin_y)
        OutsideDraw(s, s.current, t, origin_x, origin_y, area)
        if numbers != nil && numbers.open {
            PaneNumbersDraw(s, t, origin_x, origin_y)
        }
        tui.TuiClipEnd(t)
        if t.cursor_visible && !tui.TuiRectContains(area, t.cursor_x, t.cursor_y) {
            t.cursor_visible = false
        }
        CursorLook(s.current, t)
    }
    asking: bool = prompt != nil && prompt.kind != .NONE
    defer {                                              // over everything
        if popup != nil {
            PopupDraw(popup, s, t)
        }
        if menu != nil {
            MenuDraw(menu, s, t)
        }
    }
    if question != "" {
        message = question
    }
    if StatusRows(s) == 0 && message == "" && !asking {
        return
    }
    lines: int = StatusRows(s)
    first: int = 0 if OptionNumber(&s.options, "status-position") == 0 else t.rows - max(lines, 1)
    taken: int = first + min(OptionNumber(&s.options, "message-line"), max(lines, 1) - 1)    // where a message or a question goes
    for line in 0 ..< lines {
        if line == 0 && StatusFormat(s, 0) == "" || (message != "" || asking) && first + line == taken {
            continue
        }
        base: tui.Style = StatusStyle(s)
        for x in 0 ..< t.columns {
            tui.TuiPut(t, x, first + line, ' ', base)
        }
        StatusFormatDraw(s, t, StatusFormat(s, line), first + line, base)
    }
    // what is left is the line of the window list, or of a message over any of them
    y: int = taken if message != "" || asking else first
    if message == "" && !asking && StatusFormat(s, 0) != "" {
        return
    }
    style: tui.Style = StatusStyle(s)
    if message != "" || asking {
        style = StyleOption(&s.options, {s, s.current, -1}, "message-command-style" if asking && prompt.command_mode else "message-style", {})
    }
    for x in 0 ..< t.columns {
        tui.TuiPut(t, x, y, ' ', style)
    }
    switch {
    case asking:
        PromptDraw(prompt, t, y, style)
        CursorSet(t, OptionNumber(&s.options, "prompt-cursor-style"), OptionText(&s.options, "prompt-cursor-colour"))
    case message != "":
        tui.TuiText(t, 0, y, message, style)
    case:
        StatusListDraw(s, t, y)
    }
    if y != first && lines > 0 && StatusFormat(s, 0) == "" {
        base: tui.Style = StatusStyle(s)
        for x in 0 ..< t.columns {
            tui.TuiPut(t, x, first, ' ', base)
        }
        StatusListDraw(s, t, first)
    }
}

// The default first line: what `StatusParts` laid out.
@(private)
StatusListDraw :: proc(s: ^Session, t: ^tui.Tui, y: int) {
    for part in StatusParts(s, t.columns) {
        if part.to <= part.from {
            continue
        }
        tui.TuiClip(t, tui.TuiRect(part.from, y, part.to - part.from, 1))
        x: int = part.x
        for segment in part.segments {
            tui.TuiText(t, x, y, segment.text, segment.style)
            x += tui.TuiTextWidth(segment.text)
        }
        tui.TuiClipEnd(t)
    }
}

// A pane's program ended and `SessionReap` has something to do.
SessionHasExited :: proc(s: ^Session) -> bool {
    for w in s.windows[:s.count] {
        for p in w.panes[:w.count] {
            if p.exited && !p.dead {
                return true
            }
        }
    }
    return false
}

// Reads the programs of every session and ends what has no program left (panes, windows, sessions; `ServerKillSession` frees the session). True when something
// changed. `ended` runs before a session without windows is freed.
ServerPump :: proc(sv: ^Server) -> (changed: bool) {
    changed = FormatJobsPump(sv)
    for i := sv.count - 1; i >= 0; i -= 1 {
        if i >= sv.count {
            continue                                     // a group ended
        }
        s: ^Session = sv.sessions[i]
        changed = SessionPump(s) || changed
        if SessionHasExited(s) {
            changed = true
            HooksBaseline(sv)
            if !SessionReap(s) {
                ServerKillGroup(sv, s)
            }
            HooksSync(sv, true)                          // the caller runs them (`HooksDrain`)
        }
    }
    changed = AlertsCheck(sv) || changed
    return
}

@(test)
StatusTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 40, 5, command, 10, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, bindings = &bindings}

    // `%` is a time only where tmux expands it as one
    ctx: FormatContext = {&s, nil, -1}
    year: string = TimeText("%Y", LocalTime(s.created))
    testing.expect_value(t, FormatExpand(ctx, "%Y"), "%Y")
    testing.expect_value(t, FormatExpandTime(ctx, "%Y %%"), fmt.tprintf("%s %%", TimeText("%Y", LocalTime(Now()))))
    testing.expect(t, CommandRunText(&c, "set -g @when '%Y|#{session_name}'"), c.message)
    testing.expect_value(t, FormatExpand(ctx, "#{E:@when}"), "%Y|0")
    testing.expect_value(t, FormatExpand(ctx, "#{T:@when}"), fmt.tprintf("%s|0", TimeText("%Y", LocalTime(Now()))))
    testing.expect_value(t, FormatExpand(ctx, "#{t/f/%Y:session_created}"), year)
    // in a status line `%%` is the `%` of a time format
    testing.expect_value(t, FormatExpandTime(ctx, "#{t/f/%%Y:session_created}"), year)
    testing.expect_value(t, len(FormatExpand(ctx, "#{t:session_created}")), len("Thu Dec 10 14:00:00 2026"))
    testing.expect_value(t, len(FormatExpand(ctx, "#{t/p:start_time}")), 5)
    testing.expect_value(t, FormatExpand(ctx, "#{t:session_name}"), "")
    testing.expect(t, CommandRunText(&c, "display-message -p '%Y'"), c.message)
    testing.expect_value(t, c.message, TimeText("%Y", LocalTime(Now())))

    // the status line: left cut to its length, right at the edge, the window list gives way, styles are left out
    testing.expect(t, CommandRunText(&c, "set -g status-left '#[fg=red]left and long'; set -g status-right '#[bold]%Y!'; rename-window w"), c.message)
    backend: tui.MemoryBackend
    tui.MemoryBackendInit(&backend, 24, 6)
    defer tui.MemoryBackendDestroy(&backend)
    screen: tui.Tui
    cells := make([]tui.Cell, 24 * 6 * 2)
    defer delete(cells)
    output: [4096]byte
    events: [8]tui.Event
    paste: [64]byte
    _, ready := tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ready)
    defer tui.TuiClose(&screen)
    SessionDraw(&s, &screen, "")
    row: [256]byte
    testing.expect_value(t, tui.TuiRowText(&screen, 5, row[:]), fmt.tprintf("left and l0:w*     %s!", TimeText("%Y", LocalTime(Now()))))
    testing.expect(t, StatusWindowAt(&s, 11, 24) == s.current)
    testing.expect(t, StatusWindowAt(&s, 22, 24) == nil)

    // styles: the options under, `#[...]` over them, each part from its own base
    style :: proc(screen: ^tui.Tui, x: int) -> tui.Style {
        return screen.back[5 * 24 + x].style
    }
    base: tui.Style = {fg = tui.COLOR_BLACK, bg = tui.COLOR_GREEN}
    testing.expect_value(t, style(&screen, 0), tui.Style{fg = tui.COLOR_RED, bg = tui.COLOR_GREEN})
    testing.expect_value(t, style(&screen, 10), base)
    testing.expect_value(t, style(&screen, 19), tui.Style{fg = tui.COLOR_BLACK, bg = tui.COLOR_GREEN, attrs = {.BOLD}})
    testing.expect(t, CommandRunText(&c, "set -g status-style 'bg=#202020,fg=white'; set -g status-right-style fg=yellow; set -g status-right x"), c.message)
    testing.expect(t, CommandRunText(&c, "set -g window-status-current-style 'bg=blue,#{?window_active,bold,}'; set -g status-left ''; set -g status-justify centre"), c.message)
    SessionDraw(&s, &screen, "")
    testing.expect_value(t, tui.TuiRowText(&screen, 5, row[:]), "         0:w*          x")
    gray: tui.Color = tui.TuiColorRgb(32, 32, 32)
    testing.expect_value(t, style(&screen, 0), tui.Style{fg = tui.COLOR_WHITE, bg = gray})
    testing.expect_value(t, style(&screen, 10), tui.Style{fg = tui.COLOR_WHITE, bg = tui.COLOR_BLUE, attrs = {.BOLD}})
    testing.expect_value(t, style(&screen, 23), tui.Style{fg = tui.COLOR_YELLOW, bg = gray})
    testing.expect(t, StatusWindowAt(&s, 10, 24) == s.current)
    testing.expect(t, CommandRunText(&c, "set -g status-bg red; set -g message-style fg=green"), c.message)
    SessionDraw(&s, &screen, "")
    testing.expect_value(t, style(&screen, 0).bg, tui.COLOR_RED)
    SessionDraw(&s, &screen, "hello")
    testing.expect_value(t, style(&screen, 1), tui.Style{fg = tui.COLOR_GREEN})

    // the cursor: the option, or what the program of the pane asked for
    testing.expect(t, CommandRunText(&c, "set -w cursor-style bar; set -w cursor-colour red"), c.message)
    SessionDraw(&s, &screen, "")
    testing.expect_value(t, screen.cursor_shape, tui.CursorShape.BAR)
    testing.expect_value(t, screen.cursor_blink, false)
    testing.expect_value(t, string(screen.cursor_colour[:screen.cursor_colour_length]), "red")
    s.current.panes[s.current.active].vt.cursor_shape = 3
    SessionDraw(&s, &screen, "")
    testing.expect_value(t, screen.cursor_shape, tui.CursorShape.UNDERLINE)
    testing.expect_value(t, screen.cursor_blink, true)
    testing.expect(t, CommandRunText(&c, "set -wu cursor-style; set -wu cursor-colour"), c.message)
    s.current.panes[s.current.active].vt.cursor_shape = 0
    SessionDraw(&s, &screen, "")
    testing.expect_value(t, screen.cursor_shape, tui.CursorShape.DEFAULT)
    testing.expect_value(t, screen.cursor_colour_length, 0)
    // the prompt has a cursor of its own
    c.attached, c.home = true, &s
    testing.expect(t, CommandRunText(&c, "set prompt-cursor-style underline; set prompt-cursor-colour blue; command-prompt"), c.message)
    SessionDraw(&s, &screen, "", &c.prompt)
    testing.expect_value(t, screen.cursor_shape, tui.CursorShape.UNDERLINE)
    testing.expect_value(t, string(screen.cursor_colour[:screen.cursor_colour_length]), "blue")
    c.prompt.kind = .NONE

    // the status line over the window, and the borders: around the active pane in its style
    testing.expect(t, CommandRunText(&c, "split-window -h; set -g status-position top; set -g status-justify left; set -g status-right ''"), c.message)
    SessionDraw(&s, &screen, "")
    testing.expect_value(t, tui.TuiRowText(&screen, 0, row[:])[:4], "0:w*")
    split: int = WindowRect(s.current, s.current.panes[0]).width
    cell :: proc(screen: ^tui.Tui, x: int, y: int) -> tui.Cell {
        return screen.back[y * 24 + x]
    }
    // two panes, the right one active: the lower half of the border is its
    testing.expect_value(t, cell(&screen, split, 1).character, '│')
    testing.expect_value(t, cell(&screen, split, 1).style, tui.Style{})
    testing.expect_value(t, cell(&screen, split, 5).style, tui.Style{fg = tui.COLOR_GREEN})
    testing.expect(t, CommandRunText(&c, "set -g pane-border-style fg=red; set -g pane-active-border-style fg=blue; split-window -v"), c.message)
    SessionDraw(&s, &screen, "")
    // three: every side of the lower right pane, and not the border over its neighbors
    lower: tui.Rect = WindowRect(s.current, s.current.panes[2])
    testing.expect_value(t, cell(&screen, split, 1).style.fg, tui.COLOR_RED)
    testing.expect_value(t, cell(&screen, split, 1 + lower.y).style.fg, tui.COLOR_BLUE)
    testing.expect_value(t, cell(&screen, split + 1, 1 + lower.y - 1).style.fg, tui.COLOR_BLUE)

    // the mouse: the panes are a row further down
    testing.expect(t, CommandRunText(&c, "set -g mouse on"), c.message)
    c.home, c.rows, c.columns = &s, 6, 24
    ClientMouse(&c, {kind = .PRESS, button = .LEFT, x = split + 2, y = 1})
    ClientMouse(&c, {kind = .RELEASE, button = .LEFT, x = split + 2, y = 1})
    testing.expect_value(t, s.current.active, 1)
    ClientMouse(&c, {kind = .PRESS, button = .LEFT, x = split + 2, y = 1 + lower.y})
    ClientMouse(&c, {kind = .RELEASE, button = .LEFT, x = split + 2, y = 1 + lower.y})
    testing.expect_value(t, s.current.active, 2)
    testing.expect(t, CommandRunText(&c, "new-window -d"), c.message)
    ClientMouse(&c, {kind = .PRESS, button = .LEFT, x = 6, y = 0})        // the second window's name on the top line
    testing.expect_value(t, WindowNumber(&s, s.current), 1)
}

@(test)
RepeatKeyTest :: proc(t: ^testing.T) {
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
    for text in ([]string{"new-session -d -x 80 -y 23 -s a", "split-window -v", "split-window -v", "split-window -v"}) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    Press :: proc(c: ^CommandContext, names: ..string) {
        for name in names {
            key, _ := KeyFromName(name)
            ClientKey(c, key)
        }
    }
    w: ^Window = c.home.current
    // one prefix, three steps; after a key that does not repeat the arrows are the program's again
    testing.expect_value(t, w.active, 3)
    Press(&c, "C-b", "Up", "Up", "Up")
    testing.expect_value(t, w.active, 0)
    Press(&c, "c")                              // bound, but without `-r`: it goes to the program
    testing.expect_value(t, c.home.count, 1)
    Press(&c, "Down")
    testing.expect_value(t, w.active, 0)
    // the prefix key starts over
    Press(&c, "C-b", "Down", "C-b", "c")
    testing.expect_value(t, c.home.count, 2)
    testing.expect(t, CommandRunText(&c, "select-window -t :0"), c.message)
    testing.expect_value(t, w.active, 1)
    // the wait ends, and `repeat-time 0` has none
    testing.expect(t, CommandRunText(&c, "set -g repeat-time 1"), c.message)
    Press(&c, "C-b", "Down")
    time.sleep(5 * time.Millisecond)
    Press(&c, "Down")
    testing.expect_value(t, w.active, 2)
    testing.expect(t, CommandRunText(&c, "set -g repeat-time 0"), c.message)
    Press(&c, "C-b", "Down", "Down")
    testing.expect_value(t, w.active, 3)
    // a binding of one's own
    testing.expect(t, CommandRunText(&c, "set -g repeat-time 500 ; bind -r K select-pane -U"), c.message)
    Press(&c, "C-b", "K", "K")
    testing.expect_value(t, w.active, 1)
}

// Own key tables, after tmux 3.6: a table holds for one key, a key it does not know is asked of the root table and else dropped.
@(test)
KeyTableTest :: proc(t: ^testing.T) {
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
    testing.expect(t, CommandRunText(&c, "new-session -d -x 80 -y 24"), c.message)
    c.home = sv.sessions[0]
    for text in ([]string{
        "bind g switch-client -T go", "bind -T go w new-window", "bind -T go s split-window", "bind -r -T go d split-window -d",
        "bind -n F5 new-window",
    }) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    Press :: proc(c: ^CommandContext, names: ..string) {
        for name in names {
            key, _ := KeyFromName(name)
            ClientKey(c, key)
        }
    }
    Current :: proc(c: ^CommandContext) -> string {
        ClientSeen(c)
        return FormatExpand({c.home, nil, -1}, "#{client_key_table} #{client_prefix}")
    }
    testing.expect_value(t, Current(&c), "root 0")
    Press(&c, "C-b")
    testing.expect_value(t, Current(&c), "prefix 1")
    Press(&c, "g")
    testing.expect_value(t, Current(&c), "go 1")
    Press(&c, "w")
    testing.expect_value(t, c.home.count, 2)
    testing.expect_value(t, Current(&c), "root 0")
    // unbound in the table: the root table has it, or nobody
    Press(&c, "C-b", "g", "F5")
    testing.expect_value(t, c.home.count, 3)
    Press(&c, "C-b", "g", "z", "w")
    testing.expect_value(t, c.home.count, 3)
    // `-r` stays in its table, a key of it that does not repeat leaves it first
    Press(&c, "C-b", "g", "d", "d")
    testing.expect_value(t, c.home.current.count, 3)
    testing.expect_value(t, Current(&c), "go 1")
    Press(&c, "s")
    testing.expect_value(t, c.home.current.count, 3)
    testing.expect_value(t, Current(&c), "root 0")
    // `key-table` is where the client is without a prefix
    testing.expect(t, CommandRunText(&c, "set -g key-table go"), c.message)
    Press(&c, "w")
    testing.expect_value(t, c.home.count, 4)
    testing.expect(t, CommandRunText(&c, "set -g key-table root"), c.message)
    // a second prefix
    testing.expect(t, CommandRunText(&c, "set -g prefix2 C-a"), c.message)
    Press(&c, "C-a", "c")
    testing.expect_value(t, c.home.count, 5)

    testing.expect(t, CommandRunText(&c, "list-keys -T go"), c.message)
    testing.expect_value(t, c.message, "bind-key -r -T go d split-window -d\nbind-key    -T go s split-window\nbind-key    -T go w new-window")
    testing.expect(t, !CommandRunText(&c, "switch-client -T none"))
    testing.expect_value(t, c.message, "table none doesn't exist")
    // a table without keys is gone, and its place taken again
    testing.expect(t, CommandRunText(&c, "unbind -a -T go"), c.message)
    testing.expect(t, !CommandRunText(&c, "list-keys -T go"))
    testing.expect(t, !CommandRunText(&c, "unbind -T go w"))
    testing.expect(t, CommandRunText(&c, "unbind -q -T go w"), c.message)
    for i in 0 ..< KEY_TABLES_OWN {
        testing.expect(t, CommandRunText(&c, fmt.tprintf("bind -T t%d x new-window", i)), c.message)
    }
    testing.expect(t, !CommandRunText(&c, "bind -T more x new-window"))
}

@(test)
WindowStyleTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 20 -y 5; split-window -h; set -g status off"), c.message)
    s: ^Session = sv.sessions[0]
    for pane in s.current.panes[:s.current.count] {
        vt_lib.VtWrite(&pane.vt, transmute([]byte)string("\e[H\e[2Ja\e[31mb\e[44mc"))
    }

    backend: tui.MemoryBackend
    tui.MemoryBackendInit(&backend, 20, 5, context.temp_allocator)
    screen: tui.Tui
    cells: []tui.Cell = make([]tui.Cell, 20 * 5 * 2, context.temp_allocator)
    output: [4096]byte
    events: [8]tui.Event
    paste: [64]byte
    tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
    defer tui.TuiClose(&screen)

    testing.expect(t, CommandRunText(&c, "set -w window-style fg=green,bg=black ; set -w window-active-style bg=colour17"), c.message)
    SessionDraw(s, &screen, "")
    right: int = tui.TuiScreenRect(&screen).width - WindowRect(s.current, WindowActive(s.current)).width
    // the pane that is not active has `window-style`; the colours a program chose stay
    testing.expect_value(t, tui.TuiCellAt(&screen, 0, 0).style.fg, tui.COLOR_GREEN)
    testing.expect_value(t, tui.TuiCellAt(&screen, 0, 0).style.bg, tui.COLOR_BLACK)
    testing.expect_value(t, tui.TuiCellAt(&screen, 1, 0).style.fg, tui.COLOR_RED)
    testing.expect_value(t, tui.TuiCellAt(&screen, 2, 0).style.bg, tui.COLOR_BLUE)
    testing.expect_value(t, tui.TuiCellAt(&screen, 0, 4).style.bg, tui.COLOR_BLACK)    // blank cells too
    // the active one takes the background of its own style and, having no foreground, that of `window-style`
    testing.expect_value(t, tui.TuiCellAt(&screen, right, 0).style.fg, tui.COLOR_GREEN)
    testing.expect_value(t, tui.TuiCellAt(&screen, right, 0).style.bg, tui.TuiColorIndexed(17))
    // the border between them has its own style
    testing.expect_value(t, tui.TuiCellAt(&screen, right - 1, 0).style.bg, tui.COLOR_DEFAULT)
}

@(test)
TitleTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command = command
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -s work -n one ; new-window -d -n two"), c.message)
    s: ^Session = sv.sessions[0]
    client: ^DaemonClient = new(DaemonClient)
    defer free(client)
    defer delete(client.wire.outbound)
    // the title the terminal was last given, "" when nothing was sent
    Sent :: proc(client: ^DaemonClient, s: ^Session) -> string {
        clear(&client.wire.outbound)
        DaemonTitle(client, s)
        data: []byte = client.wire.outbound[:]
        return string(data[5 + len("\e]0;"):len(data) - 1]) if len(data) > 0 else ""    // behind the head of the frame
    }
    testing.expect_value(t, Sent(client, s), "")         // `set-titles` is off
    testing.expect(t, CommandRunText(&c, "set -g set-titles on ; set -g set-titles-string '#S:#I:#W [#{session_alerts}]'"), c.message)
    testing.expect_value(t, Sent(client, s), "work:0:one []")
    testing.expect_value(t, Sent(client, s), "")         // not again while it stays
    s.windows[1].alerts = {.BELL, .ACTIVITY}
    testing.expect_value(t, Sent(client, s), "work:0:one [1#!]")
}

// Several status lines: the list, then the panes and the sessions, a format of one's own with its alignment, a message on the line of `message-line`.
@(test)
StatusLinesTest :: proc(t: ^testing.T) {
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
    c: CommandContext = {server = &sv, bindings = &bindings}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 40 -y 10 -s work"), c.message)
    s: ^Session = sv.sessions[0]
    testing.expect(t, CommandRunText(&c, "set -g status 3"), c.message)
    testing.expect_value(t, StatusRows(s), 3)

    backend: tui.MemoryBackend
    tui.MemoryBackendInit(&backend, 40, 12, context.temp_allocator)
    screen: tui.Tui
    cells: []tui.Cell = make([]tui.Cell, 40 * 12 * 2, context.temp_allocator)
    output: []byte = make([]byte, 8192, context.temp_allocator)
    events: []tui.Event = make([]tui.Event, 8, context.temp_allocator)
    paste: []byte = make([]byte, 64, context.temp_allocator)
    _, opened := tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output, events = events, paste = paste})
    testing.expect(t, opened)
    defer tui.TuiClose(&screen)
    Row :: proc(s: ^Session, screen: ^tui.Tui, y: int, message: string = "") -> string {
        tui.TuiClear(screen)
        SessionDraw(s, screen, message)
        buffer: []byte = make([]byte, 256, context.temp_allocator)
        return strings.trim_right(tui.TuiRowText(screen, y, buffer), " ")
    }
    testing.expect(t, strings.has_prefix(Row(s, &screen, 9), "[work] "), Row(s, &screen, 9))
    testing.expect(t, strings.has_prefix(Row(s, &screen, 10), "0[40x"), Row(s, &screen, 10))
    testing.expect_value(t, Row(s, &screen, 11), "work")
    testing.expect(t, CommandRunText(&c, "set -g status-format[1] '#[align=left]L#[align=centre]mid#[align=right]R:#S'"), c.message)
    row: string = Row(s, &screen, 10)
    testing.expect(t, strings.has_prefix(row, "L ") && strings.has_suffix(row, "R:work") && strings.index(row, "mid") > 10, row)
    // the sessions and panes are clickable, in their styles
    testing.expect(t, CommandRunText(&c, "set -gu status-format"), c.message)
    testing.expect(t, CommandRunText(&c, "set -g session-status-current-style bg=red"), c.message)
    testing.expect_value(t, Row(s, &screen, 11), "work")
    testing.expect_value(t, tui.TuiCellAt(&screen, 0, 11).style.bg, tui.COLOR_RED)
    testing.expect_value(t, StatusRangeAt(s, StatusFormat(s, 2), 1, 40), StatusRange{.SESSION, s.id})
    testing.expect_value(t, StatusRangeAt(s, StatusFormat(s, 2), 20, 40), StatusRange{})
    testing.expect_value(t, StatusRangeAt(s, StatusFormat(s, 1), 0, 40), StatusRange{.PANE, WindowActive(s.current).id})
    c.session, c.home, c.window, c.columns, c.rows = s, s, s.current, 40, 12
    testing.expect(t, CommandRunText(&c, "set -g mouse on"), c.message)
    testing.expect(t, CommandRunText(&c, "split-window"), c.message)
    second: int = WindowActive(s.current).id
    Row(s, &screen, 10)
    ClientMouse(&c, {kind = .PRESS, button = .LEFT, x = 0, y = 10})
    testing.expect(t, WindowActive(s.current).id != second)
    testing.expect(t, CommandRunText(&c, "kill-pane -t 1"), c.message)
    // "other work" on the sessions line: a click on the first name goes there
    testing.expect(t, CommandRunText(&c, "new-session -d -s other"), c.message)
    ClientMouse(&c, {kind = .PRESS, button = .LEFT, x = 0, y = 11})
    testing.expect_value(t, c.home.name, "other")
    testing.expect(t, CommandRunText(&c, "switch-client -t work"), c.message)
    testing.expect(t, CommandRunText(&c, "kill-session -t other"), c.message)

    // a message takes its line, the list stays when that is another one
    testing.expect_value(t, Row(s, &screen, 9, "said"), "said")
    testing.expect(t, CommandRunText(&c, "set -g message-line 1"), c.message)
    testing.expect_value(t, Row(s, &screen, 10, "said"), "said")
    testing.expect(t, strings.has_prefix(Row(s, &screen, 9, "said"), "[work] "))
    // at the top the lines come first
    testing.expect(t, CommandRunText(&c, "set -g status-position top"), c.message)
    testing.expect(t, strings.has_prefix(Row(s, &screen, 0), "[work] "), Row(s, &screen, 0))
    testing.expect_value(t, Row(s, &screen, 2), "work")
}

// A read-only client (`attach -r`): its bindings run only when all their commands may, its keys and paste reach no pane, it detaches and moves only itself.
@(test)
ReadOnlyClientTest :: proc(t: ^testing.T) {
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
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true, slot = 1}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    testing.expect(t, CommandRunText(&c, "new-session -d -x 60 -y 20 -s r"), c.message)
    testing.expect(t, CommandRunText(&c, "attach-session -r -t r"), c.message)
    testing.expect(t, c.read_only)
    testing.expect(t, !CommandRunText(&c, "attach-session -d -t r"), "-d detaches others: not for a read-only client")
    s: ^Session = sv.sessions[0]

    Press :: proc(c: ^CommandContext, names: ..string) {
        for name in names {
            key, ok := KeyFromName(name)
            assert(ok, name)
            ClientKey(c, key)
        }
    }
    // a binding with a command that changes something runs none of it
    c.message = ""
    Press(&c, "C-b", "c")
    testing.expect_value(t, s.count, 1)
    testing.expect_value(t, c.message, "client is read-only")
    testing.expect(t, !ReadOnlyAllows(&c, "list-clients ; new-window"), "the whole list is looked at")
    testing.expect(t, ReadOnlyAllows(&c, "list-clients ; detach-client"))
    // what it may do: copy mode and moving in it (send-keys -X), detaching itself
    p: ^Pane = WindowActive(s.current)
    Press(&c, "C-b", "[")
    testing.expect(t, p.copy != nil, "copy mode is for looking")
    Press(&c, "q")
    testing.expect(t, p.copy == nil, "q in copy mode is send-keys -X cancel")
    testing.expect(t, !CommandRunText(&c, "send-keys -t r x"))
    testing.expect_value(t, c.message, "client is read-only")
    testing.expect(t, !CommandRunText(&c, "detach-client -a"))
    testing.expect(t, !CommandRunText(&c, "detach-client -t client-0"))
    testing.expect(t, !CommandRunText(&c, "switch-client -c client-0 -t r"))
    // a popup or prompt opened for it takes none of its keys: only bindings are looked at
    c.prompt.kind = .COMMAND
    Press(&c, "x")
    testing.expect_value(t, c.prompt.length, 0)
    c.prompt = {}
    ClientPaste(&c, "pasted")
    testing.expect(t, !ClientMouse(&c, {x = 5, y = 5, button = .LEFT, kind = .PRESS}))
    // `switch-client -r` makes it writable again, unless it is another user's
    c.guest = true
    testing.expect(t, !CommandRunText(&c, "switch-client -r -t r"))
    testing.expect(t, c.read_only)
    c.guest = false
    testing.expect(t, CommandRunText(&c, "switch-client -r -t r"), c.message)
    testing.expect(t, !c.read_only)
    Press(&c, "C-b", "c")
    testing.expect_value(t, s.count, 2)
    Press(&c, "C-b", "d")
    testing.expect(t, c.quit, "detaching itself")
}
