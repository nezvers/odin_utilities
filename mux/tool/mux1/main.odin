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
// `odin run tool/mux1 -- [-t seconds] [-s COLUMNSxROWS] [-f config] [-C commands] [-i input] [-- command [arguments]]`: with `-t` the program ends after that time and prints the screen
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
    @(static) session: mux.Session
    @(static) bindings: mux.Bindings
    context_: mux.CommandContext = {session = &session, home = &session, attached = true, bindings = &bindings}
    seconds: f64
    input: string
    config: string
    startup: string
    startup_message: string                              // what the configuration said that went wrong, shown until a key comes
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
        case "-C":
            index += 1
            startup = args[index] if index < len(args) else ""
        case "-f":
            index += 1
            config = args[index] if index < len(args) else ""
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
    if !mux.SessionInit(&session, screen.columns, screen.rows - 1, command[:], 2000, context.allocator) {
        tui.TuiClose(&screen)
        fmt.eprintln("cannot start the program")
        return 1
    }

    mux.CommandRunDefaults(&context_)
    if config != "" {
        // the configuration of tmux (the part of the language that exists here); a line that fails is shown in the status row
        mux.CommandRunText(&context_, fmt.tprintf("source-file %s", mux.QuoteWord(config)))
        startup_message = strings.clone(mux.ClientShow(&context_, context_.message))
    }
    if startup != "" {
        mux.CommandRunText(&context_, startup)                  // commands as typed after the prefix would
        if context_.message != "" {
            startup_message = strings.clone(mux.ClientShow(&context_, context_.message))
        }
    }
    started: time.Time = time.now()
    typed: bool
    kept_message: string
    defer delete(kept_message)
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
                startup_message = ""
                context_.message = ""
                quit = mux.ClientKey(&context_, e) || quit
                if context_.message != "" {
                    delete(kept_message)
                    kept_message = strings.clone(mux.ClientShow(&context_, context_.message))      // the answer is temp memory, the screen is drawn until the next key
                    startup_message = kept_message
                }
            case tui.Resize:
                for i in 0 ..< session.server.count {
                    mux.HooksEnter(&context_)
                    mux.SessionResize(session.server.sessions[i], e.columns, e.rows - 1)
                    mux.HooksLeave(&context_)
                }
            case tui.Paste:
                mux.ClientPaste(&context_, e.text)
            case tui.Mouse:
                context_.message = ""
                if mux.ClientMouse(&context_, e) {
                    startup_message = ""
                }
            case tui.Focus:
            }
        }
        for i := session.server.count - 1; i >= 0; i -= 1 {
            other: ^mux.Session = session.server.sessions[i]
            mux.SessionPump(other)                       // the windows and sessions that are not shown go on running
            if !mux.SessionHasExited(other) {
                continue
            }
            mux.HooksBaseline(session.server)
            alive: bool = mux.SessionReap(other)         // a program that ended takes its pane, and a window without panes, with it; a session without windows ends
            mux.HooksSync(session.server, true)
            if !alive {
                mux.CommandRunText(&context_, fmt.tprintf("kill-session -t '$%d'", other.id))
            }
        }
        mux.HooksDrain(&context_, session.server)
        mux.FormatJobsPump(session.server)               // `#()` of the status line
        // what was behind a `wait-for` that is over
        for {
            waiter := mux.ServerWaitEnded(session.server) or_break
            defer mux.WaiterDestroy(session.server, &waiter)
            mux.CommandRunText(&context_, waiter.rest)
        }
        // `if-shell -b` and `run-shell -b` that ended
        for {
            job, code, output := mux.ServerJobEnded(session.server) or_break
            defer mux.JobDestroy(session.server, &job)
            context_.message = ""
            mux.JobComplete(&context_, job, code, output)
            if context_.message != "" {
                delete(kept_message)
                kept_message = strings.clone(mux.ClientShow(&context_, context_.message))
                startup_message = kept_message
            }
        }
        quit = quit || context_.quit
        if quit || context_.home == nil {
            break
        }
        mux.PopupPump(&context_, screen.columns, screen.rows)
        mux.MouseTick(&context_)
        mux.ClientTick(&context_)
        mux.ClientSeen(&context_)
        mux.PaneNumbersTick(&context_.numbers)
        tui.TuiMouse(&screen, mux.OptionNumber(&context_.home.options, "mouse") != 0)
        tui.TuiClear(&screen)
        mux.SessionDraw(context_.home, &screen, startup_message, &context_.prompt, &context_.tree, &context_.numbers, &context_.menu, &context_.popup)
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
    mux.PopupClose(&context_)
    mux.SessionDestroy(&session)
    tui.TuiClose(&screen)
    if seconds > 0 {
        for y in 0 ..< rows {
            fmt.println(final[y])
        }
    }
    return 0
}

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
            case 'a':
                strings.write_byte(&builder, 0x01)       // Ctrl+A
            case:
                strings.write_byte(&builder, text[index])
            }
            continue
        }
        strings.write_byte(&builder, text[index])
    }
    return strings.to_string(builder)
}
