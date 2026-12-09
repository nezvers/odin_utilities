package tui

import "core:testing"
import "core:unicode/utf8"
import unicode "../unicode_data"

// Drawing into the back buffer. Nothing reaches the terminal before `TuiPresent`. Everything is cut to the clip rectangle (the whole screen
// until `TuiClip` narrows it). A character that is two cells wide takes two cells; one that has no width (a combining mark, a control
// character) is left out.

TuiRect :: proc(x, y, width, height: int) -> Rect {
    return {x, y, max(width, 0), max(height, 0)}
}

TuiScreenRect :: proc(t: ^Tui) -> Rect {
    return {0, 0, t.columns, t.rows}
}

TuiRectIntersect :: proc(a: Rect, b: Rect) -> Rect {
    x0: int = max(a.x, b.x)
    y0: int = max(a.y, b.y)
    x1: int = min(a.x + a.width, b.x + b.width)
    y1: int = min(a.y + a.height, b.y + b.height)
    return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

TuiRectContains :: proc(r: Rect, x: int, y: int) -> bool {
    return x >= r.x && y >= r.y && x < r.x + r.width && y < r.y + r.height
}

// The rest of a rectangle after a strip is cut off one side of it (a layout without a layout engine: cut the header, the footer, a side).
TuiRectCutTop :: proc(r: Rect, height: int) -> (cut: Rect, rest: Rect) {
    h: int = clamp(height, 0, r.height)
    return {r.x, r.y, r.width, h}, {r.x, r.y + h, r.width, r.height - h}
}

TuiRectCutBottom :: proc(r: Rect, height: int) -> (cut: Rect, rest: Rect) {
    h: int = clamp(height, 0, r.height)
    return {r.x, r.y + r.height - h, r.width, h}, {r.x, r.y, r.width, r.height - h}
}

TuiRectCutLeft :: proc(r: Rect, width: int) -> (cut: Rect, rest: Rect) {
    w: int = clamp(width, 0, r.width)
    return {r.x, r.y, w, r.height}, {r.x + w, r.y, r.width - w, r.height}
}

TuiRectCutRight :: proc(r: Rect, width: int) -> (cut: Rect, rest: Rect) {
    w: int = clamp(width, 0, r.width)
    return {r.x + r.width - w, r.y, w, r.height}, {r.x, r.y, r.width - w, r.height}
}

// The rectangle drawing is cut to.
TuiClipRect :: proc(t: ^Tui) -> Rect {
    if t.clip_count == 0 {
        return TuiScreenRect(t)
    }
    return t.clips[t.clip_count - 1]
}

// Narrows drawing to `r` (inside the clip that is set already) until `TuiClipEnd`. Up to CLIP_MAX deep.
TuiClip :: proc(t: ^Tui, r: Rect) {
    assert(t.clip_count < CLIP_MAX)
    t.clips[t.clip_count] = TuiRectIntersect(TuiClipRect(t), r)
    t.clip_count += 1
}

TuiClipEnd :: proc(t: ^Tui) {
    assert(t.clip_count > 0)
    t.clip_count -= 1
}

// The whole back buffer is blank with this style, the clip is not used.
TuiClear :: proc(t: ^Tui, style: Style = {}) {
    for &cell in t.back {
        cell = {character = ' ', style = style}
    }
}

// The cell at (x, y) of the back buffer as it is now (a blank one outside the screen).
TuiCellAt :: proc(t: ^Tui, x: int, y: int) -> Cell {
    if x < 0 || y < 0 || x >= t.columns || y >= t.rows {
        return {}
    }
    return t.back[y * t.columns + x]
}

// A wide character that loses one of its two cells to something drawn over it leaves the other half blank (a terminal would show half of it).
@(private = "file")
Detach :: proc(t: ^Tui, x: int, y: int) {
    index: int = y * t.columns + x
    switch t.back[index].part {
    case .TAIL:
        if x > 0 {
            t.back[index - 1] = {character = ' ', style = t.back[index - 1].style}
        }
    case .HEAD:
        if x + 1 < t.columns {
            t.back[index + 1] = {character = ' ', style = t.back[index + 1].style}
        }
    case .NARROW:
    }
}

// One character at (x, y). Returns how many cells it took (0: it has no width, or it is outside the clip).
TuiPut :: proc(t: ^Tui, x: int, y: int, character: rune, style: Style) -> int {
    cells: int = unicode.RuneWidth(character)
    clip: Rect = TuiClipRect(t)
    if cells == 0 || !TuiRectContains(clip, x, y) {
        return 0
    }
    if cells == 2 && !TuiRectContains(clip, x + 1, y) {
        Detach(t, x, y)
        t.back[y * t.columns + x] = {character = ' ', style = style}      // half of it would show: a blank keeps the place
        return 1
    }
    Detach(t, x, y)
    index: int = y * t.columns + x
    if cells == 2 {
        Detach(t, x + 1, y)
        t.back[index] = {character = character, style = style, part = .HEAD}
        t.back[index + 1] = {character = 0, style = style, part = .TAIL}
        return 2
    }
    t.back[index] = {character = character, style = style}
    return 1
}

// A string on one line from (x, y), cut at the clip. Returns the column after it (also when it was cut).
TuiText :: proc(t: ^Tui, x: int, y: int, text: string, style: Style) -> int {
    column: int = x
    for character in text {
        cells: int = unicode.RuneWidth(character)
        if cells == 0 {
            continue
        }
        if column >= TuiClipRect(t).x + TuiClipRect(t).width {
            return column + cells
        }
        TuiPut(t, column, y, character, style)
        column += cells
    }
    return column
}

// How many cells a string takes.
TuiTextWidth :: proc(text: string) -> int {
    width: int
    for character in text {
        width += unicode.RuneWidth(character)
    }
    return width
}

TuiFill :: proc(t: ^Tui, r: Rect, character: rune, style: Style) {
    area: Rect = TuiRectIntersect(r, TuiClipRect(t))
    for y in area.y ..< area.y + area.height {
        for x in area.x ..< area.x + area.width {
            TuiPut(t, x, y, character, style)
        }
    }
}

BoxKind :: enum u8 {
    SINGLE,
    DOUBLE,
    ROUNDED,
    HEAVY,
    ASCII,
}

// The edges of each kind: top left, top right, bottom left, bottom right, horizontal, vertical.
@(rodata)
BOX_GLYPHS := [BoxKind][6]rune {
    .SINGLE = {'┌', '┐', '└', '┘', '─', '│'},
    .DOUBLE = {'╔', '╗', '╚', '╝', '═', '║'},
    .ROUNDED = {'╭', '╮', '╰', '╯', '─', '│'},
    .HEAVY = {'┏', '┓', '┗', '┛', '━', '┃'},
    .ASCII = {'+', '+', '+', '+', '-', '|'},
}

// A frame on the edge of `r` (the inside is not touched). A rectangle under two cells wide or high is not drawn.
TuiBox :: proc(t: ^Tui, r: Rect, kind: BoxKind, style: Style) {
    if r.width < 2 || r.height < 2 {
        return
    }
    glyphs: [6]rune = BOX_GLYPHS[kind]
    right: int = r.x + r.width - 1
    bottom: int = r.y + r.height - 1
    for x in r.x + 1 ..< right {
        TuiPut(t, x, r.y, glyphs[4], style)
        TuiPut(t, x, bottom, glyphs[4], style)
    }
    for y in r.y + 1 ..< bottom {
        TuiPut(t, r.x, y, glyphs[5], style)
        TuiPut(t, right, y, glyphs[5], style)
    }
    TuiPut(t, r.x, r.y, glyphs[0], style)
    TuiPut(t, right, r.y, glyphs[1], style)
    TuiPut(t, r.x, bottom, glyphs[2], style)
    TuiPut(t, right, bottom, glyphs[3], style)
}

// Where the cursor goes at the next `TuiPresent` (hidden unless `visible`).
TuiCursor :: proc(t: ^Tui, x: int, y: int, visible: bool) {
    t.cursor_x, t.cursor_y, t.cursor_visible = x, y, visible
}

// The text of a row of the back buffer (a wide character once), for tests and for a program that wants to read what it drew.
TuiRowText :: proc(t: ^Tui, y: int, buffer: []byte) -> string {
    length: int
    for x in 0 ..< t.columns {
        cell: Cell = t.back[y * t.columns + x]
        if cell.part == .TAIL {
            continue
        }
        encoded, size := utf8.encode_rune(TuiCharacter(cell))
        if length + size > len(buffer) {
            break
        }
        copy(buffer[length:], encoded[:size])
        length += size
    }
    return string(buffer[:length])
}

@(test)
DrawTest :: proc(t: ^testing.T) {
    cells: [2 * 10 * 4]Cell
    tui: Tui = {
        storage = cells[:],
        capacity = 40,
    }
    TuiResizeScreen(&tui, 10, 4)
    TuiClear(&tui)
    row: [64]byte
    // text, cut at the right edge; the wide character that does not fit is a blank
    testing.expect_value(t, TuiText(&tui, 2, 0, "hello wor", {}), 11)
    testing.expect_value(t, TuiRowText(&tui, 0, row[:]), "  hello wo")
    testing.expect_value(t, TuiText(&tui, 8, 1, "ab世", {}), 12)
    testing.expect_value(t, TuiRowText(&tui, 1, row[:]), "        ab")
    TuiText(&tui, 8, 1, "世", {})
    testing.expect_value(t, TuiRowText(&tui, 1, row[:]), "        世")
    // a wide character over half of another one leaves no half behind
    TuiText(&tui, 0, 2, "世世", {})
    TuiPut(&tui, 1, 2, 'x', {})
    testing.expect_value(t, TuiRowText(&tui, 2, row[:]), " x世      ")
    TuiPut(&tui, 2, 2, 'y', {})
    testing.expect_value(t, TuiRowText(&tui, 2, row[:]), " xy       ")
    // clip: drawing outside it is dropped, clips nest
    TuiClip(&tui, TuiRect(1, 1, 3, 2))
    TuiText(&tui, 0, 0, "zzzzzz", {})
    TuiText(&tui, 0, 1, "zzzzzz", {})
    TuiFill(&tui, TuiRect(0, 0, 9, 9), '.', {})
    TuiClipEnd(&tui)
    testing.expect_value(t, TuiRowText(&tui, 0, row[:]), "  hello wo")
    testing.expect_value(t, TuiRowText(&tui, 1, row[:]), " ...    世")
    // a box with its corners, and the pieces of a rectangle
    TuiClear(&tui)
    TuiBox(&tui, TuiRect(0, 0, 4, 3), .ROUNDED, {})
    testing.expect_value(t, TuiRowText(&tui, 0, row[:]), "╭──╮      ")
    testing.expect_value(t, TuiRowText(&tui, 1, row[:]), "│  │      ")
    testing.expect_value(t, TuiRowText(&tui, 2, row[:]), "╰──╯      ")
    top, rest := TuiRectCutTop(TuiScreenRect(&tui), 1)
    testing.expect_value(t, top, Rect{0, 0, 10, 1})
    testing.expect_value(t, rest, Rect{0, 1, 10, 3})
    bottom, rest2 := TuiRectCutBottom(rest, 5)
    testing.expect_value(t, bottom, Rect{0, 1, 10, 3})
    testing.expect_value(t, rest2.height, 0)
    testing.expect_value(t, TuiTextWidth("a世é"), 4)
}
