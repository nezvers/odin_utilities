package main

import "core:fmt"
import "core:os"
import "core:time"
import tui "../.."
import widgets "../../widgets"

// A small tour of the library in a real terminal: a box, colors, wide characters, the last events, a button and a line you can type in. Esc or
// Ctrl+C quits. Run it in cmd, PowerShell, Windows Terminal or any Linux/macOS terminal: `odin run tool/demo`.
//
// `odin run tool/demo -define:DEMO_TEST=true` plays a script instead of waiting for a person: the same loop and the same drawing, but the events come
// from a `widgets.Player` (clicks by the name of the button, typed text), the report goes to stderr and the exit code is 0 when every check held.

MAX_COLUMNS :: 400
MAX_ROWS :: 120
DEMO_TEST :: #config(DEMO_TEST, false)

LOG_LINES :: 8
LOG_WIDTH :: 96

Demo :: struct {
    log_text: [LOG_LINES][LOG_WIDTH]u8,
    log_length: [LOG_LINES]int,
    log_count: int,
    log_items: [LOG_LINES]string,
    log_state: widgets.ListState,
    button: widgets.ButtonState,
    clicks: int,
    input: widgets.TextInputState,
    input_buffer: [256]byte,
    undo: [1024]byte,
    mouse_x, mouse_y: int,
    frames: int,
}

main :: proc() {
    os.exit(Run())
}

Run :: proc() -> int {
    @(static) cells: [2 * MAX_COLUMNS * MAX_ROWS]tui.Cell
    @(static) output: [16 * 1024]byte
    @(static) events: [64]tui.Event
    @(static) paste: [4096]byte
    @(static) clusters: [256]tui.Cluster
    @(static) links: [64]tui.Link
    @(static) demo: Demo
    @(static) ui: widgets.Ui                             // it points into itself during a frame: keep it where it is
    @(static) native: tui.NativeBackend
    @(static) screen: tui.Tui
    reason, ok := tui.TuiInit(&screen, {
        backend = tui.TuiNativeBackend(&native),
        options = tui.OPTIONS_DEFAULT + {.MOUSE, .FOCUS},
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
    defer tui.TuiClose(&screen)

    widgets.UiInit(&ui, &screen)
    widgets.TextInputInit(&demo.input, demo.input_buffer[:], demo.undo[:])

    player: widgets.Player
    terminal: tui.Terminal
    if DEMO_TEST {
        widgets.PlayerStart(&player, DemoScript())
        tui.TuiPoll(&screen, 500)                        // the answers to the questions of the start
        terminal = tui.TuiTerminal(&screen)
    }

    for {
        if DEMO_TEST {
            if widgets.PlayerFinished(&player) || player.frame >= 3000 {
                widgets.PlayerFrame(&player, &ui, &demo)          // the checks after the last step
                break
            }
            widgets.PlayerFrame(&player, &ui, &demo)
            time.sleep(8 * time.Millisecond)             // slow enough to watch
        } else {
            tui.TuiPoll(&screen, 100)
        }
        widgets.UiBegin(&ui)
        for event in ui.events {
            if key, is_key := event.(tui.Key); is_key {
                if key.code == .ESCAPE || (key.code == .CHARACTER && key.character == 'c' && .CTRL in key.modifiers) {
                    return 0
                }
                if key.code == .CHARACTER && key.character == 'z' && .CTRL in key.modifiers {
                    tui.TuiSuspend(&screen)           // like a shell: fg brings it back
                }
            }
            DemoLog(&demo, event)
        }
        demo.frames += 1
        Draw(&ui, &demo)
        widgets.UiEnd(&ui)
        tui.TuiPresent(&screen)
        free_all(context.temp_allocator)
    }

    if DEMO_TEST {
        tui.TuiClose(&screen)                            // so the report lands on a normal terminal
        fmt.eprintln("terminal:", terminal.answered, "sixel", terminal.sixel, "kitty graphics", terminal.kitty_graphics, "kitty keyboard", terminal.kitty_keyboard, "cell", terminal.cell_width, "x", terminal.cell_height, "name", tui.TerminalVersion(&terminal))
        return DemoReport(&player)
    }
    return 0
}

// What the script does, by what the screen says and not by where it is.
DemoScript :: proc() -> []widgets.Step {
    @(static) script: [12]widgets.Step
    script = {
        widgets.Wait(2),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.ThingShown(c, .BUTTON, "Click me") }, "the button lists itself"),
        widgets.ClickOn(.BUTTON, "Click me"),
        widgets.Wait(1),
        widgets.ClickOn(.BUTTON, "Click me"),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "clicked 2 times") && widgets.TextShown(c, 0, "mouse") }, "two clicks counted and the events list shows the mouse"),
        widgets.ClickOn(.TEXT_FIELD, ""),
        widgets.Type("héllo wörld"),
        widgets.Key(.BACKSPACE),
        widgets.Wait(1),
        widgets.Expect(proc(c: ^widgets.ScriptContext) -> bool { return widgets.TextShown(c, 0, "héllo wörl") && widgets.IsFocused(c, .TEXT_FIELD, "") }, "the typed text shows and the field has the focus"),
    }
    return script[:]
}

DemoReport :: proc(player: ^widgets.Player) -> int {
    report: widgets.Report = player.report
    if !PlayerFinishedOk(player) {
        fmt.eprintfln("demo test FAILED: %d of %d steps, %d frames", report.steps, len(player.script), report.frames)
        for index in 0 ..< report.failure_count {
            failure: widgets.Failure = report.failures[index]
            fmt.eprintfln("  step %d frame %d: %s", failure.step, failure.frame, failure.message)
        }
        return 1
    }
    fmt.eprintfln("demo test ok: %d steps, %d frames", report.steps, report.frames)
    return 0
}

PlayerFinishedOk :: proc(player: ^widgets.Player) -> bool {
    return player.report.ok && player.report.finished && player.report.failure_count == 0
}

// Keeps the last events as lines of fixed storage (the list reads them every frame).
DemoLog :: proc(demo: ^Demo, event: tui.Event) {
    line: [LOG_WIDTH]u8
    text: string
    switch e in event {
    case tui.Key:
        text = fmt.bprintf(line[:], "key %v %q %v", e.code, e.character if e.character != 0 else ' ', e.modifiers)
    case tui.Mouse:
        demo.mouse_x, demo.mouse_y = e.x, e.y
        text = fmt.bprintf(line[:], "mouse %v %v at %d,%d", e.kind, e.button, e.x, e.y)
    case tui.Resize:
        text = fmt.bprintf(line[:], "resize %dx%d", e.columns, e.rows)
    case tui.Paste:
        text = fmt.bprintf(line[:], "paste of %d bytes", len(e.text))
    case tui.Focus:
        text = fmt.bprintf(line[:], "focus %v", "gained" if e.gained else "lost")
    }
    if demo.log_count == LOG_LINES {
        copy(demo.log_text[:], demo.log_text[1:])
        copy(demo.log_length[:], demo.log_length[1:])
        demo.log_count -= 1
    }
    demo.log_length[demo.log_count] = copy(demo.log_text[demo.log_count][:], text)
    demo.log_count += 1
}

Draw :: proc(ui: ^widgets.Ui, demo: ^Demo) {
    screen: ^tui.Tui = ui.t
    title: tui.Style = {fg = tui.COLOR_BLACK, bg = tui.COLOR_CYAN, attrs = {.BOLD}}
    dim: tui.Style = {fg = tui.COLOR_GRAY}
    tui.TuiClear(screen)
    all: tui.Rect = tui.TuiScreenRect(screen)
    header, rest := tui.TuiRectCutTop(all, 1)
    footer, body := tui.TuiRectCutBottom(rest, 1)
    tui.TuiFill(screen, header, ' ', title)
    tui.TuiText(screen, 1, header.y, fmt.tprintf("tui demo   %dx%d   frame %d", screen.columns, screen.rows, demo.frames), title)
    tui.TuiText(screen, 1, footer.y, "Esc or Ctrl+C quits, Ctrl+Z suspends. Type, click, drag, scroll, paste, resize the window.", dim)

    events_box, left := tui.TuiRectCutLeft(body, body.width / 2)
    tui.TuiBox(screen, events_box, .ROUNDED, {fg = tui.COLOR_CYAN})
    tui.TuiText(screen, events_box.x + 2, events_box.y, " events ", {attrs = {.BOLD}})
    for index in 0 ..< demo.log_count {
        demo.log_items[index] = string(demo.log_text[index][:demo.log_length[index]])
    }
    demo.log_state.selected = max(demo.log_count - 1, 0)       // the newest line stays in view
    widgets.List(ui, tui.TuiRect(events_box.x + 1, events_box.y + 1, events_box.width - 2, events_box.height - 2), demo.log_items[:demo.log_count], &demo.log_state)

    tui.TuiBox(screen, left, .DOUBLE, {fg = tui.COLOR_YELLOW})
    tui.TuiText(screen, left.x + 2, left.y, " colors and text ", {attrs = {.BOLD}})
    for i in 0 ..< 16 {
        tui.TuiFill(screen, tui.TuiRect(left.x + 2 + i * 2, left.y + 2, 2, 1), ' ', {bg = tui.TuiColorIndexed(u8(i))})
    }
    for i in 0 ..< 32 {
        shade: u8 = u8(i * 8)
        tui.TuiPut(screen, left.x + 2 + i, left.y + 3, '▀', {fg = tui.TuiColorRgb(shade, 255 - shade, 128), bg = tui.TuiColorRgb(255 - shade, shade, 64)})
    }
    tui.TuiText(screen, left.x + 2, left.y + 5, "bold", {attrs = {.BOLD}})
    tui.TuiText(screen, left.x + 7, left.y + 5, "underline", {attrs = {.UNDERLINE}})
    tui.TuiText(screen, left.x + 17, left.y + 5, "reverse", {attrs = {.REVERSE}})
    tui.TuiText(screen, left.x + 25, left.y + 5, "italic", {attrs = {.ITALIC}})
    tui.TuiText(screen, left.x + 2, left.y + 7, "wide: 世界 こんにちは 😀 🇩🇪 👍🏽 👨\u200D👩\u200D👧 e\u0301", {})
    tui.TuiTextLink(screen, left.x + 2, left.y + 8, "a link: odin-lang.org", "https://odin-lang.org", {attrs = {.UNDERLINE}})
    tui.TuiText(screen, left.x + 2, left.y + 9, fmt.tprintf("mouse at %d,%d", demo.mouse_x, demo.mouse_y), dim)
    if widgets.Button(ui, tui.TuiRect(left.x + 2, left.y + 11, 12, 1), "Click me", &demo.button) {
        demo.clicks += 1
    }
    tui.TuiText(screen, left.x + 16, left.y + 11, fmt.tprintf("clicked %d times", demo.clicks), dim)
    prompt_y: int = left.y + left.height - 3
    tui.TuiText(screen, left.x + 2, prompt_y, "type here:", dim)
    widgets.TextInput(ui, tui.TuiRect(left.x + 13, prompt_y, max(left.width - 15, 1), 1), &demo.input, {placeholder = "..."})
    if demo.mouse_x > 0 || demo.mouse_y > 0 {
        if tui.TuiRectContains(all, demo.mouse_x, demo.mouse_y) {
            cell: tui.Cell = tui.TuiCellAt(screen, demo.mouse_x, demo.mouse_y)
            cell.style.attrs += {.REVERSE}
            tui.TuiPut(screen, demo.mouse_x, demo.mouse_y, tui.TuiCharacter(cell), cell.style)
        }
    }
}
