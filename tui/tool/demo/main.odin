package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import tui "../.."

// A small tour of the library in a real terminal: a box, colors, wide characters, the last events, a line you can type in. Esc or Ctrl+C quits.
// Run it in cmd, PowerShell, Windows Terminal or any Linux/macOS terminal: `odin run tool/demo`.

MAX_COLUMNS :: 400
MAX_ROWS :: 120

main :: proc() {
    @(static) cells: [2 * MAX_COLUMNS * MAX_ROWS]tui.Cell
    @(static) output: [16 * 1024]byte
    @(static) events: [64]tui.Event
    @(static) paste: [4096]byte
    native: tui.NativeBackend
    screen: tui.Tui
    reason, ok := tui.TuiInit(&screen, {
        backend = tui.TuiNativeBackend(&native),
        options = tui.OPTIONS_DEFAULT + {.MOUSE, .FOCUS},
        cells = cells[:],
        output = output[:],
        events = events[:],
        paste = paste[:],
    })
    if !ok {
        fmt.eprintln("cannot start:", reason)
        os.exit(1)
    }
    defer tui.TuiClose(&screen)

    typed: [256]byte
    typed_length: int
    last: [8]string
    last_count: int
    mouse_x, mouse_y: int
    frames: int
    for {
        for tui.TuiPoll(&screen, 100) > 0 {
            event, _ := tui.TuiNextEvent(&screen)
            text: string
            switch e in event {
            case tui.Key:
                if e.code == .ESCAPE || (e.code == .CHARACTER && e.character == 'c' && .CTRL in e.modifiers) {
                    return
                }
                switch {
                case e.code == .BACKSPACE:
                    for typed_length > 0 {
                        typed_length -= 1
                        if typed[typed_length] & 0xC0 != 0x80 {
                            break
                        }
                    }
                case e.code == .CHARACTER && e.modifiers - {.SHIFT} == {}:
                    encoded, size := utf8.encode_rune(e.character)
                    if typed_length + size <= len(typed) {
                        copy(typed[typed_length:], encoded[:size])
                        typed_length += size
                    }
                }
                text = fmt.tprintf("key %v %q %v", e.code, e.character if e.character != 0 else ' ', e.modifiers)
            case tui.Mouse:
                mouse_x, mouse_y = e.x, e.y
                text = fmt.tprintf("mouse %v %v at %d,%d", e.kind, e.button, e.x, e.y)
            case tui.Resize:
                text = fmt.tprintf("resize %dx%d", e.columns, e.rows)
            case tui.Paste:
                text = fmt.tprintf("paste of %d bytes", len(e.text))
                for character in e.text {
                    if character != '\n' && character != '\r' && typed_length + 4 <= len(typed) {
                        encoded, size := utf8.encode_rune(character)
                        copy(typed[typed_length:], encoded[:size])
                        typed_length += size
                    }
                }
            case tui.Focus:
                text = fmt.tprintf("focus %v", "gained" if e.gained else "lost")
            }
            if last_count == len(last) {
                copy(last[:], last[1:])
                last_count -= 1
            }
            last[last_count] = strings.clone(text, context.temp_allocator)
            last_count += 1
        }
        frames += 1
        Draw(&screen, last[:last_count], string(typed[:typed_length]), mouse_x, mouse_y, frames)
        tui.TuiPresent(&screen)
        free_all(context.temp_allocator)
    }
}

Draw :: proc(screen: ^tui.Tui, last: []string, typed: string, mouse_x: int, mouse_y: int, frames: int) {
    title: tui.Style = {fg = tui.COLOR_BLACK, bg = tui.COLOR_CYAN, attrs = {.BOLD}}
    dim: tui.Style = {fg = tui.COLOR_GRAY}
    tui.TuiClear(screen)
    all: tui.Rect = tui.TuiScreenRect(screen)
    header, rest := tui.TuiRectCutTop(all, 1)
    footer, body := tui.TuiRectCutBottom(rest, 1)
    tui.TuiFill(screen, header, ' ', title)
    tui.TuiText(screen, 1, header.y, fmt.tprintf("tui demo   %dx%d   frame %d", screen.columns, screen.rows, frames), title)
    tui.TuiText(screen, 1, footer.y, "Esc or Ctrl+C quits. Type, click, drag, scroll, paste, resize the window.", dim)

    events_box, left := tui.TuiRectCutLeft(body, body.width / 2)
    tui.TuiBox(screen, events_box, .ROUNDED, {fg = tui.COLOR_CYAN})
    tui.TuiText(screen, events_box.x + 2, events_box.y, " events ", {attrs = {.BOLD}})
    for line, i in last {
        if i + 2 >= events_box.height {
            break
        }
        tui.TuiClip(screen, tui.TuiRect(events_box.x + 1, events_box.y + 1, events_box.width - 2, events_box.height - 2))
        tui.TuiText(screen, events_box.x + 2, events_box.y + 1 + i, line, {})
        tui.TuiClipEnd(screen)
    }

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
    tui.TuiText(screen, left.x + 2, left.y + 7, "wide: 世界 こんにちは 😀 and é, ü, ñ", {})
    tui.TuiText(screen, left.x + 2, left.y + 9, fmt.tprintf("mouse at %d,%d", mouse_x, mouse_y), dim)
    prompt_y: int = left.y + left.height - 3
    tui.TuiText(screen, left.x + 2, prompt_y, "type here:", dim)
    end: int = tui.TuiText(screen, left.x + 13, prompt_y, typed, {fg = tui.COLOR_BRIGHT_GREEN})
    tui.TuiCursor(screen, end, prompt_y, true)
    if mouse_x > 0 || mouse_y > 0 {
        if tui.TuiRectContains(all, mouse_x, mouse_y) {
            cell: tui.Cell = tui.TuiCellAt(screen, mouse_x, mouse_y)
            cell.style.attrs += {.REVERSE}
            tui.TuiPut(screen, mouse_x, mouse_y, tui.TuiCharacter(cell), cell.style)
        }
    }
}
