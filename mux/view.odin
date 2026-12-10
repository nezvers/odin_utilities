package mux

import "core:fmt"
import "core:strings"
import "core:testing"
import tui "../tui"

// What a client does with a key and sees on its screen, the same for a single process (`tool/mux1`) and for the server (`daemon.odin`).

// A key typed at the client: keys go to the active pane of the client's session, after the prefix key (`set -g prefix`, C-b) they run what is bound to them.
// True when the client should leave.
ClientKey :: proc(c: ^CommandContext, key: tui.Key, prefix: ^bool) -> bool {
    if c.home == nil {
        return c.quit
    }
    if c.prompt.kind != .NONE {
        PromptKey(c, key)
        return c.quit
    }
    name: string = "C-b"
    if OptionIsSet(c.home.global, "prefix") {
        name = OptionText(c.home.global, "prefix")
    }
    prefix_key, _ := KeyFromName(name)
    pane: ^Pane = WindowActive(c.home.current)
    if !prefix^ {
        if KeyEqual(key, prefix_key) {
            prefix^ = true
            return false
        }
        // a pane in copy mode takes the keys of its table; else a binding without a prefix, else the program
        if pane.copy != nil {
            keys, _ := OptionShow(&c.home.current.options, "mode-keys")
            if text := BindingFind(c.bindings, key, .COPY_VI if keys == "vi" else .COPY); text != "" {
                CommandRunText(c, text)
            }
        } else if text := BindingFind(c.bindings, key, .ROOT); text != "" {
            CommandRunText(c, text)
        } else {
            PaneKey(pane, key)
        }
        return c.quit
    }
    prefix^ = false
    if KeyEqual(key, prefix_key) {
        if pane.copy == nil {
            PaneKey(pane, key)                           // the prefix twice sends it to the program
        }
        return false
    }
    if text := BindingFind(c.bindings, key); text != "" {
        CommandRunText(c, text)
    }
    return c.quit
}

// Text pasted at the client: into the open prompt, else to the active pane.
ClientPaste :: proc(c: ^CommandContext, text: string) {
    if c.home == nil {
        return
    }
    if c.prompt.kind != .NONE {
        PromptPaste(&c.prompt, text)
        return
    }
    PanePaste(WindowActive(c.home.current), text)
}

// The lines the status line takes (`set -g status off`: none).
StatusRows :: proc(s: ^Session) -> int {
    return 0 if OptionNumber(&s.options, "status") == 0 else 1
}

// A part of the status line as it is drawn: the styles (`#[...]`) are not honored yet, so they are left out.
@(private)
StatusText :: proc(text: string) -> string {
    if !strings.contains(text, "#[") {
        return text
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for i := 0; i < len(text); i += 1 {
        if text[i] == '#' && i + 1 < len(text) && text[i + 1] == '[' {
            if end := strings.index_byte(text[i:], ']'); end >= 0 {
                i += end
                continue
            }
        }
        strings.write_byte(&out, text[i])
    }
    return strings.to_string(out)
}

// Where the status line's parts are on `columns` cells: `status-left` from 0 to `left_end`, the window list from there to `right_at`, then `status-right`.
@(private)
StatusParts :: proc(s: ^Session, columns: int) -> (left: string, right: string, left_end: int, right_at: int) {
    ctx: FormatContext = {s, s.current, -1}
    left = StatusText(FormatExpand(ctx, "#{T:status-left}"))
    right = StatusText(FormatExpand(ctx, "#{T:status-right}"))
    left_end = min(tui.TuiTextWidth(left), OptionNumber(&s.options, "status-left-length"), columns)
    width: int = min(tui.TuiTextWidth(right), OptionNumber(&s.options, "status-right-length"))
    right_at = max(columns - width, left_end)
    return
}

// The session on the screen: the current window and under it the status line as tmux's formats say (`status-left`, the windows with `window-status-format`
// and the current one with its own, `status-right` at the right edge). An open prompt, else `message`, takes the status line's place.
SessionDraw :: proc(s: ^Session, t: ^tui.Tui, message: string, prompt: ^Prompt = nil) {
    WindowDraw(s.current, t, 0, 0)
    asking: bool = prompt != nil && prompt.kind != .NONE
    if StatusRows(s) == 0 && message == "" && !asking {
        return
    }
    y: int = t.rows - 1
    style: tui.Style = {fg = tui.COLOR_BLACK, bg = tui.COLOR_GREEN}
    if message != "" || asking {
        style.bg = tui.COLOR_YELLOW                      // tmux's `message-style`
    }
    for x in 0 ..< t.columns {
        tui.TuiPut(t, x, y, ' ', style)
    }
    switch {
    case asking:
        PromptDraw(prompt, t, y, style)
    case message != "":
        first: string = message
        if end := strings.index_byte(first, '\n'); end >= 0 {
            first = first[:end]
        }
        tui.TuiText(t, 0, y, fmt.tprintf(" %s", first), style)
    case:
        left, right, left_end, right_at := StatusParts(s, t.columns)
        windows: string = StatusText(FormatExpand({s, s.current, -1}, "#{W:#{T:window-status-format} ,#{T:window-status-current-format} }"))
        part :: proc(t: ^tui.Tui, from: int, to: int, y: int, text: string, style: tui.Style) {
            tui.TuiClip(t, tui.TuiRect(from, y, to - from, 1))
            tui.TuiText(t, from, y, text, style)
            tui.TuiClipEnd(t)
        }
        part(t, 0, left_end, y, left, style)
        part(t, left_end, right_at, y, windows, style)
        part(t, right_at, t.columns, y, right, style)
    }
}

// Reads the programs of every session and ends what has no program left (panes, windows, sessions; `ServerKillSession` frees the session). True when something
// changed. `ended` runs before a session without windows is freed.
ServerPump :: proc(sv: ^Server) -> (changed: bool) {
    for i := sv.count - 1; i >= 0; i -= 1 {
        s: ^Session = sv.sessions[i]
        changed = SessionPump(s) || changed
        exited: bool
        for k in 0 ..< s.count {
            for j in 0 ..< s.windows[k].count {
                exited = exited || s.windows[k].panes[j].exited
            }
        }
        if exited {
            changed = true
            if !SessionReap(s) {
                ServerKillSession(sv, s)
            }
        }
    }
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
}
