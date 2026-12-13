package vt

import "core:testing"
import tui "../terminal_ui"

// A resize with scratch memory, as `screen_resize` of tmux 3.6 does it. First the height: a shorter screen loses the lines under the cursor (whatever they
// hold), then its top lines go to the history; a taller one takes back what scrolled off (not what `clear` pushed away) and is blank below. Then, for another
// width, the lines that wrapped are joined and cut again, the history together with the screen, and the screen is the last rows of all of them (blank lines
// count too, so a narrower screen can push its top line into the history). The cursor keeps its character; past the text of its line it goes to the end. A line wrapped when the program printed past the last column: the last cell of such
// a row carries `WRAP_BIT` in its `link` field (link indexes never come near it), so the flag travels with the cells through scrolling and the
// history. The alternate screen is not reflowed (a program that uses it redraws on the resize).
//
// Blanks that an erase left in a color are not text: they never wrap. They stay on a line that stays one row, cut at its new width (as tmux shows them), and
// a color that went up to the right edge goes up to the new one, so a pane made narrower and wide again looks as before (tmux keeps the cells it cut).
//
// It needs room to read the old lines while the new ones are written into the same history buffer: `VtResize` takes a scratch slice of
// `VtReflowScratch` cells; without it (or too small) the old behavior stays: nothing is joined, a different width drops the history.

WRAP_BIT :: u16(0x8000)

// The index of the link a cell holds (without the wrap flag).
@(private)
LinkIndex :: proc(cell: tui.Cell) -> u16 {
    return cell.link &~ WRAP_BIT
}

// Did the line of this row go on in the next one because the program printed past the last column?
VtRowWrapped :: proc(row: []tui.Cell) -> bool {
    return len(row) > 0 && row[len(row) - 1].link & WRAP_BIT != 0
}

// A cell an erase left in a color.
@(private)
Painted :: proc(cell: tui.Cell) -> bool {
    return cell.character == 0 && cell.part == .NARROW && cell.style.bg != tui.COLOR_DEFAULT
}

// Cells of scratch memory a reflow needs now (the history and the screen, as they are).
VtReflowScratch :: proc(v: ^Vt) -> int {
    return (v.history_count + v.rows) * v.columns
}

@(private)
Reflow :: struct {
    old: []tui.Cell,                                     // the old lines, history first
    columns: int,                                        // their width
    old_rows: int,
    blank_rows: int,                                     // empty lines under them: the screen got taller
    cursor_row: int,
    cursor_col: int,
    cursor_beyond: bool,                                 // it is past the text of its line, which was cut anew: it goes to the line's end
    scrolled: int,                                       // `history_pullable` before the lines are cut anew
    scrolled_now: int,                                   // and after: lines split or joined above that mark move it (tmux's rule)

    new_main: []tui.Cell,
    history: []tui.Cell,
    nc: int,                                             // the new width
    rows: int,
    history_capacity: int,
    write: bool,                                         // second pass: the rows are written
    screen_start: int,                                   // the number of the first row that is on the screen
    history_start: int,                                  // the first row that is kept in the history

    count: int,                                          // rows made so far
    k: int,                                              // the row being made
    filled: int,
    dst: []tui.Cell,
    skip_tail: bool,
    cursor_k: int,
    cursor_x: int,
}

@(private)
OldRow :: proc(r: ^Reflow, index: int) -> []tui.Cell {
    return r.old[index * r.columns:(index + 1) * r.columns]
}

@(private)
RowWrapped :: proc(r: ^Reflow, index: int) -> bool {
    return OldRow(r, index)[r.columns - 1].link & WRAP_BIT != 0
}

// How many cells of an old row belong to its line: all of a wrapped row (minus the blank left where a wide character did not fit), else up to the last
// thing written, but at least up to the cursor.
@(private)
RowUsable :: proc(r: ^Reflow, index: int) -> int {
    row: []tui.Cell = OldRow(r, index)
    n: int = r.columns
    if RowWrapped(r, index) {
        wide_next: bool = index + 1 < r.old_rows && OldRow(r, index + 1)[0].part == .HEAD
        if wide_next && row[n - 1].character == 0 && row[n - 1].part == .NARROW {
            n -= 1
        }
    } else {
        for n > 0 && row[n - 1].character == 0 && row[n - 1].part == .NARROW {
            n -= 1
        }
    }
    if index == r.cursor_row && !r.cursor_beyond {
        n = max(n, min(r.cursor_col + 1, r.columns))
    }
    return n
}

@(private)
ReflowBegin :: proc(r: ^Reflow) {
    r.k = r.count
    r.count += 1
    r.filled = 0
    r.dst = nil
    if !r.write {
        return
    }
    switch {
    case r.k >= r.screen_start:
        r.dst = r.new_main[(r.k - r.screen_start) * r.nc:(r.k - r.screen_start + 1) * r.nc]
    case r.k >= r.history_start:
        r.dst = r.history[(r.k - r.history_start) * r.nc:(r.k - r.history_start + 1) * r.nc]
    }
    for &cell in r.dst {
        cell = BLANK
    }
}

@(private)
ReflowPut :: proc(r: ^Reflow, cell: tui.Cell, is_cursor: bool) {
    c: tui.Cell = cell
    c.link = LinkIndex(cell)
    if r.skip_tail {
        r.skip_tail = false
        if c.part == .TAIL {
            if is_cursor {
                r.cursor_k, r.cursor_x = r.k, max(r.filled - 1, 0)
            }
            return
        }
    }
    switch {
    case c.part == .HEAD && r.nc == 1:
        c = {character = ' ', style = c.style, link = c.link}      // it cannot fit at all
        r.skip_tail = true
    case c.part == .HEAD && r.filled == r.nc - 1:
        if r.dst != nil {
            r.dst[r.filled] = {style = c.style}                    // the half that does not fit stays blank, the character wraps
        }
        r.filled = r.nc
    }
    if r.filled == r.nc {
        if r.dst != nil {
            r.dst[r.nc - 1].link |= WRAP_BIT
        }
        ReflowBegin(r)
    }
    if r.dst != nil {
        r.dst[r.filled] = c
    }
    if is_cursor {
        r.cursor_k, r.cursor_x = r.k, r.filled
    }
    r.filled += 1
}

// The colored blanks behind the text of an old row, put behind it in the row being made.
@(private)
ReflowPaint :: proc(r: ^Reflow, index: int) {
    if r.dst == nil {
        return
    }
    row: []tui.Cell = OldRow(r, index)
    for x in r.filled ..< r.nc {
        cell: tui.Cell = row[min(x, r.columns - 1)]
        if Painted(cell) {
            r.dst[x] = cell
        }
    }
}

// Makes all the rows of the new size (`write` false: only counts them).
@(private)
ReflowPass :: proc(r: ^Reflow) {
    r.count, r.k, r.filled, r.dst, r.skip_tail = 0, 0, 0, nil, false
    r.scrolled_now = r.scrolled
    start: int
    for start < r.old_rows {
        end: int = start
        for end < r.old_rows - 1 && RowWrapped(r, end) {
            end += 1
        }
        ReflowBegin(r)
        first: int = r.k
        for index in start ..= end {
            row: []tui.Cell = OldRow(r, index)
            for x in 0 ..< RowUsable(r, index) {
                ReflowPut(r, row[x], index == r.cursor_row && x == r.cursor_col)
            }
        }
        if r.cursor_beyond && r.cursor_row >= start && r.cursor_row <= end {
            r.cursor_k, r.cursor_x = r.k, r.filled
        }
        if start == end && r.k == first {
            ReflowPaint(r, start)
        }
        more: int = (r.count - first) - (end - start + 1)
        switch {
        case more > 0 && start <= r.scrolled_now:
            r.scrolled_now += more
        case more < 0 && r.scrolled_now > first - more:
            r.scrolled_now += more
        case more < 0 && r.scrolled_now > first:
            r.scrolled_now = first
        }
        start = end + 1
    }
    for _ in 0 ..< r.blank_rows {
        ReflowBegin(r)
    }
}

// The main screen and the history at a new size; `scratch` holds the old lines (VtReflowScratch cells). `cursor` is the cursor of the main screen: it ends on the same character.
@(private)
DoReflow :: proc(v: ^Vt, columns: int, rows: int, new_main: []tui.Cell, scratch: []tui.Cell, cursor: ^Cursor) {
    oc: int = v.columns
    history: int = v.history_count
    // the height: lines under the cursor are given up first, and only what scrolled off comes back
    deleted: int = clamp(v.rows - rows, 0, v.rows - 1 - cursor.y)
    pushed: int = max(v.rows - rows - deleted, 0)
    pulled: int = clamp(rows - v.rows, 0, min(v.history_pullable, history))
    for line in 0 ..< history {
        copy(scratch[line * oc:(line + 1) * oc], VtHistoryRow(v, line))
    }
    kept: int = v.rows - deleted
    copy(scratch[history * oc:(history + kept) * oc], v.main[:kept * oc])
    r: Reflow = {
        old = scratch[:(history + kept) * oc],
        columns = oc,
        old_rows = history + kept,
        blank_rows = max(rows - v.rows - pulled, 0),
        cursor_row = history + cursor.y,
        cursor_col = cursor.x,
        scrolled = max(v.history_pullable + pushed - pulled, 0),
        new_main = new_main,
        history = v.history,
        nc = columns,
        rows = rows,
        history_capacity = len(v.history) / columns,
    }
    if columns != oc {
        // after a line that filled its row the cursor waits past the last column: that is the end of the text, wherever it is cut now
        r.cursor_beyond = cursor.pending_wrap || cursor.x >= RowUsable(&Reflow{old = r.old, columns = oc, cursor_row = -1}, r.cursor_row)
    }
    ReflowPass(&r)
    total: int = r.count
    r.screen_start = max(total - rows, 0)
    r.history_start = max(r.screen_start - r.history_capacity, 0)
    r.write = true
    ReflowPass(&r)
    for &cell in new_main[min(total - r.screen_start, rows) * columns:] {
        cell = BLANK
    }
    v.history_head = 0
    v.history_count = r.screen_start - r.history_start
    v.history_columns = columns
    v.history_pullable = clamp(r.scrolled_now, 0, v.history_count)
    // a cursor that went into the history is at the top left; one behind a full line wraps with the next character
    if r.cursor_k < r.screen_start {
        cursor^ = {style = cursor.style}
        return
    }
    cursor.pending_wrap = r.cursor_x >= columns || (columns == oc && cursor.pending_wrap)
    cursor.x = min(r.cursor_x, columns - 1)
    cursor.y = r.cursor_k - r.screen_start
}

@(private = "file")
Fill :: proc(v: ^Vt, text: string) {
    VtWrite(v, transmute([]byte)text)
}

@(test)
ReflowTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    testing.expect(t, VtInit(&s.v, {columns = 10, rows = 4, cells = s.cells[:], history = s.history[:], replies = s.replies[:]}))
    v: ^Vt = &s.v
    // 10 columns: a line of 25 characters wraps over three rows
    Fill(v, "abcdefghijklmnopqrstuvwxy\r\nshort")
    testing.expect_value(t, VtRowText(v, 0), "abcdefghij")
    testing.expect_value(t, VtRowText(v, 2), "uvwxy")
    big: [2 * 20 * 4 + 400]tui.Cell
    scratch: [(10 + 4) * 10 + 400]tui.Cell
    testing.expect(t, VtResize(v, 20, 4, big[:], scratch[:]))
    testing.expect_value(t, VtRowText(v, 0), "abcdefghijklmnopqrst")
    testing.expect_value(t, VtRowText(v, 1), "uvwxy")
    testing.expect_value(t, VtRowText(v, 2), "short")
    testing.expect_value(t, v.cursor.y, 2)
    testing.expect_value(t, v.cursor.x, 5)
    // and back: it wraps again, the cursor stays after "short"; the blank row under it counts as a line (tmux), so the first row goes to the history
    big2: [2 * 10 * 4]tui.Cell
    testing.expect(t, VtResize(v, 10, 4, big2[:], scratch[:]))
    testing.expect_value(t, VtHistoryText(v, 0), "abcdefghij")
    testing.expect_value(t, VtRowText(v, 0), "klmnopqrst")
    testing.expect_value(t, VtRowText(v, 1), "uvwxy")
    testing.expect_value(t, VtRowText(v, 2), "short")
    testing.expect_value(t, v.cursor.y, 2)
    testing.expect_value(t, v.cursor.x, 5)
    // a line that ends exactly at the width does not join the next one
    VtReset(v)
    Fill(v, "0123456789\r\nnext")
    testing.expect(t, VtResize(v, 20, 4, big[:], scratch[:]))
    testing.expect_value(t, VtRowText(v, 0), "0123456789")
    testing.expect_value(t, VtRowText(v, 1), "next")
}

@(test)
ReflowHeightTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    testing.expect(t, VtInit(&s.v, {columns = 10, rows = 4, cells = s.cells[:], history = s.history[:], replies = s.replies[:]}))
    v: ^Vt = &s.v
    scratch: [(10 + 4) * 10 + 400]tui.Cell
    big: [2 * 10 * 8]tui.Cell
    small: [2 * 10 * 2]tui.Cell
    // two lines scrolled off: a taller screen takes them back, the lines are not blank rows below
    Fill(v, "1\r\n2\r\n3\r\n4\r\n5\r\n6")
    testing.expect_value(t, VtHistoryCount(v), 2)
    testing.expect(t, VtResize(v, 10, 6, big[:], scratch[:]))
    testing.expect_value(t, VtHistoryCount(v), 0)
    testing.expect_value(t, VtRowText(v, 0), "1")
    testing.expect_value(t, v.cursor.y, 5)
    // what a clear sent away does not come back
    Fill(v, "\x1b[2J\x1b[H")
    testing.expect(t, VtResize(v, 10, 8, big[:], scratch[:]))
    testing.expect_value(t, VtRowText(v, 0), "")
    // a shorter screen gives up the lines under the cursor before the ones above it
    VtReset(v)
    Fill(v, "a\r\nb\r\nc\x1b[1;1H")
    testing.expect(t, VtResize(v, 10, 2, small[:], scratch[:]))
    testing.expect_value(t, VtHistoryCount(v), 0)
    testing.expect_value(t, VtRowText(v, 0), "a")
    testing.expect_value(t, VtRowText(v, 1), "b")
}

@(test)
ReflowEraseTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    testing.expect(t, VtInit(&s.v, {columns = 10, rows = 4, cells = s.cells[:], history = s.history[:], replies = s.replies[:]}))
    v: ^Vt = &s.v
    scratch: [(10 + 4) * 10 + 400]tui.Cell
    big: [2 * 20 * 4]tui.Cell
    // the line above an erased line is a line of its own (tmux's grid_clear_lines): it does not join what is written there later
    Fill(v, "0123456789abc\x1b[2Kxy")
    testing.expect(t, VtResize(v, 20, 4, big[:], scratch[:]))
    testing.expect_value(t, VtRowText(v, 0), "0123456789")
    testing.expect_value(t, VtRowText(v, 1), "   xy")
    // a cursor behind a filled row is at the end of the text after a new width
    VtReset(v)
    Fill(v, "01234567890123456789")
    testing.expect_value(t, v.cursor.pending_wrap, true)
    big2: [2 * 30 * 4]tui.Cell
    testing.expect(t, VtResize(v, 30, 4, big2[:], scratch[:]))
    testing.expect_value(t, v.cursor.x, 20)
}

@(test)
ReflowHistoryTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    testing.expect(t, VtInit(&s.v, {columns = 10, rows = 3, cells = s.cells[:], history = s.history[:], replies = s.replies[:]}))
    v: ^Vt = &s.v
    Fill(v, "one\r\ntwo\r\nabcdefghijklmno\r\nfour\r\nfive")       // the first lines scrolled into the history
    testing.expect(t, VtHistoryCount(v) > 0)
    big: [2 * 20 * 3 + 100]tui.Cell
    scratch: [(20 + 3) * 10 + 400]tui.Cell
    testing.expect(t, VtResize(v, 20, 3, big[:], scratch[:]))
    // the wrapped line was cut by the scroll between two of its rows: joined now, whatever was in the history comes back
    texts: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for line in 0 ..< VtHistoryCount(v) {
        append(&texts, VtHistoryText(v, line))
    }
    for y in 0 ..< 3 {
        append(&texts, VtRowText(v, y))
    }
    joined: bool
    for text in texts {
        joined ||= text == "abcdefghijklmno"
    }
    testing.expect(t, joined)
    testing.expect_value(t, VtRowText(v, 2), "five")
    testing.expect_value(t, v.cursor.y, 2)
    testing.expect_value(t, v.cursor.x, 4)
    // taller: the history comes back onto the screen
    big2: [2 * 20 * 8]tui.Cell
    testing.expect(t, VtResize(v, 20, 8, big2[:], scratch[:]))
    testing.expect_value(t, VtHistoryCount(v), 0)
    testing.expect_value(t, VtRowText(v, 0), "one")
    testing.expect_value(t, VtRowText(v, 1), "two")
    testing.expect_value(t, VtRowText(v, 2), "abcdefghijklmno")
    testing.expect_value(t, VtRowText(v, 4), "five")
}

@(test)
ReflowPaintedTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    testing.expect(t, VtInit(&s.v, {columns = 20, rows = 4, cells = s.cells[:], history = s.history[:], replies = s.replies[:]}))
    v: ^Vt = &s.v
    // a green erase to the end, a green line of its own, and below the cursor a blue one
    Fill(v, "abc\x1b[42m\x1b[K\r\n\x1b[K\r\n\x1b[0mx\r\n\x1b[44m\x1b[K\x1b[0m\x1b[3;2H")

    Expect :: proc(t: ^testing.T, v: ^Vt, columns: int, loc := #caller_location) {
        testing.expect_value(t, VtHistoryCount(v), 0, loc = loc)
        testing.expect_value(t, VtRowText(v, 0), "abc", loc = loc)
        testing.expect_value(t, VtRowText(v, 2), "x", loc = loc)
        testing.expect_value(t, VtCell(v, 2, 0).style.bg, tui.COLOR_DEFAULT, loc = loc)
        for x in ([]int{3, columns - 1}) {
            testing.expect_value(t, VtCell(v, x, 0).style.bg, tui.COLOR_GREEN, loc = loc)
        }
        testing.expect_value(t, VtCell(v, columns - 1, 1).style.bg, tui.COLOR_GREEN, loc = loc)
        testing.expect_value(t, VtCell(v, columns - 1, 3).style.bg, tui.COLOR_BLUE, loc = loc)
    }
    scratch: [800]tui.Cell
    narrow: [2 * 10 * 4]tui.Cell
    testing.expect(t, VtResize(v, 10, 4, narrow[:], scratch[:]))
    Expect(t, v, 10)
    wide: [2 * 30 * 4]tui.Cell
    testing.expect(t, VtResize(v, 30, 4, wide[:], scratch[:]))
    Expect(t, v, 30)
}

@(test)
ReflowWideTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    testing.expect(t, VtInit(&s.v, {columns = 10, rows = 4, cells = s.cells[:], history = s.history[:], replies = s.replies[:]}))
    v: ^Vt = &s.v
    Fill(v, "世界世界世界")                                       // 12 cells: wraps at 10 (five wide characters)
    big: [2 * 7 * 4]tui.Cell
    scratch: [(10 + 4) * 10 + 400]tui.Cell
    testing.expect(t, VtResize(v, 7, 4, big[:], scratch[:]))     // 7 columns: three characters (6 cells) and a blank
    testing.expect_value(t, VtRowText(v, 0), "世界世")
    testing.expect_value(t, VtRowText(v, 1), "界世界")
    testing.expect_value(t, VtCell(v, 0, 0).part, tui.CellPart.HEAD)
    testing.expect_value(t, VtCell(v, 1, 0).part, tui.CellPart.TAIL)
}

@(test)
ClipboardTest :: proc(t: ^testing.T) {
    s: ^ClusterVt = new(ClusterVt)
    defer free(s)
    testing.expect(t, VtInit(&s.v, {columns = 10, rows = 4, cells = s.cells[:], history = s.history[:], replies = s.replies[:]}))
    v: ^Vt = &s.v
    Fill(v, "\x1b]52;c;aGVsbG8gd29ybGQ=\x07")
    testing.expect_value(t, VtClipboard(v), "hello world")
    testing.expect_value(t, v.clipboard_version, 1)
    Fill(v, "\x1b]52;c;?\x07")                                   // a question is not answered: the clipboard is not read
    testing.expect_value(t, VtClipboard(v), "hello world")
    testing.expect_value(t, v.reply_length, 0)
    Fill(v, "\x1b]52;c;not base64!\x1b\\")
    testing.expect_value(t, VtClipboard(v), "hello world")
    Fill(v, "\x1b]52;;aGk\x1b\\")                                // no padding, an empty selection
    testing.expect_value(t, VtClipboard(v), "hi")
}
