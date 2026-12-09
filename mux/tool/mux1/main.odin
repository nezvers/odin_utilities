package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import tui "../../../tui"
import mux "../.."

// The first working multiplexer, one process and no server: a window of panes in this terminal. The prefix is Ctrl+B:
//   %  split left | right      "  split top / bottom      x  close the pane      o  next pane      arrows  select the pane that way
//   d or q  quit               Ctrl+B again sends Ctrl+B to the program
// `odin run tool/mux1 -- [-t seconds] [-s COLUMNSxROWS] [-i input] [-- command [arguments]]`: with `-t` the program ends after that time and prints the screen
// (rows of text) instead of leaving it to a person, `-s` runs on a screen in memory (no console needed); `-i` is typed after the start (\n \r \t \e \\ escapes), the way a test drives it.

MAX_COLUMNS :: 400
MAX_ROWS :: 120

main :: proc() {
    os.exit(Run())
}

Run :: proc() -> int {
    @(static) cells: [2 * MAX_COLUMNS * MAX_ROWS]tui.Cell
    @(static) output: [32 * 1024]byte
    @(static) events: [256]tui.Event
    @(static) paste: [8192]byte
    @(static) clusters: [256]tui.Cluster
    @(static) links: [64]tui.Link
    @(static) native: tui.NativeBackend
    @(static) memory: tui.MemoryBackend
    @(static) screen: tui.Tui
    @(static) window: mux.Window
    @(static) bindings: mux.Bindings
    context_: mux.CommandContext = {window = &window, bindings = &bindings}
    seconds: f64
    input: string
    test_columns, test_rows: int
    command: [dynamic]string
    args: []string = os.args[1:]
    for index := 0; index < len(args); index += 1 {
        switch args[index] {
        case "-t":
            index += 1
            seconds, _ = strconv.parse_f64(args[index] if index < len(args) else "0")
        case "-s":
            index += 1
            size: []string = strings.split(args[index] if index < len(args) else "80x24", "x", context.temp_allocator)
            test_columns, _ = strconv.parse_int(size[0])
            test_rows, _ = strconv.parse_int(size[1] if len(size) > 1 else "24")
        case "-i":
            index += 1
            input = Unescape(args[index] if index < len(args) else "")
        case "--":
            append(&command, ..args[index + 1:])
            index = len(args)
        case:
            fmt.eprintln("usage: mux1 [-t seconds] [-s COLUMNSxROWS] [-i input] [-- command [arguments]]")
            return 2
        }
    }
    if test_columns > 0 {
        tui.MemoryBackendInit(&memory, test_columns, test_rows)
    }
    reason, ok := tui.TuiInit(&screen, {
        backend = tui.TuiMemoryBackend(&memory) if test_columns > 0 else tui.TuiNativeBackend(&native),
        options = tui.OPTIONS_DEFAULT + {.FOCUS} - {.MOUSE},
        cells = cells[:],
        output = output[:],
        events = events[:],
        paste = paste[:],
        clusters = clusters[:],
        links = links[:],
    })
    if !ok {
        fmt.eprintln("cannot start:", reason)
        return 1
    }
    if !mux.WindowInit(&window, screen.columns, screen.rows - 1, command[:], 2000, context.allocator) {
        tui.TuiClose(&screen)
        fmt.eprintln("cannot start the program")
        return 1
    }

    mux.CommandRunText(&context_, mux.DEFAULT_BINDINGS)
    started: time.Time = time.now()
    typed: bool
    prefix: bool
    quit: bool
    final: [MAX_ROWS]string
    for !quit {
        tui.TuiPoll(&screen, 5)                          // one thread: waits for keys a few ms, then looks at the programs
        if input != "" && !typed && time.since(started) > 700 * time.Millisecond {
            tui.TuiFeedBytes(&screen, transmute([]byte)input)
            typed = true
        }
        for {
            event, has := tui.TuiNextEvent(&screen)
            if !has {
                break
            }
            switch e in event {
            case tui.Key:
                quit = HandleKey(&context_, e, &prefix) || quit
            case tui.Resize:
                mux.WindowResize(&window, e.columns, e.rows - 1)
            case tui.Paste:
                mux.PanePaste(mux.WindowActive(&window), e.text)
            case tui.Mouse, tui.Focus:
            }
        }
        mux.WindowPump(&window)
        quit = quit || context_.quit
        for i := window.count - 1; i >= 0; i -= 1 {      // a program that ended takes its pane with it
            if window.panes[i].exited && !mux.WindowClosePane(&window, i) {
                quit = true
            }
        }
        if window.count == 0 {
            break
        }
        tui.TuiClear(&screen)
        mux.WindowDraw(&window, &screen, 0, 0)
        status: string = fmt.tprintf(" [mux] pane %d of %d  (Ctrl+B: %% \" x o arrows d)", window.active + 1, window.count)
        tui.TuiFill(&screen, {0, screen.rows - 1, screen.columns, 1}, ' ', {fg = tui.COLOR_BLACK, bg = tui.COLOR_GREEN})
        tui.TuiText(&screen, 0, screen.rows - 1, status, {fg = tui.COLOR_BLACK, bg = tui.COLOR_GREEN})
        tui.TuiPresent(&screen)
        free_all(context.temp_allocator)
        if seconds > 0 && time.duration_seconds(time.since(started)) > seconds {
            row: [512]byte
            for y in 0 ..< screen.rows {
                final[y] = strings.clone(tui.TuiRowText(&screen, y, row[:]))
            }
            break
        }
    }
    rows: int = screen.rows
    mux.WindowDestroy(&window)
    tui.TuiClose(&screen)
    if seconds > 0 {
        for y in 0 ..< rows {
            fmt.println(final[y])
        }
    }
    return 0
}

// True when the program should end. The keys after the prefix run the commands bound to them (`DEFAULT_BINDINGS`, tmux's own text).
HandleKey :: proc(c: ^mux.CommandContext, key: tui.Key, prefix: ^bool) -> bool {
    pane: ^mux.Pane = mux.WindowActive(c.window)
    if !prefix^ {
        if mux.KeyEqual(key, PREFIX) {
            prefix^ = true
            return false
        }
        mux.PaneKey(pane, key)
        return false
    }
    prefix^ = false
    if mux.KeyEqual(key, PREFIX) {
        mux.PaneKey(pane, key)                           // the prefix twice sends it to the program
        return false
    }
    if text := mux.BindingFind(c.bindings, key); text != "" {
        mux.CommandRunText(c, text)
    }
    return c.quit
}

PREFIX :: tui.Key{code = .CHARACTER, character = 'b', modifiers = {.CTRL}}

Unescape :: proc(text: string) -> string {
    builder: strings.Builder = strings.builder_make()
    for index := 0; index < len(text); index += 1 {
        if text[index] == '\\' && index + 1 < len(text) {
            index += 1
            switch text[index] {
            case 'n':
                strings.write_byte(&builder, '\n')
            case 'r':
                strings.write_byte(&builder, '\r')
            case 't':
                strings.write_byte(&builder, '\t')
            case 'e':
                strings.write_byte(&builder, 0x1b)
            case 'b':
                strings.write_byte(&builder, 0x02)       // Ctrl+B, the prefix
            case:
                strings.write_byte(&builder, text[index])
            }
            continue
        }
        strings.write_byte(&builder, text[index])
    }
    return strings.to_string(builder)
}
