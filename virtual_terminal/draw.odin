package vt

import "core:strings"
import "core:testing"
import tui "../terminal_ui"

// Draws the screen of an emulator (or a view into its history) into the back buffer of a `Tui`, inside `area`: what a multiplexer does for every pane.
// Characters of several code points and hyperlinks go through the tables of the `Tui` (`TuiConfig.clusters`, `TuiConfig.links`); without them only the first
// code point is drawn and nothing is linked. The cursor of the emulator becomes the cursor of the `Tui` when it is shown (`show_cursor`), the program
// does not hide it (DECTCEM) and the view is the live screen.
//
// `back` lines up the history: 0 is the screen, 3 is the screen scrolled back by three lines (not for the alternate screen, which has no history).
VtDraw :: proc(v: ^Vt, t: ^tui.Tui, area: tui.Rect, back: int = 0, show_cursor: bool = true) {
    columns: int = min(area.width, v.columns)
    lines: int = min(area.height, v.rows)
    if columns <= 0 || lines <= 0 {
        return
    }
    scrolled: int = 0 if v.in_alt else clamp(back, 0, v.history_count)
    first: int = v.history_count - scrolled                // the number of the line at the top, history lines first and then the screen
    for y in 0 ..< lines {
        number: int = first + y
        row: []tui.Cell
        switch {
        case v.in_alt || scrolled == 0:
            row = VtRow(v, y)
        case number < v.history_count:
            row = VtHistoryRow(v, number)
        case number - v.history_count < v.rows:
            row = VtRow(v, number - v.history_count)
        case:
            continue
        }
        VtDrawRow(v, t, row[:columns], area.x, area.y + y)
    }
    if show_cursor && scrolled == 0 && .CURSOR_VISIBLE in v.modes && v.cursor.x < columns && v.cursor.y < lines {
        tui.TuiCursor(t, area.x + v.cursor.x, area.y + v.cursor.y, true)
    }
}

// One row of cells of this emulator (of the screen, the history or a copy of them) at (x, y). The columns from `first` up to `end` take the style `marked`.
VtDrawRow :: proc(v: ^Vt, t: ^tui.Tui, row: []tui.Cell, at_x: int, at_y: int, first: int = 0, end: int = 0, marked: ^tui.Style = nil) {
    text: [tui.CLUSTER_RUNES * 4]byte
    x: int = 0
    for x < len(row) {
        cell: tui.Cell = row[x]
        if marked != nil && x >= first && x < end {
            cell.style = marked^
        }
        switch {
        case cell.part == .TAIL:
            x += 1                                       // drawn with its head
            continue
        case cell.part == .HEAD && x + 1 >= len(row):
            tui.TuiPut(t, at_x + x, at_y, ' ', cell.style)   // the area cuts it in two
        case cell.cluster != 0:
            tui.TuiPutCluster(t, at_x + x, at_y, VtCellText(v, cell, text[:]), cell.style)
        case:
            tui.TuiPut(t, at_x + x, at_y, cell.character if cell.character != 0 else ' ', cell.style)
        }
        x += 2 if cell.part == .HEAD else 1
    }
    DrawLinks(v, t, row, at_x, at_y)
}

// The runs of cells with the same link become links of the `Tui`.
@(private)
DrawLinks :: proc(v: ^Vt, t: ^tui.Tui, row: []tui.Cell, x: int, y: int) {
    start: int
    for start < len(row) {
        link: u16 = LinkIndex(row[start])
        end: int = start + 1
        for end < len(row) && LinkIndex(row[end]) == link {
            end += 1
        }
        if link != 0 {
            tui.TuiLinkRect(t, {x + start, y, end - start, 1}, VtLinkOf(v, row[start]))
        }
        start = end
    }
}

@(test)
DrawTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    clusters: [16]tui.Cluster
    links: [4]tui.Link
    testing.expect(t, VtInit(&s.v, {columns = 20, rows = 5, cells = s.cells[:], history = s.history[:], replies = s.replies[:], clusters = clusters[:], links = links[:]}))
    v: ^Vt = &s.v

    memory: tui.MemoryBackend
    tui.MemoryBackendInit(&memory, 30, 8)
    cells: [2 * 30 * 8]tui.Cell
    output: [4096]byte
    events: [16]tui.Event
    paste: [64]byte
    tui_clusters: [16]tui.Cluster
    tui_links: [4]tui.Link
    screen: tui.Tui
    _, ok := tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&memory), options = tui.OPTIONS_DEFAULT, cells = cells[:], output = output[:], events = events[:], paste = paste[:], clusters = tui_clusters[:], links = tui_links[:]})
    testing.expect(t, ok)
    defer tui.TuiClose(&screen)
    defer tui.MemoryBackendDestroy(&memory)

    W(v, "plain \x1b[1mbold\x1b[m\r\né \U0001F1E9\U0001F1EA \x1b]8;;http://x/y\x1b\\go\x1b]8;;\x1b\\\r\n世界")
    tui.TuiClear(&screen)
    VtDraw(v, &screen, {2, 1, 18, 4})
    buffer: [64]byte
    testing.expect_value(t, strings.trim_right(tui.TuiRowText(&screen, 1, buffer[:]), " "), "  plain bold")
    testing.expect_value(t, tui.TuiClusterAt(&screen, 2, 2, buffer[:]), "é")
    testing.expect_value(t, tui.TuiClusterAt(&screen, 4, 2, buffer[:]), "\U0001F1E9\U0001F1EA")
    testing.expect_value(t, tui.TuiLinkOf(&screen, tui.TuiCellAt(&screen, 7, 2)), "http://x/y")
    testing.expect_value(t, tui.TuiLinkOf(&screen, tui.TuiCellAt(&screen, 6, 2)), "")
    testing.expect(t, .BOLD in tui.TuiCellAt(&screen, 8, 1).style.attrs)
    testing.expect_value(t, tui.TuiCellAt(&screen, 2, 3).part, tui.CellPart.HEAD)
    testing.expect_value(t, screen.cursor_x, 2 + v.cursor.x)
    testing.expect_value(t, screen.cursor_y, 1 + v.cursor.y)

    // an area narrower than the emulator cuts a wide character: a blank takes its place
    tui.TuiClear(&screen)
    VtDraw(v, &screen, {0, 0, 1, 5})
    testing.expect_value(t, tui.TuiCellAt(&screen, 0, 3).part, tui.CellPart.NARROW)

    // history: scrolled back by two lines shows the lines that scrolled off
    W(v, "\r\none\r\ntwo\r\nthree\r\nfour")
    testing.expect(t, v.history_count >= 2)
    tui.TuiClear(&screen)
    VtDraw(v, &screen, {0, 0, 20, 5}, 2)
    top: string = tui.TuiRowText(&screen, 0, buffer[:])
    testing.expect_value(t, strings.trim_right(top, " "), VtHistoryText(v, v.history_count - 2))
}
