package mux

import "base:runtime"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode"
import "core:unicode/utf8"
import tui "../terminal_ui"
import vt_lib "../virtual_terminal"

// Copy mode: a pane's history and screen as they were when it was entered, with a cursor, a selection and a search, after tmux's `window-copy.c`. The program
// goes on running underneath. The keys are bindings of the `copy-mode` (emacs) or `copy-mode-vi` table that run `send-keys -X <command>`; `CopyCommand` is that
// command. Lines are counted from the oldest line of the history.
//
// The same mode shows what a command printed (tmux's view mode, `CopyViewAdd`): its lines are that text and not the pane's, and it opens at the first.

COPY_SEARCH_MAX :: 128
VIEW_LINES_MAX :: 4000                                   // of a longer text the first lines are dropped

CopyMode :: struct {
    cells: []tui.Cell,                                   // `lines` rows of `columns`
    columns: int,
    lines: int,
    history: int,                                        // how many of the lines are history: the screen started there
    top: int,                                            // the first line shown
    x, y: int,                                           // the cursor
    want_x, want_length: int,                            // tmux's `lastcx` and `lastsx`: the column and length of the line last left up or down from before its end
    selecting: bool,
    line_selecting: bool,                                // whole lines (`V`)
    anchor_x, anchor_y: int,
    exit_at_bottom: bool,                                // `copy-mode -e`: scrolling down past the end leaves
    view: bool,                                          // the lines are what commands printed
    vt: ^vt_lib.Vt,                                      // whose table the cells' clusters are in, nil: none
    search: [COPY_SEARCH_MAX]byte,
    search_length: int,
    search_backward: bool,
    marked: bool,                                        // the matches of the search are highlighted
    found: int,                                          // how many matches the last search found in all lines
    went_backward: bool,                                 // the way the last search really went (`search-reverse` goes against `search_backward`)
    jump: CopyJump,                                      // the last jump (`f` `F` `t` `T`), for `;` and `,`
    jump_to: rune,
    mark_x, mark_y: int,                                 // `X`; where the mode was entered until then
    show_mark: bool,
    rectangle: bool,                                     // the selection is a rectangle
    hide_position: bool,
    repeat: int,                                         // `send-keys -N` alone: how often the next command runs, 0: once
}

// To a character: on it, or (`TO`) just before it.
CopyJump :: enum u8 {
    NONE,
    FORWARD,
    BACKWARD,
    TO_FORWARD,
    TO_BACKWARD,
}

// Takes the pane into copy mode (it stays as it is when it already is in it).
CopyModeEnter :: proc(p: ^Pane, exit_at_bottom: bool) {
    if p.copy != nil {
        return
    }
    v: ^vt_lib.Vt = &p.vt
    m: ^CopyMode = new(CopyMode, p.allocator)
    m^ = {exit_at_bottom = exit_at_bottom}
    CopySnapshot(p, m)
    m.top = m.history
    m.x, m.y = clamp(v.cursor.x, 0, m.columns - 1), m.history + clamp(v.cursor.y, 0, v.rows - 1)
    m.mark_x, m.mark_y = m.x, m.y
    p.copy = m
}

// Takes the lines of the pane as they are now.
@(private)
CopySnapshot :: proc(p: ^Pane, m: ^CopyMode) {
    v: ^vt_lib.Vt = &p.vt
    if m.vt != nil {
        vt_lib.VtForgetCells(m.vt, m.cells)              // the copy taken before (a resize takes the lines again)
    }
    delete(m.cells, p.allocator)
    m.columns = v.columns
    m.vt = v
    m.history = 0 if v.in_alt else vt_lib.VtHistoryCount(v)
    m.lines = m.history + v.rows
    m.cells = make([]tui.Cell, m.lines * m.columns, p.allocator)
    for line in 0 ..< m.lines {
        row: []tui.Cell = vt_lib.VtHistoryRow(v, line) if line < m.history else vt_lib.VtRow(v, line - m.history)
        copy(CopyRow(m, line), row)
    }
    if !vt_lib.VtKeepCells(v, m.cells) {
        // every place is taken by other views of the pane: the copy shows plain characters rather than another cluster or link after a sweep
        for &cell in m.cells {
            cell.cluster, cell.link = 0, 0
        }
    }
}

CopyModeLeave :: proc(p: ^Pane) {
    if p.copy == nil {
        return
    }
    if p.copy.vt != nil {
        vt_lib.VtForgetCells(p.copy.vt, p.copy.cells)
    }
    delete(p.copy.cells, p.allocator)
    free(p.copy, p.allocator)
    p.copy = nil
}

// Shows a text over the pane, to read, search and copy from; `q` closes it. When such a text is open already the new one goes under it. A copy mode of the pane
// itself is left first.
CopyViewAdd :: proc(p: ^Pane, text: string) {
    if p.copy != nil && !p.copy.view {
        CopyModeLeave(p)
    }
    columns: int = p.copy.columns if p.copy != nil else p.vt.columns
    added: []tui.Cell = TextCells(text, columns)
    if p.copy == nil {
        p.copy = new(CopyMode, p.allocator)
        p.copy^ = {columns = columns, view = true}
    }
    m: ^CopyMode = p.copy
    count: int = min(m.lines + len(added) / columns, VIEW_LINES_MAX)
    cells: []tui.Cell = make([]tui.Cell, count * columns, p.allocator)
    new_cells: int = min(len(added), len(cells))
    old_cells: int = len(cells) - new_cells
    copy(cells[:old_cells], m.cells[len(m.cells) - old_cells:])
    copy(cells[old_cells:], added[len(added) - new_cells:])
    delete(m.cells, p.allocator)
    m.cells, m.lines = cells, count
    m.history = max(count - p.vt.rows, 0)
}

// The lines of a text as an emulator `columns` wide writes them: long ones wrap, wide characters take two cells. Temp memory.
@(private)
TextCells :: proc(text: string, columns: int) -> []tui.Cell {
    rows: int = 1
    length: int
    for b in transmute([]byte)text {
        if b == '\n' {
            rows += 1 + length / max(columns - 1, 1)     // a wide character that does not fit goes to the next line
            length = 0
        } else {
            length += 8 if b == '\t' else 1
        }
    }
    rows = min(rows + length / max(columns - 1, 1), VIEW_LINES_MAX)
    v: vt_lib.Vt
    cells: []tui.Cell = make([]tui.Cell, 2 * columns * rows, context.temp_allocator)
    if !vt_lib.VtInit(&v, {columns = columns, rows = rows, cells = cells}) {
        return nil
    }
    lines, _ := strings.replace_all(text, "\n", "\r\n", context.temp_allocator)
    vt_lib.VtWrite(&v, transmute([]byte)lines)
    return v.main[:(v.cursor.y + 1) * columns]
}

@(private)
CopyRow :: proc(m: ^CopyMode, line: int) -> []tui.Cell {
    return m.cells[line * m.columns:(line + 1) * m.columns]
}

@(private)
CopyWrapped :: proc(m: ^CopyMode, line: int) -> bool {
    return vt_lib.VtRowWrapped(CopyRow(m, line))
}

// How many columns of a line are text: the whole width when it goes on in the next one.
@(private)
LineLength :: proc(m: ^CopyMode, line: int) -> int {
    row: []tui.Cell = CopyRow(m, line)
    if CopyWrapped(m, line) {
        return len(row)
    }
    length: int = len(row)
    for length > 0 && row[length - 1].part != .TAIL && (row[length - 1].character == 0 || row[length - 1].character == ' ') {
        length -= 1
    }
    return length
}

@(private)
CursorLimit :: proc(m: ^CopyMode, line: int) -> int {
    return min(LineLength(m, line), m.columns - 1)
}

// Keeps the cursor inside the lines and the view around it.
@(private)
CopyFollow :: proc(m: ^CopyMode, rows: int) {
    m.y = clamp(m.y, 0, m.lines - 1)
    m.x = clamp(m.x, 0, m.columns - 1)
    if m.y < m.top {
        m.top = m.y
    }
    if m.y >= m.top + rows {
        m.top = m.y - rows + 1
    }
    m.top = clamp(m.top, 0, max(m.lines - rows, 0))
}

@(private)
CopyVertical :: proc(m: ^CopyMode, by: int) {
    if m.rectangle && m.selecting {
        m.y = clamp(m.y + by, 0, m.lines - 1)
        return                                           // a rectangle goes past the ends of lines
    }
    // as tmux: from the end of a line the column to go to is still the one of before, and where that was past its line the cursor sticks to the ends
    if length: int = CursorLimit(m, m.y); m.x != length {
        m.want_x, m.want_length = m.x, length
    }
    m.y = clamp(m.y + by, 0, m.lines - 1)
    m.x = m.want_x
    if end: int = CursorLimit(m, m.y); (m.x >= m.want_length && m.x != end) || m.x > end {
        m.x = end
    }
    if OnTail(m, m.x, m.y) {
        m.x -= 1
    }
}

// A movement along the text that left the view: it is scrolled there line by line as by up and down, which sets the column they keep.
@(private)
CopyAcquire :: proc(m: ^CopyMode, rows: int, from_x: int, from_y: int) {
    x, y := m.x, m.y
    if y >= m.top && y < m.top + rows {
        return
    }
    m.x, m.y = from_x, from_y
    for y < m.top && m.top > 0 {
        CopyScroll(m, rows, -1, false)
    }
    for y >= m.top + rows && m.top < m.lines - rows {
        CopyScroll(m, rows, 1, false)
    }
    m.x, m.y = x, y
}

// Moves the view, the cursor staying in the same row of it. A page that cannot be turned whole takes the cursor that far in the view instead (tmux's
// `window_copy_pageup1`); a scroll by a line at either end does nothing.
@(private)
CopyScroll :: proc(m: ^CopyMode, rows: int, by: int, page: bool) {
    row: int = m.y - m.top
    top: int = clamp(m.top + by, 0, max(m.lines - rows, 0))
    if page && top != m.top + by {
        row = clamp(row + by, 0, rows - 1)
    }
    m.top = top
    CopyVertical(m, top + row - m.y)
}

// ---- words ---------------------------------------------------------------------------------------------------------------------------------------------

// 0: blank (also the end of a line), 1: a separator, 2: part of a word
@(private)
CopyClass :: proc(m: ^CopyMode, x: int, y: int, separators: string) -> int {
    if x >= LineLength(m, y) {
        return 0
    }
    cell: tui.Cell = CopyRow(m, y)[x]
    if cell.part == .TAIL && x > 0 {
        cell = CopyRow(m, y)[x - 1]
    }
    switch {
    case cell.character == 0 || cell.character == ' ' || cell.character == '\t':
        return 0
    case strings.contains_rune(separators, cell.character):
        return 1
    }
    return 2
}

// The second cell of a wide character is no place for the cursor.
@(private)
OnTail :: proc(m: ^CopyMode, x: int, y: int) -> bool {
    return x >= 0 && x < m.columns && CopyRow(m, y)[x].part == .TAIL
}

@(private)
CopyForward :: proc(m: ^CopyMode, x: ^int, y: ^int) -> bool {
    last: int = LineLength(m, y^) - 1 if CopyWrapped(m, y^) else LineLength(m, y^)
    if x^ < min(last, m.columns - 1) {
        x^ += 1
        return !OnTail(m, x^, y^) || CopyForward(m, x, y)
    }
    if y^ + 1 >= m.lines {
        return false
    }
    y^, x^ = y^ + 1, 0
    return true
}

@(private)
CopyBackward :: proc(m: ^CopyMode, x: ^int, y: ^int) -> bool {
    if x^ > 0 {
        x^ -= 1
        return !OnTail(m, x^, y^) || CopyBackward(m, x, y)
    }
    if y^ == 0 {
        return false
    }
    y^ -= 1
    x^ = CursorLimit(m, y^)
    return true
}

// To the start of the next word (`separators` "" counts only blanks, as `next-space` does).
@(private)
NextWord :: proc(m: ^CopyMode, separators: string) {
    x, y := m.x, m.y
    class: int = CopyClass(m, x, y, separators)
    for class != 0 && CopyClass(m, x, y, separators) == class && CopyForward(m, &x, &y) {}
    for CopyClass(m, x, y, separators) == 0 && CopyForward(m, &x, &y) {}
    m.x, m.y = x, y
}

// To the end of the word: on its last character (vi), or after it (emacs).
@(private)
NextWordEnd :: proc(m: ^CopyMode, separators: string, vi: bool) {
    x, y := m.x, m.y
    if vi && !CopyForward(m, &x, &y) {
        return
    }
    for CopyClass(m, x, y, separators) == 0 && CopyForward(m, &x, &y) {}
    class: int = CopyClass(m, x, y, separators)
    for CopyClass(m, x, y, separators) == class && class != 0 {
        next_x, next_y := x, y
        if !CopyForward(m, &next_x, &next_y) || (vi && CopyClass(m, next_x, next_y, separators) != class) {
            break
        }
        x, y = next_x, next_y
    }
    m.x, m.y = x, y
}

@(private)
PreviousWord :: proc(m: ^CopyMode, separators: string) {
    x, y := m.x, m.y
    if !CopyBackward(m, &x, &y) {
        return
    }
    for CopyClass(m, x, y, separators) == 0 && CopyBackward(m, &x, &y) {}
    class: int = CopyClass(m, x, y, separators)
    for {
        before_x, before_y := x, y
        if !CopyBackward(m, &before_x, &before_y) || CopyClass(m, before_x, before_y, separators) != class {
            break
        }
        x, y = before_x, before_y
    }
    m.x, m.y = x, y
}

// ---- selection -----------------------------------------------------------------------------------------------------------------------------------------

// The selected cells: from (from_x, from_y) up to but not (to_x, to_y). emacs leaves out the character under the cursor, vi takes it.
@(private)
CopySelection :: proc(m: ^CopyMode, vi: bool) -> (from_x, from_y, to_x, to_y: int, ok: bool) {
    if !m.selecting {
        return
    }
    from_x, from_y, to_x, to_y = m.anchor_x, m.anchor_y, m.x, m.y
    if m.rectangle && !m.line_selecting {
        // the columns from the left one on, the same in every line (tmux: the one of the cursor is out in emacs when it is the right one)
        if from_x < to_x {
            to_x += 1 if vi else 0
        } else {
            from_x, to_x = to_x, from_x + 1
        }
        return from_x, min(from_y, to_y), to_x, max(from_y, to_y), true
    }
    if to_y < from_y || (to_y == from_y && to_x < from_x) {
        from_x, from_y, to_x, to_y = to_x, to_y, from_x, from_y
    }
    if m.line_selecting {
        return 0, from_y, m.columns, to_y, true
    }
    if vi {
        to_x += 1
        if to_x < m.columns && CopyRow(m, to_y)[to_x].part == .TAIL {
            to_x += 1
        }
    }
    return from_x, from_y, to_x, to_y, true
}

@(private)
CopyCell :: proc(out: ^strings.Builder, m: ^CopyMode, cell: tui.Cell) {
    if cell.cluster != 0 && m.vt != nil {
        text: [tui.CLUSTER_RUNES * 4]byte
        strings.write_string(out, vt_lib.VtCellText(m.vt, cell, text[:]))
        return
    }
    strings.write_rune(out, ' ' if cell.character == 0 else cell.character)
}

// The text between two places (temp memory): lines that wrapped are one line, blanks at the end of the others go.
@(private)
CopyText :: proc(m: ^CopyMode, from_x, from_y, to_x, to_y: int) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for y in from_y ..= to_y {
        row: []tui.Cell = CopyRow(m, y)
        first: int = from_x if y == from_y else 0
        end: int = min(to_x, LineLength(m, y)) if y == to_y else LineLength(m, y)
        for x in first ..< end {
            if row[x].part != .TAIL {
                CopyCell(&out, m, row[x])
            }
        }
        if y < to_y && !CopyWrapped(m, y) {
            strings.write_byte(&out, '\n')
        }
    }
    return strings.to_string(out)
}

// The text of a rectangle: the same columns of every line.
@(private)
CopyRectangle :: proc(m: ^CopyMode, from_x, from_y, to_x, to_y: int, vi: bool) -> string {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for y in from_y ..= to_y {
        length: int = LineLength(m, y)
        row: []tui.Cell = CopyRow(m, y)
        for x in min(from_x, length) ..< min(to_x, length) {
            if row[x].part != .TAIL {
                CopyCell(&out, m, row[x])
            }
        }
        if !CopyWrapped(m, y) || to_x < length {
            strings.write_byte(&out, '\n')
        }
    }
    text: string = strings.to_string(out)
    // the last newline stays in vi when the rectangle goes past the end of the last line
    if strings.has_suffix(text, "\n") && (!vi || to_x <= LineLength(m, to_y)) {
        text = text[:len(text) - 1]
    }
    return text
}

// ---- jumps, brackets and the word under the cursor -------------------------------------------------------------------------------------------------------

// One cell on or back in the line, which goes on over the places where it wrapped; false at its ends.
@(private)
CopyInLine :: proc(m: ^CopyMode, x: ^int, y: ^int, step: int) -> bool {
    next: int = x^ + step
    switch {
    case next >= 0 && next < m.columns:
        x^ = next
    case next >= m.columns && CopyWrapped(m, y^) && y^ + 1 < m.lines:
        x^, y^ = 0, y^ + 1
    case next < 0 && y^ > 0 && CopyWrapped(m, y^ - 1):
        x^, y^ = m.columns - 1, y^ - 1
    case:
        return false
    }
    return true
}

@(private)
CopyJumpTo :: proc(m: ^CopyMode, kind: CopyJump) {
    if kind == .NONE || m.jump_to == 0 {
        return
    }
    step: int = 1 if kind == .FORWARD || kind == .TO_FORWARD else -1
    short: bool = kind == .TO_FORWARD || kind == .TO_BACKWARD
    x, y := m.x, m.y
    // `t` looks past the character it is already before
    if short && !CopyInLine(m, &x, &y, step) {
        return
    }
    for CopyInLine(m, &x, &y, step) {
        cell: tui.Cell = CopyRow(m, y)[x]
        if cell.part != .TAIL && (' ' if cell.character == 0 else cell.character) == m.jump_to {
            if short {
                CopyInLine(m, &x, &y, -step)
            }
            m.x, m.y = x, y
            return
        }
    }
}

@(private)
CopyChar :: proc(m: ^CopyMode, x: int, y: int) -> rune {
    return CopyRow(m, y)[x].character if x < LineLength(m, y) else 0
}

BRACKETS_OPEN :: "{[("
BRACKETS_CLOSE :: "}])"

// To the other bracket of the one under the cursor (or, emacs: next to it; vi: further on in the line).
@(private)
CopyBracket :: proc(m: ^CopyMode, forward: bool, vi: bool) {
    x, y := m.x, m.y
    own: string = BRACKETS_OPEN if forward else BRACKETS_CLOSE
    other: string = BRACKETS_CLOSE if forward else BRACKETS_OPEN
    at: int = strings.index_rune(own, CopyChar(m, x, y))
    if at < 0 && forward && vi {
        // from a closing bracket vi goes back to the opening one
        if strings.index_rune(other, CopyChar(m, x, y)) >= 0 {
            CopyBracket(m, false, vi)
            return
        }
        for at < 0 && CopyInLine(m, &x, &y, 1) {
            if strings.index_rune(other, CopyChar(m, x, y)) >= 0 {
                m.x, m.y = x, y
                CopyBracket(m, false, vi)
                return
            }
            at = strings.index_rune(own, CopyChar(m, x, y))
        }
    }
    if at < 0 && !vi {
        step: int = 1 if forward else -1
        if x + step >= 0 && x + step < m.columns {
            x += step
            at = strings.index_rune(own, CopyChar(m, x, y))
        }
    }
    if at < 0 {
        return
    }
    wanted, found: rune = rune(other[at]), rune(own[at])
    depth: int = 1
    for depth > 0 {
        if !(CopyForward(m, &x, &y) if forward else CopyBackward(m, &x, &y)) {
            return
        }
        switch CopyChar(m, x, y) {
        case found:
            depth += 1
        case wanted:
            depth -= 1
        }
    }
    m.x, m.y = x, y
}

// The word the cursor is on, or the next one (temp memory): `*` and `#` search for it.
CopyCursorWord :: proc(m: ^CopyMode, separators: string) -> string {
    Part :: proc(m: ^CopyMode, x: int, y: int, separators: string) -> bool {
        r: rune = CopyChar(m, x, y)
        return r != 0 && r != ' ' && r != '\t' && !strings.contains_rune(separators, r)
    }
    x, y := m.x, m.y
    for Part(m, x, y, separators) {
        before_x, before_y := x, y
        if !CopyInLine(m, &before_x, &before_y, -1) || !Part(m, before_x, before_y, separators) {
            break
        }
        x, y = before_x, before_y
    }
    for !Part(m, x, y, separators) {
        if !CopyInLine(m, &x, &y, 1) {
            return ""
        }
    }
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    for Part(m, x, y, separators) {
        if CopyRow(m, y)[x].part != .TAIL {
            strings.write_rune(&out, CopyChar(m, x, y))
        }
        if !CopyInLine(m, &x, &y, 1) {
            break
        }
    }
    return strings.to_string(out)
}

// ---- search --------------------------------------------------------------------------------------------------------------------------------------------

// The column where `wanted` starts in a line, the first after `after` (`backward`: the last before it), -1 when it is not there.
@(private)
SearchLine :: proc(m: ^CopyMode, line: int, wanted: []rune, ignore_case: bool, after: int, backward: bool) -> int {
    runes, columns := LineRunes(m, line, ignore_case)
    found: int = -1
    for start in 0 ..= len(runes) - len(wanted) {
        if !RunesStartWith(runes[start:], wanted) {
            continue
        }
        if backward {
            if columns[start] >= after {
                break
            }
            found = columns[start]
        } else if columns[start] > after {
            return columns[start]
        }
    }
    return found
}

// The characters of a line and the column of each, as a search sees them (temp memory).
@(private)
LineRunes :: proc(m: ^CopyMode, line: int, ignore_case: bool) -> (runes: []rune, columns: []int) {
    row: []tui.Cell = CopyRow(m, line)
    all_runes: []rune = make([]rune, m.columns, context.temp_allocator)
    all_columns: []int = make([]int, m.columns, context.temp_allocator)
    count: int
    for x in 0 ..< LineLength(m, line) {
        if row[x].part == .TAIL {
            continue
        }
        r: rune = ' ' if row[x].character == 0 else row[x].character
        all_runes[count], all_columns[count] = unicode.to_lower(r) if ignore_case else r, x
        count += 1
    }
    return all_runes[:count], all_columns[:count]
}

@(private)
RunesStartWith :: proc(runes: []rune, wanted: []rune) -> bool {
    if len(runes) < len(wanted) {
        return false
    }
    for r, i in wanted {
        if runes[i] != r {
            return false
        }
    }
    return true
}

// The search string as runes; a string without capitals matches them too (temp memory).
@(private)
SearchWanted :: proc(m: ^CopyMode) -> (wanted: []rune, ignore_case: bool) {
    wanted = utf8.string_to_runes(string(m.search[:m.search_length]), context.temp_allocator)
    ignore_case = true
    for r in wanted {
        ignore_case = ignore_case && !unicode.is_upper(r)
    }
    return
}

// The column behind a match of `length` characters that starts at `column`.
@(private)
MatchEnd :: proc(m: ^CopyMode, line: int, column: int, length: int) -> int {
    row: []tui.Cell = CopyRow(m, line)
    x: int = column
    for _ in 0 ..< length {
        x += 2 if row[x].part == .HEAD else 1
    }
    return x
}

// Looks for the search string from the cursor on, round the end when `wrap` (`wrap-search`). A string without capitals matches them too.
@(private)
CopySearch :: proc(m: ^CopyMode, rows: int, backward: bool, wrap: bool, vi: bool) -> bool {
    wanted, ignore_case := SearchWanted(m)
    if len(wanted) == 0 {
        return false
    }
    m.went_backward = backward
    step: int = -1 if backward else 1
    line: int = m.y
    for i in 0 ..= m.lines {
        // as in tmux: forward emacs takes a match that starts at the cursor and leaves the cursor behind it, vi looks past the cursor and stays on the start
        after: int = m.x - (0 if vi || backward else 1) if i == 0 else (m.columns if backward else -1)
        if at := SearchLine(m, line, wanted, ignore_case, after, backward); at >= 0 {
            m.x, m.y = at, line
            if !vi && !backward {
                m.x = min(MatchEnd(m, line, at, len(wanted)), m.columns - 1)
            }
            // tmux's `window_copy_scroll_to`: a match out of sight is shown a quarter of the pane above the bottom, near either end of the text at that end
            if m.y < m.top || m.y >= m.top + rows {
                gap: int = rows / 4
                switch {
                case m.y < rows:
                    m.top = 0
                case m.y > m.lines - gap:
                    m.top = m.lines - rows
                case:
                    m.top = m.y + gap - rows
                }
            }
            return true
        }
        if !wrap && (line + step < 0 || line + step >= m.lines) {
            break
        }
        line = (line + step + m.lines) % m.lines
    }
    return false
}

// ---- commands ------------------------------------------------------------------------------------------------------------------------------------------

// `send-keys -X name [argument]` on a pane in copy mode. `copied` takes the text of the commands that copy. False when there is no such command (`message` of
// the context says so) or the search found nothing.
CopyCommand :: proc(c: ^CommandContext, p: ^Pane, name: string, argument: string) -> bool {
    m: ^CopyMode = p.copy
    rows: int = p.vt.rows
    options: ^Options = &c.window.options
    vi: bool
    if value, ok := OptionShow(options, "mode-keys"); ok {
        vi = value == "vi"
    }
    separators: string = OptionText(&c.session.options, "word-separators")
    page: int = rows - 2 if rows > 2 else 1
    // which commands take the highlight of the matches away (the `clear` of tmux's command table): moving does in emacs and not in vi, a search puts it back
    switch name {
    case "copy-pipe-no-clear", "copy-selection-no-clear", "pipe-no-clear", "toggle-position":
    case "bottom-line", "cursor-down", "cursor-left", "cursor-right", "cursor-up", "cursor-centre-vertical", "cursor-centre-horizontal", "end-of-line",
         "goto-line", "halfpage-down", "halfpage-up", "history-bottom", "history-top", "jump-again", "jump-backward", "jump-forward", "jump-reverse",
         "jump-to-backward", "jump-to-forward", "middle-line", "next-paragraph", "next-space", "next-space-end", "next-word", "next-word-end", "other-end",
         "page-down", "page-up", "previous-paragraph", "previous-space", "previous-word", "scroll-down", "scroll-up", "start-of-line", "top-line":
        m.marked = m.marked && vi
    case:
        m.marked = false
    }
    old_x, old_y := m.x, m.y
    switch name {
    case "cancel":
        CopyModeLeave(p)
        return true
    case "cursor-left":
        CopyBackward(m, &m.x, &m.y)
    case "cursor-right":
        if m.rectangle && m.selecting {
            m.x = min(m.x + 1, m.columns - 1)
        } else {
            CopyForward(m, &m.x, &m.y)
        }
    case "cursor-up":
        CopyVertical(m, -1)
    case "cursor-down":
        CopyVertical(m, 1)
    case "start-of-line":
        m.x = 0
    case "end-of-line":
        m.x = CursorLimit(m, m.y)
    case "back-to-indentation":
        m.x = 0
        for m.x < CursorLimit(m, m.y) && CopyClass(m, m.x, m.y, "") == 0 {
            m.x += 1
        }
    case "page-up", "halfpage-up":
        CopyScroll(m, rows, -(page if name == "page-up" else max(rows / 2, 1)), true)
    case "page-down", "halfpage-down":
        if m.exit_at_bottom && m.top >= m.lines - rows {
            CopyModeLeave(p)
            return true
        }
        CopyScroll(m, rows, page if name == "page-down" else max(rows / 2, 1), true)
    case "scroll-up":
        CopyScroll(m, rows, -1, false)
    case "scroll-down":
        if m.exit_at_bottom && m.top >= m.lines - rows {
            CopyModeLeave(p)
            return true
        }
        CopyScroll(m, rows, 1, false)
    case "history-top":
        m.x, m.y = 0, 0
    case "history-bottom":
        m.y = m.lines - 1
        m.x = CursorLimit(m, m.y)
    case "top-line":
        m.x, m.y = 0, m.top
    case "middle-line":
        m.x, m.y = 0, m.top + (rows - 1) / 2
    case "bottom-line":
        m.x, m.y = 0, m.top + rows - 1
    case "next-word":
        NextWord(m, separators)
    case "next-space":
        NextWord(m, "")
    case "next-word-end":
        NextWordEnd(m, separators, vi)
    case "next-space-end":
        NextWordEnd(m, "", vi)
    case "previous-word":
        PreviousWord(m, separators)
    case "previous-space":
        PreviousWord(m, "")
    case "previous-paragraph":
        for m.y > 0 && LineLength(m, m.y) == 0 {
            m.y -= 1
        }
        for m.y > 0 && LineLength(m, m.y) > 0 {
            m.y -= 1
        }
        m.x = 0
    case "next-paragraph":
        for m.y < m.lines - 1 && LineLength(m, m.y) == 0 {
            m.y += 1
        }
        for m.y < m.lines - 1 && LineLength(m, m.y) > 0 {
            m.y += 1
        }
        m.x = 0
    case "goto-line":
        if number, ok := strconv.parse_int(argument); ok {
            // the number is how far up from the screen, as the indicator counts
            m.top = clamp(m.history - number, 0, max(m.lines - rows, 0))
            m.y = clamp(m.y, m.top, m.top + rows - 1)
        }
    case "select-word":
        class: int = CopyClass(m, m.x, m.y, separators)
        if class != 0 {
            for m.x > 0 && CopyClass(m, m.x - 1, m.y, separators) == class {
                m.x -= 1
            }
            m.selecting, m.line_selecting, m.anchor_x, m.anchor_y = true, false, m.x, m.y
            for CopyClass(m, m.x + 1, m.y, separators) == class && m.x + 1 < m.columns {
                m.x += 1
            }
            if !vi {
                m.x = min(m.x + 1, m.columns - 1)        // emacs leaves out the character under the cursor
            }
        }
    case "begin-selection":
        m.selecting, m.line_selecting, m.anchor_x, m.anchor_y = true, false, m.x, m.y
    case "select-line":
        // a line that wrapped is one line
        first: int = m.y
        for first > 0 && CopyWrapped(m, first - 1) {
            first -= 1
        }
        for m.y + 1 < m.lines && CopyWrapped(m, m.y) {
            m.y += 1
        }
        m.selecting, m.line_selecting, m.anchor_x, m.anchor_y = true, true, 0, first
    case "clear-selection":
        m.selecting = false
    case "other-end":
        if m.selecting {
            m.x, m.anchor_x = m.anchor_x, m.x
            m.y, m.anchor_y = m.anchor_y, m.y
        }
    case "copy-selection", "copy-selection-no-clear", "copy-selection-and-cancel", "copy-pipe", "copy-pipe-no-clear", "copy-pipe-and-cancel", "pipe", "pipe-no-clear",
         "pipe-and-cancel", "append-selection", "append-selection-and-cancel":
        if from_x, from_y, to_x, to_y, ok := CopySelection(m, vi); ok {
            rectangle: bool = m.rectangle && !m.line_selecting
            text: string = CopyRectangle(m, from_x, from_y, to_x, to_y, vi) if rectangle else CopyText(m, from_x, from_y, to_x, to_y)
            if strings.has_prefix(name, "append") && c.home.server.buffer_count > 0 {
                text = strings.concatenate({c.home.server.buffers[c.home.server.buffer_count - 1], text}, context.temp_allocator)
            }
            if !strings.has_prefix(name, "pipe") {
                CopyToClipboard(c, text)
            }
            if strings.has_prefix(name, "pipe") || strings.has_prefix(name, "copy-pipe") {
                CopyPipe(c, p, argument, text)
            }
        }
        m.selecting = m.selecting && strings.has_suffix(name, "-no-clear")
        if strings.has_suffix(name, "-and-cancel") {
            CopyModeLeave(p)
            return true
        }
    case "copy-end-of-line-and-cancel", "copy-pipe-end-of-line-and-cancel":
        text: string = CopyText(m, m.x, m.y, m.columns, m.y)
        CopyToClipboard(c, text)
        if name == "copy-pipe-end-of-line-and-cancel" {
            CopyPipe(c, p, argument, text)
        }
        CopyModeLeave(p)
        return true
    case "search-forward", "search-backward":
        if argument != "" {
            m.search_length = copy(m.search[:], argument)
        }
        m.search_backward = name == "search-backward"
        if !CopySearch(m, rows, m.search_backward, OptionNumber(options, "wrap-search") != 0, vi) {
            c.message = fmt.tprintf("no match: %s", string(m.search[:m.search_length]))
            return false
        }
        m.marked, m.found = true, CopyCount(m)
    case "search-again", "search-reverse":
        if m.search_length > 0 && !CopySearch(m, rows, m.search_backward != (name == "search-reverse"), OptionNumber(options, "wrap-search") != 0, vi) {
            c.message = fmt.tprintf("no match: %s", string(m.search[:m.search_length]))
            return false
        }
        m.marked = m.search_length > 0
        m.found = CopyCount(m)
    case "jump-forward", "jump-backward", "jump-to-forward", "jump-to-backward":
        if argument != "" {
            m.jump_to, _ = utf8.decode_rune_in_string(argument)
            m.jump = .FORWARD if name == "jump-forward" else .BACKWARD if name == "jump-backward" else .TO_FORWARD if name == "jump-to-forward" else .TO_BACKWARD
            CopyJumpTo(m, m.jump)
        }
    case "jump-again":
        CopyJumpTo(m, m.jump)
    case "jump-reverse":
        reverse: [CopyJump]CopyJump = {.NONE = .NONE, .FORWARD = .BACKWARD, .BACKWARD = .FORWARD, .TO_FORWARD = .TO_BACKWARD, .TO_BACKWARD = .TO_FORWARD}
        CopyJumpTo(m, reverse[m.jump])
    case "set-mark":
        m.mark_x, m.mark_y, m.show_mark = m.x, m.y, true
    case "jump-to-mark":
        m.x, m.mark_x = m.mark_x, m.x
        m.y, m.mark_y = m.mark_y, m.y
        m.show_mark = true
    case "rectangle-toggle":
        m.rectangle = !m.rectangle
        m.x = min(m.x, CursorLimit(m, m.y))
    case "toggle-position":
        m.hide_position = !m.hide_position
    case "refresh-from-pane":
        if !m.view {
            CopySnapshot(p, m)
            m.selecting = false
        }
    case "scroll-middle":
        top: int = m.top + (m.y - m.top) - (rows - 1) / 2
        if top >= 0 && top <= m.lines - rows {
            m.top = top
        }
    case "cursor-centre-vertical":
        m.y = m.top + rows / 2
        m.x = min(m.x, CursorLimit(m, min(m.y, m.lines - 1)))
    case "cursor-centre-horizontal":
        m.x = min(p.vt.columns / 2, CursorLimit(m, m.y))
    case "next-matching-bracket":
        CopyBracket(m, true, vi)
    case "previous-matching-bracket":
        CopyBracket(m, false, vi)
    case:
        c.message = fmt.tprintf("unknown copy mode command: %s", name)
        return false
    }
    switch name {
    // the commands tmux ends with `window_copy_acquire_cursor_up`/`down`
    case "start-of-line", "end-of-line", "back-to-indentation", "cursor-left", "cursor-right", "next-word", "next-space", "next-word-end", "next-space-end",
         "previous-word", "previous-space", "jump-forward", "jump-backward", "jump-to-forward", "jump-to-backward", "jump-again", "jump-reverse":
        CopyAcquire(m, rows, old_x, old_y)
    }
    CopyFollow(m, rows)
    return true
}

// The text goes to the input of `command`, or of `copy-command` when there is none.
@(private)
CopyPipe :: proc(c: ^CommandContext, p: ^Pane, command: string, text: string) {
    line: string = command
    if line == "" {
        line = OptionText(&c.home.server.global, "copy-command")
    } else {
        line = FormatExpand({c.session, c.window, -1}, line)
    }
    if line != "" && text != "" {
        PipeText(c, line, text)
    }
}

// The text becomes the newest paste buffer, and the client puts it on the system's clipboard.
@(private)
CopyToClipboard :: proc(c: ^CommandContext, text: string) {
    if text == "" {
        return
    }
    BufferAdd(c.home.server, text)
    c.copied = strings.clone(text, context.temp_allocator)
}

// ---- drawing -------------------------------------------------------------------------------------------------------------------------------------------

// `copy-mode-position-format` on the first row: at the right when it says `align=right`, else at the left; a text wider than the pane is not shown.
@(private)
CopyPositionDraw :: proc(t: ^tui.Tui, area: tui.Rect, format: string, ctx: FormatContext, style: tui.Style) {
    shown: strings.Builder = strings.builder_make(context.temp_allocator)
    for segment in StyleSegments(FormatExpand(ctx, format), {}) {
        strings.write_string(&shown, segment.text)
    }
    text: string = strings.to_string(shown)
    width: int = tui.TuiTextWidth(text)
    if width == 0 || width > area.width {
        return
    }
    tui.TuiText(t, area.x + (area.width - width if strings.contains(format, "align=right") else 0), area.y, text, style)
}

// The styles of the `copy-mode-*-style` options.
CopyStyles :: struct {
    selection, match, current, mark, position: tui.Style,
}

@(private)
CopyStylesOf :: proc(options: ^Options, ctx: FormatContext) -> CopyStyles {
    return {
        selection = StyleOption(options, ctx, "copy-mode-selection-style", {}),
        match = StyleOption(options, ctx, "copy-mode-match-style", {}),
        current = StyleOption(options, ctx, "copy-mode-current-match-style", {}),
        mark = StyleOption(options, ctx, "copy-mode-mark-style", {}),
        position = StyleOption(options, ctx, "copy-mode-position-style", {}),
    }
}

// The matches of the search in all lines (not overlapping).
@(private)
CopyCount :: proc(m: ^CopyMode) -> (found: int) {
    wanted, ignore_case := SearchWanted(m)
    if len(wanted) == 0 {
        return
    }
    for line in 0 ..< m.lines {
        runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
        runes, _ := LineRunes(m, line, ignore_case)
        for at := 0; at <= len(runes) - len(wanted); {
            if RunesStartWith(runes[at:], wanted) {
                found, at = found + 1, at + len(wanted)
            } else {
                at += 1
            }
        }
    }
    return
}

// Highlights the matches of the search in the cells of a line; the one at the cursor is the current one (tmux's `window_copy_update_style`: in emacs after a
// search down also the one the cursor is just behind).
@(private)
CopyMarkMatches :: proc(m: ^CopyMode, line: int, cells: []tui.Cell, styles: CopyStyles, vi: bool) {
    wanted, ignore_case := SearchWanted(m)
    if len(wanted) == 0 {
        return
    }
    runes, columns := LineRunes(m, line, ignore_case)
    row: []tui.Cell = CopyRow(m, line)
    for at := 0; at <= len(runes) - len(wanted); {
        if !RunesStartWith(runes[at:], wanted) {
            at += 1
            continue
        }
        last: int = columns[at + len(wanted) - 1]
        first, end: int = columns[at], last + (2 if row[last].part == .HEAD else 1)
        current: bool = line == m.y && ((m.x >= first && m.x < end) || (!vi && !m.went_backward && m.x == end))
        for x in first ..< min(end, len(cells)) {
            cells[x].style = styles.current if current else styles.match
        }
        at += len(wanted)
    }
}

// The pane in copy mode: the lines in view, the selection, how far up it is (top right) and the cursor.
CopyDraw :: proc(p: ^Pane, t: ^tui.Tui, area: tui.Rect, styles: CopyStyles, ctx: FormatContext, vi: bool, show_cursor: bool) {
    m: ^CopyMode = p.copy
    rows: int = min(area.height, p.vt.rows)
    columns: int = min(area.width, m.columns)
    if rows <= 0 || columns <= 0 {
        return
    }
    if m.view {
        m.history = max(m.lines - rows, 0)               // how far down the text can go
    }
    CopyFollow(m, rows)                                  // the pane may have another size now
    from_x, from_y, to_x, to_y, selected := CopySelection(m, vi)
    cells: []tui.Cell = make([]tui.Cell, columns, context.temp_allocator)
    for row in 0 ..< rows {
        line: int = m.top + row
        if line >= m.lines {
            break
        }
        copy(cells, CopyRow(m, line))
        // the mark, the matches over it and the selection over both
        if m.show_mark && line == m.mark_y {
            for &cell in cells {
                cell.style = styles.mark
            }
        }
        if m.marked {
            CopyMarkMatches(m, line, cells, styles, vi)
        }
        if m.show_mark && line == m.mark_y && m.mark_x < columns {
            style: ^tui.Style = &cells[m.mark_x].style
            style.fg, style.bg = style.bg, style.fg
        }
        if selected && line >= from_y && line <= to_y {
            rectangle: bool = m.rectangle && !m.line_selecting
            first: int = from_x if rectangle || line == from_y else 0
            end: int = to_x if rectangle || line == to_y else columns
            for x in first ..< min(end, columns) {
                cells[x].style = styles.selection
            }
        }
        vt_lib.VtDrawRow(&p.vt, t, cells, area.x, area.y + row)
    }
    if !m.hide_position && ctx.window != nil {
        CopyPositionDraw(t, area, OptionText(FormatOptions(ctx, ctx.window, ctx.session), "copy-mode-position-format"), ctx, styles.position)
    }
    if show_cursor && m.x < area.width {
        tui.TuiCursor(t, area.x + m.x, area.y + m.y - m.top, true)
    }
}

// ---- tests ---------------------------------------------------------------------------------------------------------------------------------------------

@(test)
CopyModeTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 100
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    testing.expect(t, CommandRunText(&c, "new-session -d -x 20 -y 5"), c.message)
    c.home = sv.sessions[0]
    p: ^Pane = WindowActive(c.home.current)
    // the screen is written by hand: what the program of the test prints would come at a time nobody knows
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[H\e[2Jone two.three\r\nAlpha beta\r\n\r\nabcdefghijklmnopqrstuvwxy\r\nfour\r\nfive\r\nsix"))
    Press :: proc(c: ^CommandContext, key: tui.Key) {
        ClientKey(c, key)
    }
    Char :: proc(r: rune, control: bool = false) -> tui.Key {
        return {code = .CHARACTER, character = r, modifiers = {.CTRL} if control else {}}
    }
    Send :: proc(t: ^testing.T, c: ^CommandContext, line: string) {
        testing.expect(t, CommandRunText(c, fmt.tprintf("send-keys -X %s", line)), c.message)
    }

    testing.expect(t, !CommandRunText(&c, "send-keys -X cancel"))
    testing.expect_value(t, c.message, "not in a mode")
    Press(&c, Char('b', true))
    Press(&c, Char('['))
    testing.expect(t, p.copy != nil)
    m: ^CopyMode = p.copy
    testing.expect_value(t, m.history, 3)
    testing.expect_value(t, m.y, 7)

    // the search goes round, a string without capitals finds them
    Send(t, &c, "search-backward -- alpha")
    testing.expect_value(t, m.y, 1)
    testing.expect_value(t, m.x, 0)
    testing.expect(t, !CommandRunText(&c, "send-keys -X search-backward -- Beta"))

    // emacs: the selection leaves out the character under the cursor
    Press(&c, Char(' ', true))
    Send(t, &c, "next-word-end")
    Press(&c, Char('w', true))                  // copy and leave
    testing.expect(t, p.copy == nil)
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "Alpha")
    testing.expect_value(t, c.copied, "Alpha")

    // a wrapped line is one line, vi takes the character under the cursor
    testing.expect(t, CommandRunText(&c, "set-window-option mode-keys vi; copy-mode"), c.message)
    m = p.copy
    Send(t, &c, "history-top")
    Send(t, &c, "search-forward -- abc")
    Press(&c, Char(' '))
    Press(&c, Char('j'))
    Press(&c, Char('$'))
    Press(&c, {code = .ENTER})
    testing.expect(t, p.copy == nil)
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "abcdefghijklmnopqrstuvwxy")

    // words and separators
    testing.expect(t, CommandRunText(&c, "copy-mode"), c.message)
    m = p.copy
    Send(t, &c, "history-top")
    Press(&c, Char('w'))
    testing.expect_value(t, m.x, 4)
    Press(&c, Char('w'))
    testing.expect_value(t, m.x, 7)                      // the dot is a word of its own
    Press(&c, Char('b'))
    testing.expect_value(t, m.x, 4)
    Press(&c, Char('V'))
    Press(&c, Char('j'))
    Send(t, &c, "copy-selection")
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "one two.three\nAlpha beta")

    // "/" asks for what to search
    Press(&c, Char('/'))
    testing.expect_value(t, PromptLabel(&c.prompt), "(search down) ")
    for r in "five" {
        Press(&c, Char(r))
    }
    Press(&c, {code = .ENTER})
    testing.expect_value(t, m.y, 6)
    Press(&c, Char('q'))
    testing.expect(t, p.copy == nil)

    // PageUp enters scrolled up; with -e scrolling past the end leaves
    Press(&c, Char('b', true))
    Press(&c, {code = .PAGE_UP})
    testing.expect(t, p.copy != nil && p.copy.top == 0)
    testing.expect(t, CommandRunText(&c, "send-keys -X cancel; copy-mode -e"), c.message)
    Send(t, &c, "page-down")
    testing.expect(t, p.copy == nil)

    // `history-limit` is taken by the panes of the windows made after it
    testing.expect(t, CommandRunText(&c, "set -g history-limit 7; new-window"), c.message)
    testing.expect_value(t, WindowActive(c.home.current).history_lines, 7)
}

@(test)
CopyViewTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    s: Session
    testing.expect(t, SessionInit(&s, 12, 4, command, 10, context.allocator))
    defer SessionDestroy(&s)
    bindings: Bindings
    c: CommandContext = {session = &s, window = s.current, home = &s, attached = true, bindings = &bindings}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    p: ^Pane = WindowActive(s.current)

    // one line is for the status line, more are shown over the pane, from the first
    testing.expect_value(t, ClientShow(&c, "one line\n"), "one line")
    testing.expect(t, CommandRunText(&c, "display-message -p printed"), c.message)
    testing.expect_value(t, ClientShow(&c, c.message), "")
    testing.expect(t, p.copy != nil && p.copy.view)
    CopyModeLeave(p)
    testing.expect(t, p.copy == nil)
    testing.expect_value(t, ClientShow(&c, "first\nabcdefghijklmnop\n\u4e16\u754c\nfourth"), "")
    testing.expect(t, p.copy != nil && p.copy.view)
    testing.expect_value(t, p.copy.lines, 5)             // the long line takes two
    testing.expect_value(t, p.copy.top, 0)
    testing.expect_value(t, p.copy.y, 0)
    testing.expect_value(t, CopyText(p.copy, 0, 0, 12, 4), "first\nabcdefghijklmnop\n\u4e16\u754c\nfourth")
    testing.expect_value(t, FormatExpand({&s, s.current, -1}, "#{pane_in_mode}"), "1")

    // what comes next goes under it
    testing.expect_value(t, ClientShow(&c, "fifth\nsixth"), "")
    testing.expect_value(t, p.copy.lines, 7)
    testing.expect_value(t, p.copy.history, 3)
    testing.expect(t, CommandRunText(&c, "send-keys -X history-bottom"), c.message)
    testing.expect_value(t, p.copy.top, 3)

    // `q` closes it, as copy mode
    ClientKey(&c, {code = .CHARACTER, character = 'q'})
    testing.expect(t, p.copy == nil)

    // an open copy mode of the pane gives way
    CopyModeEnter(p, false)
    testing.expect_value(t, ClientShow(&c, "a\nb"), "")
    testing.expect(t, p.copy.view)
    testing.expect_value(t, p.copy.lines, 2)
}

// The keys of tmux's tables that move to characters and brackets, repeat, select a rectangle, mark and search the word under the cursor.
@(test)
CopyKeysTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 100
    defer ServerDestroy(&sv)
    bindings: Bindings
    c: CommandContext = {server = &sv, bindings = &bindings, attached = true}
    testing.expect(t, CommandRunDefaults(&c), c.message)
    testing.expect(t, CommandRunText(&c, "new-session -d -x 40 -y 8"), c.message)
    testing.expect(t, CommandRunText(&c, "set -g mode-keys vi"), c.message)
    c.home = sv.sessions[0]
    p: ^Pane = WindowActive(c.home.current)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[H\e[2Jone two one (a [b] c) end\r\nabcdef\r\ngh\r\nijklmn\r\none"))

    Type :: proc(c: ^CommandContext, text: string) {
        for r in text {
            key: tui.Key = {code = .CHARACTER, character = r}
            if r == ' ' {
                key.character = ' '
            }
            ClientKey(c, key)
        }
    }
    Named :: proc(c: ^CommandContext, name: string) {
        key, ok := KeyFromName(name)
        assert(ok, name)
        ClientKey(c, key)
    }
    At :: proc(p: ^Pane) -> [2]int {
        return {p.copy.x, p.copy.y - p.copy.history}
    }
    testing.expect(t, CommandRunText(&c, "copy-mode"), c.message)
    Type(&c, "gg0")
    testing.expect_value(t, At(p), [2]int{0, 0})

    // `f` `F` `t` `T` and `;` `,`
    Type(&c, "fo")
    testing.expect_value(t, At(p), [2]int{6, 0})
    Type(&c, ";")
    testing.expect_value(t, At(p), [2]int{8, 0})
    Type(&c, ",")
    testing.expect_value(t, At(p), [2]int{6, 0})
    Type(&c, "t(")
    testing.expect_value(t, At(p), [2]int{11, 0})
    Type(&c, "To")
    testing.expect_value(t, At(p), [2]int{9, 0})
    Type(&c, "Fo")
    testing.expect_value(t, At(p), [2]int{8, 0})

    // a number first repeats what follows, once
    Type(&c, "03l")
    testing.expect_value(t, At(p), [2]int{3, 0})
    Type(&c, "l")
    testing.expect_value(t, At(p), [2]int{4, 0})
    Type(&c, "12h")
    testing.expect_value(t, At(p), [2]int{0, 0})
    Type(&c, "2fo")
    testing.expect_value(t, At(p), [2]int{8, 0})

    // `%`: from further left in the line, over the pair inside, and back
    Type(&c, "%")
    testing.expect_value(t, At(p), [2]int{20, 0})
    Type(&c, "%")
    testing.expect_value(t, At(p), [2]int{12, 0})

    // `*` and `#` look for the word under the cursor
    Type(&c, "0*")
    testing.expect_value(t, At(p), [2]int{8, 0})
    Type(&c, "#")
    testing.expect_value(t, At(p), [2]int{0, 0})

    // `X` marks, M-x goes there and back
    Type(&c, "jX")
    Type(&c, "jj")
    Named(&c, "M-x")
    testing.expect_value(t, At(p), [2]int{0, 1})
    Named(&c, "M-x")
    testing.expect_value(t, At(p), [2]int{0, 3})

    // a rectangle: the same columns of every line, past the end of a short one
    Type(&c, "kkl v")
    Type(&c, "lljj")
    testing.expect_value(t, At(p), [2]int{3, 3})
    Named(&c, "Enter")
    testing.expect(t, p.copy == nil)
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "bcd\nh\njkl")

    // emacs: M-2 repeats, `R` is the rectangle, the column of a cursor on the right is left out
    testing.expect(t, CommandRunText(&c, "set -g mode-keys emacs"), c.message)
    testing.expect(t, CommandRunText(&c, "copy-mode"), c.message)
    Named(&c, "M-<")
    Named(&c, "Down")
    Named(&c, "M-2")
    Named(&c, "Right")
    testing.expect_value(t, At(p), [2]int{2, 1})
    Named(&c, "C-Space")
    Type(&c, "R")
    Named(&c, "M-2")
    Named(&c, "Down")
    Named(&c, "M-2")
    Named(&c, "Right")
    Named(&c, "M-w")
    testing.expect_value(t, sv.buffers[sv.buffer_count - 1], "cd\n\nkl")
}

// The matches of a search are highlighted, the one at the cursor apart, until a command takes the highlight away.
@(test)
CopyHighlightTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 20 -y 3"), c.message)
    s: ^Session = sv.sessions[0]
    p: ^Pane = WindowActive(s.current)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[H\e[2Jab Ab \u4e16ab"))

    // the background of each cell of the first line as a letter: m a match, c the current one, s the selection, k the mark, . none of them
    Painted :: proc(t: ^testing.T, c: ^CommandContext, s: ^Session, line: string, expected: string, loc := #caller_location) {
        if line != "" {
            testing.expect(t, CommandRunText(c, line), c.message, loc = loc)
        }
        backend: tui.MemoryBackend
        tui.MemoryBackendInit(&backend, 20, 3, context.temp_allocator)
        screen: tui.Tui
        cells: []tui.Cell = make([]tui.Cell, 20 * 3 * 2, context.temp_allocator)
        output: [4096]byte
        events: [8]tui.Event
        paste: [64]byte
        tui.TuiInit(&screen, {backend = tui.TuiMemoryBackend(&backend), cells = cells, output = output[:], events = events[:], paste = paste[:]})
        defer tui.TuiClose(&screen)
        w: ^Window = s.current
        p: ^Pane = WindowActive(w)
        keys, _ := OptionShow(&w.options, "mode-keys")
        CopyDraw(p, &screen, {0, 0, 20, 3}, CopyStylesOf(&w.options, {s, w, 0}), {s, w, 0}, keys == "vi", false)
        letters: [10]byte
        for &letter, x in letters {
            switch tui.TuiCellAt(&screen, x, 0).style.bg {
            case tui.TuiColorIndexed(6):  letter = 'm'
            case tui.TuiColorIndexed(5):  letter = 'c'
            case tui.TuiColorIndexed(3):  letter = 's'
            case tui.TuiColorIndexed(1):  letter = 'k'
            case:                         letter = '.'
            }
        }
        testing.expect_value(t, string(letters[:]), expected, loc = loc)
    }

    testing.expect(t, CommandRunText(&c, "set -w mode-keys vi ; copy-mode ; send-keys -X history-top"), c.message)
    // the cursor steps over a wide character as one
    for column in ([?]int{1, 2, 3, 4, 5, 6, 8, 9}) {
        testing.expect(t, CommandRunText(&c, "send-keys -X cursor-right"), c.message)
        testing.expect_value(t, p.copy.x, column)
    }
    testing.expect(t, CommandRunText(&c, "send-keys -X cursor-left ; send-keys -X cursor-left"), c.message)
    testing.expect_value(t, p.copy.x, 6)
    testing.expect(t, CommandRunText(&c, "send-keys -X start-of-line ; send-keys -X toggle-position"), c.message)    // it would cover the line
    Painted(t, &c, s, "", "..........")
    // from the first column the first match found is the next one; no capitals: both writings match
    Painted(t, &c, s, "send-keys -X search-forward ab", "mm.cc...mm")
    Painted(t, &c, s, "send-keys -X search-again", "mm.mm...cc")
    Painted(t, &c, s, "send-keys -X cursor-left", "mm.mm...mm")       // vi keeps the highlight
    Painted(t, &c, s, "send-keys -X begin-selection", "......ss..")
    Painted(t, &c, s, "send-keys -X search-forward Ab", "...sssss..")  // the selection is over the match
    Painted(t, &c, s, "send-keys -X clear-selection", "..........")
    Painted(t, &c, s, "set -w copy-mode-current-match-style bg=red", "..........")
    Painted(t, &c, s, "send-keys -X search-again", "...kk.....")
    Painted(t, &c, s, "set -w mode-keys emacs ; send-keys -X cursor-right", "..........")
    // emacs searches forward from the cursor itself and leaves it behind the match
    testing.expect(t, CommandRunText(&c, "send-keys -X start-of-line ; send-keys -X search-forward ab"), c.message)
    testing.expect_value(t, p.copy.x, 2)
    Painted(t, &c, s, "", "kk.mm...mm")
    testing.expect(t, CommandRunText(&c, "send-keys -X search-again"), c.message)
    testing.expect_value(t, p.copy.x, 5)
    testing.expect(t, CommandRunText(&c, "send-keys -X search-reverse"), c.message)
    testing.expect_value(t, p.copy.x, 3)
    testing.expect(t, CommandRunText(&c, "send-keys -X search-backward ab ; send-keys -X search-reverse"), c.message)
    testing.expect_value(t, p.copy.x, 2)
    Painted(t, &c, s, "", "kk.mm...mm")                              // searched down last, whatever `search_backward` says

    // the position says how many matches the last search found, also when they are no longer highlighted (tmux keeps the number)
    format: string = "#{scroll_position}/#{history_size} #{?search_count,#{search_count},-}"
    testing.expect_value(t, FormatExpand({s, s.current, 0}, format), "0/0 3")
    testing.expect(t, CommandRunText(&c, "send-keys -X cursor-left"), c.message)    // emacs: moving takes them away
    testing.expect_value(t, FormatExpand({s, s.current, 0}, format), "0/0 3")
    testing.expect_value(t, FormatExpand({s, s.current, 0}, "#{search_present}"), "0")
}

// Up and down as tmux 3.6 does them: the column is kept over short lines, and from the end of a line that was never left from before it the cursor stays at the ends.
@(test)
CopyColumnTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 20 -y 4"), c.message)
    p: ^Pane = WindowActive(sv.sessions[0].current)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[H\e[2Jabcdefghij\r\nab\r\nabcdefghijklmn\r\nabcdef"))
    testing.expect(t, CommandRunText(&c, "copy-mode ; send-keys -X history-top"), c.message)

    Run :: proc(t: ^testing.T, c: ^CommandContext, p: ^Pane, command: string, x: int, loc := #caller_location) {
        testing.expect(t, CommandRunText(c, fmt.tprintf("send-keys -X %s", command)), c.message, loc = loc)
        testing.expect_value(t, p.copy.x, x, loc = loc)
    }
    Run(t, &c, p, "end-of-line", 10)
    Run(t, &c, p, "cursor-down", 2)                                  // nothing was stored yet: the end
    Run(t, &c, p, "cursor-down", 14)
    Run(t, &c, p, "cursor-up", 2)
    Run(t, &c, p, "start-of-line", 0)
    for _ in 0 ..< 8 {
        CommandRunText(&c, "send-keys -X cursor-up ; send-keys -X cursor-down")
    }
    Run(t, &c, p, "cursor-up", 0)
    for column in 1 ..= 5 {
        Run(t, &c, p, "cursor-right", column)
    }
    Run(t, &c, p, "cursor-down", 2)                                  // a short line cuts the column
    Run(t, &c, p, "cursor-down", 5)                                  // and does not forget it
    // no history, so a page cannot turn: the cursor goes a page up instead, and a scroll by a line does nothing
    testing.expect_value(t, p.copy.y, 2)
    Run(t, &c, p, "page-up", 5)
    testing.expect_value(t, p.copy.y, 0)
    Run(t, &c, p, "scroll-up", 5)
    testing.expect_value(t, p.copy.y, 0)
    Run(t, &c, p, "halfpage-down", 5)
    testing.expect_value(t, p.copy.y, 2)

    // a movement along the text that leaves the view scrolls there as up and down do, and so changes the column they keep
    testing.expect(t, CommandRunText(&c, "send-keys -X cancel ; resize-window -y 2 ; copy-mode ; send-keys -X history-top"), c.message)
    Run(t, &c, p, "cursor-down", 0)
    Run(t, &c, p, "cursor-down", 0)
    Run(t, &c, p, "cursor-right", 1)
    Run(t, &c, p, "cursor-up", 1)                                    // the first row of the view, the column kept is 1
    Run(t, &c, p, "cursor-left", 0)
    Run(t, &c, p, "cursor-left", 10)                                 // up out of the view, from column 0
    Run(t, &c, p, "cursor-down", 0)
}

// The program goes on writing while copy mode shows a copy: when the pane's link and cluster tables fill up, the copy keeps what it showed.
@(test)
CopyKeepsLinksTest :: proc(t: ^testing.T) {
    when ODIN_OS == .Windows {
        command: []string = {"cmd", "/c", "ping -n 30 127.0.0.1 >nul"}
    } else {
        command: []string = {"/bin/sh", "-c", "sleep 30"}
    }
    sv: Server
    ServerInit(&sv, context.allocator)
    sv.command, sv.history_lines = command, 10
    defer ServerDestroy(&sv)
    c: CommandContext = {server = &sv}
    testing.expect(t, CommandRunText(&c, "new-session -d -x 30 -y 3"), c.message)
    p: ^Pane = WindowActive(sv.sessions[0].current)
    vt_lib.VtWrite(&p.vt, transmute([]byte)string("\e[H\e[2J\e]8;;https://example.com/kept\e\\kept\e]8;;\e\\ e\u0301"))
    testing.expect(t, CommandRunText(&c, "copy-mode"), c.message)
    m: ^CopyMode = p.copy
    testing.expect(t, m != nil)
    if m == nil {
        return
    }
    row: []tui.Cell = CopyRow(m, m.history)
    // more links and clusters than the tables hold, the screen and history cleared between, so the sweep frees what only the copy uses
    buffer: [64]byte
    for round in 0 ..< PANE_LINKS + 8 {
        vt_lib.VtWrite(&p.vt, transmute([]byte)fmt.tprintf("\e[2J\e[3J\e[H\e]8;;https://example.com/%d\e\\x\e]8;;\e\\ %c\u0301", round, 'a' + rune(round % 20)))
    }
    testing.expect_value(t, vt_lib.VtLinkOf(&p.vt, row[0]), "https://example.com/kept")
    testing.expect_value(t, vt_lib.VtCellText(&p.vt, row[5], buffer[:]), "e\u0301")
    testing.expect_value(t, vt_lib.VtLinkOf(&p.vt, vt_lib.VtCell(&p.vt, 0, 0)), fmt.tprintf("https://example.com/%d", PANE_LINKS + 7))
    // leaving lets them go
    CopyModeLeave(p)
    testing.expect_value(t, p.vt.kept_count, 0)
}
