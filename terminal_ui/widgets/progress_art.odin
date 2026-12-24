package widgets

import "core:math"
import "core:testing"
import tui ".."

// What the loading art of `loading_bar.odin`, `loading_toy.odin`, `text_effect.odin`, `download_waves.odin`, `border_progress.odin`,
// `heart_monitor.odin`, `cat.odin` and `subway_map.odin` shares: a row of characters with a tone each, the tones as styles, braille dot
// surfaces, and the small numbers that keep the motion the same from frame to frame. A translation of cli-kit by Ben Gordon (MIT,
// github.com/benjilx/cli-kit): the shapes and timings are his, the code is written for our rules (caller's storage, no allocation).

// How a character of the art is colored. BRIGHT is the style the widget was given, DIM the same dimmed, the rest replace the foreground.
ArtTone :: enum u8 {
    BRIGHT,
    DIM,
    RED,
    GREEN,
    YELLOW,
    BLUE,
    CYAN,
    PINK,
    GRAY,                                                // `ArtCell.level` 0..23 of the gray ramp of the 256 colors (232..255)
    INVERSE,
    WATER,                                               // the darker blue under the waterline
    WATERLINE,
    DIM_GREEN,
    DIM_RED,
    ALERT,                                               // the red of a glitch, softer than RED
    TEAL,                                                // the cyan of a glitch
}

ArtCell :: struct {
    character: rune,
    tone: ArtTone,
    level: u8,
}

ART_ROW_MAX :: 512

// One row of art, built left to right; what does not fit is dropped.
ArtRow :: struct {
    cells: [ART_ROW_MAX]ArtCell,
    count: int,
}

ArtAdd :: proc(row: ^ArtRow, character: rune, tone: ArtTone, level: u8 = 0) {
    if row.count < ART_ROW_MAX {
        row.cells[row.count] = {character, tone, level}
        row.count += 1
    }
}

// `count` copies of a character; a negative count is none (the shapes compute lengths that go below zero at the ends).
ArtRepeat :: proc(row: ^ArtRow, character: rune, count: int, tone: ArtTone) {
    for _ in 0 ..< max(count, 0) {
        ArtAdd(row, character, tone)
    }
}

ArtString :: proc(row: ^ArtRow, text: string, tone: ArtTone) {
    for character in text {
        ArtAdd(row, character, tone)
    }
}

// `text` repeated `times` times.
ArtStrings :: proc(row: ^ArtRow, text: string, times: int, tone: ArtTone) {
    for _ in 0 ..< max(times, 0) {
        ArtString(row, text, tone)
    }
}

ArtStyle :: proc(base: tui.Style, tone: ArtTone, level: u8 = 0) -> tui.Style {
    style: tui.Style = base
    switch tone {
    case .BRIGHT:
    case .DIM:       style.attrs += {.DIM}
    case .RED:       style.fg = tui.COLOR_RED
    case .GREEN:     style.fg = tui.COLOR_GREEN
    case .YELLOW:    style.fg = tui.COLOR_YELLOW
    case .BLUE:      style.fg = tui.COLOR_BLUE
    case .CYAN:      style.fg = tui.COLOR_CYAN
    case .PINK:      style.fg = tui.TuiColorIndexed(211)
    case .GRAY:      style.fg = tui.TuiColorIndexed(232 + min(level, 23))
    case .INVERSE:   style.attrs += {.REVERSE}
    case .WATER:     style.fg = tui.TuiColorIndexed(68)
    case .WATERLINE: style.fg = tui.TuiColorIndexed(153)
    case .DIM_GREEN: style.fg = tui.COLOR_GREEN; style.attrs += {.DIM}
    case .DIM_RED:   style.fg = tui.COLOR_RED; style.attrs += {.DIM}
    case .ALERT:     style.fg = tui.TuiColorIndexed(203)
    case .TEAL:      style.fg = tui.TuiColorIndexed(80)
    }
    return style
}

// Draws the row from (x, y), at most `width` cells. Every character of the art is one code point of one cell, so `TuiPut` is right here.
ArtDraw :: proc(t: ^tui.Tui, x: int, y: int, row: ^ArtRow, width: int, base: tui.Style) {
    for index in 0 ..< min(row.count, width) {
        cell: ArtCell = row.cells[index]
        tui.TuiPut(t, x + index, y, cell.character, ArtStyle(base, cell.tone, cell.level))
    }
}

// The same input always gives the same number in 0..1, so the noise of a frame does not flicker between draws of the same tick.
ArtHash :: proc(a: f64, b: f64 = 0) -> f64 {
    s: f64 = math.sin(a * 127.1 + b * 311.7) * 43758.5453
    return s - math.floor(s)
}

// Rounds half up, as the shapes were tuned with (JavaScript's Math.round).
ArtRound :: proc(x: f64) -> int {
    return int(math.floor(x + 0.5))
}

ArtFloor :: proc(x: f64) -> int {
    return int(math.floor(x))
}

ArtClamp :: proc(x: f64) -> f64 {
    return clamp(x, 0, 1) if !math.is_nan(x) else 0
}

// Smoothstep of 0..1.
ArtEase :: proc(x: f64) -> f64 {
    c: f64 = ArtClamp(x)
    return c * c * (3 - 2 * c)
}

// The tick of the art: 30 a second, the rate the shapes were drawn at.
ArtTick :: proc(elapsed: f64) -> int {
    return ArtFloor(max(elapsed, 0) * 30 + 1e-6)
}

// Which bit of a braille character (U+2800 + bits) a dot sets, by column (0, 1) and row (0..3) inside the cell.
@(rodata)
ART_BRAILLE_BIT := [2][4]u8{{1, 2, 4, 64}, {8, 16, 32, 128}}

// A surface of braille dots: 2 dots across and 4 down a character. `cells` is the caller's, `columns * rows` bytes.
ArtDots :: struct {
    cells: []u8,
    columns: int,                                        // characters
    rows: int,
}

ArtDotsInit :: proc(dots: ^ArtDots, cells: []u8, columns: int, rows: int) {
    assert(len(cells) >= columns * rows)
    dots^ = {cells[:columns * rows], columns, rows}
    for &cell in dots.cells {
        cell = 0
    }
}

// Sets the dot nearest to (x, y), in dots; outside is ignored.
ArtDotSet :: proc(dots: ^ArtDots, x: f64, y: f64) {
    column: int = ArtRound(x)
    row: int = ArtRound(y)
    if column < 0 || row < 0 || column >= dots.columns * 2 || row >= dots.rows * 4 {
        return
    }
    dots.cells[(row >> 2) * dots.columns + (column >> 1)] |= ART_BRAILLE_BIT[column & 1][row & 3]
}

ArtDotLine :: proc(dots: ^ArtDots, x0: f64, y0: f64, x1: f64, y1: f64) {
    steps: int = max(1, int(math.ceil(max(abs(x1 - x0), abs(y1 - y0)))))
    for index in 0 ..= steps {
        u: f64 = f64(index) / f64(steps)
        ArtDotSet(dots, x0 + (x1 - x0) * u, y0 + (y1 - y0) * u)
    }
}

// A filled disc.
ArtDotDisc :: proc(dots: ^ArtDots, cx: f64, cy: f64, radius: f64) {
    for y in ArtFloor(cy - radius) ..= int(math.ceil(cy + radius)) {
        for x in ArtFloor(cx - radius) ..= int(math.ceil(cx + radius)) {
            dx: f64 = f64(x) - cx
            dy: f64 = f64(y) - cy
            if dx * dx + dy * dy <= radius * radius + 0.3 {
                ArtDotSet(dots, f64(x), f64(y))
            }
        }
    }
}

// A picture of '#' (dot) and anything else (none), one string a dot row, its top left corner at (x, y).
ArtDotPicture :: proc(dots: ^ArtDots, x: int, rows: []string, y: int = 0) {
    for line, row in rows {
        for index in 0 ..< len(line) {
            if line[index] == '#' {
                ArtDotSet(dots, f64(x + index), f64(y + row))
            }
        }
    }
}

ArtDotsAt :: proc(dots: ^ArtDots, column: int, row: int) -> u8 {
    return dots.cells[row * dots.columns + column]
}

ArtBraille :: proc(bits: u8) -> rune {
    return ' ' if bits == 0 else rune(0x2800 + int(bits))
}

@(test)
ProgressArtTest :: proc(t: ^testing.T) {
    // the dots land in the bits of the braille cells, outside is ignored
    storage: [4]u8
    dots: ArtDots
    ArtDotsInit(&dots, storage[:], 2, 2)
    ArtDotSet(&dots, 0, 0)
    ArtDotSet(&dots, 1, 3)
    ArtDotSet(&dots, 3, 7)
    ArtDotSet(&dots, -1, 0)
    ArtDotSet(&dots, 4, 0)
    testing.expect_value(t, storage[0], u8(1 | 128))
    testing.expect_value(t, storage[3], u8(128))
    testing.expect_value(t, ArtBraille(storage[0]), '⢁')
    testing.expect_value(t, ArtBraille(0), ' ')

    // rounding is half up, also below zero; the hash stays in 0..1 and repeats
    testing.expect_value(t, ArtRound(-0.5), 0)
    testing.expect_value(t, ArtRound(2.5), 3)
    for index in 0 ..< 50 {
        h: f64 = ArtHash(f64(index), 3)
        testing.expect(t, h >= 0 && h < 1)
        testing.expect_value(t, h, ArtHash(f64(index), 3))
    }

    // a full row drops what does not fit
    row: ^ArtRow = new(ArtRow)
    defer free(row)
    ArtRepeat(row, 'x', ART_ROW_MAX + 5, .BRIGHT)
    ArtRepeat(row, 'y', -3, .BRIGHT)
    testing.expect_value(t, row.count, ART_ROW_MAX)
    testing.expect(t, .DIM in ArtStyle({}, .DIM).attrs)
    testing.expect_value(t, ArtStyle({}, .GRAY, 30).fg, tui.TuiColorIndexed(255))
}
