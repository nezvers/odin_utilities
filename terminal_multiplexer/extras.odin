package mux

import "core:fmt"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// The small things behind keys of the prefix table: `list-buffers`, `delete-buffer`, `show-messages` and `clock-mode`.

BUFFER_SAMPLE :: 200                                     // bytes of a buffer that `#{buffer_sample}` shows

// A buffer on one line, as tmux's `paste_make_sample`: control bytes escaped, cut with `...` (temp memory).
@(private)
BufferSample :: proc(text: string) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    cut: bool = len(text) > BUFFER_SAMPLE
    for r in text {
        if strings.builder_len(out) >= BUFFER_SAMPLE {
            cut = true
            break
        }
        switch r {
        case 0:
            strings.write_string(&out, "\\0")
        case '\\':
            strings.write_string(&out, "\\\\")
        case '\a' ..= '\r':
            letters := [7]string{"\\a", "\\b", "\\t", "\\n", "\\v", "\\f", "\\r"}
            strings.write_string(&out, letters[r - '\a'])
        case 1 ..= 6, 14 ..= 31, 127:
            fmt.sbprintf(&out, "\\%03o", int(r))
        case:
            strings.write_rune(&out, r)
        }
    }
    if cut {
        strings.write_string(&out, "...")
    }
    return strings.to_string(out)
}

// `list-buffers [-F format] [-f filter]`: the newest first.
@(private)
CmdListBuffers :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("F:f:", args)
    if !ok {
        c.message = reason
        return false
    }
    sv: ^Server = c.session.server
    template: string = a.value['F'] if a.present['F'] else `#{buffer_name}: #{buffer_size} bytes: "#{buffer_sample}"`
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    defer sv.listing_buffer = 0
    for i := sv.buffer_count - 1; i >= 0; i -= 1 {
        sv.listing_buffer = i + 1
        ListRow(&out, {c.session, c.window, -1}, template, a.value['f'])
    }
    c.message = strings.to_string(out)
    return true
}

// `delete-buffer [-b name]`: the newest without a name.
@(private)
CmdDeleteBuffer :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("b:", args)
    if !ok {
        c.message = reason
        return false
    }
    sv: ^Server = c.session.server
    index: int = BufferFind(sv, a.value['b']) if a.present['b'] else BufferTop(sv)
    if index < 0 {
        c.message = "no buffers" if !a.present['b'] else fmt.tprintf("no buffer %s", a.value['b'])
        return false
    }
    BufferRemove(sv, index)
    return true
}

// `show-messages`: the newest first.
@(private)
CmdShowMessages :: proc(c: ^CommandContext, args: []string) -> bool {
    sv: ^Server = c.session.server
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    #reverse for text, i in sv.messages[:sv.message_count] {
        fmt.sbprintfln(&out, "%s: %s", TimeText("%H:%M", LocalTime(sv.message_times[i])), text)
    }
    c.message = strings.trim_right(strings.to_string(out), "\n")
    return true
}

// `clock-mode [-t target]`
@(private)
CmdClockMode :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("t:", args)
    if !ok {
        c.message = reason
        return false
    }
    index: int = TargetPane(c, &a) or_return
    CopyModeLeave(c.window.panes[index])
    c.window.panes[index].clock = true
    return true
}

@(private)
CLOCK_COLON := [5]u8{0b00000, 0b00100, 0b00000, 0b00100, 0b00000}

// The time in the middle of the pane, in big digits when there is room (`clock-mode-colour`, `clock-mode-style`).
ClockDraw :: proc(w: ^Window, t: ^tui.Tui, area: tui.Rect) {
    style: string = OptionText(&w.options, "clock-mode-style")
    seconds: bool = strings.has_suffix(style, "seconds")
    format: string = "%H:%M:%S" if seconds else "%H:%M"
    if strings.has_prefix(style, "12") {
        format = "%l:%M:%S %p" if seconds else "%l:%M %p"
    }
    text: string = TimeText(format, LocalTime(Now()))
    color: tui.Color = tui.TuiColorIndexed(u8(OptionNumber(&w.options, "clock-mode-colour")))
    if name := OptionText(&w.options, "clock-mode-colour"); name != "" {
        color, _ = ColorFromName(name)
    }
    tui.TuiFill(t, area, ' ', {})
    // only digits and colons have big shapes
    digits: string = text
    if end := strings.index_byte(digits, ' '); end > 0 {
        digits = digits[:end]
    }
    if area.width < 6 * len(digits) || area.height < 6 {
        if len(text) <= area.width && area.height > 0 {
            tui.TuiText(t, area.x + (area.width - len(text)) / 2, area.y + area.height / 2, text, {fg = color})
        }
        return
    }
    x: int = area.x + (area.width - 6 * len(digits)) / 2
    y: int = area.y + area.height / 2 - 3
    block: tui.Style = {bg = color}
    for r in digits {
        if r >= '0' && r <= '9' || r == ':' {
            shape: [5]u8 = CLOCK_COLON if r == ':' else BIG_DIGITS[r - '0']
            for row, j in shape {
                for column in 0 ..< 5 {
                    if row & (0b10000 >> uint(column)) != 0 {
                        tui.TuiPut(t, x + column, y + j, ' ', block)
                    }
                }
            }
        }
        x += 6
    }
}

// What the keys of this file's commands and of the marked pane and `find-window` do.
@(test)
PrefixKeysTest :: proc(t: ^testing.T) {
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
    testing.expect(t, CommandRunText(&c, "new-session -d -x 60 -y 12 -s k -n one"), c.message)
    c.home = sv.sessions[0]

    Prefix :: proc(c: ^CommandContext, name: string) {
        key, ok := KeyFromName(name)
        assert(ok, name)
        ClientKey(c, {code = .CHARACTER, character = 'b', modifiers = {.CTRL}})
        ClientKey(c, key)
    }
    Plain :: proc(c: ^CommandContext, name: string) {
        key, _ := KeyFromName(name)
        ClientKey(c, key)
    }
    Run :: proc(t: ^testing.T, c: ^CommandContext, text: string, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, text), c.message, loc = loc)
    }

    // buffers: listed the newest first, `-` takes the newest
    Run(t, &c, "set-buffer first")
    Run(t, &c, "set-buffer 'second one'")
    Run(t, &c, "list-buffers")
    testing.expect_value(t, c.message, "buffer1: 10 bytes: \"second one\"\nbuffer0: 5 bytes: \"first\"")
    Prefix(&c, "-")
    Run(t, &c, "list-buffers")
    testing.expect_value(t, c.message, "buffer0: 5 bytes: \"first\"")

    // `/` takes the next key and says what it does
    Prefix(&c, "/")
    testing.expect_value(t, c.prompt.kind, PromptKind.COMMAND)
    Plain(&c, "t")
    testing.expect_value(t, c.prompt.kind, PromptKind.NONE)
    testing.expect(t, strings.contains(c.message, "Show a clock"), c.message)

    // `t` shows the clock, a key ends it
    pane: ^Pane = WindowActive(c.home.current)
    Prefix(&c, "t")
    testing.expect(t, pane.clock)
    Plain(&c, "q")
    testing.expect(t, !pane.clock)

    // the marked pane is what `swap-pane` and `join-pane` take without `-s`
    Run(t, &c, "split-window -h")
    left, right: ^Pane = c.home.current.panes[0], c.home.current.panes[1]
    Prefix(&c, "m")
    testing.expect_value(t, sv.marked, right.id + 1)
    Run(t, &c, "display-message -p '#{window_flags} #{window_marked_flag}'")
    testing.expect_value(t, c.message, "*M 1")
    Run(t, &c, "swap-pane -t 0")
    testing.expect(t, c.home.current.panes[0] == right && c.home.current.panes[1] == left)
    Prefix(&c, "M")
    testing.expect_value(t, sv.marked, 0)

    // `f` opens the tree with only what has the text
    Run(t, &c, "new-window -n another")
    Run(t, &c, "find-window anoth")
    testing.expect(t, c.tree.open)
    lines: []TreeLine = TreeLines(&c.tree, &sv)
    testing.expect_value(t, len(lines), 3)               // the session, the window and its pane
    Plain(&c, "q")
    Run(t, &c, "find-window nowhere-at-all")
    testing.expect(t, !c.tree.open)

    // the messages, the newest first
    MessageLog(&sv, "one")
    MessageLog(&sv, "two")
    CommandRunText(&c, "set -s message-limit 1")
    MessageLog(&sv, "three")
    testing.expect_value(t, sv.message_count, 1)
    CommandRunText(&c, "set -s message-limit 1000")
    MessageLog(&sv, "one")
    MessageLog(&sv, "two")
    Run(t, &c, "show-messages")
    testing.expect(t, strings.index(c.message, "two") < strings.index(c.message, "one"), c.message)
}
