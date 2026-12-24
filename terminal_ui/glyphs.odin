package tui

import "core:testing"

// The classic Windows console draws with one font and has no fallback: a symbol its font lacks shows as a rectangle. Consolas and Lucida
// Console, its usual fonts, have the box lines, blocks and arrows, but not the symbols below. When `Tui.basic_glyphs` is set (the backend
// says so) they are drawn as the nearest one the font has. A new symbol a widget draws that such a font lacks gets a line here.
BasicGlyph :: proc(character: rune) -> rune {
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
    // the drawing uses it only where the backend asks for it
    cells: [2 * 4]Cell
    output: [64]byte
    events: [4]Event
    paste: [8]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 4, 1)
    defer MemoryBackendDestroy(&memory)
    memory.basic_glyphs = true
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok && screen.basic_glyphs)
    TuiClear(&screen)
    TuiText(&screen, 0, 0, "[✓]", {})
    buffer: [32]byte
    testing.expect_value(t, TuiRowText(&screen, 0, buffer[:]), "[√] ")
}
