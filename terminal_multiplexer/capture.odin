package mux

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

// What scripts take out of a running server and put into it: `capture-pane` and `clear-history` after `cmd-capture-pane.c` of tmux 3.6, the paste buffers
// (`set-buffer`, `show-buffer`, `load-buffer`, `save-buffer`; a buffer with a name of its own stays, one named by the server is `bufferN`) and `list-clients`.

// ---- paste buffers ---------------------------------------------------------------------------------------------------------------------------------------

BufferName :: proc(sv: ^Server, i: int) -> string {
    return sv.buffer_names[i]
}

// The newest buffer the server named, which is what is pasted and shown when none is asked for. -1 when there is none.
BufferTop :: proc(sv: ^Server) -> int {
    #reverse for own, i in sv.buffer_automatic[:sv.buffer_count] {
        if own {
            return i
        }
    }
    return -1
}

// The buffer of `-b`, else the top one. -1: `c.message` says why.
@(private)
BufferChosen :: proc(c: ^CommandContext, a: ^Arguments) -> int {
    sv: ^Server = c.session.server
    if !a.present['b'] {
        i: int = BufferTop(sv)
        if i < 0 {
            c.message = "no buffers"
        }
        return i
    }
    i: int = BufferFind(sv, a.value['b'])
    if i < 0 {
        c.message = fmt.tprintf("no buffer %s", a.value['b'])
    }
    return i
}

// Puts `text` into the buffer called `name`, which is made when there is none; "": a new buffer. `append`: after what it has.
BufferSet :: proc(sv: ^Server, name: string, text: string, append_to: bool = false) {
    if name == "" {
        BufferAdd(sv, text)
        return
    }
    if i := BufferFind(sv, name); i >= 0 {
        whole: string = strings.concatenate({sv.buffers[i] if append_to else "", text}, sv.allocator)
        delete(sv.buffers[i], sv.allocator)
        sv.buffers[i] = whole
        return
    }
    BufferAdd(sv, text, name)
}

// `set-buffer [-aw] [-b name] [-n new-name] text`, `show-buffer [-b name]`, `load-buffer [-w] [-b name] path` and `save-buffer [-a] [-b name] path`
// ("-": the answer, and for `load-buffer` the standard input of the shell that runs it).
@(private)
CmdBuffer :: proc(c: ^CommandContext, name: string, args: []string) -> bool {
    a, reason, ok := ArgsParse("awb:n:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    sv: ^Server = c.session.server
    switch name {
    case "set-buffer", "setb":
        if a.present['n'] {
            i: int = BufferChosen(c, &a)
            if i < 0 {
                return false
            }
            delete(sv.buffer_names[i], sv.allocator)
            sv.buffer_names[i] = strings.clone(a.value['n'], sv.allocator)
            sv.buffer_automatic[i] = false
            return true
        }
        if len(a.positional) != 1 {
            c.message = "set-buffer: usage: set-buffer text"
            return false
        }
        BufferSet(sv, a.value['b'], a.positional[0], a.present['a'])
        if a.present['w'] {
            c.copied = strings.clone(a.positional[0], context.temp_allocator)
        }
        return true
    case "load-buffer", "loadb":
        if len(a.positional) != 1 {
            c.message = "load-buffer: usage: load-buffer path"
            return false
        }
        data: []byte
        if a.positional[0] == "-" {
            if !c.outside {
                c.message = "load-buffer: no standard input here"
                return false
            }
            data = transmute([]byte)strings.clone(c.input, context.temp_allocator)
        } else {
            error: os.Error
            data, error = os.read_entire_file(CommandPath(c, c.session, a.positional[0]), context.temp_allocator)
            if error != nil {
                c.message = fmt.tprintf("%s: %s", a.positional[0], os.error_string(error))
                return false
            }
        }
        if len(data) > 0 {
            BufferSet(sv, a.value['b'], string(data))
            if a.present['w'] {
                c.copied = string(data)
            }
        }
        return true
    }
    i: int = BufferChosen(c, &a)
    if i < 0 {
        return false
    }
    if name == "show-buffer" || name == "showb" {
        c.message = strings.clone(sv.buffers[i], context.temp_allocator)
        c.raw = true
        return true
    }
    if len(a.positional) != 1 {
        c.message = "save-buffer: usage: save-buffer path"
        return false
    }
    if a.positional[0] == "-" {
        c.message = strings.clone(sv.buffers[i], context.temp_allocator)
        c.printed, c.raw = true, true
        return true
    }
    path: string = CommandPath(c, c.session, a.positional[0])
    text: string = sv.buffers[i]
    if a.present['a'] {
        before, _ := os.read_entire_file(path, context.temp_allocator)
        text = strings.concatenate({string(before), text}, context.temp_allocator)
    }
    if error := os.write_entire_file(path, transmute([]byte)text); error != nil {
        c.message = fmt.tprintf("%s: %s", a.positional[0], os.error_string(error))
        return false
    }
    return true
}

// ---- capture-pane ----------------------------------------------------------------------------------------------------------------------------------------

// The SGR sequences that turn the style `last` into `style`, as tmux writes them: a lost attribute starts over from 0.
@(private)
CaptureStyle :: proc(out: ^strings.Builder, last: ^tui.Style, style: tui.Style, escaped: bool) {
    introducer: string = "\\033[" if escaped else "\e["
    codes := [tui.Attr]int{.BOLD = 1, .DIM = 2, .ITALIC = 3, .UNDERLINE = 4, .BLINK = 5, .REVERSE = 7, .STRIKE = 9}
    reset: bool = last.attrs - style.attrs != {}
    had: tui.Attrs = {} if reset else last.attrs
    added: tui.Attrs = style.attrs - had
    if reset || added != {} {
        strings.write_string(out, introducer)
        written: bool = reset
        if reset {
            strings.write_string(out, "0")
        }
        for attr in tui.Attr {
            if attr in added {
                fmt.sbprintf(out, "%s%d", ";" if written else "", codes[attr])
                written = true
            }
        }
        strings.write_string(out, "m")
    }
    Colour :: proc(out: ^strings.Builder, introducer: string, was: tui.Color, is_: tui.Color, base: int, reset: bool) {
        if (!reset && was == is_) || (reset && is_ == tui.COLOR_DEFAULT) {
            return
        }
        switch is_.kind {
        case .DEFAULT:
            fmt.sbprintf(out, "%s%dm", introducer, base + 9)
        case .INDEXED:
            switch {
            case is_.r < 8:
                fmt.sbprintf(out, "%s%dm", introducer, base + int(is_.r))
            case is_.r < 16:
                fmt.sbprintf(out, "%s%dm", introducer, base + 60 + int(is_.r) - 8)
            case:
                fmt.sbprintf(out, "%s%d;5;%dm", introducer, base + 8, is_.r)
            }
        case .RGB:
            fmt.sbprintf(out, "%s%d;2;%d;%d;%dm", introducer, base + 8, is_.r, is_.g, is_.b)
        }
    }
    Colour(out, introducer, last.fg, style.fg, 30, reset)
    Colour(out, introducer, last.bg, style.bg, 40, reset)
    last^ = style
}

// The cells of a row tmux would have: `used` up to the last one a program wrote, `size` up to what tmux allots a line (a quarter, half or all of the width),
// which `-N` pads to and whose colours `-e` writes.
@(private)
CaptureExtent :: proc(row: []tui.Cell) -> (used: int, size: int) {
    if vt_lib.VtRowWrapped(row) {
        return len(row), len(row)
    }
    for cell, x in row {
        if cell.character != 0 || cell.part == .TAIL {
            used = x + 1
        }
        if cell.character != 0 || cell.part == .TAIL || cell.style.bg != tui.COLOR_DEFAULT {
            size = x + 1
        }
    }
    if size > 0 {
        size = len(row) / 4 if size < len(row) / 4 else len(row) / 2 if size < len(row) / 2 else len(row)
    }
    return
}

// `capture-pane [-aCeJNpqT] [-b name] [-S line] [-E line] [-t pane]`: line 0 is the top of the screen, negative ones are history, "-" is the first (`-S`) or
// the last (`-E`). `-p` answers with the text, else it goes into a buffer.
@(private)
CmdCapturePane :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("aCeJNpqTb:E:S:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int = TargetPane(c, &a) or_return
    v: ^vt_lib.Vt = &c.window.panes[index].vt
    history: int = vt_lib.VtHistoryCount(v)
    main_screen: bool = a.present['a']
    if main_screen {
        if !v.in_alt {
            if !a.present['q'] {
                c.message = "no alternate screen"
                return false
            }
            return true
        }
        history = 0
    }
    last_line: int = history + v.rows - 1
    Line :: proc(text: string, present: bool, history: int, last_line: int, missing: int, whole: int) -> int {
        if !present {
            return missing
        }
        if text == "-" {
            return whole
        }
        number, ok := strconv.parse_int(text)
        return clamp(history + number, 0, last_line) if ok else missing
    }
    top: int = Line(a.value['S'], a.present['S'], history, last_line, history, 0)
    bottom: int = Line(a.value['E'], a.present['E'], history, last_line, last_line, last_line)
    if bottom < top {
        top, bottom = bottom, top
    }

    join: bool = a.present['J']
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    style: tui.Style
    cluster: [64]byte
    for line in top ..= bottom {
        row: []tui.Cell
        switch {
        case main_screen:
            row = v.main[line * v.columns:(line + 1) * v.columns]
        case line < history:
            row = vt_lib.VtHistoryRow(v, line)
        case:
            row = vt_lib.VtRow(v, line - history)
        }
        wrapped: bool = vt_lib.VtRowWrapped(row)
        used, size := CaptureExtent(row)
        start: int = strings.builder_len(out)
        for cell in row[:used if join || a.present['T'] else size] {
            if cell.part == .TAIL {
                continue
            }
            if a.present['e'] {
                CaptureStyle(&out, &style, cell.style, a.present['C'])
            }
            if cell.character == 0 {
                strings.write_byte(&out, ' ')
            } else if cell.character == '\\' && a.present['C'] {
                strings.write_string(&out, "\\\\")
            } else {
                strings.write_string(&out, vt_lib.VtCellText(v, cell, cluster[:]))
            }
        }
        if !join && !a.present['N'] {
            for strings.builder_len(out) > start && out.buf[len(out.buf) - 1] == ' ' {
                strings.pop_byte(&out)
            }
        }
        if !join || !wrapped {
            strings.write_byte(&out, '\n')
        }
    }
    text: string = strings.to_string(out)
    if a.present['p'] {
        c.message = strings.trim_suffix(text, "\n")
        c.printed = true
        return true
    }
    BufferSet(c.session.server, a.value['b'], text)
    return true
}

@(private)
CmdClearHistory :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("Ht:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int = TargetPane(c, &a) or_return
    p: ^Pane = c.window.panes[index]
    CopyModeLeave(p)
    vt_lib.VtClearHistory(&p.vt)
    return true
}

// ---- clients ---------------------------------------------------------------------------------------------------------------------------------------------

// tmux's, without `client_termname` (the server never learns the terminal: clients send events): another user's client says `[user alice]`, flags follow.
CLIENT_FORMAT :: "#{client_name}: #{session_name} [#{client_width}x#{client_height}] #{?#{!=:#{client_uid},#{uid}},[user #{?client_user,#{client_user},#{client_uid},}] ,}#{?client_flags,(,}#{client_flags}#{?client_flags,),}"

// `list-clients [-F format] [-t session]`: a client is `client-N`, as `detach-client -t` takes it.
@(private)
CmdListClients :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("F:f:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    sv: ^Server = c.session.server
    only: ^Session
    if a.present['t'] {
        only = TargetSession(c, a.value['t']) or_return
    }
    template: string = a.value['F'] if a.present['F'] else CLIENT_FORMAT
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    defer sv.listing_client = 0
    for s, slot in sv.client_homes {
        if s == nil || (only != nil && s != only) {
            continue
        }
        sv.listing_client = slot + 1
        ctx: FormatContext = {s, s.current, -1}
        if !a.present['f'] || FormatTrue(FormatExpand(ctx, a.value['f'])) {
            strings.write_string(&out, FormatExpand(ctx, template))
            strings.write_byte(&out, '\n')
        }
    }
    c.message = strings.trim_suffix(strings.to_string(out), "\n")
    return true
}

// The captures and the buffers as a script sees them.
@(test)
CaptureTest :: proc(t: ^testing.T) {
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
    testing.expect(t, CommandRunText(&c, "new-session -d -s a -x 10 -y 3"), c.message)
    p: ^Pane = WindowActive(sv.sessions[0].current)
    // nothing of the program is read here: the screen is what is written now
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[2J\e[Hone\r\ntwo  \r\n\e[1;31mred\e[0m\r\n0123456789ABC\r\nlast"))

    Capture :: proc(t: ^testing.T, c: ^CommandContext, flags: string, expected: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, fmt.tprintf("capture-pane -p %s", flags)), c.message, loc = loc)
        testing.expect_value(t, c.message, expected, loc = loc)
    }
    Capture(t, &c, "", "0123456789\nABC\nlast")
    Capture(t, &c, "-J", "0123456789ABC\nlast")
    Capture(t, &c, "-S -", "one\ntwo\nred\n0123456789\nABC\nlast")
    Capture(t, &c, "-S -3 -E -2", "one\ntwo")
    Capture(t, &c, "-S - -E -", "one\ntwo\nred\n0123456789\nABC\nlast")
    Capture(t, &c, "-e -S -1 -E -1", "\e[1m\e[31mred\e[0m")
    Capture(t, &c, "-N -S -2 -E -2", "two       ")

    // into a buffer, named or not
    testing.expect(t, CommandRunText(&c, "capture-pane -E 0 -b mine"), c.message)
    testing.expect(t, !CommandRunText(&c, "show-buffer"), "a named buffer is not the top one")
    testing.expect(t, CommandRunText(&c, "set-buffer top"), c.message)
    testing.expect(t, CommandRunText(&c, "set-buffer -a -b mine tail"), c.message)
    testing.expect(t, CommandRunText(&c, "show-buffer -b mine"), c.message)
    testing.expect_value(t, c.message, "0123456789\ntail")
    testing.expect(t, CommandRunText(&c, "show-buffer"), c.message)
    testing.expect_value(t, c.message, "top")

    directory, error := os.make_directory_temp("", "mux-buffer-*", context.temp_allocator)
    testing.expect(t, error == nil)
    defer os.remove_all(directory)
    c.folder = directory
    testing.expect(t, CommandRunText(&c, "save-buffer -b mine kept"), c.message)
    testing.expect(t, CommandRunText(&c, "save-buffer -a kept"), c.message)
    testing.expect(t, CommandRunText(&c, "load-buffer -b back kept"), c.message)
    testing.expect(t, CommandRunText(&c, "show-buffer -b back"), c.message)
    testing.expect_value(t, c.message, "0123456789\ntailtop")
    testing.expect(t, !CommandRunText(&c, "load-buffer nothing-here"))

    testing.expect(t, CommandRunText(&c, "set -g buffer-limit 2"), c.message)
    for text in ([]string{"1", "2", "3"}) {
        testing.expect(t, CommandRunText(&c, fmt.tprintf("set-buffer %s", text)), c.message)
    }
    testing.expect_value(t, sv.buffer_count, 4)              // the two newest of the server's and the two with names

    // characters of several code points stay whole
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[2J\e[He\u0301 \U0001F1E9\U0001F1EA."))
    Capture(t, &c, "-E 0", "e\u0301 \U0001F1E9\U0001F1EA.")

    testing.expect(t, CommandRunText(&c, "clear-history"), c.message)
    testing.expect_value(t, vt_lib.VtHistoryCount(&p.vt), 0)

    // the server's own client, then another user's read-only one: tmux's template names the user and the flags
    sv.client_homes[2] = sv.sessions[0]
    sv.client_who[2] = {user = UserSelf(), attached = true, focused = true}
    testing.expect(t, CommandRunText(&c, "list-clients"), c.message)
    testing.expect_value(t, c.message, "client-2: a [10x4] (attached,focused,UTF-8)")
    when ODIN_OS == .Windows {
        GUEST :: "NETWORK SERVICE"
    } else {
        GUEST :: "nobody"
    }
    guest, name, found := UserLookup(GUEST, false)
    testing.expect(t, found)
    sv.client_homes[3] = sv.sessions[0]
    sv.client_who[3] = {user = guest, attached = true, read_only = true}
    testing.expect(t, CommandRunText(&c, "list-clients -t a"), c.message)
    testing.expect_value(t, c.message, fmt.tprintf("client-2: a [10x4] (attached,focused,UTF-8)\nclient-3: a [10x4] [user %s] (attached,ignore-size,read-only,UTF-8)", name))
    testing.expect(t, CommandRunText(&c, "list-clients -F '#{client_user}:#{client_readonly}:#{==:#{client_uid},#{uid}}'"), c.message)
    testing.expect_value(t, c.message, fmt.tprintf("%s:0:1\n%s:1:0", UserGroupName(UserSelf(), false), name))
    // a client nobody could name: no user, as tmux leaves it empty
    sv.client_who[3] = {attached = true}
    testing.expect(t, CommandRunText(&c, "list-clients -F '[#{client_user}#{client_uid}]' -f '#{!=:#{client_uid},#{uid}}'"), c.message)
    testing.expect_value(t, c.message, "[]")
}
