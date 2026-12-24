package widgets

import "core:strings"
import "core:fmt"
import "core:testing"
import tui ".."

// Markdown drawn straight from its text, with no parsed copy of it: the source is a string of the caller and every frame reads it again, block
// by block, writing through pens. Memory is the scratch line of the Ui (`ui.glyphs`) and the stack; a document that is taller than the view costs
// its whole length each frame (rows above the view are counted, not drawn), and the number of rows is cached in the state per width.
//
// The subset: ATX and setext headings, paragraphs (hard breaks with two spaces or a backslash), **bold**, *italic*, ***both***, ~~strike~~,
// `code`, [links](url) and <autolinks> (the link text underlined, the address after it with `urls`), ![images](url) (as their alt text),
// backslash escapes; bulleted, numbered and task lists nested by indentation; > quotes, nested too; fenced and indented code blocks (highlighted
// when the fence names a language of `LanguageByName`); horizontal rules; GFM tables (up to MARKDOWN_COLUMNS_MAX columns, a cell is one row long
// and ends in "…" when the column is narrower). Containers nest up to MARKDOWN_DEPTH_MAX deep; deeper than that the line is plain text.
//
// Limits, all chosen to stay free of memory: emphasis opens only when its closing mark is on the same source line, reference links
// ([text][ref]), footnotes, HTML and entities are shown as written, and links are clickable (OSC 8) where the program gave the Tui a link table
// (`TuiConfig.links`). Inline code and code blocks use theme.code_string and the code colors; quote text is italic.

MARKDOWN_DEPTH_MAX :: 8                                  // quotes and list items inside each other
MARKDOWN_COLUMNS_MAX :: 16
MARKDOWN_WHEEL_STEP :: 3

MarkdownOptions :: struct {
    name: string,                                        // what a screen reader calls the document; "" is "Document"
    scrollbar: bool,                                     // in the rightmost column, when the text overflows
    max_width: int,                                      // text no wider than this (readable lines); 0: the whole area
    urls: bool,                                          // write the address after the text of a link, in theme.muted
}

MarkdownState :: struct {
    scroll: int,                                         // the document row at the top of the view
    rows: int,                                           // the rows of the document at the width drawn last
    bar: int,                                            // the scrollbar's offset (its identity while dragged)

    // The row counts known for this source and options, for the last two widths (with a scrollbar the text is laid out twice).
    cache_source: rawptr,
    cache_length: int,
    cache_options: MarkdownOptions,
    cache_width: [2]int,
    cache_rows: [2]int,
    cache_used: int,
}

// The rows `source` takes at `width` cells: to size a scroll view for `MarkdownDraw`.
MarkdownRows :: proc(ui: ^Ui, source: string, width: int, options: MarkdownOptions = {}) -> int {
    if width <= 0 {
        return 0
    }
    return MdRun(ui, nil, {0, 0, width, 0}, source, 0, options)
}

// Draws the document into `area` from row `scroll` on, reads no input. Returns the rows of the whole document, so it can go in a `ScrollView`
// (give it the content rectangle and scroll 0). Rows outside the clip are not drawn.
MarkdownDraw :: proc(ui: ^Ui, area: tui.Rect, source: string, scroll: int = 0, options: MarkdownOptions = {}) -> int {
    if area.width <= 0 || area.height <= 0 {
        return 0
    }
    return MdRun(ui, ui.t, area, source, scroll, options)
}

// A Markdown document in a view that scrolls: Up Down (k j) PageUp PageDown Home End (g G) while focused, the wheel over it, a click focuses.
// Returns the rows of the document.
//
//   MarkdownView(&ui, inner, #load("help.md", string), &state, {scrollbar = true})
MarkdownView :: proc(ui: ^Ui, area: tui.Rect, source: string, state: ^MarkdownState, options: MarkdownOptions = {}) -> int {
    if area.width <= 0 || area.height <= 0 {
        return 0
    }
    body: tui.Rect = area
    bar: tui.Rect
    rows: int = MdCachedRows(ui, state, source, body.width, options)
    if options.scrollbar && rows > body.height && body.width > 1 {
        bar, body = tui.TuiRectCutRight(body, 1)
        rows = MdCachedRows(ui, state, source, body.width, options)
    }
    state.rows = rows
    max_scroll: int = max(rows - body.height, 0)
    page: int = max(body.height - 1, 1)

    key_it: EventIter
    for key, index in UiNextKey(ui, state, &key_it) {
        used: bool = true
        switch {
        case key.code == .UP || MdPlainKey(key, 'k'):
            state.scroll -= 1
        case key.code == .DOWN || MdPlainKey(key, 'j'):
            state.scroll += 1
        case key.code == .PAGE_UP:
            state.scroll -= page
        case key.code == .PAGE_DOWN:
            state.scroll += page
        case key.code == .HOME || MdPlainKey(key, 'g'):
            state.scroll = 0
        case key.code == .END || MdPlainKey(key, 'G'):
            state.scroll = max_scroll
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
        }
    }
    mouse_area: tui.Rect = {area.x, area.y, area.width - bar.width, area.height}
    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, nil, mouse_area, &mouse_it) {
        #partial switch mouse.kind {
        case .WHEEL_UP:
            state.scroll -= MARKDOWN_WHEEL_STEP
            UiConsume(ui, index)
        case .WHEEL_DOWN:
            state.scroll += MARKDOWN_WHEEL_STEP
            UiConsume(ui, index)
        case .PRESS:
            UiFocus(ui, state)
        }
    }
    state.scroll = clamp(state.scroll, 0, max_scroll)

    UiAccess(ui, {role = .VIEW, name = options.name if options.name != "" else "Document", value = f32(state.scroll) / f32(max_scroll) if max_scroll > 0 else 0, rect = area, focusable = true, focused = UiFocused(ui, state)})
    MdRun(ui, ui.t, body, source, state.scroll, options)
    if bar.width > 0 {
        state.bar = state.scroll
        if Scrollbar(ui, bar, rows, body.height, &state.bar) {
            state.scroll = clamp(state.bar, 0, max_scroll)
        }
    }
    return rows
}

// The caller changed the text in place (same address and length): forget the row counts.
MarkdownInvalidate :: proc(state: ^MarkdownState) {
    state.cache_used = 0
    state.cache_source = nil
}

@(private)
MdPlainKey :: proc(key: tui.Key, character: rune) -> bool {
    return key.code == .CHARACTER && key.character == character && key.modifiers - {.SHIFT} == {}
}

@(private)
MdCachedRows :: proc(ui: ^Ui, state: ^MarkdownState, source: string, width: int, options: MarkdownOptions) -> int {
    if state.cache_source != rawptr(raw_data(source)) || state.cache_length != len(source) || state.cache_options != options {
        state.cache_source, state.cache_length, state.cache_options, state.cache_used = rawptr(raw_data(source)), len(source), options, 0
    }
    for index in 0 ..< min(state.cache_used, 2) {
        if state.cache_width[index] == width {
            return state.cache_rows[index]
        }
    }
    rows: int = MarkdownRows(ui, source, width, options)
    slot: int = state.cache_used % 2
    state.cache_width[slot], state.cache_rows[slot] = width, rows
    state.cache_used += 1
    return rows
}

// ---- the reader -----------------------------------------------------------------------------------------------------------------------------------------

MdContainerKind :: enum u8 {
    QUOTE,
    ITEM,
}

// A quote or a list item that is open: the lines inside it are the lines with its prefix taken off. The line that opens an item is stripped by
// the width of its marker (`first`), the ones after it by the indent of its content, until the line is not indented that far (the item ends).
@(private)
MdContainer :: struct {
    kind: MdContainerKind,
    first: int,                                          // bytes of the marker line before the content
    indent: int,                                         // columns of the content on the following lines
    started: bool,                                       // the marker line was read
}

@(private)
MdContext :: struct {
    ui: ^Ui,
    t: ^tui.Tui,                                         // nil: only count rows
    area: tui.Rect,
    scroll: int,
    options: MarkdownOptions,
    width: int,                                          // cells the document may use
    rest: string,                                        // the source not read yet
    row: int,                                            // the document row the next block starts on
    x: int,                                              // columns taken by the containers around
    base: tui.Style,
    blank: bool,                                         // a blank line was read since the last block
    emitted: bool,                                       // a block was drawn (in this container)
    loud: bool,                                          // the last block wants space around it (heading, code, table, rule)
    list_level: int,
    containers: [MARKDOWN_DEPTH_MAX]MdContainer,
    depth: int,
}

@(private)
MdRun :: proc(ui: ^Ui, t: ^tui.Tui, area: tui.Rect, source: string, scroll: int, options: MarkdownOptions) -> int {
    width: int = area.width
    if options.max_width > 0 {
        width = min(width, options.max_width)
    }
    ctx: MdContext = {ui = ui, t = t, area = area, scroll = scroll, options = options, width = width, rest = source, base = ui.theme.text}
    MdBlocks(&ctx)
    return ctx.row
}

// The k-th unread line, without its end of line.
@(private)
MdRaw :: proc(ctx: ^MdContext, k: int) -> (line: string, ok: bool) {
    rest: string = ctx.rest
    for _ in 0 ..< k {
        newline: int = strings.index_byte(rest, '\n')
        if newline < 0 {
            return "", false
        }
        rest = rest[newline + 1:]
    }
    if rest == "" {
        return "", false
    }
    newline: int = strings.index_byte(rest, '\n')
    return strings.trim_suffix(rest if newline < 0 else rest[:newline], "\r"), true
}

@(private)
MdAdvance :: proc(ctx: ^MdContext) {
    newline: int = strings.index_byte(ctx.rest, '\n')
    ctx.rest = "" if newline < 0 else ctx.rest[newline + 1:]
    for index in 0 ..< ctx.depth {
        ctx.containers[index].started = true
    }
}

@(private)
MdBlank :: proc(line: string) -> bool {
    for character in transmute([]u8)line {
        if character != ' ' && character != '\t' {
            return false
        }
    }
    return true
}

// Takes `columns` of leading white space off (a tab goes to the next multiple of 4).
@(private)
MdStripColumns :: proc(line: string, columns: int) -> (rest: string, ok: bool) {
    column: int
    index: int
    for index < len(line) && column < columns {
        switch line[index] {
        case ' ':
            column += 1
        case '\t':
            column += 4 - column % 4
        case:
            return line, false
        }
        index += 1
    }
    return line[index:], column >= columns
}

// The k-th unread line with the prefixes of all open containers taken off; false when the line is not inside them (they end there).
@(private)
MdLine :: proc(ctx: ^MdContext, k: int) -> (content: string, ok: bool) {
    raw: string = MdRaw(ctx, k) or_return
    content = raw
    for index in 0 ..< ctx.depth {
        container: MdContainer = ctx.containers[index]
        switch container.kind {
        case .QUOTE:
            position: int
            for position < 3 && position < len(content) && content[position] == ' ' {
                position += 1
            }
            if position >= len(content) || content[position] != '>' {
                return "", false
            }
            position += 1
            if position < len(content) && content[position] == ' ' {
                position += 1
            }
            content = content[position:]
        case .ITEM:
            if MdBlank(content) {
                content = ""
            } else if !container.started && k == 0 {
                if len(content) < container.first {
                    return "", false
                }
                content = content[container.first:]
            } else {
                content = MdStripColumns(content, container.indent) or_return
            }
        }
    }
    return content, true
}

// Leading columns and bytes of white space.
@(private)
MdLead :: proc(line: string) -> (columns: int, bytes: int) {
    for bytes < len(line) && (line[bytes] == ' ' || line[bytes] == '\t') {
        columns += 4 - columns % 4 if line[bytes] == '\t' else 1
        bytes += 1
    }
    return
}

// Space between this block and the one before: a blank line in the source, or a block that wants it.
@(private)
MdGap :: proc(ctx: ^MdContext, loud: bool) {
    if ctx.emitted && (ctx.blank || loud || ctx.loud) {
        ctx.row += 1
    }
    ctx.blank = false
}

@(private)
MdDone :: proc(ctx: ^MdContext, loud: bool) {
    ctx.emitted = true
    ctx.loud = loud
}

// The blocks of the container that is open now, until a line is outside of it or the source ends.
@(private)
MdBlocks :: proc(ctx: ^MdContext) {
    for {
        line, ok := MdLine(ctx, 0)
        if !ok {
            return
        }
        if MdBlank(line) {
            MdAdvance(ctx)
            ctx.blank = true
            continue
        }
        columns, bytes := MdLead(line)
        rest: string = line[bytes:]
        nested: bool = ctx.depth < MARKDOWN_DEPTH_MAX
        switch {
        case columns >= 4:
            MdIndentedCode(ctx)
        case strings.has_prefix(rest, "```") || strings.has_prefix(rest, "~~~"):
            MdFence(ctx, rest)
        case MdHeadingLevel(rest) > 0:
            level: int = MdHeadingLevel(rest)
            MdAdvance(ctx)
            MdHeading(ctx, MdHeadingText(rest), level)
        case MdIsRule(rest):
            MdAdvance(ctx)
            MdGap(ctx, true)
            if y, visible := MdScreenY(ctx, ctx.row); visible {
                tui.TuiFill(ctx.t, {ctx.area.x + ctx.x, y, max(ctx.width - ctx.x, 0), 1}, '─', ctx.ui.theme.muted)
            }
            ctx.row += 1
            MdDone(ctx, true)
        case rest[0] == '>' && nested:
            MdQuote(ctx)
        case nested && MdItemMarker(rest) > 0:
            MdItem(ctx, columns, bytes, rest)
        case MdTableStart(ctx, line):
            MdTable(ctx)
        case:
            MdParagraph(ctx)
        }
    }
}

// ---- pens and rows --------------------------------------------------------------------------------------------------------------------------------------

// The screen row of document row `row`, when it is inside the view and there is a screen at all.
@(private)
MdScreenY :: proc(ctx: ^MdContext, row: int) -> (y: int, visible: bool) {
    shown: int = row - ctx.scroll
    return ctx.area.y + shown, ctx.t != nil && shown >= 0 && shown < ctx.area.height
}

// A pen that writes from the document row `ctx.row`, `x` columns in: rows above the view are skipped by the pen (it still counts them), rows below
// the view are not drawn.
@(private)
MdPen :: proc(ctx: ^MdContext, x: int, width: int, wrap: Wrap, align: Align = .LEFT) -> Pen {
    top: int = ctx.row - ctx.scroll
    skip: int = max(-top, 0)
    y: int = max(top, 0)
    height: int = ctx.area.height - y
    target: ^tui.Tui = ctx.t if height > 0 else nil
    return PenBegin(target, {ctx.area.x + x, ctx.area.y + y, max(width, 1), max(height, 0)}, ctx.ui.glyphs[:], wrap, align, {}, skip)
}

// ---- inline ---------------------------------------------------------------------------------------------------------------------------------------------

@(private)
MdInlineState :: struct {
    bold, italic, strike, link: bool,
    url: string,                                         // what the text of a link goes to
}

@(private)
MdStyle :: proc(ctx: ^MdContext, state: ^MdInlineState, base: tui.Style) -> tui.Style {
    style: tui.Style = base
    if state.bold {
        style.attrs += {.BOLD}
    }
    if state.italic {
        style.attrs += {.ITALIC}
    }
    if state.strike {
        style.attrs += {.STRIKE}
    }
    if state.link {
        style = StylePatch(style, ctx.ui.theme.accent)
        style.attrs += {.UNDERLINE}
    }
    return style
}

@(private)
MdFlush :: proc(ctx: ^MdContext, p: ^Pen, text: string, from: int, to: int, state: ^MdInlineState, base: tui.Style) {
    if from < to {
        p.link = state.url
        PenWrite(p, text[from:to], MdStyle(ctx, state, base))
    }
}

@(private)
MdIsAlnum :: proc(c: u8) -> bool {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c >= 0x80
}

@(private)
MdIsPunct :: proc(c: u8) -> bool {
    return c > ' ' && c < 0x7f && !MdIsAlnum(c)
}

// Whether a closing run of `n` marks `c` follows (not after a space, so "2 * 3 * 4" opens nothing).
@(private)
MdHasCloser :: proc(rest: string, c: u8, n: int) -> bool {
    i: int
    for i < len(rest) {
        switch {
        case rest[i] == '\\':
            i += 2
        case rest[i] == c:
            j: int = i
            for j < len(rest) && rest[j] == c {
                j += 1
            }
            if j - i == n && i > 0 && rest[i - 1] != ' ' && (c != '_' || j == len(rest) || !MdIsAlnum(rest[j])) {
                return true
            }
            i = j
        case:
            i += 1
        }
    }
    return false
}

// The end of "[label](url)" at `at` (a '['): where the label ends, and the url.
@(private)
MdLink :: proc(text: string, at: int) -> (label_end: int, url: string, end: int, ok: bool) {
    depth: int
    i: int = at
    for i < len(text) {
        switch text[i] {
        case '\\':
            i += 1
        case '[':
            depth += 1
        case ']':
            depth -= 1
        }
        if depth == 0 {
            break
        }
        i += 1
    }
    if i + 1 >= len(text) || depth != 0 || text[i + 1] != '(' {
        return 0, "", 0, false
    }
    label_end = i
    depth = 1
    j: int = i + 2
    for j < len(text) {
        if text[j] == '\\' {
            j += 2
            continue
        }
        if text[j] == '(' {
            depth += 1
        } else if text[j] == ')' {
            depth -= 1
            if depth == 0 {
                break
            }
        }
        j += 1
    }
    if j >= len(text) {
        return 0, "", 0, false
    }
    url = strings.trim_space(text[label_end + 2:j])
    if space: int = strings.index_byte(url, ' '); space >= 0 {
        url = url[:space]                                // the title is not shown
    }
    return label_end, url, j + 1, true
}

// Writes `text` (one source line, or one table cell) through the pen with the inline marks of Markdown. `state` carries bold and the like over
// to the next line of the paragraph.
@(private)
MdInline :: proc(ctx: ^MdContext, p: ^Pen, text: string, state: ^MdInlineState, base: tui.Style) {
    theme: ^Theme = &ctx.ui.theme
    start: int
    i: int
    for i < len(text) {
        c: u8 = text[i]
        switch c {
        case '\\':
            if i + 1 < len(text) && MdIsPunct(text[i + 1]) {
                MdFlush(ctx, p, text, start, i, state, base)
                start = i + 1
                i += 2
            } else {
                i += 1
            }
        case '`':
            n: int = 1
            for i + n < len(text) && text[i + n] == '`' {
                n += 1
            }
            close: int = MdCodeClose(text, i + n, n)
            if close < 0 {
                i += n
                break
            }
            MdFlush(ctx, p, text, start, i, state, base)
            code: string = text[i + n:close]
            if len(code) > 1 && code[0] == ' ' && code[len(code) - 1] == ' ' {
                code = code[1:len(code) - 1]
            }
            PenWrite(p, code, StylePatch(base, theme.code_string))
            i = close + n
            start = i
        case '*', '_', '~':
            n: int = 1
            for i + n < len(text) && text[i + n] == c {
                n += 1
            }
            if (c == '~' && n != 2) || n > 3 {
                i += n
                break
            }
            prev: u8 = ' ' if i == 0 else text[i - 1]
            next: u8 = ' ' if i + n >= len(text) else text[i + n]
            is_on: bool
            switch {
            case c == '~':
                is_on = state.strike
            case n == 1:
                is_on = state.italic
            case n == 2:
                is_on = state.bold
            case:
                is_on = state.bold && state.italic
            }
            can_close: bool = prev != ' ' && (c != '_' || !MdIsAlnum(next))
            can_open: bool = next != ' ' && (c != '_' || !MdIsAlnum(prev))
            toggle: bool
            if is_on && can_close {
                toggle = true
            } else if !is_on && can_open && MdHasCloser(text[i + n:], c, n) {
                toggle = true
            }
            if !toggle {
                i += n
                break
            }
            MdFlush(ctx, p, text, start, i, state, base)
            on: bool = !is_on
            switch {
            case c == '~':
                state.strike = on
            case n == 1:
                state.italic = on
            case n == 2:
                state.bold = on
            case:
                state.bold, state.italic = on, on
            }
            i += n
            start = i
        case '[', '!':
            at: int = i
            image: bool = c == '!'
            if image {
                at += 1
            }
            if at >= len(text) || text[at] != '[' {
                i += 1
                break
            }
            label_end, url, end, ok := MdLink(text, at)
            if !ok {
                i += 1
                break
            }
            MdFlush(ctx, p, text, start, i, state, base)
            label: string = text[at + 1:label_end]
            if image {
                PenWrite(p, "[image: ", StylePatch(base, theme.muted))
                MdInline(ctx, p, label, state, StylePatch(base, theme.muted))
                PenWrite(p, "]", StylePatch(base, theme.muted))
            } else {
                state.link, state.url = true, url
                MdInline(ctx, p, label, state, base)
                state.link, state.url = false, ""
                p.link = ""
                if ctx.options.urls && url != "" {
                    PenWrite(p, " (", StylePatch(base, theme.muted))
                    PenWrite(p, url, StylePatch(base, theme.muted))
                    PenWrite(p, ")", StylePatch(base, theme.muted))
                }
            }
            i = end
            start = i
        case '<':
            close: int = strings.index_byte(text[i:], '>')
            address: string = text[i + 1:i + close] if close > 0 else ""
            if close > 0 && (strings.has_prefix(address, "http://") || strings.has_prefix(address, "https://") || strings.has_prefix(address, "mailto:")) && !strings.contains_any(address, " \t") {
                MdFlush(ctx, p, text, start, i, state, base)
                state.link = true
                p.link = address
                PenWrite(p, address, MdStyle(ctx, state, base))
                p.link, state.link = "", false
                i += close + 1
                start = i
            } else {
                i += 1
            }
        case:
            i += 1
        }
    }
    MdFlush(ctx, p, text, start, len(text), state, base)
}

// Where a run of exactly `n` backticks begins at or after `from`, or -1.
@(private)
MdCodeClose :: proc(text: string, from: int, n: int) -> int {
    i: int = from
    for i < len(text) {
        if text[i] != '`' {
            i += 1
            continue
        }
        j: int = i
        for j < len(text) && text[j] == '`' {
            j += 1
        }
        if j - i == n {
            return i
        }
        i = j
    }
    return -1
}

// Cells the text takes written as inline Markdown on one line.
@(private)
MdInlineWidth :: proc(ctx: ^MdContext, text: string) -> int {
    p: Pen = PenBegin(nil, {0, 0, 1 << 20, 0}, ctx.ui.glyphs[:], .CLIP)
    state: MdInlineState
    MdInline(ctx, &p, text, &state, {})
    PenFinish(&p)
    return p.max_width
}

// ---- block kinds ----------------------------------------------------------------------------------------------------------------------------------------

@(private)
MdHeadingLevel :: proc(rest: string) -> int {
    level: int
    for level < len(rest) && rest[level] == '#' {
        level += 1
    }
    if level < 1 || level > 6 || (level < len(rest) && rest[level] != ' ' && rest[level] != '\t') {
        return 0
    }
    return level
}

// The text of an ATX heading without its marks ("## Title ##" is "Title").
@(private)
MdHeadingText :: proc(rest: string) -> string {
    level: int = MdHeadingLevel(rest)
    text: string = strings.trim_space(rest[level:])
    closing: string = strings.trim_right(text, "#")
    if len(closing) < len(text) && (closing == "" || closing[len(closing) - 1] == ' ') {
        text = strings.trim_space(closing)
    }
    return text
}

@(private)
MdIsRule :: proc(rest: string) -> bool {
    mark: u8
    count: int
    for character in transmute([]u8)rest {
        switch {
        case character == ' ' || character == '\t':
        case (character == '-' || character == '*' || character == '_') && (mark == 0 || mark == character):
            mark = character
            count += 1
        case:
            return false
        }
    }
    return count >= 3
}

// The setext underline level of a line (1 for "===", 2 for "--"), or 0.
@(private)
MdSetext :: proc(line: string) -> int {
    columns, bytes := MdLead(line)
    text: string = strings.trim_right_space(line[bytes:])
    if columns >= 4 || len(text) == 0 {
        return 0
    }
    if strings.trim_left(text, "=") == "" {
        return 1
    }
    if len(text) >= 2 && strings.trim_left(text, "-") == "" {
        return 2
    }
    return 0
}

// Bytes of a list marker at the start of `rest` ("-", "12."), 0 when it is not one. The marker is followed by a space or the end of the line.
@(private)
MdItemMarker :: proc(rest: string) -> int {
    if len(rest) == 0 {
        return 0
    }
    length: int
    switch rest[0] {
    case '-', '+', '*':
        length = 1
    case '0' ..= '9':
        for length < len(rest) && length < 9 && rest[length] >= '0' && rest[length] <= '9' {
            length += 1
        }
        if length >= len(rest) || (rest[length] != '.' && rest[length] != ')') {
            return 0
        }
        length += 1
    case:
        return 0
    }
    if length < len(rest) && rest[length] != ' ' && rest[length] != '\t' {
        return 0
    }
    return length
}

// A line that ends a paragraph without a blank line before it.
@(private)
MdInterrupts :: proc(line: string) -> bool {
    columns, bytes := MdLead(line)
    rest: string = line[bytes:]
    if columns >= 4 || rest == "" {
        return false
    }
    if strings.has_prefix(rest, "```") || strings.has_prefix(rest, "~~~") || MdHeadingLevel(rest) > 0 || rest[0] == '>' || MdIsRule(rest) {
        return true
    }
    marker: int = MdItemMarker(rest)
    // an ordered list may interrupt only when it starts at 1, a list needs something after the marker
    return marker > 0 && !MdBlank(rest[marker:]) && (rest[0] < '0' || rest[0] > '9' || rest[0] == '1')
}

@(private)
MdHeadingStyle :: proc(ctx: ^MdContext, level: int) -> tui.Style {
    style: tui.Style = ctx.base
    style.attrs += {.BOLD}
    if level <= 2 {
        style = StylePatch(style, ctx.ui.theme.accent)
    }
    if level == 1 {
        style.attrs += {.UNDERLINE}
    }
    return style
}

@(private)
MdHeading :: proc(ctx: ^MdContext, text: string, level: int) {
    MdGap(ctx, true)
    p: Pen = MdPen(ctx, ctx.x, ctx.width - ctx.x, .WORD)
    state: MdInlineState
    MdInline(ctx, &p, text, &state, MdHeadingStyle(ctx, level))
    ctx.row += PenFinish(&p)
    MdDone(ctx, true)
}

// One paragraph: its lines up to a blank line or the start of another block. When an underline of === or --- follows, it is a heading.
@(private)
MdParagraph :: proc(ctx: ^MdContext) {
    count: int = 1
    level: int
    for {
        line, ok := MdLine(ctx, count)
        if !ok || MdBlank(line) {
            break
        }
        if level = MdSetext(line); level > 0 {
            break
        }
        if MdInterrupts(line) {
            break
        }
        count += 1
    }
    if level == 0 {
        MdGap(ctx, false)
    } else {
        MdGap(ctx, true)
    }
    base: tui.Style = ctx.base if level == 0 else MdHeadingStyle(ctx, level)
    p: Pen = MdPen(ctx, ctx.x, ctx.width - ctx.x, .WORD)
    state: MdInlineState
    for index in 0 ..< count {
        line, _ := MdLine(ctx, 0)
        MdAdvance(ctx)
        text: string = strings.trim_space(line)
        hard: bool = strings.has_suffix(line, "  ") || strings.has_suffix(text, "\\")
        text = strings.trim_suffix(text, "\\")
        MdInline(ctx, &p, text, &state, base)
        if index + 1 < count {
            if hard {
                PenNewline(&p)
            } else {
                PenWrite(&p, " ", base)
            }
        }
    }
    if level > 0 {
        MdAdvance(ctx)                                   // the underline
    }
    ctx.row += PenFinish(&p)
    MdDone(ctx, level > 0)
}

// Writes a code line through the pen, one run of equal tokens at a time.
@(private)
MdCodeLine :: proc(ctx: ^MdContext, p: ^Pen, line: string, language: ^Language, comment_open: bool) -> (in_comment: bool) {
    if language == nil {
        PenWrite(p, line, ctx.ui.theme.text)
        return false
    }
    kinds: [CODE_LINE_MAX]CodeToken
    used: int = min(len(line), CODE_LINE_MAX)
    in_comment = CodeHighlight(line, language, comment_open, kinds[:used])
    index: int
    for index < len(line) {
        kind: CodeToken = kinds[index] if index < used else .PLAIN
        end: int = index + 1
        for end < len(line) && (kinds[end] if end < used else CodeToken.PLAIN) == kind {
            end += 1
        }
        PenWrite(p, line[index:end], CodeTokenStyle(ctx.ui, kind, ctx.ui.theme.text))
        index = end
    }
    return in_comment
}

// One row of code: a bar at the left, then the line cut at the edge.
@(private)
MdCodeRow :: proc(ctx: ^MdContext, line: string, language: ^Language, comment_open: bool) -> (in_comment: bool) {
    if y, visible := MdScreenY(ctx, ctx.row); visible {
        tui.TuiPut(ctx.t, ctx.area.x + ctx.x, y, '▏', ctx.ui.theme.muted)
    }
    p: Pen = MdPen(ctx, ctx.x + 2, ctx.width - ctx.x - 2, .CLIP)
    in_comment = MdCodeLine(ctx, &p, line, language, comment_open)
    PenNewline(&p)
    ctx.row += p.lines
    return in_comment
}

@(private)
MdFence :: proc(ctx: ^MdContext, opening: string) {
    mark: u8 = opening[0]
    length: int
    for length < len(opening) && opening[length] == mark {
        length += 1
    }
    info: string = strings.trim_space(opening[length:])
    if space: int = strings.index_byte(info, ' '); space >= 0 {
        info = info[:space]
    }
    language: ^Language = LanguageByName(info)
    MdAdvance(ctx)
    MdGap(ctx, true)
    in_comment: bool
    for {
        line, ok := MdLine(ctx, 0)
        if !ok {
            break
        }
        MdAdvance(ctx)
        _, bytes := MdLead(line)
        trimmed: string = strings.trim_right_space(line[bytes:])
        if len(trimmed) >= length && strings.trim_left(trimmed, string([]u8{mark})) == "" {
            break                                        // the closing fence
        }
        in_comment = MdCodeRow(ctx, line, language, in_comment)
    }
    MdDone(ctx, true)
}

@(private)
MdIndentedCode :: proc(ctx: ^MdContext) {
    MdGap(ctx, true)
    for {
        line, ok := MdLine(ctx, 0)
        if !ok {
            break
        }
        code: string
        if MdBlank(line) {
            // a blank line belongs to the block only when more code follows
            next: int = 1
            following: string
            for {
                following, ok = MdLine(ctx, next)
                if !ok || !MdBlank(following) {
                    break
                }
                next += 1
            }
            columns, _ := MdLead(following)
            if !ok || columns < 4 {
                break
            }
        } else {
            columns, _ := MdLead(line)
            if columns < 4 {
                break
            }
            code, _ = MdStripColumns(line, 4)
        }
        MdAdvance(ctx)
        MdCodeRow(ctx, code, nil, false)
    }
    MdDone(ctx, true)
}

@(private)
MdQuote :: proc(ctx: ^MdContext) {
    MdGap(ctx, false)
    start: int = ctx.row
    ctx.containers[ctx.depth] = {kind = .QUOTE}
    ctx.depth += 1
    ctx.x += 2
    base: tui.Style = ctx.base
    ctx.base.attrs += {.ITALIC}
    emitted, loud := ctx.emitted, ctx.loud
    ctx.emitted = false
    MdBlocks(ctx)
    ctx.emitted, ctx.loud = emitted, loud
    ctx.base = base
    ctx.x -= 2
    ctx.depth -= 1
    for row in start ..< ctx.row {
        if y, visible := MdScreenY(ctx, row); visible {
            tui.TuiPut(ctx.t, ctx.area.x + ctx.x, y, '│', ctx.ui.theme.muted)
        }
    }
    MdDone(ctx, false)
}

@(private)
MdItem :: proc(ctx: ^MdContext, columns: int, bytes: int, rest: string) {
    marker: int = MdItemMarker(rest)
    after: string = rest[marker:]
    spaces: int
    for spaces < len(after) && (after[spaces] == ' ' || after[spaces] == '\t') {
        spaces += 1
    }
    content: string = after[spaces:]
    if content == "" {
        spaces = 0
    } else if spaces > 4 {
        spaces = 1                                       // five spaces or more start a code block inside the item
        content = after[spaces:]
    }
    if content == "" {
        // an empty item: nothing can start on its line, so it is only its mark
        MdAdvance(ctx)
        MdGap(ctx, false)
        if y, visible := MdScreenY(ctx, ctx.row); visible {
            TextDraw(ctx.t, ctx.area.x + ctx.x, y, "• ", ctx.ui.theme.accent)
        }
        ctx.row += 1
        MdDone(ctx, false)
        return
    }
    container: MdContainer = {kind = .ITEM, first = bytes + marker + spaces, indent = columns + marker + max(spaces, 1)}
    // the mark of the item: a bullet that depends on the level, the number as written, or a task box
    buffer: [16]u8
    text: string
    style: tui.Style = ctx.ui.theme.accent
    switch {
    case strings.has_prefix(content, "[ ] "), strings.has_prefix(content, "[x] "), strings.has_prefix(content, "[X] "):
        text = "[ ] " if content[1] == ' ' else "[x] "
        container.first += 4
    case rest[0] >= '0' && rest[0] <= '9':
        copy(buffer[:], rest[:marker])
        buffer[marker] = ' '
        text = string(buffer[:marker + 1])
    case:
        text = "• " if ctx.list_level % 3 == 0 else "◦ " if ctx.list_level % 3 == 1 else "▪ "
    }
    MdGap(ctx, false)
    start: int = ctx.row
    if y, visible := MdScreenY(ctx, start); visible {
        TextDraw(ctx.t, ctx.area.x + ctx.x, y, text, style)
    }
    width: int = TextCells(text)
    ctx.containers[ctx.depth] = container
    ctx.depth += 1
    ctx.x += width
    ctx.list_level += 1
    emitted, loud := ctx.emitted, ctx.loud
    ctx.emitted = false
    MdBlocks(ctx)
    ctx.emitted, ctx.loud = emitted, loud
    ctx.list_level -= 1
    ctx.x -= width
    ctx.depth -= 1
    if ctx.row == start {
        ctx.row += 1                                     // an empty item still takes its row
    }
    MdDone(ctx, false)
}

// ---- tables ---------------------------------------------------------------------------------------------------------------------------------------------

// The cell `index` of a table row, trimmed; false when the row has fewer cells.
@(private)
MdCell :: proc(line: string, index: int) -> (cell: string, ok: bool) {
    text: string = strings.trim_space(line)
    text = strings.trim_prefix(text, "|")
    if strings.has_suffix(text, "|") && !strings.has_suffix(text, "\\|") {
        text = text[:len(text) - 1]
    }
    start: int
    current: int
    i: int
    for i <= len(text) {
        if i == len(text) || (text[i] == '|' && (i == 0 || text[i - 1] != '\\')) {
            if current == index {
                return strings.trim_space(text[start:i]), true
            }
            current += 1
            start = i + 1
        }
        i += 1
    }
    return "", false
}

@(private)
MdCellCount :: proc(line: string) -> int {
    count: int
    for {
        _, ok := MdCell(line, count)
        if !ok {
            return count
        }
        count += 1
    }
}

// A row of "---", ":--:" cells with as many cells as the header.
@(private)
MdDelimiter :: proc(line: string, cells: int) -> bool {
    if MdCellCount(line) != cells {
        return false
    }
    for index in 0 ..< cells {
        cell, _ := MdCell(line, index)
        dashes: string = strings.trim_suffix(strings.trim_prefix(cell, ":"), ":")
        if dashes == "" || strings.trim_left(dashes, "-") != "" {
            return false
        }
    }
    return true
}

// The line is a table header: it has a pipe and the next line is the delimiter row.
@(private)
MdTableStart :: proc(ctx: ^MdContext, line: string) -> bool {
    if strings.index_byte(line, '|') < 0 {
        return false
    }
    next, ok := MdLine(ctx, 1)
    return ok && MdDelimiter(next, MdCellCount(line))
}

@(private)
MdTable :: proc(ctx: ^MdContext) {
    header, _ := MdLine(ctx, 0)
    delimiter, _ := MdLine(ctx, 1)
    columns: int = min(MdCellCount(header), MARKDOWN_COLUMNS_MAX)
    aligns: [MARKDOWN_COLUMNS_MAX]Align
    widths: [MARKDOWN_COLUMNS_MAX]int
    for index in 0 ..< columns {
        cell, _ := MdCell(delimiter, index)
        switch {
        case strings.has_prefix(cell, ":") && strings.has_suffix(cell, ":"):
            aligns[index] = .CENTER
        case strings.has_suffix(cell, ":"):
            aligns[index] = .RIGHT
        }
    }
    // how many body rows: up to a blank line or another block
    body: int
    for {
        line, ok := MdLine(ctx, 2 + body)
        if !ok || MdBlank(line) || MdInterrupts(line) {
            break
        }
        body += 1
    }
    for row in 0 ..< body + 2 {
        if row == 1 {
            continue
        }
        line, _ := MdLine(ctx, row)
        for index in 0 ..< columns {
            cell, _ := MdCell(line, index)
            widths[index] = max(widths[index], MdInlineWidth(ctx, cell))
        }
    }
    // Too wide: the widest column gives up a cell at a time.
    available: int = ctx.width - ctx.x
    separators: int = 3 * (columns - 1)
    for {
        total: int = separators
        widest: int
        for index in 0 ..< columns {
            total += widths[index]
            if widths[index] > widths[widest] {
                widest = index
            }
        }
        if total <= available || widths[widest] <= 1 {
            break
        }
        widths[widest] -= 1
    }
    MdGap(ctx, true)
    for row in 0 ..< body + 2 {
        line, _ := MdLine(ctx, 0)
        MdAdvance(ctx)
        if row == 1 {
            MdTableRule(ctx, widths[:columns])
            continue
        }
        x: int = ctx.x
        for index in 0 ..< columns {
            cell, _ := MdCell(line, index)
            p: Pen = MdPen(ctx, x, widths[index], .ELLIPSIS, aligns[index])
            state: MdInlineState
            MdInline(ctx, &p, cell, &state, StylePatch(ctx.base, ctx.ui.theme.header) if row == 0 else ctx.base)
            PenFinish(&p)
            x += widths[index]
            if index + 1 < columns {
                if y, visible := MdScreenY(ctx, ctx.row); visible {
                    tui.TuiPut(ctx.t, ctx.area.x + x + 1, y, '│', ctx.ui.theme.muted)
                }
                x += 3
            }
        }
        ctx.row += 1
    }
    MdDone(ctx, true)
}

// The line under the header: ─ across each column, ┼ where the bars are.
@(private)
MdTableRule :: proc(ctx: ^MdContext, widths: []int) {
    if y, visible := MdScreenY(ctx, ctx.row); visible {
        x: int = ctx.x
        for width, index in widths {
            tui.TuiFill(ctx.t, {ctx.area.x + x, y, width, 1}, '─', ctx.ui.theme.muted)
            x += width
            if index + 1 < len(widths) {
                tui.TuiText(ctx.t, ctx.area.x + x, y, "─┼─", ctx.ui.theme.muted)
                x += 3
            }
        }
    }
    ctx.row += 1
}

@(test)
MarkdownTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 20)
    defer UiRigDestroy(rig)
    ui: ^Ui = &rig.ui

    frame :: proc(rig: ^UiRig, area: tui.Rect, source: string, state: ^MarkdownState, options: MarkdownOptions = {}) -> int {
        UiRigBegin(rig)
        rows: int = MarkdownView(&rig.ui, area, source, state, options)
        UiRigEnd(rig)
        return rows
    }
    state: MarkdownState

    source :: "# Title\n\nSome **bold** and *italic* with `code` and [link](http://x.y).\n\n- one\n- two\n  - nested\n\n1. first\n2. second\n\n> quoted\n> text\n\n---\n"
    rows: int = frame(rig, {0, 0, 40, 20}, source, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "Title")
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 0).style.attrs && .UNDERLINE in UiRigCell(rig, 0, 0).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 1), "")
    testing.expect_value(t, UiRigRow(rig, 2), "Some bold and italic with code and link.")
    // the link text links to its address, the rest does not
    link_cell: tui.Cell = UiRigCell(rig, 37, 2)
    testing.expect_value(t, tui.TuiLinkOf(&rig.screen, link_cell), "http://x.y")
    testing.expect_value(t, tui.TuiLinkOf(&rig.screen, UiRigCell(rig, 0, 2)), "")
    // styles of the pieces: "Some " is plain, "bold" bold, "italic" italic, `code` in the code color, the link underlined
    testing.expect_value(t, UiRigCell(rig, 0, 2).style, ui.theme.text)
    testing.expect(t, .BOLD in UiRigCell(rig, 5, 2).style.attrs)
    testing.expect(t, .ITALIC in UiRigCell(rig, 14, 2).style.attrs)
    testing.expect_value(t, UiRigCell(rig, 26, 2).style.fg, THEME_DEFAULT.code_string.fg)
    testing.expect(t, .UNDERLINE in UiRigCell(rig, 36, 2).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 3), "")
    testing.expect_value(t, UiRigRow(rig, 4), "• one")
    testing.expect_value(t, UiRigRow(rig, 5), "• two")
    testing.expect_value(t, UiRigRow(rig, 6), "  ◦ nested")
    testing.expect_value(t, UiRigRow(rig, 8), "1. first")
    testing.expect_value(t, UiRigRow(rig, 9), "2. second")
    testing.expect_value(t, UiRigRow(rig, 11), "│ quoted text")
    testing.expect(t, .ITALIC in UiRigCell(rig, 3, 11).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 13), "────────────────────────────────────────")
    testing.expect_value(t, rows, 14)
    testing.expect_value(t, MarkdownRows(ui, source, 40), 14)
    testing.expect_value(t, MarkdownRows(ui, source, 20), 15)   // the paragraph wraps to two rows ... and the quote to one more

    // wrapping at a narrow width, the list marker hangs
    narrow :: "- a long item that has to wrap around\n"
    frame(rig, {0, 0, 14, 5}, narrow, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "• a long item")
    testing.expect_value(t, UiRigRow(rig, 1), "  that has to")
    testing.expect_value(t, UiRigRow(rig, 2), "  wrap around")

    // code fences with a language, and an indented block
    code :: "```odin\nx: int = 4 // hi\n```\n\n    indented\n"
    state = {}
    frame(rig, {0, 0, 40, 6}, code, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "▏ x: int = 4 // hi")
    testing.expect_value(t, UiRigCell(rig, 5, 0).style.fg, THEME_DEFAULT.code_type.fg)
    testing.expect_value(t, UiRigCell(rig, 11, 0).style.fg, THEME_DEFAULT.code_number.fg)
    testing.expect_value(t, UiRigCell(rig, 14, 0).style.fg, THEME_DEFAULT.code_comment.fg)
    testing.expect_value(t, UiRigRow(rig, 2), "▏ indented")

    // a table: columns are as wide as their content, the header is rule underlined, alignment follows the delimiter row
    table :: "| Name | Qty |\n|:-----|----:|\n| apple | 3 |\n| **fig** | 12 |\n"
    state = {}
    frame(rig, {0, 0, 40, 6}, table, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "Name  │ Qty")
    testing.expect_value(t, UiRigRow(rig, 1), "──────┼────")
    testing.expect_value(t, UiRigRow(rig, 2), "apple │   3")
    testing.expect_value(t, UiRigRow(rig, 3), "fig   │  12")
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 3).style.attrs)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, THEME_DEFAULT.header.fg)
    frame(rig, {0, 0, 8, 6}, table, &state)               // too narrow: the widest column is cut with an ellipsis
    testing.expect_value(t, UiRigRow(rig, 2), "a… │   3")

    // setext heading, escapes, hard breaks, task list, unclosed marks stay literal
    mixed :: "Heading\n=======\n\n2 * 3 * 4 and \\*not\\* snake_case_name  \nline one  \nline two\n\n- [x] done\n- [ ] todo\n"
    state = {}
    frame(rig, {0, 0, 40, 12}, mixed, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "Heading")
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 0).style.attrs)
    testing.expect_value(t, UiRigRow(rig, 2), "2 * 3 * 4 and *not* snake_case_name")
    testing.expect_value(t, UiRigRow(rig, 3), "line one")
    testing.expect_value(t, UiRigRow(rig, 4), "line two")
    testing.expect_value(t, UiRigRow(rig, 6), "[x] done")
    testing.expect_value(t, UiRigRow(rig, 7), "[ ] todo")

    // links with their address, images as alt text
    frame(rig, {0, 0, 40, 3}, "[docs](https://a.b/c \"title\") ![logo](x.png) <https://z.io>", &state, {urls = true})
    testing.expect_value(t, UiRigRow(rig, 0), "docs (https://a.b/c) [image: logo]")
    testing.expect_value(t, UiRigRow(rig, 1), "https://z.io")

    // scrolling: keys need the focus, the wheel does not, the view is clamped
    long: [200]u8
    length: int
    for index in 0 ..< 20 {
        text: string = "para\n\n"
        copy(long[length:], text)
        length += len(text)
        _ = index
    }
    paragraphs: string = string(long[:length])
    state = {}
    UiFocus(ui, nil)
    rows = frame(rig, {0, 0, 20, 6}, paragraphs, &state)
    testing.expect_value(t, rows, 39)
    UiRigKey(rig, .DOWN)
    frame(rig, {0, 0, 20, 6}, paragraphs, &state)
    testing.expect_value(t, state.scroll, 0)
    UiRigMouse(rig, .WHEEL_DOWN, 3, 3, .NONE)
    frame(rig, {0, 0, 20, 6}, paragraphs, &state)
    testing.expect_value(t, state.scroll, 3)
    testing.expect_value(t, UiRigRow(rig, 0), "")
    testing.expect_value(t, UiRigRow(rig, 1), "para")
    UiRigMouse(rig, .PRESS, 3, 3)
    frame(rig, {0, 0, 20, 6}, paragraphs, &state)
    UiRigKey(rig, .END)
    frame(rig, {0, 0, 20, 6}, paragraphs, &state)
    testing.expect_value(t, state.scroll, 33)
    UiRigKey(rig, .DOWN)
    UiRigKey(rig, .PAGE_DOWN)
    frame(rig, {0, 0, 20, 6}, paragraphs, &state)
    testing.expect_value(t, state.scroll, 33)
    UiRigKey(rig, .PAGE_UP)
    frame(rig, {0, 0, 20, 6}, paragraphs, &state)
    testing.expect_value(t, state.scroll, 28)
    UiRigKey(rig, .HOME)
    frame(rig, {0, 0, 20, 6}, paragraphs, &state, {scrollbar = true})
    testing.expect_value(t, state.scroll, 0)
    testing.expect_value(t, UiRigCell(rig, 19, 0).character, '┃')

    // the part of a block above the view is skipped, not drawn
    state = {scroll = 1}
    frame(rig, {0, 0, 14, 2}, narrow, &state)
    testing.expect_value(t, UiRigRow(rig, 0), "  that has to")

    // edges: zero size, an empty text, deep nesting, a narrow area, wide characters, MarkdownDraw in a clip
    testing.expect_value(t, frame(rig, {0, 0, 0, 5}, source, &state), 0)
    testing.expect_value(t, frame(rig, {0, 0, 5, 0}, source, &state), 0)
    testing.expect_value(t, frame(rig, {0, 0, 10, 5}, "", &state), 0)
    deep :: "> > > > > > > > > > deep\n"
    testing.expect(t, frame(rig, {0, 0, 40, 5}, deep, &state) >= 1)
    testing.expect_value(t, frame(rig, {0, 0, 1, 5}, "- ab\n", &state), 2)
    frame(rig, {0, 0, 8, 5}, "世界世界世界", &state)
    testing.expect_value(t, UiRigRow(rig, 0), "世界世界")
    testing.expect_value(t, UiRigRow(rig, 1), "世界")
    testing.expect_value(t, frame(rig, {0, 0, 10, 4}, "-\n- \n", &state), 2)
    UiRigBegin(rig)
    testing.expect_value(t, MarkdownDraw(ui, {0, -3, 10, 20}, "a\n\nb\n\nc", 0), 5)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "c")                 // the rows above the screen are cut
    testing.expect_value(t, rig.screen.clip_count, 0)
}

@(test)
MarkdownViewScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        state: MarkdownState,
        source: [512]u8,
        length: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.length = len(fmt.bprintf(program.source[:], "# Title\n\n"))
    for number in 0 ..< 20 {
        program.length += len(fmt.bprintf(program.source[program.length:], "- item %d\n", number))
    }
    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        MarkdownView(ui, {0, 0, 24, 6}, string(program.source[:program.length]), &program.state, {name = "Help"})
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 24, 6)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .VIEW, "Help")
            return ok && node.value == 0 && node.focusable && node.rect == tui.Rect{0, 0, 24, 6}
        }, "the document lists itself at the top"),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 0, "Title") }, "the heading is drawn"),
        ClickOn(.VIEW, "Help"),
        Key(.END),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .VIEW, "Help")
            return IsFocused(c, .VIEW, "Help") && node.value == 1 && TextShown(c, 0, "item 19")
        }, "End shows the last item"),
        Key(.HOME),
        Key(.PAGE_DOWN),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 0, "item 3") }, "PageDown scrolls by a page less one"),
        Scroll(3, 2, -5),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 0, "Title") }, "the wheel scrolls back to the top"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
