package tui

import "core:testing"

// The legacy console (Windows without escape sequences): cells are not written as text with escape sequences but as character and attribute pairs
// with the console API, 16 colors. This file is the part that needs no console: which attribute a style becomes and what a row of the screen turns
// into. The console API calls are in backend_windows.odin; a backend says it is a legacy one with `Backend.legacy` and draws with `Backend.draw`.

LegacyCell :: struct {
    character: u16,                                      // UTF-16 unit (a character outside of the first plane is a replacement character)
    attributes: u16,                                     // bits 0..3 foreground (blue, green, red, intensity), 4..7 background, LEGACY_* flags
}

LEGACY_LEADING :: u16(0x100)                             // COMMON_LVB_LEADING_BYTE: the first half of a wide character
LEGACY_TRAILING :: u16(0x200)
LEGACY_UNDERLINE :: u16(0x8000)

// The 16 colors in ANSI order (black, red, green, yellow, blue, magenta, cyan, white, then the bright ones) as the console draws them.
@(private)
LEGACY_PALETTE :: [16][3]int{
    {0, 0, 0}, {128, 0, 0}, {0, 128, 0}, {128, 128, 0}, {0, 0, 128}, {128, 0, 128}, {0, 128, 128}, {192, 192, 192},
    {128, 128, 128}, {255, 0, 0}, {0, 255, 0}, {255, 255, 0}, {0, 0, 255}, {255, 0, 255}, {0, 255, 255}, {255, 255, 255},
}

// The ANSI index (0..15) closest to a color; -1 for the default color.
LegacyIndex :: proc(color: Color) -> int {
    rgb: [3]int
    switch color.kind {
    case .DEFAULT:
        return -1
    case .INDEXED:
        index: int = int(color.r)
        switch {
        case index < 16:
            return index
        case index < 232:
            levels: [6]int = {0, 95, 135, 175, 215, 255}
            cube: int = index - 16
            rgb = {levels[cube / 36], levels[cube / 6 % 6], levels[cube % 6]}
        case:
            gray: int = 8 + 10 * (index - 232)
            rgb = {gray, gray, gray}
        }
    case .RGB:
        rgb = {int(color.r), int(color.g), int(color.b)}
    }
    palette: [16][3]int = LEGACY_PALETTE
    best, best_distance: int = 0, max(int)
    for index in 0 ..< 16 {
        distance: int
        for channel in 0 ..< 3 {
            difference: int = rgb[channel] - palette[index][channel]
            distance += difference * difference
        }
        if distance < best_distance {
            best, best_distance = index, distance
        }
    }
    return best
}

// ANSI index to console bits: the console has blue as bit 0 and red as bit 2, ANSI the other way round.
@(private)
LegacyBits :: proc(index: int) -> u16 {
    return u16((index & 1) * 4 + (index & 2) + (index & 4) / 4 + (index & 8))
}

// The attribute of a style; `default` is what the console used before the program (its default colors).
LegacyAttributes :: proc(style: Style, default: u16) -> u16 {
    fg: u16 = default & 0xF
    bg: u16 = default >> 4 & 0xF
    if index := LegacyIndex(style.fg); index >= 0 {
        fg = LegacyBits(index)
    }
    if index := LegacyIndex(style.bg); index >= 0 {
        bg = LegacyBits(index)
    }
    if .BOLD in style.attrs {
        fg |= 8
    }
    if .REVERSE in style.attrs {
        fg, bg = bg, fg
    }
    result: u16 = fg | bg << 4
    if .UNDERLINE in style.attrs {
        result |= LEGACY_UNDERLINE
    }
    return result
}

// The cells x0 ..< x1 of row y of the back buffer.
LegacyRow :: proc(t: ^Tui, y: int, x0: int, x1: int, default: u16, into: []LegacyCell) -> int {
    count: int = min(x1 - x0, len(into))
    for index in 0 ..< count {
        cell: Cell = t.back[y * t.columns + x0 + index]
        character: u16 = ' ' if cell.character == 0 else (u16(cell.character) if cell.character < 0x10000 else 0xFFFD)
        attributes: u16 = LegacyAttributes(cell.style, default)
        switch cell.part {
        case .NARROW:
        case .HEAD:
            attributes |= LEGACY_LEADING
        case .TAIL:
            attributes |= LEGACY_TRAILING
            character = into[index - 1].character if index > 0 else ' '
        }
        into[index] = {character, attributes}
    }
    return count
}

@(test)
LegacyTest :: proc(t: ^testing.T) {
    // the 16 theme colors keep their place, the console has red and blue the other way round
    testing.expect_value(t, LegacyBits(1), 4)            // red
    testing.expect_value(t, LegacyBits(4), 1)            // blue
    testing.expect_value(t, LegacyBits(14), 11)          // bright cyan
    // other colors become the nearest of the 16
    testing.expect_value(t, LegacyIndex(TuiColorRgb(250, 10, 10)), 9)
    testing.expect_value(t, LegacyIndex(TuiColorIndexed(196)), 9)
    testing.expect_value(t, LegacyIndex(TuiColorIndexed(244)), 8)
    testing.expect_value(t, LegacyIndex(COLOR_DEFAULT), -1)
    // default colors are the console's own; bold lights the foreground; reverse swaps; underline is a flag
    default: u16 = 0x07
    testing.expect_value(t, LegacyAttributes({}, default), 0x07)
    testing.expect_value(t, LegacyAttributes({fg = COLOR_RED, bg = COLOR_BLUE}, default), 0x14)
    testing.expect_value(t, LegacyAttributes({fg = COLOR_GREEN, attrs = {.BOLD}}, default), 0x0A)
    testing.expect_value(t, LegacyAttributes({fg = COLOR_RED, bg = COLOR_BLUE, attrs = {.REVERSE}}, default), 0x41)
    testing.expect_value(t, LegacyAttributes({attrs = {.UNDERLINE}}, default), 0x8007)

    // a row: wide characters are a leading and a trailing cell with the same character
    cells: [2 * 6 * 1]Cell
    output: [64]byte
    events: [1]Event
    paste: [1]byte
    memory: MemoryBackend
    MemoryBackendInit(&memory, 6, 1)
    defer MemoryBackendDestroy(&memory)
    screen: Tui
    _, ok := TuiInit(&screen, {backend = TuiMemoryBackend(&memory), options = {}, cells = cells[:], output = output[:], events = events[:], paste = paste[:]})
    testing.expect(t, ok)
    TuiClear(&screen)
    TuiText(&screen, 0, 0, "a世🙂", {fg = COLOR_RED})
    row: [6]LegacyCell
    testing.expect_value(t, LegacyRow(&screen, 0, 0, 6, default, row[:]), 6)
    testing.expect_value(t, row[0], LegacyCell{'a', 0x04})
    testing.expect_value(t, row[1], LegacyCell{'世', 0x04 | LEGACY_LEADING})
    testing.expect_value(t, row[2], LegacyCell{'世', 0x04 | LEGACY_TRAILING})
    testing.expect_value(t, row[3].character, 0xFFFD)   // outside the first plane
    testing.expect_value(t, row[5], LegacyCell{' ', 0x07})
}
