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

// Gives the cells of `r` (inside the clip) that have the terminal's own foreground or background these colours instead.
TuiDefaultColors :: proc(t: ^Tui, r: Rect, fg: Color, bg: Color) {
    area: Rect = TuiRectIntersect(r, TuiClipRect(t))
    for y in area.y ..< area.y + area.height {
        for &cell in t.back[y * t.columns + area.x:][:area.width] {
            if cell.style.fg == COLOR_DEFAULT {
                cell.style.fg = fg
            }
            if cell.style.bg == COLOR_DEFAULT {
                cell.style.bg = bg
            }
        }
    }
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
    return PutCell(t, x, y, character, 0, unicode.RuneWidth(character), style)
}

// One grapheme cluster at (x, y): `text` is what a person sees as a character, all of its code points (a letter and its accent, a flag, an emoji
// with a skin tone, a family). It takes one or two cells (`TuiClusterWidth`). Without a cluster table in the Tui only its first code point is drawn.
// Returns how many cells it took (0: it has no width, or it is outside the clip).
TuiPutCluster :: proc(t: ^Tui, x: int, y: int, text: string, style: Style) -> int {
    runes: [CLUSTER_RUNES]rune
    count: int = ClusterDecode(text, &runes)
    if count == 0 {
        return 0
    }
    if count == 1 {
        return PutCell(t, x, y, runes[0], 0, unicode.RuneWidth(runes[0]), style)
    }
    width: int = TuiClusterWidth(runes[:count])
    entry: u16 = ClusterIntern(t, runes[:count])
    if entry == 0 {
        width = unicode.RuneWidth(runes[0])              // no table: the first code point as it is
    }
    return PutCell(t, x, y, runes[0], entry, width, style)
}

@(private = "file")
PutCell :: proc(t: ^Tui, x: int, y: int, character: rune, cluster: u16, cells: int, style: Style) -> int {
    character: rune = character
    if t.basic_glyphs && cluster == 0 {
        character = BasicGlyph(character, t.narrow_glyphs)
    }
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
        t.back[index] = {character = character, style = style, part = .HEAD, cluster = cluster}
        t.back[index + 1] = {character = 0, style = style, part = .TAIL}
        return 2
    }
    t.back[index] = {character = character, style = style, cluster = cluster}
    return 1
}

// A string on one line from (x, y), cut at the clip. Returns the column after it (also when it was cut). A cluster is drawn as one.
TuiText :: proc(t: ^Tui, x: int, y: int, text: string, style: Style) -> int {
    column: int = x
    rest: string = text
    for len(rest) > 0 {
        size: int = ClusterSize(rest)
        cluster: string = rest[:size]
        rest = rest[size:]
        if column >= TuiClipRect(t).x + TuiClipRect(t).width {
            column += ClusterCells(cluster)
            continue
        }
        cells: int = ClusterCells(cluster)
        if cells > 0 {
            TuiPutCluster(t, column, y, cluster, style)    // left of the clip it draws nothing but the column moves on
            column += cells
        }
    }
    return column
}

// The bytes of the first grapheme cluster of `text` (all of it when it is one).
ClusterSize :: proc(text: string) -> int {
    state: unicode.GraphemeState
    for character, index in text {
        if unicode.GraphemeBreak(&state, character) && index > 0 {
            return index
        }
    }
    return len(text)
}

// The cells of a cluster given as text.
ClusterCells :: proc(cluster: string) -> int {
    runes: [CLUSTER_RUNES]rune
    return TuiClusterWidth(runes[:ClusterDecode(cluster, &runes)])
}

// How many cells a string takes (a cluster counts as one character).
TuiTextWidth :: proc(text: string) -> int {
    width: int
    rest: string = text
    for len(rest) > 0 {
        size: int = ClusterSize(rest)
        width += ClusterCells(rest[:size])
        rest = rest[size:]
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
    return TuiRowTextRange(t, y, 0, t.columns - 1, buffer)
}

// The same for the cells from `first` to `last` (both included) of the row; a wide character counts when either of its cells is in the range.
TuiRowTextRange :: proc(t: ^Tui, y: int, first: int, last: int, buffer: []byte) -> string {
    length: int
    for x in max(first, 0) ..= min(last, t.columns - 1) {
        cell: Cell = t.back[y * t.columns + x]
        if cell.part == .TAIL {
            continue
        }
        runes: [CLUSTER_RUNES]rune
        count: int = TuiClusterRunes(t, cell, &runes)
        if cell.cluster == 0 {
            runes[0] = TuiCharacter(cell)
        }
        for index in 0 ..< count {
            encoded, size := utf8.encode_rune(runes[index])
            if length + size > len(buffer) {
                return string(buffer[:length])
            }
            copy(buffer[length:], encoded[:size])
            length += size
        }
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

@(test)
TuiDefaultColorsTest :: proc(t: ^testing.T) {
    back: [8]Cell
    screen: Tui = {columns = 4, rows = 2, back = back[:]}
    TuiClear(&screen)
    TuiPut(&screen, 1, 0, 'a', {fg = COLOR_RED})
    TuiDefaultColors(&screen, {1, 0, 9, 1}, COLOR_GREEN, COLOR_BLUE)     // wider than the screen
    testing.expect_value(t, TuiCellAt(&screen, 0, 0).style, Style{})
    testing.expect_value(t, TuiCellAt(&screen, 1, 0).style, Style{fg = COLOR_RED, bg = COLOR_BLUE})
    testing.expect_value(t, TuiCellAt(&screen, 3, 0).style, Style{fg = COLOR_GREEN, bg = COLOR_BLUE})
    testing.expect_value(t, TuiCellAt(&screen, 1, 1).style, Style{})
}
