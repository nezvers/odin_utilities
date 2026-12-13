package main

import "core:fmt"
import "core:strings"
import "core:testing"
import widgets "../../../terminal_ui/widgets"

// A Markdown table of an agent's answer as Claude Code draws it: boxed, the header bold, the text of a cell wrapped when the screen is narrow.

TABLE_COLUMNS_MAX :: 12
TABLE_NARROW :: 3                                        // cells a column is not made narrower than

@(private = "file")
CellStyle :: enum u8 {
    NONE,
    CODE,
    BOLD,
}

// The text of a cell without its marks, and how each byte looks.
@(private = "file")
Cell :: struct {
    text: [dynamic]u8,
    style: [dynamic]CellStyle,
}

// The cells of a row (`\|` is a bar in the text), trimmed. Temp memory.
TableCells :: proc(line: string) -> []string {
    text: string = strings.trim_space(line)
    text = strings.trim_prefix(text, "|")
    if strings.has_suffix(text, "|") && !strings.has_suffix(text, "\\|") {
        text = text[:len(text) - 1]
    }
    cells: [dynamic]string = make([dynamic]string, context.temp_allocator)
    start: int
    for i := 0; i <= len(text); i += 1 {
        if i == len(text) || (text[i] == '|' && (i == 0 || text[i - 1] != '\\')) {
            cell, _ := strings.replace_all(strings.trim_space(text[start:i]), "\\|", "|", context.temp_allocator)
            append(&cells, cell)
            start = i + 1
        }
    }
    return cells[:]
}

// A row of "---", ":--:" cells under a header with as many.
TableDelimiter :: proc(line: string, header: string) -> bool {
    cells: []string = TableCells(line)
    if !strings.contains_rune(line, '-') || len(cells) != len(TableCells(header)) {
        return false
    }
    for cell in cells {
        dashes: string = strings.trim_suffix(strings.trim_prefix(cell, ":"), ":")
        if dashes == "" || strings.trim_left(dashes, "-") != "" {
            return false
        }
    }
    return true
}

@(private = "file")
CellParse :: proc(source: string) -> (cell: Cell) {
    cell.text = make([dynamic]u8, context.temp_allocator)
    cell.style = make([dynamic]CellStyle, context.temp_allocator)
    put :: proc(cell: ^Cell, text: string, style: CellStyle) {
        append(&cell.text, text)
        for _ in 0 ..< len(text) {
            append(&cell.style, style)
        }
    }
    for i := 0; i < len(source); {
        mark: string = "`" if source[i] == '`' else "**" if strings.has_prefix(source[i:], "**") else ""
        if mark != "" {
            if length := strings.index(source[i + len(mark):], mark); length > 0 {
                put(&cell, source[i + len(mark):][:length], .CODE if mark == "`" else .BOLD)
                i += 2 * len(mark) + length
                continue
            }
        }
        put(&cell, source[i:i + 1], .NONE)
        i += 1
    }
    return
}

// Where the rows of a cell start and end when it is `width` cells wide: at spaces where there are some.
@(private = "file")
CellWrap :: proc(text: string, width: int) -> [][2]int {
    rows: [dynamic][2]int = make([dynamic][2]int, context.temp_allocator)
    start: int
    for start < len(text) {
        at, used, space: int = start, 0, -1
        for at < len(text) {
            size, cells := widgets.TextCluster(text[at:])   // a whole character as drawn, so that it is never cut
            if used + cells > width {
                break
            }
            if text[at] == ' ' {
                space = at
            }
            used += cells
            at += size
        }
        end, next: int = at, at
        if at < len(text) {
            if text[at] == ' ' {
                next = at + 1
            } else if space > start {
                end, next = space, space + 1
            }
        }
        if end == start {
            break                                        // a character wider than the column
        }
        append(&rows, [2]int{start, end})
        start = next
    }
    return rows[:]
}

// The lines (markup of the log) of the table in `rows`: the header, the delimiter, then the body, each as written. False when it cannot be drawn in
// `width` cells: the caller keeps the text as it is. Temp memory.
TableLines :: proc(rows: []string, width: int) -> (lines: []string, ok: bool) {
    if len(rows) < 2 || !TableDelimiter(rows[1], rows[0]) {
        return
    }
    columns: int = len(TableCells(rows[0]))
    if columns == 0 || columns > TABLE_COLUMNS_MAX {
        return
    }
    right, center: [TABLE_COLUMNS_MAX]bool
    for cell, i in TableCells(rows[1]) {
        right[i] = strings.has_suffix(cell, ":") && !strings.has_prefix(cell, ":")
        center[i] = strings.has_suffix(cell, ":") && strings.has_prefix(cell, ":")
    }
    table: [dynamic][]Cell = make([dynamic][]Cell, context.temp_allocator)
    widths: [TABLE_COLUMNS_MAX]int
    for line, number in rows {
        if number == 1 {
            continue
        }
        sources: []string = TableCells(line)
        row: []Cell = make([]Cell, columns, context.temp_allocator)
        for i in 0 ..< columns {
            row[i] = CellParse(sources[i] if i < len(sources) else "")
            widths[i] = max(widths[i], widgets.TextCells(string(row[i].text[:])), 1)
        }
        append(&table, row)
    }
    // too wide: the widest column gives up a cell at a time
    for {
        total: int = 3 * columns + 1
        widest: int
        for i in 0 ..< columns {
            total += widths[i]
            if widths[i] > widths[widest] {
                widest = i
            }
        }
        if total <= width {
            break
        }
        if widths[widest] <= TABLE_NARROW {
            return
        }
        widths[widest] -= 1
    }

    out: [dynamic]string = make([dynamic]string, context.temp_allocator)
    rule :: proc(widths: []int, left, middle, last: string) -> string {
        b: strings.Builder = strings.builder_make(context.temp_allocator)
        strings.write_string(&b, "[dim]")
        strings.write_string(&b, left)
        for w, i in widths {
            for _ in 0 ..< w + 2 {
                strings.write_string(&b, "─")
            }
            strings.write_string(&b, last if i == len(widths) - 1 else middle)
        }
        strings.write_string(&b, "[/]")
        return strings.to_string(b)
    }
    append(&out, rule(widths[:columns], "┌", "┬", "┐"))
    for row, number in table {
        wrapped: [TABLE_COLUMNS_MAX][][2]int
        height: int = 1
        for i in 0 ..< columns {
            wrapped[i] = CellWrap(string(row[i].text[:]), widths[i])
            height = max(height, len(wrapped[i]))
        }
        for k in 0 ..< height {
            b: strings.Builder = strings.builder_make(context.temp_allocator)
            strings.write_string(&b, "[dim]│[/]")
            for i in 0 ..< columns {
                part: [2]int = wrapped[i][k] if k < len(wrapped[i]) else {}
                room: int = widths[i] - widgets.TextCells(string(row[i].text[part.x:part.y]))
                before: int = room if right[i] else room / 2 if center[i] || number == 0 else 0
                fmt.sbprintf(&b, " %*s", before, "")
                for at := part.x; at < part.y; {
                    end: int = at + 1
                    for end < part.y && row[i].style[end] == row[i].style[at] {
                        end += 1
                    }
                    text: string = MarkupEscape(string(row[i].text[at:end]))
                    switch {
                    case row[i].style[at] == .CODE:
                        fmt.sbprintf(&b, "[%s]%s[/]", CODE_COLOR, text)
                    case row[i].style[at] == .BOLD || number == 0:
                        fmt.sbprintf(&b, "[b]%s[/]", text)
                    case:
                        strings.write_string(&b, text)
                    }
                    at = end
                }
                fmt.sbprintf(&b, "%*s [dim]│[/]", room - before, "")
            }
            append(&out, strings.to_string(b))
        }
        if number < len(table) - 1 {
            append(&out, rule(widths[:columns], "├", "┼", "┤"))
        }
    }
    append(&out, rule(widths[:columns], "└", "┴", "┘"))
    return out[:], true
}

@(test)
TableTest :: proc(t: ^testing.T) {
    testing.expect_value(t, len(TableCells("| a | b \\| c |")), 2)
    testing.expect_value(t, TableCells("| a | b \\| c |")[1], "b | c")
    testing.expect(t, TableDelimiter("|:--|--:|", "| a | b |"))
    testing.expect(t, !TableDelimiter("| 1 | 2 |", "| a | b |"))

    rows: []string = {"| Name | Qty |", "|---|--:|", "| `fig` | 3 |"}
    lines, ok := TableLines(rows, 40)
    testing.expect(t, ok)
    testing.expect_value(t, len(lines), 5)
    testing.expect_value(t, lines[0], "[dim]┌──────┬─────┐[/]")
    testing.expect_value(t, lines[1], "[dim]│[/] [b]Name[/] [dim]│[/] [b]Qty[/] [dim]│[/]")
    testing.expect_value(t, lines[3], "[dim]│[/] [#b1b9f9]fig[/]  [dim]│[/]   3 [dim]│[/]")
    testing.expect_value(t, lines[4], "[dim]└──────┴─────┘[/]")

    // narrow: the long cell is wrapped at its spaces, and every line fits
    lines, ok = TableLines({"| a | what it does |", "|-|-|", "| x | reads the whole file again |"}, 24)
    testing.expect(t, ok)
    testing.expect(t, len(lines) > 5)
    glyphs: [256]widgets.Glyph
    for line in lines {
        testing.expectf(t, widgets.MarkupWidth(glyphs[:], line) <= 24, "%s", line)
    }
    // an emoji of several code points (a family of three, two flags) is one character two cells wide: never cut, measured as drawn
    family: string = "\U0001F468\u200d\U0001F469\u200d\U0001F467"
    testing.expect_value(t, len(CellWrap(family, 2)), 1)
    parts: [][2]int = CellWrap("\U0001F1E9\U0001F1EA\U0001F1EB\U0001F1EE", 2)
    testing.expect_value(t, len(parts), 2)
    testing.expect_value(t, parts[0], [2]int{0, 8})
    _, ok = TableLines(rows, 8)
    testing.expect(t, !ok)                               // no room at all: kept as written
    _, ok = TableLines({"| a |", "| b |"}, 40)
    testing.expect(t, !ok)                               // no delimiter, no table
}
