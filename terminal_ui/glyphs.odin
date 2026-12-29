package tui

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:unicode"
import "core:unicode/utf8"

// The classic Windows console draws with one font and has no fallback: a symbol its font lacks shows as a rectangle. Consolas and Lucida
// Console, its usual fonts, have the box lines, blocks and arrows, but not the symbols below. When `Tui.basic_glyphs` is set (the backend
// says so) they are drawn as the nearest one the font has. With `narrow` (`Tui.narrow_glyphs`: Lucida Console, the raster fonts) also what only
// Consolas of the two has. A new symbol a widget draws that such a font lacks gets a line here: `ConsoleFontsTest` reads both fonts and fails.
BasicGlyph :: proc(character: rune, narrow: bool = false) -> rune {
    basic: rune = ConsolasGlyph(character)
    return NarrowGlyph(basic) if narrow else basic
}

// What Consolas lacks.
@(private = "file")
ConsolasGlyph :: proc(character: rune) -> rune {
    switch character {
    case '✓', '✔':
        return '√'
    case '✗', '✘':
        return '×'
    case '◉', '◕', '▰':
        return '●' if character != '▰' else '█'
    case '◌', '◎', '◔', '♡', '☆':
        return '○'
    case '★':
        return '*'
    case '▱':
        return '░'
    case '◀':
        return '◄'
    case '◆':
        return '♦'
    case '▔':
        return '▀'
    case '▁', '▂':
        return '_'
    case '▃', '▅':
        return '▄'
    case '▆', '▇', '▉', '▊':
        return '█'
    case '▋', '▍', '▎', '▏':
        return '▌'
    case '▕':
        return '▐'
    case '⎿':
        return '└'
    case '∴':
        return ':'
    case '✢', '✽':
        return '+'
    case '✳', '✻':
        return '*'
    case '⠀' ..= '⣿':
        return BasicBraille(character)
    case '◜' ..= '◡', '◐' ..= '◓', '◴' ..= '◷':
        // the frames of the spinners (arcs, half circles, clock quarters): a turning line, another one for most steps of the turn
        return BASIC_TURNING[int(character) % len(BASIC_TURNING)]
    }
    return character
}

// What Lucida Console and the raster fonts lack of what Consolas has: heavy and rounded lines become thin ones, small triangles large ones.
@(private = "file")
NarrowGlyph :: proc(character: rune) -> rune {
    switch character {
    case '━', '╍':
        return '─'
    case '┃':
        return '│'
    case '┏', '╭':
        return '┌'
    case '┓', '╮':
        return '┐'
    case '┗', '╰':
        return '└'
    case '┛', '╯':
        return '┘'
    case '┝', '┠', '┣':
        return '├'
    case '┥', '┨', '┫':
        return '┤'
    case '┯', '┰', '┳':
        return '┬'
    case '┷', '┸', '┻':
        return '┴'
    case '▴':
        return '▲'
    case '▾':
        return '▼'
    case '▸':
        return '►'
    case '●':
        return '•'
    case '▪':
        return '■'
    case '◦':
        return '○'
    }
    return character
}

// What a spinner shows for a braille frame in a basic font: braille pictures become blocks, which do not turn.
@(rodata)
BASIC_TURNING := [4]rune{'|', '/', '-', '\\'}

// A braille cell (2 x 4 dots) as the block of the code page font that looks most like it: a lone dot, a half (top, bottom, left, right), or a
// shade by how many dots are set. Pictures (graphs, canvases, waves) keep their shape at half the resolution.
BasicBraille :: proc(character: rune) -> rune {
    dots: u8 = u8(character - '⠀')
    TOP :: 0x1B                                          // dots 1 2 4 5
    BOTTOM :: 0xE4                                       // dots 3 6 7 8
    LEFT :: 0x47                                         // dots 1 2 3 7
    RIGHT :: 0xB8                                        // dots 4 5 6 8
    count: int = 0
    for bit in 0 ..< 8 {
        count += int((dots >> u8(bit)) & 1)
    }
    switch {
    case count == 0:
        return ' '
    case count == 1:
        return '·'
    case dots & BOTTOM == 0:
        return '▀'
    case dots & TOP == 0:
        return '▄'
    case dots & RIGHT == 0:
        return '▌'
    case dots & LEFT == 0:
        return '▐'
    case count >= 7:
        return '█'
    case count >= 5:
        return '▓'
    }
    return '▒'
}

@(test)
BasicGlyphTest :: proc(t: ^testing.T) {
    testing.expect_value(t, BasicGlyph('✓'), '√')
    testing.expect_value(t, BasicGlyph('a'), 'a')
    testing.expect_value(t, BasicGlyph('│'), '│')
    testing.expect(t, BasicGlyph('◜') < 128 && BasicGlyph('◐') < 128 && BasicGlyph('◷') < 128)
    // braille as blocks: blank, a dot, the halves, shades by count
    testing.expect_value(t, BasicGlyph('⠀'), ' ')
    testing.expect_value(t, BasicGlyph('⠁'), '·')
    testing.expect_value(t, BasicGlyph('⠛'), '▀')
    testing.expect_value(t, BasicGlyph('⣤'), '▄')
    testing.expect_value(t, BasicGlyph('⡇'), '▌')
    testing.expect_value(t, BasicGlyph('⢸'), '▐')
    testing.expect_value(t, BasicGlyph('⣿'), '█')
    testing.expect_value(t, BasicGlyph('⡱'), '▒')       // a diagonal: dots 1 5 6 7
    testing.expect_value(t, BasicGlyph('⠉'), '▀')       // a line along the top
    // the symbols of the cli-kit set
    testing.expect_value(t, BasicGlyph('✔'), '√')
    testing.expect_value(t, BasicGlyph('▰'), '█')
    testing.expect_value(t, BasicGlyph('◕'), '●')
    testing.expect_value(t, BasicGlyph('☆'), '○')
    // a narrow font: what Consolas has stays without `narrow`
    testing.expect_value(t, BasicGlyph('╭'), '╭')
    testing.expect_value(t, BasicGlyph('╭', true), '┌')
    testing.expect_value(t, BasicGlyph('◕', true), '•')
    testing.expect_value(t, BasicGlyph('✓', true), '√')
    // the drawing uses it only where the backend asks for it
    cells: [2 * 4]Cell
    output: [64]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 4, 1)
    defer MemoryBackendDestroy(&memory)
    memory.glyphs = .NARROW
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok && screen.basic_glyphs && screen.narrow_glyphs)
    TuiClear(&screen)
    TuiText(&screen, 0, 0, "[✓╭", {})
    buffer: [32]byte
    testing.expect_value(t, TuiRowText(&screen, 0, buffer[:]), "[√┌ ")
}

// Every symbol this package, its widgets and its programs (demo, showcase) write in a character or string literal, after `BasicGlyph`, is in Consolas, and with `narrow` in Lucida Console:
// read from the fonts' character maps (Windows; the fonts are part of it).
@(test)
ConsoleFontsTest :: proc(t: ^testing.T) {
    // before the source scan: a test program on another system (a phone) has no source folder to read
    if ODIN_OS != .Windows {
        fmt.println("SKIPPED: the console fonts are those of Windows")
        return
    }
    // the symbols: literals of the code (tests left out), the braille cells and spinner frames BasicGlyph handles by range
    symbols: [dynamic]rune = make([dynamic]rune, context.temp_allocator)
    for folder in ([]string{#directory, #directory + "/widgets", #directory + "/tool/demo", #directory + "/tool/showcase"}) {
        infos, error := os.read_all_directory_by_path(folder, context.temp_allocator)
        testing.expect(t, error == nil, folder)
        for info in infos {
            if info.type != .Regular || len(info.name) < 5 || info.name[len(info.name) - 5:] != ".odin" {
                continue
            }
            text, _ := os.read_entire_file(info.fullpath, context.temp_allocator)
            SourceSymbols(string(text), &symbols)
        }
    }
    testing.expect(t, len(symbols) > 20, "the literals were found")
    for r in '⠀' ..= '⣿' {
        append(&symbols, r)
    }
    for r in ([]rune{'◜', '◝', '◞', '◟', '◠', '◡', '◐', '◑', '◒', '◓', '◴', '◵', '◶', '◷'}) {
        append(&symbols, r)
    }
    if ODIN_OS != .Windows {
        fmt.println("SKIPPED: the console fonts are those of Windows")
        return
    }
    fonts: string = fmt.tprintf("%s/Fonts", os.get_env("WINDIR", context.temp_allocator))
    consolas, consolas_error := os.read_entire_file(fmt.tprintf("%s/consola.ttf", fonts), context.temp_allocator)
    lucida, lucida_error := os.read_entire_file(fmt.tprintf("%s/lucon.ttf", fonts), context.temp_allocator)
    if consolas_error != nil || lucida_error != nil {
        fmt.println("SKIPPED: Consolas or Lucida Console is not in", fonts)
        return
    }
    for symbol in symbols {
        basic: rune = BasicGlyph(symbol)
        narrow: rune = BasicGlyph(symbol, true)
        testing.expectf(t, FontHas(consolas, basic), "Consolas has no %q (U+%04X, from %q): give BasicGlyph a line", basic, basic, symbol)
        testing.expectf(t, FontHas(lucida, narrow), "Lucida Console has no %q (U+%04X, from %q): give NarrowGlyph a line", narrow, narrow, symbol)
    }
}

// The non ASCII characters of the character and string literals ('x', "text", `raw`) of Odin source, comments and tests left out: what a widget can
// draw. Left out, as the program's choice and not BasicGlyph's to replace: letters of any script (the demo shows Japanese on purpose), and what is
// past the first plane (emoji, flags), which no classic console font can show.
@(private = "file")
SourceSymbols :: proc(text: string, symbols: ^[dynamic]rune) {
    code: string = text
    if end: int = strings.index(code, "\n@(test)"); end >= 0 {
        code = code[:end]                                // tests are at the bottom of a file
    }
    index: int = 0
    for index < len(code) {
        switch {
        case strings.has_prefix(code[index:], "//"):
            next: int = strings.index_byte(code[index:], '\n')
            index = len(code) if next < 0 else index + next
        case strings.has_prefix(code[index:], "/*"):
            next: int = strings.index(code[index + 2:], "*/")
            index = len(code) if next < 0 else index + 2 + next + 2
        case code[index] == '"' || code[index] == '\'' || code[index] == '`':
            quote: u8 = code[index]
            index += 1
            for index < len(code) && code[index] != quote {
                if quote != '`' && code[index] == '\\' {
                    index += 2                           // an escape: ASCII, or a number for a character (\u2500), not read
                    continue
                }
                if quote != '`' && code[index] == '\n' {
                    break                                // not a literal after all
                }
                r, size := utf8.decode_rune_in_string(code[index:])
                if r >= 128 && r <= 0xFFFF && !unicode.is_letter(r) {
                    append(symbols, r)
                }
                index += size
            }
            index += 1
        case:
            index += 1
        }
    }
}

// Whether a TrueType font maps `r` to a glyph: its cmap subtable for Windows Unicode BMP (format 4).
@(private = "file")
FontHas :: proc(font: []byte, r: rune) -> bool {
    U16 :: proc(data: []byte, at: int) -> int {
        return int(data[at]) << 8 | int(data[at + 1])
    }
    if r > 0xFFFF || len(font) < 12 {
        return false
    }
    c: int = int(r)
    cmap: int = -1
    for table in 0 ..< U16(font, 4) {
        entry: int = 12 + 16 * table
        if string(font[entry:entry + 4]) == "cmap" {
            cmap = U16(font, entry + 8) << 16 | U16(font, entry + 10)
        }
    }
    if cmap < 0 {
        return false
    }
    for index in 0 ..< U16(font, cmap + 2) {
        record: int = cmap + 4 + 8 * index
        sub: int = cmap + (U16(font, record + 4) << 16 | U16(font, record + 6))
        if U16(font, record) != 3 || U16(font, record + 2) != 1 || U16(font, sub) != 4 {
            continue
        }
        segments: int = U16(font, sub + 6) / 2
        ends: int = sub + 14
        starts: int = ends + 2 * segments + 2
        deltas: int = starts + 2 * segments
        offsets: int = deltas + 2 * segments
        for segment in 0 ..< segments {
            if c > U16(font, ends + 2 * segment) {
                continue
            }
            start: int = U16(font, starts + 2 * segment)
            if c < start {
                return false
            }
            delta: int = U16(font, deltas + 2 * segment)
            offset: int = U16(font, offsets + 2 * segment)
            if offset == 0 {
                return (c + delta) & 0xFFFF != 0
            }
            glyph: int = U16(font, offsets + 2 * segment + offset + 2 * (c - start))
            return glyph != 0 && (glyph + delta) & 0xFFFF != 0
        }
    }
    return false
}
