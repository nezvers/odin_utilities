package tui

import "core:testing"

// The title of the terminal window and the shape of the cursor: both are told to the terminal only when they changed (`TuiPresent`), and both are
// given back at the end (`TuiLeave`: the title the terminal had before is restored where it can push and pop titles, the cursor goes back to
// the user's choice).

TITLE_MAX :: 120

CursorShape :: enum u8 {
    DEFAULT,                                             // what the user chose in the terminal
    BLOCK,
    UNDERLINE,
    BAR,
}

// The window title: control characters are left out, the text is cut at TITLE_MAX bytes (at a character).
TuiTitle :: proc(t: ^Tui, title: string) {
    clean: [TITLE_MAX]u8
    length: int
    for index in 0 ..< len(title) {
        b: u8 = title[index]
        if b < 0x20 || b == 0x7f {
            continue
        }
        if length >= TITLE_MAX {
            if b & 0xC0 == 0x80 {
                // the limit cut a character: leave it out whole
                for length > 0 {
                    length -= 1
                    if clean[length] & 0xC0 != 0x80 {
                        break
                    }
                }
            }
            break
        }
        clean[length] = b
        length += 1
    }
    if t.title_set && string(clean[:length]) == string(t.title[:t.title_length]) {
        return
    }
    t.title = clean
    t.title_length = length
    t.title_set = true
    t.title_dirty = true
}

// The shape of the cursor while it is visible (`TuiCursor`), blinking or steady.
TuiCursorShape :: proc(t: ^Tui, shape: CursorShape, blink: bool = true) {
    t.cursor_shape, t.cursor_blink = shape, blink
}

CURSOR_COLOUR_MAX :: 32

// The colour of the cursor as the terminal reads it after OSC 12 (`red`, `#ff8800`); "" gives it back to the user's choice. Text that is too long or has
// control characters is ignored.
TuiCursorColour :: proc(t: ^Tui, colour: string) {
    if len(colour) > CURSOR_COLOUR_MAX {
        return
    }
    for b in transmute([]byte)colour {
        if b < 0x20 || b == 0x7f {
            return
        }
    }
    copy(t.cursor_colour[:], colour)
    t.cursor_colour_length = len(colour)
}

// The code of DECSCUSR: 0 the user's choice, 1/2 block, 3/4 underline, 5/6 bar; the odd one blinks.
@(private)
CursorShapeCode :: proc(shape: CursorShape, blink: bool) -> int {
    if shape == .DEFAULT {
        return 0
    }
    return int(shape) * 2 - 1 + (0 if blink else 1)
}

// What `TuiPresent` adds at the end of a frame.
@(private)
WindowPresent :: proc(t: ^Tui) {
    if t.title_dirty {
        t.title_dirty = false
        if !t.title_pushed {
            TuiWrite(t, "\x1b[22;2t")                    // the title the terminal had comes back at the end
            t.title_pushed = true
        }
        TuiWrite(t, "\x1b]2;")
        TuiWrite(t, string(t.title[:t.title_length]))
        TuiWrite(t, "\x1b\\")
    }
    code: int = CursorShapeCode(t.cursor_shape, t.cursor_blink)
    if code != t.shown.shape_code {
        buffer: [8]byte = {0x1b, '[', byte('0' + code), ' ', 'q', 0, 0, 0}
        TuiWrite(t, string(buffer[:5]))
        t.shown.shape_code = code
    }
    if string(t.cursor_colour[:t.cursor_colour_length]) != string(t.shown.colour[:t.shown.colour_length]) {
        if t.cursor_colour_length == 0 {
            TuiWrite(t, "\x1b]112\x1b\\")
        } else {
            TuiWrite(t, "\x1b]12;")
            TuiWrite(t, string(t.cursor_colour[:t.cursor_colour_length]))
            TuiWrite(t, "\x1b\\")
        }
        t.shown.colour, t.shown.colour_length = t.cursor_colour, t.cursor_colour_length
    }
}

@(private)
WindowLeave :: proc(t: ^Tui) {
    if t.shown.shape_code != 0 {
        TuiWrite(t, "\x1b[0 q")
        t.shown.shape_code = 0
    }
    if t.shown.colour_length != 0 {
        TuiWrite(t, "\x1b]112\x1b\\")
        t.shown.colour_length = 0
    }
    if t.title_pushed {
        TuiWrite(t, "\x1b[23;2t")
        t.title_pushed = false
        t.title_set = false
    }
}

@(test)
WindowTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 2]Cell
    output: [256]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 10, 2)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = {}, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    written :: proc(m: ^MemoryBackend) -> string {
        return string(m.written[:])
    }
    count :: proc(m: ^MemoryBackend, text: string) -> int {
        found: int
        data: string = string(m.written[:])
        for index in 0 ..< len(data) - len(text) + 1 {
            found += 1 if data[index:index + len(text)] == text else 0
        }
        return found
    }
    TuiTitle(&screen, "amsg \x1b[31m- chat")             // the control character is left out
    TuiCursorShape(&screen, .BAR, blink = false)
    TuiPresent(&screen)
    testing.expect_value(t, count(&memory, "\x1b[22;2t\x1b]2;amsg [31m- chat\x1b\\"), 1)
    testing.expect_value(t, count(&memory, "\x1b[6 q"), 1)
    // the same again: nothing
    TuiTitle(&screen, "amsg \x1b[31m- chat")
    TuiCursorShape(&screen, .BAR, blink = false)
    length: int = len(memory.written)
    TuiPresent(&screen)
    testing.expect_value(t, len(memory.written), length)
    // a change is sent without pushing the old title again
    TuiTitle(&screen, "other")
    TuiCursorShape(&screen, .UNDERLINE)
    TuiPresent(&screen)
    testing.expect_value(t, count(&memory, "\x1b]2;other\x1b\\"), 1)
    testing.expect_value(t, count(&memory, "\x1b[22;2t"), 1)
    testing.expect_value(t, count(&memory, "\x1b[3 q"), 1)
    // a long title is cut inside the limit, at a character
    long: [TITLE_MAX + 5]u8
    for &b in long {
        b = 'a'
    }
    long[TITLE_MAX - 1], long[TITLE_MAX], long[TITLE_MAX + 1] = 0xE2, 0x82, 0xAC            // a euro sign across the limit
    TuiTitle(&screen, string(long[:TITLE_MAX + 2]))
    testing.expect_value(t, screen.title_length, TITLE_MAX - 1)
    // the way out gives both back
    TuiClose(&screen)
    testing.expect_value(t, count(&memory, "\x1b[0 q"), 1)
    TuiCursorColour(&screen, "#ff8800")
    TuiPresent(&screen)
    TuiCursorColour(&screen, "#ff8800")
    TuiPresent(&screen)
    testing.expect_value(t, count(&memory, "\x1b]12;#ff8800\x1b\\"), 1)
    TuiCursorColour(&screen, "")
    TuiPresent(&screen)
    testing.expect_value(t, count(&memory, "\x1b]112\x1b\\"), 1)
    testing.expect_value(t, count(&memory, "\x1b[23;2t"), 1)
}
