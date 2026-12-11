package tui

import "core:fmt"
import "core:testing"
import "core:unicode/utf8"
import unicode "../unicode_data"

// The terminal's side of a frame: only the cells that differ from what the terminal shows are written, with the cursor moves and color
// changes that need the fewest bytes. Everything goes through the output buffer of the `Tui` and leaves it in pieces of its size.

// What the terminal has been told, so the next frame can start from there.
ScreenState :: struct {
    style: Style,
    style_known: bool,
    x, y: int,
    position_known: bool,                                // false after the last column (the terminal waits to wrap) and after a resize
    cursor_visible: bool,
    link: u16,                                           // the link the terminal has open (0: none)
    shape_code: int,                                     // the cursor shape sent last (DECSCUSR)
    colour: [CURSOR_COLOUR_MAX]u8,                       // the cursor colour sent last
    colour_length: int,
}

// Bytes for the terminal, in the output buffer; it goes to the backend when it is full.
TuiWrite :: proc(t: ^Tui, bytes: string) {
    if t.legacy {
        return                                           // a console without escape sequences: `Backend.draw` shows the frame
    }
    if len(bytes) > len(t.output) - t.output_length {
        TuiFlush(t)
    }
    if len(bytes) > len(t.output) {
        t.backend.write(t.backend.state, transmute([]byte)bytes)         // longer than the buffer: straight through
        return
    }
    copy(t.output[t.output_length:], bytes)
    t.output_length += len(bytes)
}

TuiFlush :: proc(t: ^Tui) {
    if t.output_length > 0 {
        t.backend.write(t.backend.state, t.output[:t.output_length])
        t.output_length = 0
    }
}

// What the terminal is told to start with (the modes of the options, the cursor hidden, a clean screen) and, at the end, the way back in the
// opposite order. A terminal ignores the modes it does not know.
TuiEnter :: proc(t: ^Tui) {
    if .ALT_SCREEN in t.options {
        TuiWrite(t, "\x1b[?1049h")
    }
    TuiWrite(t, "\x1b[?25l")
    if .MOUSE in t.options {
        TuiWrite(t, "\x1b[?1000h\x1b[?1002h\x1b[?1006h")
    }
    if .BRACKETED_PASTE in t.options {
        TuiWrite(t, "\x1b[?2004h")
    }
    if .FOCUS in t.options {
        TuiWrite(t, "\x1b[?1004h")
    }
    if .KITTY_KEYBOARD in t.options && !t.backend.reports_keys {
        TuiWrite(t, "\x1b[>1u\x1b[>4;2m")
    }
    TuiWrite(t, "\x1b[0m\x1b[2J")
    if .QUERY in t.options {
        TuiQueryTerminal(t)
    }
    TuiFlush(t)
}

// Takes the mouse (clicks, drags, the wheel) or gives it back while running. Without it the terminal's own selection and copy work, so a
// program can offer both and let the person switch. The option follows, so `TuiLeave` undoes what is on.
TuiMouse :: proc(t: ^Tui, on: bool) {
    if on == (.MOUSE in t.options) {
        return
    }
    if on {
        t.options += {.MOUSE}
        TuiWrite(t, "\x1b[?1000h\x1b[?1002h\x1b[?1006h")
    } else {
        t.options -= {.MOUSE}
        TuiWrite(t, "\x1b[?1006l\x1b[?1002l\x1b[?1000l")
    }
    t.backend.mouse(t.backend.state, on)
    TuiFlush(t)
}

TuiLeave :: proc(t: ^Tui) {
    RawEraseAll(t)
    WindowLeave(t)
    if .KITTY_KEYBOARD in t.options && !t.backend.reports_keys {
        TuiWrite(t, "\x1b[<u\x1b[>4m")
    }
    if .FOCUS in t.options {
        TuiWrite(t, "\x1b[?1004l")
    }
    if .BRACKETED_PASTE in t.options {
        TuiWrite(t, "\x1b[?2004l")
    }
    if .MOUSE in t.options {
        TuiWrite(t, "\x1b[?1006l\x1b[?1002l\x1b[?1000l")
    }
    TuiWrite(t, "\x1b[0m\x1b[?25h")
    if .ALT_SCREEN in t.options {
        TuiWrite(t, "\x1b[?1049l")
    }
    TuiFlush(t)
}

@(private = "file")
Number :: proc(buffer: []byte, length: ^int, value: int) {
    digits: [20]byte
    count: int
    v: int = max(value, 0)
    for {
        digits[count] = byte('0' + v % 10)
        count += 1
        v /= 10
        if v == 0 {
            break
        }
    }
    for i := count - 1; i >= 0; i -= 1 {
        buffer[length^] = digits[i]
        length^ += 1
    }
}

// The cursor goes to (x, y) of the screen.
@(private)
MoveTo :: proc(t: ^Tui, x: int, y: int) {
    s: ^ScreenState = &t.shown
    if s.position_known && s.x == x && s.y == y {
        return
    }
    buffer: [48]byte
    length: int
    if s.position_known && s.y == y && x > s.x {
        buffer[0], buffer[1] = 0x1b, '['
        length = 2
        Number(buffer[:], &length, x - s.x)
        buffer[length] = 'C'
        length += 1
    } else if s.position_known && s.x == x && y > s.y && y - s.y < 4 {
        buffer[0], buffer[1] = 0x1b, '['
        length = 2
        Number(buffer[:], &length, y - s.y)
        buffer[length] = 'B'
        length += 1
    } else {
        buffer[0], buffer[1] = 0x1b, '['
        length = 2
        Number(buffer[:], &length, y + 1)
        buffer[length] = ';'
        length += 1
        Number(buffer[:], &length, x + 1)
        buffer[length] = 'H'
        length += 1
    }
    TuiWrite(t, string(buffer[:length]))
    s.x, s.y, s.position_known = x, y, true
}

@(private = "file")
ColorCodes :: proc(buffer: []byte, length: ^int, color: Color, foreground: bool) {
    base: int = 30 if foreground else 40
    put :: proc(buffer: []byte, length: ^int, value: int) {
        buffer[length^] = ';'
        length^ += 1
        Number(buffer, length, value)
    }
    switch color.kind {
    case .DEFAULT:
        put(buffer, length, base + 9)
    case .INDEXED:
        switch {
        case color.r < 8:
            put(buffer, length, base + int(color.r))
        case color.r < 16:
            put(buffer, length, base + 60 + int(color.r) - 8)
        case:
            put(buffer, length, base + 8)
            put(buffer, length, 5)
            put(buffer, length, int(color.r))
        }
    case .RGB:
        put(buffer, length, base + 8)
        put(buffer, length, 2)
        put(buffer, length, int(color.r))
        put(buffer, length, int(color.g))
        put(buffer, length, int(color.b))
    }
}

// The link the terminal marks the next text with (OSC 8), 0 for none.
@(private = "file")
SetLink :: proc(t: ^Tui, link: u16) {
    if t.shown.link == link {
        return
    }
    t.shown.link = link
    TuiWrite(t, "\x1b]8;;")
    if link != 0 {
        TuiWrite(t, TuiLinkOf(t, Cell{link = link}))
    }
    TuiWrite(t, "\x1b\\")
}

// The terminal's colors and attributes become `style`: only what changed when that is enough, else everything after a reset.
@(private = "file")
SetStyle :: proc(t: ^Tui, style: Style) {
    s: ^ScreenState = &t.shown
    if s.style_known && s.style == style {
        return
    }
    buffer: [96]byte
    buffer[0], buffer[1] = 0x1b, '['
    length: int = 2
    if s.style_known && s.style.attrs == style.attrs {
        // only colors: no reset, no attributes
        if s.style.fg != style.fg {
            ColorCodes(buffer[:], &length, style.fg, true)
        }
        if s.style.bg != style.bg {
            ColorCodes(buffer[:], &length, style.bg, false)
        }
        // the first parameter has a ';' in front that the sequence does not need
        copy(buffer[2:], buffer[3:length])
        length -= 1
    } else {
        buffer[length] = '0'
        length += 1
        names: [Attr]int = {.BOLD = 1, .DIM = 2, .ITALIC = 3, .UNDERLINE = 4, .BLINK = 5, .REVERSE = 7, .STRIKE = 9}
        for attr in Attr {
            if attr in style.attrs {
                buffer[length] = ';'
                length += 1
                Number(buffer[:], &length, names[attr])
            }
        }
        if style.fg.kind != .DEFAULT {
            ColorCodes(buffer[:], &length, style.fg, true)
        }
        if style.bg.kind != .DEFAULT {
            ColorCodes(buffer[:], &length, style.bg, false)
        }
    }
    buffer[length] = 'm'
    length += 1
    TuiWrite(t, string(buffer[:length]))
    s.style, s.style_known = style, true
}

// Writes what the program drew since the last call. The cursor ends where `TuiCursor` says (hidden otherwise).
TuiPresent :: proc(t: ^Tui) {
    begun: bool
    RawPrepare(t)
    if t.legacy {
        t.backend.draw(t.backend.state, t)
        copy(t.front, t.back)
        t.raw_count, t.raw_shown_count = 0, 0            // no pictures there
        t.title_dirty = false
        ClusterCompact(t)
        LinkCompact(t)
        return
    }
    // the frame is announced (a terminal that knows it shows the frame at once) and the cursor hidden while cells are written, but only
    // when there is something to write: a frame that changed nothing sends nothing
    begin :: proc(t: ^Tui, begun: ^bool) {
        if begun^ {
            return
        }
        begun^ = true
        if .SYNC_UPDATE in t.options {
            TuiWrite(t, "\x1b[?2026h")
        }
        if t.shown.cursor_visible {
            TuiWrite(t, "\x1b[?25l")
            t.shown.cursor_visible = false
        }
    }
    for y in 0 ..< t.rows {
        x: int
        for x < t.columns {
            index: int = y * t.columns + x
            cell: Cell = t.back[index]
            if cell == t.front[index] || cell.part == .TAIL {
                x += 1
                continue
            }
            begin(t, &begun)
            MoveTo(t, x, y)
            SetStyle(t, cell.style)
            SetLink(t, cell.link)
            text: [CLUSTER_RUNES * 4]byte
            TuiWrite(t, ClusterText(t, cell, text[:]))
            t.front[index] = cell
            width: int = 1
            if cell.part == .HEAD {
                t.front[index + 1] = t.back[index + 1]
                width = 2
            }
            t.shown.x += width
            if t.shown.x >= t.columns || cell.cluster != 0 {
                // at the last column the terminal waits to wrap; and a terminal may count the cells of a cluster differently than we do: where
                // the cursor is next is not sure, so the next cell is addressed
                t.shown.position_known = false
            }
            x += width
        }
    }
    if t.shown.link != 0 {
        SetLink(t, 0)                                    // no link stays open over the next frame
    }
    RawSend(t, begin, &begun)
    if t.cursor_visible {
        MoveTo(t, clamp(t.cursor_x, 0, t.columns - 1), clamp(t.cursor_y, 0, t.rows - 1))
        if !t.shown.cursor_visible {
            TuiWrite(t, "\x1b[?25h")
            t.shown.cursor_visible = true
        }
    } else if t.shown.cursor_visible {
        TuiWrite(t, "\x1b[?25l")
        t.shown.cursor_visible = false
    }
    if begun && .SYNC_UPDATE in t.options {
        TuiWrite(t, "\x1b[?2026l")
    }
    WindowPresent(t)
    TuiFlush(t)
    ClusterCompact(t)
    LinkCompact(t)
}

// ------------------------------------------------------------------------------------------------------------------ a terminal for the tests

// What a terminal makes of the bytes the renderer writes: the cells, the cursor and the colors. Only what the renderer sends is understood
// (cursor moves, colors and attributes, text, the private modes it sets).
TestScreen :: struct {
    columns, rows: int,
    cells: [dynamic]Cell,
    x, y: int,
    pending: bool,
    style: Style,
    cursor_visible: bool,
    clusters: [dynamic]Cluster,                          // what each cell shows, all code points
    last: int,                                           // the cell the last character went to (-1: none, a cursor move ended the cluster)
    grapheme: unicode.GraphemeState,
}

TestScreenInit :: proc(s: ^TestScreen, columns: int, rows: int) {
    s.columns, s.rows = columns, rows
    s.cells = make([dynamic]Cell, columns * rows)
    s.clusters = make([dynamic]Cluster, columns * rows)
    s.last = -1
    s.grapheme = {}
    s.x, s.y, s.pending, s.style = 0, 0, false, {}
}

TestScreenFeed :: proc(s: ^TestScreen, bytes: []byte) {
    i: int
    for i < len(bytes) {
        b: byte = bytes[i]
        if b == 0x1b {
            if i + 1 < len(bytes) && (bytes[i + 1] == 'P' || bytes[i + 1] == '_' || bytes[i + 1] == ']') {
                // a string (sixel, kitty graphics): up to the terminator ESC \, no cells
                i += 2
                for i < len(bytes) && bytes[i] != 0x07 && !(bytes[i] == 0x1b && i + 1 < len(bytes) && bytes[i + 1] == '\\') {
                    i += 1
                }
                i += 1 if i < len(bytes) && bytes[i] == 0x07 else 2
                continue
            }
            if i + 1 >= len(bytes) || bytes[i + 1] != '[' {
                i += 1
                continue
            }
            i += 2
            numbers: [24]int
            count: int = 1
            private: bool
            for i < len(bytes) && (bytes[i] == '?' || bytes[i] == '>' || bytes[i] == '<' || bytes[i] == ';' || (bytes[i] >= '0' && bytes[i] <= '9')) {
                switch {
                case bytes[i] == ';':
                    count = min(count + 1, len(numbers))
                case bytes[i] >= '0' && bytes[i] <= '9':
                    numbers[count - 1] = numbers[count - 1] * 10 + int(bytes[i] - '0')
                case:
                    private = true
                }
                i += 1
            }
            if i < len(bytes) && bytes[i] == ' ' {
                i += 1                                   // an intermediate byte (cursor shape: `CSI n SP q`)
            }
            final: byte = bytes[i]
            i += 1
            s.pending = false
            s.last = -1
            s.grapheme = {}
            switch {
            case private:
                if final == 'h' || final == 'l' {
                    if numbers[0] == 25 {
                        s.cursor_visible = final == 'h'
                    }
                }
            case final == 'H':
                s.y, s.x = clamp(max(numbers[0], 1) - 1, 0, s.rows - 1), clamp(max(numbers[1], 1) - 1, 0, s.columns - 1)
            case final == 'C':
                s.x = min(s.x + max(numbers[0], 1), s.columns - 1)
            case final == 'B':
                s.y = min(s.y + max(numbers[0], 1), s.rows - 1)
            case final == 'm':
                SetTestStyle(s, numbers[:count])
            case final == 'J':
                for &cell in s.cells {
                    cell = {}
                }
                for &cluster in s.clusters {
                    cluster = {}
                }
            }
            continue
        }
        character, size := utf8.decode_rune(bytes[i:])
        i += size
        broke: bool = unicode.GraphemeBreak(&s.grapheme, character)
        if s.last >= 0 && !broke {
            // the character belongs to the cluster before it: a terminal puts it on that cell
            entry: ^Cluster = &s.clusters[s.last]
            if int(entry.count) < CLUSTER_RUNES {
                entry.runes[entry.count] = character
                entry.count += 1
            }
            if TuiClusterWidth(entry.runes[:entry.count]) == 2 && s.cells[s.last].part == .NARROW && s.last % s.columns + 1 < s.columns {
                s.cells[s.last].part = .HEAD
                s.cells[s.last + 1] = {character = 0, style = s.cells[s.last].style, part = .TAIL}
                s.x = s.last % s.columns + 2
                if s.x >= s.columns {
                    s.x = s.columns - 1
                    s.pending = true
                }
            }
            continue
        }
        cells: int = unicode.RuneWidth(character)
        if cells == 0 {
            s.last = -1
            continue
        }
        if s.pending || s.x + cells > s.columns {
            s.x = 0
            s.y = min(s.y + 1, s.rows - 1)
            s.pending = false
        }
        s.last = s.y * s.columns + s.x
        s.cells[s.last] = {character = character, style = s.style, part = .HEAD if cells == 2 else .NARROW}
        s.clusters[s.last] = {count = 1}
        s.clusters[s.last].runes[0] = character
        if cells == 2 {
            s.cells[s.last + 1] = {character = 0, style = s.style, part = .TAIL}
        }
        s.x += cells
        if s.x >= s.columns {
            s.x = s.columns - 1
            s.pending = true
        }
    }
}

@(private = "file")
SetTestStyle :: proc(s: ^TestScreen, numbers: []int) {
    i: int
    for i < len(numbers) {
        n: int = numbers[i]
        i += 1
        switch {
        case n == 0:
            s.style = {}
        case n >= 1 && n <= 9 && n != 8:
            attrs: [10]Attr = {.BOLD, .BOLD, .DIM, .ITALIC, .UNDERLINE, .BLINK, .BLINK, .REVERSE, .BOLD, .STRIKE}
            s.style.attrs += {attrs[n]}
        case (n >= 30 && n <= 37) || (n >= 40 && n <= 47):
            color: Color = {kind = .INDEXED, r = u8(n % 10)}
            if n < 40 { s.style.fg = color } else { s.style.bg = color }
        case (n >= 90 && n <= 97) || (n >= 100 && n <= 107):
            color: Color = {kind = .INDEXED, r = u8(n % 10 + 8)}
            if n < 100 { s.style.fg = color } else { s.style.bg = color }
        case n == 39:
            s.style.fg = {}
        case n == 49:
            s.style.bg = {}
        case n == 38 || n == 48:
            color: Color
            if i < len(numbers) && numbers[i] == 5 && i + 1 < len(numbers) {
                color = {kind = .INDEXED, r = u8(numbers[i + 1])}
                i += 2
            } else if i < len(numbers) && numbers[i] == 2 && i + 3 < len(numbers) {
                color = {kind = .RGB, r = u8(numbers[i + 1]), g = u8(numbers[i + 2]), b = u8(numbers[i + 3])}
                i += 4
            }
            if n == 38 { s.style.fg = color } else { s.style.bg = color }
        }
    }
}

// The backend of the tests below and of a program that wants the frames without a terminal: it keeps the output and answers with a scripted input.
@(test)
RenderTest :: proc(t: ^testing.T) {
    columns, rows: int = 12, 5
    cells: [2 * 12 * 5]Cell
    output: [80]byte                                     // small: a frame is written in several pieces
    events: [8]Event
    paste: [16]byte
    clusters: [16]Cluster                                 // small: the table fills up and is swept during the test
    memory: MemoryBackend
    MemoryBackendInit(&memory, columns, rows)
    defer MemoryBackendDestroy(&memory)
    tui: Tui
    reason, ok := TuiInit(&tui, {backend = TuiMemoryBackend(&memory), options = OPTIONS_DEFAULT, cells = cells[:], output = output[:], events = events[:], paste = paste[:], clusters = clusters[:]})
    testing.expect(t, ok, reason)
    screen: TestScreen
    TestScreenInit(&screen, columns, rows)
    defer delete(screen.cells)
    defer delete(screen.clusters)
    // the first frame is drawn whole, a frame that is the same writes nothing
    TuiClear(&tui)
    TuiText(&tui, 1, 1, "hello 世界", {fg = COLOR_RED, attrs = {.BOLD}})
    TuiBox(&tui, TuiRect(0, 0, 12, 5), .SINGLE, {bg = TuiColorRgb(10, 20, 30)})
    TuiPresent(&tui)
    TestScreenFeed(&screen, memory.written[:])
    testing.expect(t, ScreensEqual(&screen, &tui), "first frame")
    before: int = len(memory.written)
    TuiPresent(&tui)
    testing.expect_value(t, len(memory.written) - before, 0)
    // a change of one cell is a few bytes
    TuiPut(&tui, 5, 3, 'x', {fg = TuiColorIndexed(200)})
    TuiPresent(&tui)
    testing.expect(t, len(memory.written) - before < 48, "one cell is a short update")
    TestScreenFeed(&screen, memory.written[before:])
    testing.expect(t, ScreensEqual(&screen, &tui), "one cell")
    // random drawing, frame after frame: what the terminal makes of the bytes is the back buffer
    seed: u32 = 12345
    for frame in 0 ..< 300 {
        before = len(memory.written)
        for _ in 0 ..< 6 {
            seed = seed * 1664525 + 1013904223
            x: int = int(seed >> 8) % columns
            y: int = int(seed >> 16) % rows
            seed = seed * 1664525 + 1013904223
            style: Style = {fg = RandomColor(seed), bg = RandomColor(seed >> 7), attrs = transmute(Attrs)u8(seed >> 24) & {.BOLD, .UNDERLINE, .REVERSE}}
            choices: []rune = {'a', 'b', ' ', '世', 'é', '#'}
            character: rune = choices[int(seed >> 5) % len(choices)]
            pieces: []string = {"e\u0301", "🇩🇪", "👍🏽", "👨\u200D👩\u200D👧", "a\u0308\u0323", "❤\uFE0F", "🇫🇮", "o\u0302", "u\u0308", "🇱🇻", "🙂", "n\u0303", "c\u0327", "i\u0301", "🇯🇵", "👩🏿"}
            switch (seed >> 2) % 5 {
            case 0:
                TuiPut(&tui, x, y, character, style)
            case 1:
                TuiText(&tui, x, y, "ab世c", style)
            case 2:
                TuiFill(&tui, TuiRect(x, y, 3, 2), character, style)
            case 3:
                TuiPutCluster(&tui, x, y, pieces[int(seed >> 12) % len(pieces)], style)
            case 4:
                TuiText(&tui, x, y, "ae\u0301🇩🇪z", style)
            }
        }
        TuiCursor(&tui, int(seed >> 11) % columns, int(seed >> 17) % rows, frame % 3 != 0)
        TuiPresent(&tui)
        TestScreenFeed(&screen, memory.written[before:])
        if !ScreensEqual(&screen, &tui) {
            testing.expectf(t, false, "frame %d differs from what was drawn", frame)
            break
        }
        testing.expect_value(t, screen.cursor_visible, tui.cursor_visible)
    }
    // a resize starts over: the new size is drawn whole
    memory.columns, memory.rows = 8, 3
    TuiPoll(&tui, 0)
    testing.expect_value(t, tui.columns, 8)
    resized, _ := TuiNextEvent(&tui)
    testing.expect_value(t, resized, Resize{8, 3})
    delete(screen.cells)
    delete(screen.clusters)
    TestScreenInit(&screen, 8, 3)
    TuiClear(&tui)
    TuiText(&tui, 0, 0, "small", {})
    before = len(memory.written)
    TuiPresent(&tui)
    TestScreenFeed(&screen, memory.written[before:])
    testing.expect(t, ScreensEqual(&screen, &tui), "after the resize")
    // closing writes the way back
    TuiClose(&tui)
    testing.expect(t, strings_has_suffix(memory.written[:], "\x1b[?1049l"))
    testing.expect(t, memory.closed)
}

@(private = "file")
RandomColor :: proc(seed: u32) -> Color {
    switch (seed >> 3) % 3 {
    case 0:
        return {}
    case 1:
        return {kind = .INDEXED, r = u8(seed >> 9)}
    }
    return {kind = .RGB, r = u8(seed >> 9), g = u8(seed >> 13), b = u8(seed >> 17)}
}

@(private = "file")
ScreensEqual :: proc(s: ^TestScreen, t: ^Tui) -> bool {
    if s.columns != t.columns || s.rows != t.rows {
        return false
    }
    for i in 0 ..< len(t.back) {
        want: Cell = t.back[i]
        if want.character == 0 && want.part != .TAIL {
            want.character = ' '
        }
        want_runes: [CLUSTER_RUNES]rune
        want_count: int = TuiClusterRunes(t, want, &want_runes)
        want.cluster = 0
        got: Cell = s.cells[i]
        if got.character == 0 && got.part != .TAIL {
            got.character = ' '
        }
        got_count: int = int(s.clusters[i].count) if got.part != .TAIL else 1
        if got_count == 0 {
            got_count = 1
        }
        same: bool = want == got && want_count == got_count
        if want.part != .TAIL {
            for index in 0 ..< want_count {
                same = same && want_runes[index] == s.clusters[i].runes[index]
            }
        }
        if !same {
            fmt.eprintfln("cell %d (%d,%d): want %v %v got %v %v", i, i % t.columns, i / t.columns, want, want_runes[:want_count], got, s.clusters[i].runes[:got_count])
            return false
        }
    }
    return true
}

@(private = "file")
strings_has_suffix :: proc(bytes: []byte, suffix: string) -> bool {
    return len(bytes) >= len(suffix) && string(bytes[len(bytes) - len(suffix):]) == suffix
}
