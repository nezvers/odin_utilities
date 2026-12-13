package mux

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import tui "../terminal_ui"

// `display-panes`, after `cmd-display-panes.c` of tmux 3.6: the numbers of the panes, big, over each pane; a digit (a letter from ten on) goes to that one. It is
// of the client, like the tree, and ends after `display-panes-time` milliseconds (0: with a key).

PaneNumbers :: struct {
    open: bool,
    keys: bool,                                          // a number key chooses (`-N`: none does)
    until: time.Tick,                                    // when it ends, {}: not by itself
    template: [TREE_TEXT_MAX]u8,
    template_length: int,
}

// The digits of tmux's `window_clock_table`, five by five, a row to a number.
@(private)
BIG_DIGITS := [10][5]u8{
    {0b11111, 0b10001, 0b10001, 0b10001, 0b11111},
    {0b00001, 0b00001, 0b00001, 0b00001, 0b00001},
    {0b11111, 0b00001, 0b11111, 0b10000, 0b11111},
    {0b11111, 0b00001, 0b11111, 0b00001, 0b11111},
    {0b10001, 0b10001, 0b11111, 0b00001, 0b00001},
    {0b11111, 0b10000, 0b11111, 0b00001, 0b11111},
    {0b11111, 0b10000, 0b11111, 0b10001, 0b11111},
    {0b11111, 0b00001, 0b00001, 0b00001, 0b00001},
    {0b11111, 0b10001, 0b11111, 0b10001, 0b11111},
    {0b11111, 0b10001, 0b11111, 0b00001, 0b11111},
}

// `display-panes [-bN] [-d milliseconds] [template]`. tmux without `-b` holds the commands behind it back until the numbers are gone; here they run at once.
@(private)
CmdDisplayPanes :: proc(c: ^CommandContext, args: []string) -> bool {
    a, reason, ok := ArgsParse("bd:Nt:", args)
    if !ok {
        c.message = reason
        return false
    }
    if c.home == nil {
        c.message = "no client"
        return false
    }
    delay: int = OptionNumber(&c.home.options, "display-panes-time")
    if a.present['d'] {
        number, good := ParseNumber(a.value['d'])
        if !good {
            c.message = "delay invalid"
            return false
        }
        delay = number
    }
    n: ^PaneNumbers = &c.numbers
    n^ = {open = true, keys = !a.present['N']}
    if delay > 0 {
        n.until = time.tick_add(time.tick_now(), time.Duration(delay) * time.Millisecond)
    }
    n.template_length = copy(n.template[:], a.positional[0] if len(a.positional) > 0 else `select-pane -t "%%%"`)
    return true
}

@(private)
ParseNumber :: proc(text: string) -> (number: int, ok: bool) {
    for r in text {
        if r < '0' || r > '9' || number > 1_000_000_000 {
            return 0, false
        }
        number = number * 10 + int(r - '0')
    }
    return number, text != ""
}

// Ends the numbers whose time is over; true when it did (the screen is to be drawn).
PaneNumbersTick :: proc(n: ^PaneNumbers) -> bool {
    if !n.open || n.until == {} || time.tick_diff(n.until, time.tick_now()) < 0 {
        return false
    }
    n.open = false
    return true
}

// A key while the numbers show. True when it was for them; others go where they always go and the numbers stay.
@(private)
PaneNumbersKey :: proc(c: ^CommandContext, key: tui.Key) -> bool {
    n: ^PaneNumbers = &c.numbers
    PaneNumbersTick(n)
    if !n.open || !n.keys || key.code != .CHARACTER {
        return false
    }
    index: int
    switch {
    case key.character >= '0' && key.character <= '9':
        index = int(key.character - '0')
    case key.character >= 'a' && key.character <= 'z' && key.modifiers == {}:
        index = 10 + int(key.character - 'a')
    case:
        return false
    }
    n.open = false
    w: ^Window = c.home.current
    place: int = index - OptionNumber(&w.options, "pane-base-index")
    if place < 0 || place >= w.count {
        return true
    }
    id: string = fmt.tprintf("%%%d", w.panes[place].id)
    WindowUnzoom(w)
    template: string = strings.clone(string(n.template[:n.template_length]), context.temp_allocator)
    CommandRunText(c, TemplateReplace(template, id, 1))
    return true
}

// `display-panes-active-colour` or `display-panes-colour`: unset, the table has the default as the number of a colour.
@(private)
PaneColour :: proc(s: ^Session, active: bool) -> tui.Color {
    name: string = "display-panes-active-colour" if active else "display-panes-colour"
    if text := OptionText(&s.options, name); text != "" {
        color, _ := ColorFromName(text)
        return color
    }
    return tui.TuiColorIndexed(u8(OptionNumber(&s.options, name)))
}

// The numbers over the panes of the window that is drawn from the row `y`.
PaneNumbersDraw :: proc(s: ^Session, t: ^tui.Tui, at_x: int, at_y: int) {
    w: ^Window = s.current
    base: int = OptionNumber(&w.options, "pane-base-index")
    for pane, i in w.panes[:w.count] {
        if w.zoomed && i != w.active {
            continue
        }
        r: tui.Rect = WindowRect(w, pane)
        r.x += at_x
        r.y += at_y
        number: int = base + i
        text: string = fmt.tprintf("%d", number)
        if r.width < len(text) || r.height <= 0 {
            continue
        }
        color: tui.Color = PaneColour(s, i == w.active)
        letter: string = fmt.tprintf("%c", rune('a' + number - 10)) if number > 9 && number < 36 else ""
        x: int = r.x + r.width / 2
        top: int = r.y + r.height / 2
        letters: tui.Style = {fg = color}
        if r.width < len(text) * 6 || r.height < 5 {
            if letter != "" && r.width >= len(text) + 2 {
                tui.TuiText(t, x - (len(text) + 2) / 2, top, fmt.tprintf("%s %s", text, letter), letters)
            } else {
                tui.TuiText(t, x - len(text) / 2, top, text, letters)
            }
            continue
        }
        x -= len(text) * 3
        top -= 2
        block: tui.Style = {bg = color}
        for digit in text {
            for row, j in BIG_DIGITS[digit - '0'] {
                for column in 0 ..< 5 {
                    if row & (0b10000 >> uint(column)) != 0 {
                        tui.TuiPut(t, x + column, top + j, ' ', block)
                    }
                }
            }
            x += 6
        }
        if r.height <= 6 {
            continue
        }
        size: string = fmt.tprintf("%dx%d", r.width, r.height)
        if r.width >= len(size) {
            tui.TuiText(t, r.x + r.width - len(size), r.y, size, letters)
        }
        if letter != "" {
            tui.TuiText(t, r.x + r.width / 2 + len(text) * 3 - len(letter) - 1, top + 5, letter, letters)
        }
    }
}

// The places and sizes are those on tmux 3.6's screen for the same panes.
@(test)
DisplayPanesTest :: proc(t: ^testing.T) {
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
    for text in ([]string{"new-session -d -x 80 -y 23 -s a", "split-window -h", "split-window -v", "select-pane -t 2"}) {
        testing.expect(t, CommandRunText(&c, text), c.message)
    }
    backend: tui.MemoryBackend
    tui.MemoryBackendInit(&backend, 80, 23, context.temp_allocator)
    screen: tui.Tui
    cells: []tui.Cell = make([]tui.Cell, 80 * 23 * 2, context.temp_allocator)
    output: [4096]byte
    events: [8]tui.Event
    paste: [64]byte
    tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
    defer tui.TuiClose(&screen)

    testing.expect(t, CommandRunText(&c, "display-panes -d 0"), c.message)
    tui.TuiClear(&screen)
    PaneNumbersDraw(c.home, &screen, 0, 0)
    Block :: proc(screen: ^tui.Tui, x: int, y: int) -> bool {
        return screen.back[y * screen.columns + x].style.bg != tui.COLOR_DEFAULT
    }
    // pane 0 is 40x23 at the left: the digit starts at 17, 9; pane 1 is 39x11 at the top right: 57, 3
    testing.expect(t, Block(&screen, 17, 9) && Block(&screen, 21, 13) && !Block(&screen, 18, 10))
    testing.expect(t, Block(&screen, 61, 3) && Block(&screen, 61, 7) && !Block(&screen, 57, 3))
    row: [512]byte
    testing.expect(t, strings.has_suffix(strings.trim_right(tui.TuiRowText(&screen, 0, row[:]), " "), "39x11"))
    testing.expect(t, strings.contains(tui.TuiRowText(&screen, 0, row[:]), "40x23"))

    Press :: proc(c: ^CommandContext, name: string) {
        key, _ := KeyFromName(name)
        ClientKey(c, key)
    }
    testing.expect_value(t, PaneColour(c.home, true), tui.COLOR_RED)
    testing.expect_value(t, PaneColour(c.home, false), tui.COLOR_BLUE)
    testing.expect(t, CommandRunText(&c, "set -g display-panes-colour green"), c.message)
    testing.expect_value(t, PaneColour(c.home, false), tui.TuiColorIndexed(2))

    // other keys leave them there, a number of a pane goes to it
    w: ^Window = c.home.current
    testing.expect_value(t, w.active, 2)
    Press(&c, "Enter")
    testing.expect(t, c.numbers.open)
    Press(&c, "0")
    testing.expect(t, !c.numbers.open)
    testing.expect_value(t, w.active, 0)
    // a number there is no pane for only ends them, as does the time
    testing.expect(t, CommandRunText(&c, "display-panes -d 0"), c.message)
    Press(&c, "7")
    testing.expect(t, !c.numbers.open)
    testing.expect_value(t, w.active, 0)
    testing.expect(t, CommandRunText(&c, "display-panes -d 1"), c.message)
    time.sleep(5 * time.Millisecond)
    testing.expect(t, PaneNumbersTick(&c.numbers))
    testing.expect(t, CommandRunText(&c, "display-panes -d 0 'resize-pane -Z -t \"%%%\"'"), c.message)
    Press(&c, "1")
    testing.expect(t, w.zoomed && w.active == 1)
}
