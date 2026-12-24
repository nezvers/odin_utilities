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
    case '⠀' ..= '⣿', '◜' ..= '◡', '◐' ..= '◓', '◴' ..= '◷':
        // the frames of the spinners (braille, arcs, half circles, clock quarters): a turning line, another one for most steps of the turn
        turning: [4]rune = {'|', '/', '-', '\\'}
        return turning[int(character) % len(turning)]
    }
    return character
}

@(test)
BasicGlyphTest :: proc(t: ^testing.T) {
    testing.expect_value(t, BasicGlyph('✓'), '√')
    testing.expect_value(t, BasicGlyph('a'), 'a')
    testing.expect_value(t, BasicGlyph('│'), '│')
    testing.expect(t, BasicGlyph('⠋') < 128 && BasicGlyph('◜') < 128 && BasicGlyph('◐') < 128 && BasicGlyph('◷') < 128)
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
