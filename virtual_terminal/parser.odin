package vt

import "core:unicode/utf8"
import "core:strconv"
import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// The state machine of the DEC ANSI parser (vt100.net/emu/dec_ansi_parser), with UTF-8 in the ground state.
State :: enum u8 {
    GROUND,
    ESCAPE,                                              // after ESC
    ESCAPE_INTERMEDIATE,                                 // ESC ( ) * + # and so on, waiting for the final byte
    CSI,                                                 // after ESC [ : parameters
    CSI_IGNORE,                                          // a malformed sequence: swallowed up to its final byte
    OSC,                                                 // ESC ] ... BEL or ST
    STRING,                                              // DCS, APC, PM, SOS: swallowed up to ST
    STRING_ESCAPE,                                       // an ESC inside OSC or STRING: `\` ends it
}

// Feeds what the program printed. Characters are drawn, sequences are carried out; a sequence cut in two writes goes on in the next call.
VtWrite :: proc(v: ^Vt, data: []byte) {
    for b in data {
        Feed(v, b)
    }
}

@(private)
Feed :: proc(v: ^Vt, b: byte) {
    // These work in every state: CAN and SUB abort a sequence, ESC starts one (inside a string it may be the start of ST)
    switch v.state {
    case .OSC, .STRING:
        if v.passing {
            if b == 0x1B {
                v.state = .STRING_ESCAPE
            } else {
                PassByte(v, b)                           // BEL and the like are data here
            }
            return
        }
        if v.state == .STRING && v.dcs_prefix >= 0 {
            prefix: string = "tmux;"
            v.dcs_prefix = v.dcs_prefix + 1 if b == prefix[v.dcs_prefix] else -1
            if v.dcs_prefix == len(prefix) {
                v.dcs_prefix = -1
                v.passing, v.passthrough_run, v.passthrough_full = true, 0, false
            }
        }
        switch b {
        case 0x07:
            if !v.osc_rename {                           // the name of `ESC k` ends with ST only
                EndString(v)
            }
            return
        case 0x1B:
            v.state = .STRING_ESCAPE
            return
        case 0x18, 0x1A:
            v.state = .GROUND
            return
        }
        if v.state == .OSC && !(v.osc_rename && b < 0x20) {
            if v.osc_length < OSC_MAX {
                v.osc[v.osc_length] = b
                v.osc_length += 1
            }
        }
        return
    case .STRING_ESCAPE:
        if b == '\\' {
            EndString(v)
        } else if v.passing && b == 0x1B {
            PassByte(v, b)                               // a doubled ESC of the data
            v.state = .STRING
        } else {
            v.passing = false
            v.state = .ESCAPE                            // not an ST: the ESC started a new sequence
            v.osc_length = 0
            Feed(v, b)
        }
        return
    case .GROUND, .ESCAPE, .ESCAPE_INTERMEDIATE, .CSI, .CSI_IGNORE:
    }
    if b == 0x18 || b == 0x1A {
        v.state = .GROUND
        return
    }
    if b == 0x1B {
        v.state = .ESCAPE
        v.intermediate = 0
        v.utf8_left = 0
        return
    }
    if b == 0x7F {
        return                                           // DEL is ignored
    }
    if b < 0x20 {
        Control(v, b)                                    // C0 controls act inside a sequence too, the sequence goes on
        return
    }
    switch v.state {
    case .GROUND:
        Ground(v, b)
    case .ESCAPE:
        EscapeByte(v, b)
    case .ESCAPE_INTERMEDIATE:
        EscapeIntermediate(v, b)
    case .CSI:
        CsiByte(v, b)
    case .CSI_IGNORE:
        if b >= 0x40 && b <= 0x7E {
            v.state = .GROUND
        }
    case .OSC, .STRING, .STRING_ESCAPE:
    }
}

@(private)
Ground :: proc(v: ^Vt, b: byte) {
    if b < 0x80 {
        v.utf8_left = 0
        Print(v, rune(b))
        return
    }
    switch {
    case b & 0xC0 == 0x80:                               // a continuation byte
        if v.utf8_left == 0 {
            Print(v, 0xFFFD)
            return
        }
        v.utf8_rune = v.utf8_rune << 6 | rune(b & 0x3F)
        v.utf8_left -= 1
        if v.utf8_left == 0 {
            r: rune = v.utf8_rune
            if r > 0x10FFFF || (r >= 0xD800 && r <= 0xDFFF) {
                r = 0xFFFD
            }
            Print(v, r)
        }
    case b & 0xE0 == 0xC0:
        v.utf8_rune, v.utf8_left = rune(b & 0x1F), 1
    case b & 0xF0 == 0xE0:
        v.utf8_rune, v.utf8_left = rune(b & 0x0F), 2
    case b & 0xF8 == 0xF0:
        v.utf8_rune, v.utf8_left = rune(b & 0x07), 3
    case:
        v.utf8_left = 0
        Print(v, 0xFFFD)
    }
}

@(private)
Control :: proc(v: ^Vt, b: byte) {
    switch b {
    case 0x07:
        v.bells += 1
    case 0x08:                                           // BS
        if v.cursor.x > 0 {
            v.cursor.x -= 1
        }
        v.cursor.pending_wrap = false
    case 0x09:                                           // HT
        TabForward(v, 1)
    case 0x0A, 0x0B, 0x0C:                               // LF VT FF
        LineFeed(v)
        if .NEWLINE in v.modes {
            v.cursor.x = 0
        }
    case 0x0D:
        v.cursor.x = 0
        v.cursor.pending_wrap = false
    case 0x0E:
        v.cursor.shifted = true
    case 0x0F:
        v.cursor.shifted = false
    }
}

@(private)
TabForward :: proc(v: ^Vt, count: int) {
    for _ in 0 ..< count {
        x: int = v.cursor.x + 1
        for x < v.columns - 1 && !v.tabs[x] {
            x += 1
        }
        v.cursor.x = min(x, v.columns - 1)
    }
    v.cursor.pending_wrap = false
}

@(private)
TabBackward :: proc(v: ^Vt, count: int) {
    for _ in 0 ..< count {
        x: int = v.cursor.x - 1
        for x > 0 && !v.tabs[x] {
            x -= 1
        }
        v.cursor.x = max(x, 0)
    }
    v.cursor.pending_wrap = false
}

@(private)
EscapeByte :: proc(v: ^Vt, b: byte) {
    v.state = .GROUND
    switch b {
    case '[':
        v.state = .CSI
        v.param_count = 0
        v.marker, v.intermediate = 0, 0
        for i in 0 ..< PARAMS_MAX {
            v.params[i], v.colon[i], v.present[i] = 0, false, false
        }
    case ']':
        v.state = .OSC
        v.osc_active, v.osc_rename = true, false
        v.osc_length = 0
    case 'k':                                            // a window name: collected like an OSC
        v.state = .OSC
        v.osc_active, v.osc_rename = true, true
        v.osc_length = 0
    case 'P', 'X', '^', '_':                             // DCS SOS PM APC
        v.state = .STRING
        v.osc_active, v.osc_rename = false, false
        v.passing = false
        v.dcs_prefix = 0 if b == 'P' else -1
    case ' ', '#', '(', ')', '*', '+', '%':
        v.state = .ESCAPE_INTERMEDIATE
        v.intermediate = b
    case '7':
        SaveCursor(v)
    case '8':
        RestoreCursor(v)
    case 'D':
        LineFeed(v)
    case 'E':
        v.cursor.x = 0
        LineFeed(v)
    case 'H':
        v.tabs[v.cursor.x] = true
    case 'M':
        ReverseIndex(v)
    case 'c':
        VtReset(v)
    case '=':
        v.modes += {.KEYPAD}
    case '>':
        v.modes -= {.KEYPAD}
    case:
    }
}

@(private)
EscapeIntermediate :: proc(v: ^Vt, b: byte) {
    v.state = .GROUND
    switch v.intermediate {
    case '(', ')':
        index: int = 0 if v.intermediate == '(' else 1
        v.cursor.charsets[index] = .LINES if b == '0' else .ASCII
    case '#':
        if b == '8' {                                    // DECALN: the screen filled with E, a test pattern
            for y in 0 ..< v.rows {
                row: []tui.Cell = VtRow(v, y)
                for &cell in row {
                    cell = {character = 'E'}
                }
            }
        }
    case:
    }
}

// DECSC keeps the origin mode with the position and the pen.
@(private)
SaveCursor :: proc(v: ^Vt) {
    v.cursor.origin = .ORIGIN in v.modes
    v.saved = v.cursor
}

@(private)
RestoreCursor :: proc(v: ^Vt) {
    v.cursor = v.saved
    v.modes = v.modes + {.ORIGIN} if v.cursor.origin else v.modes - {.ORIGIN}
    v.cursor.x = min(v.cursor.x, v.columns - 1)
    v.cursor.y = min(v.cursor.y, v.rows - 1)
    v.cursor.pending_wrap = false
}

@(private)
CsiByte :: proc(v: ^Vt, b: byte) {
    switch {
    case b >= '0' && b <= '9':
        index: int = max(v.param_count - 1, 0)
        if v.param_count == 0 {
            v.param_count = 1
        }
        if index < PARAMS_MAX {
            v.params[index] = min(v.params[index] * 10 + int(b - '0'), 1 << 24)
            v.present[index] = true
        }
    case b == ';' || b == ':':
        if v.param_count == 0 {
            v.param_count = 1
        }
        if v.param_count < PARAMS_MAX {
            v.colon[v.param_count] = b == ':'
        }
        v.param_count += 1
    case b >= '<' && b <= '?':
        if v.param_count == 0 && v.marker == 0 {
            v.marker = b
        } else {
            v.state = .CSI_IGNORE
        }
    case b >= 0x20 && b <= 0x2F:
        v.intermediate = b
    case b >= 0x40 && b <= 0x7E:
        v.param_count = min(v.param_count, PARAMS_MAX)
        v.state = .GROUND
        Csi(v, b)
    case:
        v.state = .CSI_IGNORE
    }
}

@(private)
PassByte :: proc(v: ^Vt, b: byte) {
    at: int = v.passthrough_length + v.passthrough_run
    if at >= len(v.passthrough) {
        v.passthrough_full = true
        return
    }
    v.passthrough[at] = b
    v.passthrough_run += 1
}

@(private)
EndString :: proc(v: ^Vt) {
    was_osc: bool = v.osc_active
    v.state = .GROUND
    if v.passing {
        v.passing = false
        if !v.passthrough_full {
            v.passthrough_length += v.passthrough_run
        }
        return
    }
    if v.osc_rename {
        if utf8.valid_string(string(v.osc[:v.osc_length])) {
            v.rename_length = copy(v.rename[:], v.osc[:v.osc_length])
            v.rename_version += 1
        }
        v.osc_rename = false
    } else if was_osc {
        Osc(v)
    }
    v.osc_length = 0
}

// `file://host/path` with `%XX` escapes (OSC 7) as a path; `/C:/x` is `C:/x`. Anything else leaves the folder as it is.
@(private)
FolderSet :: proc(v: ^Vt, url: string) {
    if !strings.has_prefix(url, "file://") {
        return
    }
    rest: string = url[len("file://"):]
    slash: int = strings.index_byte(rest, '/')
    if slash < 0 {
        return
    }
    rest = rest[slash:]
    if len(rest) >= 3 && rest[2] == ':' {
        rest = rest[1:]
    }
    length: int
    for i := 0; i < len(rest) && length < len(v.folder); i += 1 {
        value: byte = rest[i]
        if value == '%' && i + 2 < len(rest) {
            if code, ok := strconv.parse_uint(rest[i + 1:i + 3], 16); ok {
                value = byte(code)
                i += 2
            }
        }
        v.folder[length] = value
        length += 1
    }
    v.folder_length = length
}

// OSC: `number ; text`. Titles and the folder are kept; the rest (links, clipboard, colors, prompt marks) is read and left alone for now.
@(private)
Osc :: proc(v: ^Vt) {
    text: []byte = v.osc[:v.osc_length]
    number, at: int
    for at < len(text) && text[at] >= '0' && text[at] <= '9' {
        number = number * 10 + int(text[at] - '0')
        at += 1
    }
    if at < len(text) && text[at] == ';' {
        at += 1
    }
    switch number {
    case 8:                                              // hyperlink: `8 ; params ; url`, an empty url ends it
        url: string = string(text[at:])
        if semicolon := strings.index_byte(url, ';'); semicolon >= 0 {
            url = url[semicolon + 1:]
        } else {
            url = ""
        }
        v.link = LinkIntern(v, url)
    case 52:                                             // clipboard: `52 ; selection ; base64`; a question (`?`) is never answered
        data: string = string(text[at:])
        if semicolon := strings.index_byte(data, ';'); semicolon >= 0 {
            ClipboardSet(v, data[semicolon + 1:])
        }
    case 0, 2:
        if v.title_locked {
            return
        }
        v.title_length = min(len(text) - at, len(v.title))
        copy(v.title[:v.title_length], text[at:at + v.title_length])
        v.title_version += 1
    case 7:
        FolderSet(v, string(text[at:]))
    }
}

// ---- tests ------------------------------------------------------------------------------------------------------------------------------------------

@(test)
FolderTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    testing.expect_value(t, VtFolder(&s.v), "")
    VtWrite(&s.v, transmute([]byte)string("\e]7;file://host/home/me/a%20b\a"))
    testing.expect_value(t, VtFolder(&s.v), "/home/me/a b")
    VtWrite(&s.v, transmute([]byte)string("\e]7;file:///C:/work\e\\"))
    testing.expect_value(t, VtFolder(&s.v), "C:/work")
    VtWrite(&s.v, transmute([]byte)string("\e]7;https://x/y\a"))
    testing.expect_value(t, VtFolder(&s.v), "C:/work")
}

@(private = "file")
TestVt :: struct {
    v: Vt,
    cells: [2 * 20 * 5]tui.Cell,
    history: [10 * 20]tui.Cell,
    replies: [256]byte,
}

@(private = "file")
TestInit :: proc(s: ^TestVt) {
    ok: bool = VtInit(&s.v, {columns = 20, rows = 5, cells = s.cells[:], history = s.history[:], replies = s.replies[:]})
    assert(ok)
}

@(private = "file")
Rows :: proc(v: ^Vt) -> string {
    text: [dynamic]byte = make([dynamic]byte, context.temp_allocator)
    for y in 0 ..< v.rows {
        append(&text, ..transmute([]byte)VtRowText(v, y))
        append(&text, '|')
    }
    return string(text[:])
}

@(test)
PrintTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("hello\r\nworld"))
    testing.expect_value(t, VtRowText(&s.v, 0), "hello")
    testing.expect_value(t, VtRowText(&s.v, 1), "world")
    testing.expect_value(t, s.v.cursor.x, 5)
    testing.expect_value(t, s.v.cursor.y, 1)
    // UTF-8 split between two writes, and a wide character takes two cells
    VtWrite(&s.v, {0xC3})
    VtWrite(&s.v, {0xA9})
    VtWrite(&s.v, transmute([]byte)string("世"))
    testing.expect_value(t, VtRowText(&s.v, 1), "worldé世")
    testing.expect_value(t, VtCell(&s.v, 6, 1).part, tui.CellPart.HEAD)
    testing.expect_value(t, VtCell(&s.v, 7, 1).part, tui.CellPart.TAIL)
    // a bad byte is U+FFFD, not a hang
    VtWrite(&s.v, {0xFF, 'x'})
    testing.expect_value(t, VtRowText(&s.v, 1), "worldé世�x")
}

@(test)
WrapAndScrollTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    // 20 columns: the 21st character wraps, but only when the next one comes (the pending wrap)
    VtWrite(&s.v, transmute([]byte)string("01234567890123456789"))
    testing.expect_value(t, s.v.cursor.y, 0)
    testing.expect(t, s.v.cursor.pending_wrap)
    VtWrite(&s.v, transmute([]byte)string("X"))
    testing.expect_value(t, VtRowText(&s.v, 1), "X")
    // a wide character that does not fit in the last column moves to the next line
    VtWrite(&s.v, transmute([]byte)string("\r\n\r\n\r\n\r\n"))
    testing.expect_value(t, VtHistoryCount(&s.v), 1)
    testing.expect_value(t, VtHistoryText(&s.v, 0), "01234567890123456789")
    testing.expect_value(t, VtRowText(&s.v, 0), "X")
    // WRAP off: the last column is overwritten
    VtWrite(&s.v, transmute([]byte)string("\x1b[?7l\x1b[2J\x1b[Habcdefghijklmnopqrstuvwxyz"))
    testing.expect_value(t, VtRowText(&s.v, 0), "abcdefghijklmnopqrsz")
    testing.expect_value(t, s.v.cursor.y, 0)
}

@(test)
CursorAndEraseTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("\x1b[2;3Hab\x1b[1;1Hcd\x1b[3;1Hxyz"))
    testing.expect_value(t, Rows(&s.v), "cd|  ab|xyz|||")
    VtWrite(&s.v, transmute([]byte)string("\x1b[2;4H\x1b[K"))             // erase to the end of the line: "a" stays
    testing.expect_value(t, VtRowText(&s.v, 1), "  a")
    VtWrite(&s.v, transmute([]byte)string("\x1b[3;2H\x1b[1K"))            // erase to the start of the line
    testing.expect_value(t, VtRowText(&s.v, 2), "  z")
    VtWrite(&s.v, transmute([]byte)string("\x1b[2;2H\x1b[J"))             // erase to the end of the screen
    testing.expect_value(t, Rows(&s.v), "cd|||||")
    VtWrite(&s.v, transmute([]byte)string("\x1b[2J\x1b[H12345\x1b[3D\x1b[2C\x1b[X"))   // back 3, forward 2, erase one: the "5" at column 5
    testing.expect_value(t, VtRowText(&s.v, 0), "1234")
    VtWrite(&s.v, transmute([]byte)string("\x1b[1;2H\x1b[2P"))            // delete two characters
    testing.expect_value(t, VtRowText(&s.v, 0), "14")
    VtWrite(&s.v, transmute([]byte)string("\x1b[1;2H\x1b[2@"))            // insert two blanks
    testing.expect_value(t, VtRowText(&s.v, 0), "1  4")
}

@(test)
ScrollRegionTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("a\r\nb\r\nc\r\nd\r\ne"))
    VtWrite(&s.v, transmute([]byte)string("\x1b[2;4r"))                   // the region is rows 2..4, the cursor goes home
    testing.expect_value(t, s.v.cursor.y, 0)
    VtWrite(&s.v, transmute([]byte)string("\x1b[4;1H\n"))                 // a line feed on the last row of the region scrolls it
    testing.expect_value(t, Rows(&s.v), "a|c|d||e|")
    testing.expect_value(t, VtHistoryCount(&s.v), 0)                      // not a full screen scroll: nothing goes to the history
    VtWrite(&s.v, transmute([]byte)string("\x1b[2;1H\x1bM"))              // reverse index on the first row of the region scrolls down
    testing.expect_value(t, Rows(&s.v), "a||c|d|e|")
    VtWrite(&s.v, transmute([]byte)string("\x1b[2;1H\x1b[L"))             // insert line
    testing.expect_value(t, Rows(&s.v), "a|||c|e|")
    VtWrite(&s.v, transmute([]byte)string("\x1b[M"))                      // delete line
    testing.expect_value(t, Rows(&s.v), "a||c||e|")
    // origin mode counts from the top of the region
    VtWrite(&s.v, transmute([]byte)string("\x1b[?6h\x1b[1;1HZ"))
    testing.expect_value(t, VtRowText(&s.v, 1), "Z")
}

@(test)
StyleTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("\x1b[1;31mA\x1b[0mB\x1b[38;5;200;48;2;1;2;3mC\x1b[38:2::9:8:7mD\x1b[4;9mE\x1b[24;29;39;49mF\x1b[91;104mG"))
    cell :: proc(v: ^Vt, x: int) -> tui.Cell {
        return VtCell(v, x, 0)
    }
    testing.expect_value(t, cell(&s.v, 0).style, tui.Style{fg = tui.COLOR_RED, attrs = {.BOLD}})
    testing.expect_value(t, cell(&s.v, 1).style, tui.Style{})
    testing.expect_value(t, cell(&s.v, 2).style, tui.Style{fg = tui.TuiColorIndexed(200), bg = tui.TuiColorRgb(1, 2, 3)})
    testing.expect_value(t, cell(&s.v, 3).style.fg, tui.TuiColorRgb(9, 8, 7))
    testing.expect_value(t, cell(&s.v, 4).style.attrs, tui.Attrs{.UNDERLINE, .STRIKE})
    testing.expect_value(t, cell(&s.v, 5).style, tui.Style{})               // 24, 29, 39 and 49 undo underline, strike and both colors
    testing.expect_value(t, cell(&s.v, 6).style, tui.Style{fg = tui.TuiColorIndexed(9), bg = tui.TuiColorIndexed(12)})
}

@(test)
ModesAndAltScreenTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("main\x1b[?1049hALT"))
    testing.expect(t, s.v.in_alt)
    testing.expect_value(t, VtRowText(&s.v, 0), "    ALT")                  // the alternate screen was cleared, the cursor stayed where it was
    VtWrite(&s.v, transmute([]byte)string("\x1b[?1049l"))
    testing.expect_value(t, VtRowText(&s.v, 0), "main")
    testing.expect_value(t, s.v.cursor.x, 4)
    VtWrite(&s.v, transmute([]byte)string("\x1b[?25l\x1b[?2004h\x1b[?1002h\x1b[?1006h\x1b[?1h"))
    testing.expect(t, .CURSOR_VISIBLE not_in s.v.modes)
    testing.expect(t, {.BRACKETED_PASTE, .MOUSE_DRAG, .MOUSE_SGR, .CURSOR_KEYS} <= s.v.modes)
    VtWrite(&s.v, transmute([]byte)string("\x1b[?25h\x1b[?2004l"))
    testing.expect(t, .CURSOR_VISIBLE in s.v.modes && .BRACKETED_PASTE not_in s.v.modes)
}

@(test)
RepliesAndStringsTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("\x1b[3;5H\x1b[6n\x1b[c\x1b[>c\x1b[5n"))
    testing.expect_value(t, string(VtTakeReplies(&s.v)), "\x1b[3;5R\x1b[?1;2c\x1b[>84;0;0c\x1b[0n")
    testing.expect_value(t, len(VtTakeReplies(&s.v)), 0)
    // titles, with BEL and with ST, split over writes; other strings are swallowed
    VtWrite(&s.v, transmute([]byte)string("\x1b]0;my ti"))
    VtWrite(&s.v, transmute([]byte)string("tle\x07"))
    testing.expect_value(t, VtTitle(&s.v), "my title")
    VtWrite(&s.v, transmute([]byte)string("\x1b]2;other\x1b\\\x1bP1$r0m\x1b\\\x1b_Gq=1;AAAA\x1b\\ok"))
    testing.expect_value(t, VtTitle(&s.v), "other")
    testing.expect_value(t, s.v.title_version, 2)
    testing.expect_value(t, VtRowText(&s.v, 2), "    ok")
    // the name of `ESC k` is kept apart and printed nowhere; a locked title stays
    VtWrite(&s.v, transmute([]byte)string("\x1bkbui"))
    VtWrite(&s.v, transmute([]byte)string("ld\x07er\x1b\\"))
    testing.expect_value(t, VtRename(&s.v), "builder")
    testing.expect_value(t, s.v.rename_version, 1)
    testing.expect_value(t, VtTitle(&s.v), "other")
    s.v.title_locked = true
    VtWrite(&s.v, transmute([]byte)string("\x1b]2;mine\x07"))
    testing.expect_value(t, VtTitle(&s.v), "other")
    testing.expect_value(t, VtRowText(&s.v, 2), "    ok")
    // a cancelled sequence prints nothing and the next one works
    VtWrite(&s.v, transmute([]byte)string("\x1b[12\x18z"))
    testing.expect_value(t, VtRowText(&s.v, 2), "    okz")
}

@(test)
LineDrawingAndTabsTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("\x1b(0lqk\x1b(Bx\ta\tb"))
    testing.expect_value(t, VtRowText(&s.v, 0), "┌─┐x    a       b")
    VtWrite(&s.v, transmute([]byte)string("\r\x1b[3g\x1b[2K\x1b[10G\x1bH\r\ta"))  // clear all tab stops, set one at column 10
    testing.expect_value(t, VtRowText(&s.v, 0), "         a")
}

@(test)
ResizeTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    VtWrite(&s.v, transmute([]byte)string("a\r\nb\r\nc\r\nd\r\ne"))
    big: [2 * 30 * 3]tui.Cell
    testing.expect(t, VtResize(&s.v, 30, 3, big[:]))
    // two lines no longer fit: the top ones went to the history, the cursor stays on its text
    testing.expect_value(t, Rows(&s.v), "c|d|e|")
    testing.expect_value(t, s.v.cursor.y, 2)
}

// Cases found by comparing with tmux 3.6 (WSL): random streams of cursor, erase, scroll and mode sequences, both screens compared row by row.
@(test)
TmuxCornersTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    // insert and delete line keep the column; the scroll region home is the corner of the screen even in origin mode
    VtWrite(&s.v, transmute([]byte)string("\x1b[?6h\x1b[2;4r"))
    testing.expect_value(t, s.v.cursor.y, 0)
    VtWrite(&s.v, transmute([]byte)string("\x1b[?6l\x1b[1;5Hab\x1b[L"))
    testing.expect_value(t, s.v.cursor.x, 6)
    // a bottom of 0 is 1: the region would be too small, nothing happens (the cursor stays too)
    VtWrite(&s.v, transmute([]byte)string("\x1b[3;3H\x1b[1;0r"))
    testing.expect_value(t, s.v.cursor.y, 2)
    // IL outside the region pushes lines down to the end of the screen; a count that does not fit does nothing
    VtWrite(&s.v, transmute([]byte)string("\x1b[r\x1b[2J\x1b[1;1Hr0\r\nr1\r\nr2\r\nr3\r\nr4\x1b[2;4r\x1b[1;1H\x1b[2L"))
    testing.expect_value(t, Rows(&s.v), "||r0|r1|r2|")
    VtWrite(&s.v, transmute([]byte)string("\x1b[9L"))
    testing.expect_value(t, Rows(&s.v), "||r0|r1|r2|")
    // DECSC keeps the origin mode
    VtWrite(&s.v, transmute([]byte)string("\x1b[?6h\x1b7\x1b[?6l\x1b8"))
    testing.expect(t, .ORIGIN in s.v.modes)
}

@(test)
ScrollOnClearTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    // off: a cleared screen is gone
    VtWrite(&s.v, transmute([]byte)string("one\r\ntwo\x1b[2J"))
    testing.expect_value(t, s.v.history_count, 0)
    // on: its lines up to the last used one are kept, a blank screen adds nothing
    s.v.scroll_on_clear = true
    VtWrite(&s.v, transmute([]byte)string("\x1b[2J\x1b[Hone\r\n\r\nthree\x1b[2J\x1b[2J"))
    testing.expect_value(t, s.v.history_count, 3)
    testing.expect_value(t, VtHistoryText(&s.v, 2), "three")
    testing.expect_value(t, VtRowText(&s.v, 0), "")
    // the same for "home, then to the end", not for a part of the screen, and not on the alternate screen
    VtWrite(&s.v, transmute([]byte)string("\x1b[Hfour\x1b[H\x1b[J"))
    testing.expect_value(t, s.v.history_count, 4)
    VtWrite(&s.v, transmute([]byte)string("five\x1b[J\x1b[?1049hsix\x1b[2J\x1b[?1049l"))
    testing.expect_value(t, s.v.history_count, 4)
}

@(test)
NoAlternateTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    s.v.no_alternate = true
    VtWrite(&s.v, transmute([]byte)string("one\x1b[?1049h two\x1b[?1049l three\x1b[?47h!"))
    testing.expect(t, !s.v.in_alt)
    testing.expect_value(t, VtRowText(&s.v, 0), "one two three!")
    // turned off while a program is on the alternate screen: it can still leave it
    s.v.no_alternate = false
    VtWrite(&s.v, transmute([]byte)string("\x1b[?1049h"))
    s.v.no_alternate = true
    VtWrite(&s.v, transmute([]byte)string("\x1b[?1049l"))
    testing.expect(t, !s.v.in_alt)
}

@(test)
ExtendedKeysTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    Level :: proc(t: ^testing.T, s: ^TestVt, text: string, want: int, location := #caller_location) {
        VtWrite(&s.v, transmute([]byte)text)
        testing.expect_value(t, s.v.extended_keys, want, loc = location)
    }
    Level(t, &s, "\x1b[>4;2m", 2)
    Level(t, &s, "\x1b[>4;1m", 1)
    Level(t, &s, "\x1b[>4m", 0)
    Level(t, &s, "\x1b[>4;2m\x1b[>4n", 0)
    Level(t, &s, "\x1b[>1;2m", 0)                       // another resource of xterm
    Level(t, &s, "\x1b[>4;2m\x1bc", 0)
}

@(test)
PassthroughTest :: proc(t: ^testing.T) {
    s: TestVt
    TestInit(&s)
    buffer: [16]byte
    Write :: proc(s: ^TestVt, text: string) {
        VtWrite(&s.v, transmute([]byte)text)
    }
    Held :: proc(s: ^TestVt) -> string {
        return string(s.v.passthrough[:s.v.passthrough_length])
    }
    // without a buffer it is swallowed whole, doubled ESC and all
    Write(&s, "a\x1bPtmux;\x1b\x1b]0;x\x07\x1b\\b")
    testing.expect_value(t, VtRowText(&s.v, 0), "ab")
    s.v.passthrough = buffer[:]
    Write(&s, "\x1bPtmux;\x1b\x1b]1;y\x07\x1b\\c\x1bPtmux;z")
    testing.expect_value(t, Held(&s), "\x1b]1;y\x07")
    Write(&s, "\x1b\\")                                  // one cut in two writes
    testing.expect_value(t, Held(&s), "\x1b]1;y\x07z")
    // too long for the room left: dropped, the ones before stay; other control strings are not passed
    Write(&s, "\x1bPtmux;0123456789012345\x1b\\\x1bPtmuy;no\x1b\\d")
    testing.expect_value(t, Held(&s), "\x1b]1;y\x07z")
    testing.expect_value(t, VtRowText(&s.v, 0), "abcd")
}
