package widgets

import "core:strconv"
import "core:strings"
import "core:testing"
import tui ".."

// Text helpers every widget shares: clusters, the Pen (styled, wrapped, aligned text) and inline markup.

// The first grapheme cluster of `text`: its length in bytes, and the cells it takes (`tui.ClusterCells`: one or two, a flag or an emoji with a skin
// tone is one wide cluster, a letter with its accents one narrow one). Empty text gives 0, 0.
TextCluster :: proc(text: string) -> (bytes: int, cells: int) {
    if len(text) == 0 {
        return 0, 0
    }
    bytes = tui.ClusterSize(text)
    return bytes, tui.ClusterCells(text[:bytes])
}

// The cluster that ends at byte `end` of `text`: its start. Used to step the caret back.
TextClusterBefore :: proc(text: string, end: int) -> int {
    if end <= 0 {
        return 0
    }
    start: int = end
    // walk the clusters from a safe point: the text before may hold a long sequence, so go forward from the start of the line
    line_start: int = strings.last_index_byte(text[:end], '\n') + 1
    position: int = line_start
    for position < end {
        size, _ := TextCluster(text[position:end])
        if size == 0 {
            break
        }
        start = position
        position += size
    }
    return start
}

// Cells a string takes (clusters count by their first character).
TextCells :: proc(text: string) -> int {
    cells: int
    rest: string = text
    for len(rest) > 0 {
        bytes, width := TextCluster(rest)
        cells += width
        rest = rest[bytes:]
    }
    return cells
}

// The cells of the first `count` bytes of `text`.
TextCellsBefore :: proc(text: string, count: int) -> int {
    return TextCells(text[:clamp(count, 0, len(text))])
}

// The byte offset of the cluster that covers cell `cell` of `text` (counted from its start); the end of the text when it is past it.
TextByteAtCell :: proc(text: string, cell: int) -> int {
    position: int
    column: int
    for position < len(text) {
        bytes, width := TextCluster(text[position:])
        if column + width > cell {
            return position
        }
        column += width
        position += bytes
    }
    return len(text)
}

// A string on one line at (x, y), at most `max_width` cells (a wide character that would not fit is left out). Returns the cells it used.
TextDraw :: proc(t: ^tui.Tui, x: int, y: int, text: string, style: tui.Style, max_width: int = 1 << 30) -> int {
    column: int
    rest: string = text
    for len(rest) > 0 {
        bytes, width := TextCluster(rest)
        if column + width > max_width {
            break
        }
        if width > 0 {
            tui.TuiPutCluster(t, x + column, y, rest[:bytes], style)
        }
        column += width
        rest = rest[bytes:]
    }
    return column
}

// Like TextDraw, but the text is cut with an ellipsis when it does not fit.
TextDrawEllipsis :: proc(t: ^tui.Tui, x: int, y: int, text: string, style: tui.Style, max_width: int) -> int {
    if max_width <= 0 {
        return 0
    }
    if TextCells(text) <= max_width {
        return TextDraw(t, x, y, text, style, max_width)
    }
    used: int = TextDraw(t, x, y, text, style, max_width - 1)
    tui.TuiPut(t, x + used, y, '…', style)
    return used + 1
}

// ---- Pen ------------------------------------------------------------------------------------------------------------------------------------------------------------

PEN_LINE_MAX :: 512                                      // the cells of one line the pen holds back (a wider line loses its end)

Wrap :: enum u8 {
    WORD,                                                // break at spaces; a word longer than a line breaks anywhere
    CHAR,                                                // break anywhere
    CLIP,                                                // no wrapping: what does not fit is cut off
    ELLIPSIS,                                            // no wrapping: cut off lines end in "…"
}

Align :: enum u8 {
    LEFT,
    CENTER,
    RIGHT,
}

GLYPH_BYTES :: 32                                        // the code points of a cluster the pen keeps (a longer one is cut at a code point)

Glyph :: struct {
    text: [GLYPH_BYTES]u8,                               // one grapheme cluster, UTF-8
    length: u8,
    width: u8,
    space: bool,
    style: tui.Style,
    url: string,                                         // what it links to
}

// A pen writes styled text into an area of the screen, flowing it into lines as it goes. The line being written is held back until it is
// complete (alignment and word wrap need to see all of it), so call `PenFinish` at the end. With `t = nil` nothing is drawn but the lines are
// counted: a pen is a measuring tool too (`PenMeasure`). `line` is scratch memory of the caller (`UiPen` gives the one of the Ui).
Pen :: struct {
    t: ^tui.Tui,
    area: tui.Rect,
    wrap: Wrap,
    align: Align,
    base: tui.Style,                                     // under the style of every write
    link: string,                                        // what the next writes link to (an OSC 8 hyperlink); "": nothing. Must stay valid until the frame is presented
    scroll: int,                                         // lines to skip at the top
    tab_width: int,
    hang: int,                                           // cells the rows that a wrap started are indented by

    lines: int,                                          // completed lines, scrolled off and overflowing ones included
    max_width: int,                                      // the widest completed line

    line: []Glyph,
    line_count: int,
    line_width: int,
    break_at: int,                                       // the index just past the last space of the line, or -1
    clipped: bool,                                       // dropping the rest of this line
    wrapped: bool,                                       // the current line started by a wrap (it drops leading spaces)
    soft: []u8,                                          // optional, one entry per row of the area: set to 1 for a row that a wrap ended (the text goes on in the next row), 2 when a space was dropped there
}

PenBegin :: proc(t: ^tui.Tui, area: tui.Rect, line: []Glyph, wrap: Wrap = .WORD, align: Align = .LEFT, base: tui.Style = {}, scroll: int = 0) -> Pen {
    return Pen{t = t, area = area, wrap = wrap, align = align, base = base, scroll = scroll, tab_width = 4, line = line, break_at = -1}
}

// Places the last line. Returns how many lines the text took in all (it may exceed the height of the area).
PenFinish :: proc(p: ^Pen) -> int {
    if p.line_count > 0 {
        PenEmit(p, p.line_count, false)
    }
    return p.lines
}

// True once the text has run past the bottom of the area.
PenOverflowed :: proc(p: ^Pen) -> bool {
    return p.lines - p.scroll > p.area.height || (p.lines - p.scroll == p.area.height && p.line_count > 0)
}

PenWrite :: proc(p: ^Pen, text: string, style: tui.Style = {}) {
    if p.area.width <= 0 {
        return
    }
    glyph_style: tui.Style = StylePatch(p.base, style)
    rest: string = text
    for len(rest) > 0 {
        size: int = tui.ClusterSize(rest)
        cluster: string = rest[:size]
        rest = rest[size:]
        switch cluster {
        case "\n", "\r\n":
            PenNewline(p)
        case "\r":
        case "\t":
            count: int = p.tab_width - p.line_width % p.tab_width
            for _ in 0 ..< count {
                PenAdd(p, GlyphOf(" ", 1, glyph_style, p.link))
            }
        case:
            width: int = tui.ClusterCells(cluster)
            if width == 0 {
                continue                                 // a control character, or a mark with nothing to sit on
            }
            PenAdd(p, GlyphOf(cluster, width, glyph_style, p.link))
        }
    }
}

// A glyph of a cluster (cut when it is longer than GLYPH_BYTES, at a code point).
@(private)
GlyphOf :: proc(cluster: string, width: int, style: tui.Style, url: string = "") -> Glyph {
    glyph: Glyph = {width = u8(width), space = cluster == " ", style = style, url = url}
    length: int = min(len(cluster), GLYPH_BYTES)
    for length > 0 && length < len(cluster) && cluster[length] & 0xC0 == 0x80 {
        length -= 1                                      // not in the middle of a code point
    }
    copy(glyph.text[:], cluster[:length])
    glyph.length = u8(length)
    return glyph
}

// Ends the current line (a hard line break).
PenNewline :: proc(p: ^Pen) {
    PenEmit(p, p.line_count, false)
    p.clipped = false
    p.wrapped = false
}

// How many lines `text` takes at `width` cells, and the width of its widest line.
PenMeasure :: proc(line: []Glyph, text: string, width: int, wrap: Wrap = .WORD) -> (lines: int, max_width: int) {
    p: Pen = PenBegin(nil, {0, 0, width, 0}, line, wrap)
    PenWrite(&p, text)
    lines = PenFinish(&p)
    return lines, p.max_width
}

@(private)
PenAdd :: proc(p: ^Pen, glyph: Glyph) {
    width: int = PenRoom(p)
    if p.clipped {
        return
    }
    if p.line_width + int(glyph.width) > width {
        switch p.wrap {
        case .CLIP:
            p.clipped = true
            return
        case .ELLIPSIS:
            p.clipped = true
            for p.line_count > 0 && p.line_width + 1 > width {
                p.line_count -= 1
                p.line_width -= int(p.line[p.line_count].width)
            }
            if width >= 1 {
                p.line[p.line_count] = GlyphOf("…", 1, glyph.style, glyph.url)
                p.line_count += 1
                p.line_width += 1
            }
            return
        case .WORD, .CHAR:
            for p.line_width + int(glyph.width) > width && p.line_count > 0 {
                count: int = p.line_count
                if p.wrap == .WORD && !glyph.space && p.break_at > 0 {
                    count = p.break_at                   // the unfinished word moves to the next line
                }
                PenEmit(p, count, true)
                p.wrapped = true
                width = PenRoom(p)
            }
            if int(glyph.width) > width {
                return                                   // never fits (a wide character in a one cell area)
            }
        }
    }
    if glyph.space && p.wrapped && p.line_count == 0 {
        return                                           // no leading spaces on a wrapped line
    }
    if p.line_count >= len(p.line) {
        return                                           // the scratch line is full
    }
    p.line[p.line_count] = glyph
    p.line_count += 1
    p.line_width += int(glyph.width)
    if glyph.space {
        p.break_at = p.line_count
    }
}

// The cells the current row has.
@(private)
PenRoom :: proc(p: ^Pen) -> int {
    return p.area.width - p.hang if p.wrapped && p.hang < p.area.width else p.area.width
}

// Places line[:count] on the next row and keeps the rest as the start of the next line. A soft (wrapped) line drops its trailing spaces.
@(private)
PenEmit :: proc(p: ^Pen, count: int, soft: bool) {
    end: int = count
    if soft {
        for end > 0 && p.line[end - 1].space {
            end -= 1
        }
    }
    line_width: int
    for glyph in p.line[:end] {
        line_width += int(glyph.width)
    }
    row: int = p.lines - p.scroll
    if soft && row >= 0 && row < len(p.soft) {
        p.soft[row] = 2 if end < count else 1
    }
    if p.t != nil && row >= 0 && row < p.area.height {
        x: int = p.area.x
        switch p.align {
        case .LEFT:
        case .CENTER:
            x += (p.area.width - line_width) / 2
        case .RIGHT:
            x += p.area.width - line_width
        }
        if p.wrapped && p.hang < p.area.width {
            x += p.hang
        }
        for &glyph in p.line[:end] {
            tui.TuiPutCluster(p.t, x, p.area.y + row, string(glyph.text[:glyph.length]), glyph.style)
            if glyph.url != "" {
                tui.TuiLinkRect(p.t, {x, p.area.y + row, int(glyph.width), 1}, glyph.url)
            }
            x += int(glyph.width)
        }
    }
    p.max_width = max(p.max_width, line_width)
    p.lines += 1

    remaining: int = p.line_count - count
    copy(p.line[:remaining], p.line[count:p.line_count])
    p.line_count = remaining
    p.line_width = 0
    p.break_at = -1
    for index in 0 ..< remaining {
        p.line_width += int(p.line[index].width)
        if p.line[index].space {
            p.break_at = index + 1
        }
    }
}

// ---- markup ---------------------------------------------------------------------------------------------------------------------------------------------------------

MARKUP_DEPTH :: 16

// Writes `src` through the pen, reading inline style tags: "[b]CPU[/] [red]92%[/]  [i dim]idle[/]  [black on #ffcc00] warn [/]".
// A tag is a list of words separated by spaces, applied on top of the style outside it; `[/]` closes the innermost open tag.
//   attributes  b bold, d dim, i italic, u underline, blink, r reverse, s strike
//   colors      black red green yellow blue magenta cyan white, bright_<name>, gray, default, #rrggbb, @n (256 color index)
//   background  `on <color>`
// `[[` is a literal `[`. What is in brackets and is not a tag ("[1/3]", "[x]") is written as it is.
PenMarkup :: proc(p: ^Pen, src: string, base: tui.Style = {}) {
    stack: [MARKUP_DEPTH]tui.Style
    depth: int
    current: tui.Style = base
    rest: string = src
    for len(rest) > 0 {
        open: int = strings.index_byte(rest, '[')
        if open < 0 {
            PenWrite(p, rest, current)
            break
        }
        PenWrite(p, rest[:open], current)
        rest = rest[open:]
        if strings.has_prefix(rest, "[[") {
            PenWrite(p, "[", current)
            rest = rest[2:]
            continue
        }
        close: int = strings.index_byte(rest, ']')
        if close < 0 {
            PenWrite(p, rest, current)
            break
        }
        tag: string = rest[1:close]
        if tag == "/" {
            if depth > 0 {
                depth -= 1
                current = stack[depth]
            }
        } else if patch, ok := MarkupTag(tag); ok {
            if depth < MARKUP_DEPTH {
                stack[depth] = current
                depth += 1
            }
            current = StylePatch(current, patch)
        } else {
            PenWrite(p, rest[:close + 1], current)
        }
        rest = rest[close + 1:]
    }
}

// `src` without its markup tags ("[b]CPU[/] [[1]" gives "CPU [1]"): what a person reads, for a name that a test or an agent looks for. Lives in the temp
// allocator (one frame). Text that is not a tag is kept, as `PenMarkup` writes it.
MarkupPlain :: proc(src: string) -> string {
    if !strings.contains_rune(src, '[') {
        return src
    }
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    rest: string = src
    for len(rest) > 0 {
        open: int = strings.index_byte(rest, '[')
        if open < 0 {
            strings.write_string(&builder, rest)
            break
        }
        strings.write_string(&builder, rest[:open])
        rest = rest[open:]
        if strings.has_prefix(rest, "[[") {
            strings.write_byte(&builder, '[')
            rest = rest[2:]
            continue
        }
        close: int = strings.index_byte(rest, ']')
        if close < 0 {
            strings.write_string(&builder, rest)
            break
        }
        tag: string = rest[1:close]
        if _, ok := MarkupTag(tag); !ok && tag != "/" {
            strings.write_string(&builder, rest[:close + 1])
        }
        rest = rest[close + 1:]
    }
    return strings.to_string(builder)
}

// The inside of a tag ("b red on #202020") as a style; false when a word is not known.
MarkupTag :: proc(tag: string) -> (style: tui.Style, ok: bool) {
    words: string = tag
    seen: bool
    for word in strings.fields_iterator(&words) {
        seen = true
        if word == "on" {
            next, found := strings.fields_iterator(&words)
            if !found {
                return {}, false
            }
            style.bg = MarkupColor(next) or_return
            continue
        }
        switch word {
        case "b", "bold":
            style.attrs += {.BOLD}
        case "d", "dim":
            style.attrs += {.DIM}
        case "i", "italic":
            style.attrs += {.ITALIC}
        case "u", "underline":
            style.attrs += {.UNDERLINE}
        case "blink":
            style.attrs += {.BLINK}
        case "r", "reverse":
            style.attrs += {.REVERSE}
        case "s", "strike":
            style.attrs += {.STRIKE}
        case:
            style.fg = MarkupColor(word) or_return
        }
    }
    return style, seen
}

MarkupColor :: proc(word: string) -> (color: tui.Color, ok: bool) {
    if len(word) == 7 && word[0] == '#' {
        value, parsed := strconv.parse_uint(word[1:], 16)
        if !parsed {
            return {}, false
        }
        return tui.TuiColorRgb(u8(value >> 16), u8(value >> 8), u8(value)), true
    }
    if len(word) > 1 && word[0] == '@' {
        value, parsed := strconv.parse_uint(word[1:], 10)
        if !parsed || value > 255 {
            return {}, false
        }
        return tui.TuiColorIndexed(u8(value)), true
    }
    name: string = word
    bright: bool = strings.has_prefix(name, "bright_")
    if bright {
        name = name[len("bright_"):]
    }
    index: u8
    switch name {
    case "default":
        return tui.COLOR_DEFAULT, !bright
    case "gray", "grey":
        return tui.COLOR_GRAY, !bright
    case "black":
        index = 0
    case "red":
        index = 1
    case "green":
        index = 2
    case "yellow":
        index = 3
    case "blue":
        index = 4
    case "magenta":
        index = 5
    case "cyan":
        index = 6
    case "white":
        index = 7
    case:
        return {}, false
    }
    return tui.TuiColorIndexed(index + 8 if bright else index), true
}

// Cells a text with markup takes on one line (the tags do not count).
MarkupWidth :: proc(line: []Glyph, src: string) -> int {
    p: Pen = PenBegin(nil, {0, 0, 1 << 20, 0}, line, .CLIP)
    PenMarkup(&p, src)
    PenFinish(&p)
    return p.max_width
}

@(test)
TextTest :: proc(t: ^testing.T) {
    bytes, cells := TextCluster("世界")
    testing.expect_value(t, bytes, 3)
    testing.expect_value(t, cells, 2)
    testing.expect_value(t, TextCells("ab世"), 4)
    testing.expect_value(t, TextByteAtCell("ab世c", 3), 2)
    // clusters: an accent with its letter, a flag, an emoji with a skin tone are one character each
    bytes, cells = TextCluster("e\u0301x")
    testing.expect_value(t, bytes, 3)
    testing.expect_value(t, cells, 1)
    bytes, cells = TextCluster("🇩🇪🇫🇮")
    testing.expect_value(t, bytes, 8)
    testing.expect_value(t, cells, 2)
    testing.expect_value(t, TextCells("a🇩🇪👍🏽e\u0301"), 6)
    testing.expect_value(t, TextClusterBefore("a🇩🇪", 9), 1)
    testing.expect_value(t, TextClusterBefore("ab世", 5), 2)

    line: [64]Glyph
    lines, widest := PenMeasure(line[:], "one two three four", 8)
    testing.expect_value(t, lines, 3)
    testing.expect_value(t, widest, 7)
    lines, widest = PenMeasure(line[:], "one two three four", 8, .CHAR)
    testing.expect_value(t, lines, 3)
    testing.expect_value(t, MarkupWidth(line[:], "[b]CPU[/] [[x] [1/3]"), 3 + 1 + 3 + 1 + 5)

    style, ok := MarkupTag("b red on #102030")
    testing.expect(t, ok && .BOLD in style.attrs && style.fg == tui.COLOR_RED && style.bg == tui.TuiColorRgb(0x10, 0x20, 0x30))
    _, ok = MarkupTag("1/3")
    testing.expect(t, !ok)

    // wrapping never cuts a cluster, and a flag counts two cells
    lines, widest = PenMeasure(line[:], "🇩🇪🇫🇮🇱🇻", 4, .CHAR)
    testing.expect_value(t, lines, 2)
    testing.expect_value(t, widest, 4)

    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 4)
    defer UiRigDestroy(rig)
    TextDraw(&rig.screen, 0, 0, "e\u0301🇩🇪👍🏽x", {})
    testing.expect_value(t, UiRigRow(rig, 0), "e\u0301🇩🇪👍🏽x")
    testing.expect_value(t, UiRigCell(rig, 1, 0).part, tui.CellPart.HEAD)
    testing.expect_value(t, TextDraw(&rig.screen, 0, 1, "🇩🇪🇫🇮", {}, 3), 2)   // the second flag does not fit
    tui.TuiClear(&rig.screen)
    pen: Pen = PenBegin(&rig.screen, {0, 0, 10, 3}, rig.ui.glyphs[:], .WORD, .CENTER)
    PenMarkup(&pen, "[b]hi[/] there")
    PenFinish(&pen)
    testing.expect_value(t, UiRigRow(rig, 0), " hi there")
}
