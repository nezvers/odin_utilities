package mux

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// `choose-buffer` and `choose-client`, after `window-buffer.c` and `window-client.c` of tmux 3.6: the list of `tree.odin` over the paste buffers or the clients.
// A client has no terminal name here, it is `client-N` by its slot.

// `choose-buffer|choose-client [-NrZ] [-f filter] [-O name] [-t target] [template]`. With nothing to list nothing opens.
@(private)
CmdChoose :: proc(c: ^CommandContext, mode: TreeMode, args: []string) -> bool {
    a, reason, ok := ArgsParse("F:f:K:NO:rt:yZ", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.home == nil {
        c.message = "no client"
        return false
    }
    t: ^Tree = &c.tree
    t^ = {open = true, pressed_line = -1, mode = mode, home = c.home.id}
    t.preview = .OFF if a.present['N'] else .NORMAL
    t.sort = .NAME if a.value['O'] == "name" else .INDEX
    t.reversed = a.present['r']
    t.template_length = copy(t.template[:], a.positional[0] if len(a.positional) > 0 else "")
    lines: []TreeLine = TreeLines(t, c.home.server)
    if len(lines) == 0 {
        t.open = false
        return true
    }
    t.current = lines[0].item
    return true
}

// The lines of the two lists: the buffers the newest first, the clients by their slot.
@(private)
ChooserLines :: proc(t: ^Tree, sv: ^Server, lines: ^[dynamic]TreeLine) {
    home: ^Session = sv.sessions[0] if sv.count > 0 else nil
    for s in sv.sessions[:sv.count] {
        if s.id == t.home {
            home = s
        }
    }
    if home == nil {
        return
    }
    if t.mode == .BUFFERS {
        #reverse for id, i in sv.buffer_ids[:sv.buffer_count] {
            append(lines, TreeLine{item = {kind = .BUFFER, pane = id}, session = home, pane = -1, parent = -1, name = BufferName(sv, i)})
        }
    } else {
        for s, slot in sv.client_homes {
            if s != nil {
                append(lines, TreeLine{item = {kind = .CLIENT, pane = slot}, session = s, pane = -1, parent = -1, name = fmt.tprintf("client-%d", slot)})
            }
        }
    }
    if t.sort == .NAME {
        slice.sort_by(lines[:], proc(a, b: TreeLine) -> bool {return a.name < b.name})
    }
    if t.reversed {
        slice.reverse(lines[:])
    }
    if len(lines) > 0 {
        lines[len(lines) - 1].last = true
    }
}

// The text of the buffer a line is of.
@(private)
ChooserBuffer :: proc(line: TreeLine) -> string {
    sv: ^Server = line.session.server
    for id, i in sv.buffer_ids[:sv.buffer_count] {
        if id == line.item.pane {
            return sv.buffers[i]
        }
    }
    return ""
}

// What follows the name: when it was copied and how it starts; the session of a client.
@(private)
ChooserText :: proc(line: TreeLine) -> string {
    if line.item.kind == .CLIENT {
        return fmt.tprintf("session %s", line.session.name)
    }
    sv: ^Server = line.session.server
    at: int = BufferFind(sv, line.name)
    if at < 0 {
        return ""
    }
    sample, _ := strings.replace_all(sv.buffers[at], "\n", "\\n", context.temp_allocator)
    sample, _ = strings.replace_all(sample, "\t", "\\t", context.temp_allocator)
    // `#` is not a format here
    sample, _ = strings.replace_all(sample, "#", "##", context.temp_allocator)
    return fmt.tprintf("%s: %s", PrettyTime(sv.buffer_times[at], Now()), sample)
}

// The lines of the buffer, as many as fit.
@(private)
ChooserBufferPreview :: proc(line: TreeLine, t: ^tui.Tui, area: tui.Rect) {
    rest: string = ChooserBuffer(line)
    tui.TuiClip(t, area)
    defer tui.TuiClipEnd(t)
    for row in 0 ..< area.height {
        if rest == "" {
            break
        }
        end: int = strings.index_byte(rest, '\n')
        text: string = rest if end < 0 else rest[:end]
        rest = "" if end < 0 else rest[end + 1:]
        text, _ = strings.replace_all(text, "\t", "        ", context.temp_allocator)
        tui.TuiText(t, area.x, area.y + row, text, {})
    }
}

// The keys only these lists have: `p` `P` paste, `d` `D` delete a buffer or detach a client.
@(private)
ChooserKey :: proc(c: ^CommandContext, line: TreeLine, key: tui.Key) -> bool {
    t: ^Tree = &c.tree
    switch {
    case t.mode == .BUFFERS && TreeIs(key, "p"):
        TreeChoose(c, line)
    case t.mode == .BUFFERS && TreeIs(key, "P"):
        t.open = false
        TreeEachTagged(c, proc(c: ^CommandContext, line: TreeLine) {CommandRunText(c, fmt.tprintf("paste-buffer -p -b %s", line.name))})
    case t.mode == .BUFFERS && TreeIs(key, "d"):
        CommandRunText(c, fmt.tprintf("delete-buffer -b %s", line.name))
    case t.mode == .BUFFERS && TreeIs(key, "D"):
        TreeEachTagged(c, proc(c: ^CommandContext, line: TreeLine) {CommandRunText(c, fmt.tprintf("delete-buffer -b %s", line.name))})
    case t.mode == .CLIENTS && TreeIs(key, "d"):
        CommandRunText(c, fmt.tprintf("detach-client -t %s", line.name))
    case t.mode == .CLIENTS && TreeIs(key, "D"):
        TreeEachTagged(c, proc(c: ^CommandContext, line: TreeLine) {CommandRunText(c, fmt.tprintf("detach-client -t %s", line.name))})
    case:
        return false
    }
    return true
}

// `detach-client [-t client-N]`
@(private)
CmdDetachClient :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("aPE:s:t:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.read_only && (a.present['s'] || a.present['a'] || (a.present['t'] && a.value['t'] != fmt.tprintf("client-%d", c.slot))) {
        c.message = "client is read-only"                // it detaches only itself
        return false
    }
    if !a.present['t'] {
        c.quit = true
        return true
    }
    sv: ^Server = c.server if c.server != nil else c.home.server
    slot, valid := strconv.parse_int(strings.trim_prefix(a.value['t'], "client-"))
    if !valid || slot < 0 || slot >= len(sv.client_homes) || sv.client_homes[slot] == nil {
        c.message = fmt.tprintf("can't find client: %s", a.value['t'])
        return false
    }
    if slot == c.slot && c.attached {
        c.quit = true
    } else {
        sv.detach[slot] = true
    }
    return true
}

// The lists of buffers and clients, their keys, tags and the filter of the window tree.
@(test)
ChooserTest :: proc(t: ^testing.T) {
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
    for text in ([]string{"new-session -d -x 60 -y 20 -s k -n one", "set-buffer first", "set-buffer 'second one'", "set-buffer third"}) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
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
        tui.MemoryBackendInit(&backend, 60, 19, context.temp_allocator)
        screen: tui.Tui
        cells: []tui.Cell = make([]tui.Cell, 60 * 19 * 2, context.temp_allocator)
        output: [4096]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        TreeDraw(&c.tree, c.server, &screen, 0, 19)
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        row: [512]byte
        for y in 0 ..< 19 {
            strings.write_string(&out, tui.TuiRowText(&screen, y, row[:]))
            strings.write_byte(&out, '\n')
        }
        return strings.to_string(out)
    }

    // the buffers, the newest first; `d` deletes one, tagged ones go with `D`
    Press(&c, "C-b", "=")
    testing.expect(t, c.tree.open)
    screen: string = Screen(&c)
    testing.expect(t, strings.has_prefix(screen, "(0) buffer2: "), screen)
    testing.expect(t, strings.contains(screen, ": second one"), screen)
    Press(&c, "j", "d")
    testing.expect_value(t, sv.buffer_count, 2)
    Press(&c, "g", "t", "t")
    testing.expect(t, strings.contains(Screen(&c), "buffer0*: "), Screen(&c))
    Press(&c, "D")
    testing.expect_value(t, sv.buffer_count, 0)
    testing.expect(t, !c.tree.open || len(TreeLines(&c.tree, &sv)) == 0)
    Press(&c, "q")
    c.tree.open = false
    Press(&c, "C-b", "=")
    testing.expect(t, !c.tree.open)                      // nothing to list

    // the clients: another one is sent away by the daemon
    sv.client_homes[0], sv.client_homes[3] = c.home, c.home
    Press(&c, "C-b", "D")
    screen = Screen(&c)
    testing.expect(t, strings.contains(screen, "client-0: session k") && strings.contains(screen, "client-3: session k"), screen)
    Press(&c, "j", "d")
    testing.expect(t, sv.detach[3] && !c.quit)
    Press(&c, "q")
    sv.client_homes[0], sv.client_homes[3], sv.detach[3] = nil, nil, false

    // `f` in the tree asks for a filter; `t` tags, `X` kills the tagged
    for text in ([]string{"new-window -n two", "new-window -n three"}) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    Press(&c, "C-b", "w", "f")
    testing.expect_value(t, c.prompt.kind, PromptKind.FILTER)
    for r in "#{==:#{window_name},two}" {
        ClientKey(&c, {code = .CHARACTER, character = r})
    }
    Press(&c, "Enter")
    testing.expect_value(t, len(TreeLines(&c.tree, &sv)), 2)
    Press(&c, "f", "C-u", "Enter")
    testing.expect_value(t, len(TreeLines(&c.tree, &sv)), 4)
    Press(&c, "g", "j", "t", "t", "X")
    testing.expect_value(t, TreeQuestion(&c.tree, &sv), "Kill 2 tagged? ")
    Press(&c, "y")
    testing.expect_value(t, sv.sessions[0].count, 1)
}
