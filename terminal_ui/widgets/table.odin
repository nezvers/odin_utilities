package widgets

import "core:slice"
import "core:strconv"
import "core:testing"
import "core:unicode"
import "core:unicode/utf8"
import tui ".."

TABLE_COLUMNS_MAX :: 32                                  // columns past this are not drawn
TABLE_SCROLL_STEP :: 4                                   // how far Left Right scroll a table that is wider than its area

// A share of the width that is left after the gaps.
TablePercent :: struct {
    value: int,
}

// A share of what the cells and percents leave, by weight (below 1 counts as 1).
TableFill :: struct {
    weight: int,
}

// Cells (an int), TablePercent or TableFill. The zero value is a TableFill of weight 1.
TableWidth :: union {
    int,
    TablePercent,
    TableFill,
}

TableColumn :: struct {
    title: string,                                       // markup
    width: TableWidth,
    align: Align,
    min_width: int,                                      // for a percent or fill column: the least it gets before the table scrolls sideways
}

TableState :: struct {
    using rows: RowsState,                               // the selection and the scroll, as in a list (first, so it is the identity)
    sort: Maybe(int),                                    // the column the rows are sorted by; nil: as given
    descending: bool,
    sorted: bool,                                        // the sort changed and the rows need sorting: TableSort does it and clears this
    scroll_x: int,                                       // cells scrolled to the right, when the columns don't fit
}

TableOptions :: struct {
    scrollbar: bool,
    gap: int,                                            // cells between columns (0 means the default, 1)
    sortable: bool,                                      // a header click or < > I sort (see TableState.sort)
    hscrollbar: bool,                                    // a scrollbar along the bottom when the columns don't fit
    frozen: int,                                         // the first columns stay in place while the rest scroll sideways
    no_selection: bool,                                  // a read-only grid: no row is selected or hovered, the keys that would move them are left alone
    name: string,                                        // what the table is called for `UiAccess` (a row is listed by the text of its first cell)
}

// Rows of cells under a header, the strings are the caller's. Columns are sized like a split (cells, percent, fill). Navigation and mouse
// work like List. Returns true when the selection changed.
//
// When the least widths of the columns (cells, or `min_width`) do not fit, they get those widths and the table scrolls sideways: Left
// Right (h l) while focused, Shift+wheel or a sideways wheel, or the optional scrollbar. The first `options.frozen` columns stay in place.
//
// With `options.sortable`, clicking a header sorts by that column (again: the other way), and while focused < > move the sort to the
// previous or next column and I reverses it; the header shows an arrow. The table only keeps the order in the state and sets
// `state.sorted`: sort the rows with TableSort (or your own code) before drawing them.
//
//   if state.sorted { TableSort(rows, &state) }
//   Table(&ui, inner, columns, rows, &state, {sortable = true})
Table :: proc(ui: ^Ui, area: tui.Rect, columns: []TableColumn, rows: [][]string, state: ^TableState, options: TableOptions = {}) -> (changed: bool) {
    state.activated = false
    count: int = min(len(columns), TABLE_COLUMNS_MAX)
    if area.width <= 0 || area.height <= 0 || count == 0 {
        return false
    }
    gap: int = options.gap if options.gap > 0 else 1

    // The least width of every column, and whether they fit.
    least: [TABLE_COLUMNS_MAX]int
    need: int = gap * (count - 1)
    for column, index in columns[:count] {
        switch width in column.width {
        case int:
            least[index] = max(width, 0)
        case TablePercent, TableFill, nil:
            least[index] = max(column.min_width, 0)
        }
        need += least[index]
    }
    body: tui.Rect = area
    bar_needed: bool = options.scrollbar && len(rows) > area.height - 1
    width: int = area.width - (1 if bar_needed else 0)
    wide: bool = need > width
    hbar_needed: bool = options.hscrollbar && wide && area.height >= 3
    if hbar_needed && options.scrollbar && !bar_needed && len(rows) > area.height - 2 {
        bar_needed = true
        width -= 1
    }
    bar: tui.Rect
    hbar: tui.Rect
    header: tui.Rect
    if bar_needed {
        bar, body = tui.TuiRectCutRight(body, 1)
    }
    if hbar_needed {
        hbar, body = tui.TuiRectCutBottom(body, 1)
    }
    header, body = tui.TuiRectCutTop(body, 1)

    // Column positions from body.x, before any sideways scroll.
    positions: [TABLE_COLUMNS_MAX]int
    widths: [TABLE_COLUMNS_MAX]int
    total: int = body.width
    if wide {
        x: int
        for index in 0 ..< count {
            positions[index], widths[index] = x, least[index]
            x += least[index] + gap
        }
        total = need
    } else {
        TableSplit(body.width, gap, columns[:count], &positions, &widths)
    }
    frozen: int = clamp(options.frozen, 0, count) if wide else 0
    frozen_width: int = positions[frozen - 1] + widths[frozen - 1] + gap if frozen > 0 else 0
    max_scroll: int = max(total - body.width, 0)
    state.scroll_x = clamp(state.scroll_x, 0, max_scroll)

    // Sideways keys and wheels and header clicks, before the handling of the rows takes the keys and presses it knows.
    key_it: EventIter
    for key, index in UiNextKey(ui, state, &key_it) {
        used: bool = true
        #partial switch key.code {
        case .LEFT:
            used = wide
            if wide {
                state.scroll_x -= TABLE_SCROLL_STEP
            }
        case .RIGHT:
            used = wide
            if wide {
                state.scroll_x += TABLE_SCROLL_STEP
            }
        case .CHARACTER:
            current, has := state.sort.?
            plain: bool = key.modifiers == {}
            switch {
            case wide && key.character == 'h' && plain:
                state.scroll_x -= TABLE_SCROLL_STEP
            case wide && key.character == 'l' && plain:
                state.scroll_x += TABLE_SCROLL_STEP
            case options.sortable && key.character == '<':
                TableSortBy(ui, state, (current - 1 + count) % count if has else count - 1)
                state.descending = false
            case options.sortable && key.character == '>':
                TableSortBy(ui, state, (current + 1) % count if has else 0)
                state.descending = false
            case options.sortable && key.character == 'I':
                TableSortBy(ui, state, current)          // same column: the other way
            case:
                used = false
            }
        case:
            used = false
        }
        if used {
            UiConsume(ui, index)
            state.scroll_x = clamp(state.scroll_x, 0, max_scroll)
        }
    }
    whole: tui.Rect = {body.x, header.y, body.width, body.height + 1}
    mouse_it: EventIter
    for mouse, index in UiNextMouse(ui, nil, whole, &mouse_it) {
        #partial switch mouse.kind {
        case .WHEEL_UP, .WHEEL_DOWN, .WHEEL_LEFT, .WHEEL_RIGHT:
            sideways: bool = mouse.kind == .WHEEL_LEFT || mouse.kind == .WHEEL_RIGHT || .SHIFT in mouse.modifiers
            if !wide || !sideways {
                continue
            }
            left: bool = mouse.kind == .WHEEL_LEFT || mouse.kind == .WHEEL_UP
            state.scroll_x = clamp(state.scroll_x + (-TABLE_SCROLL_STEP if left else TABLE_SCROLL_STEP), 0, max_scroll)
        case .PRESS:
            if !options.sortable || mouse.button != .LEFT || mouse.y != header.y {
                continue
            }
            for column in 0 ..< count {
                x: int = TableScreenX(&positions, column, frozen, state.scroll_x, body.x)
                if column >= frozen && x < body.x + frozen_width {
                    continue                             // scrolled under the frozen ones
                }
                if mouse.x >= x && mouse.x < x + widths[column] {
                    TableSortBy(ui, state, column)
                    break
                }
            }
            UiFocus(ui, state)
        case:
            continue
        }
        UiConsume(ui, index)
    }

    old: int = state.selected
    if !options.no_selection {
        ListSelectRows(ui, state, &state.rows, body, 1, len(rows))
    }

    frozen_area: tui.Rect = {body.x, header.y, min(frozen_width, body.width), body.height + 1}
    scrolled_area: tui.Rect = {body.x + frozen_width, header.y, max(body.width - frozen_width, 0), body.height + 1}

    tui.TuiFill(ui.t, {header.x, header.y, body.width, 1}, ' ', ui.theme.header)
    for column in 0 ..< count {
        tui.TuiClip(ui.t, frozen_area if column < frozen else scrolled_area)
        cell: tui.Rect = {TableScreenX(&positions, column, frozen, state.scroll_x, body.x), header.y, widths[column], 1}
        if sort, ok := state.sort.?; ok && options.sortable && sort == column && cell.width >= 2 {
            arrow: rune = '▼' if state.descending else '▲'
            if columns[column].align == .RIGHT {
                tui.TuiPut(ui.t, cell.x, cell.y, arrow, ui.theme.header)
                cell.x += 2
                cell.width -= 2
            } else {
                tui.TuiPut(ui.t, cell.x + cell.width - 1, cell.y, arrow, ui.theme.header)
                cell.width -= 2
            }
        }
        pen: Pen = PenBegin(ui.t, cell, ui.glyphs[:], .ELLIPSIS, columns[column].align, ui.theme.header)
        PenMarkup(&pen, columns[column].title)
        PenFinish(&pen)
        tui.TuiClipEnd(ui.t)
    }

    row_style: tui.Style = ui.theme.selected if UiFocused(ui, state) else ui.theme.selected_unfocused
    hot: int = -1
    if !options.no_selection {
        if _, y, over := UiHover(ui, state, body); over {
            hot = state.offset + y - body.y
        }
    }
    UiAccess(ui, {role = .TABLE, name = options.name, rect = area, value = ListScrollValue(state.offset, len(rows), body.height), focusable = true, focused = UiFocused(ui, state)})
    for row in max(state.offset, 0) ..< min(state.offset + body.height, len(rows)) {
        y: int = body.y + row - state.offset
        UiAccess(ui, {
            role = .LIST_ITEM, name = rows[row][0] if len(rows[row]) > 0 else "", rect = {body.x, y, body.width, 1},
            selected = row == state.selected && !options.no_selection,
        })
        base: tui.Style = ui.theme.text
        switch {
        case row == state.selected && !options.no_selection:
            base = StylePatch(base, row_style)
        case row == hot:
            base = StylePatch(base, ui.theme.hover)
        }
        tui.TuiFill(ui.t, {body.x, y, body.width, 1}, ' ', base)
        for column in 0 ..< min(count, len(rows[row])) {
            tui.TuiClip(ui.t, frozen_area if column < frozen else scrolled_area)
            cell: tui.Rect = {TableScreenX(&positions, column, frozen, state.scroll_x, body.x), y, widths[column], 1}
            pen: Pen = PenBegin(ui.t, cell, ui.glyphs[:], .ELLIPSIS, columns[column].align, base)
            PenWrite(&pen, rows[row][column])
            PenFinish(&pen)
            tui.TuiClipEnd(ui.t)
        }
    }

    if bar.width > 0 {
        Scrollbar(ui, {bar.x, body.y, 1, body.height}, len(rows), body.height, &state.offset)
    }
    if hbar.width > 0 {
        // The scrolled part: what scrolls and the room it has.
        visible: int = body.width - frozen_width
        ScrollbarH(ui, {hbar.x + frozen_width, hbar.y, max(visible, 0), 1}, total - frozen_width, visible, &state.scroll_x)
    }
    return state.selected != old
}

// Sorts `rows` by the sort column and direction of the state (stable, in place; nothing happens without a column) and clears
// `state.sorted`. Cells that both start with a number ("12", "-3.5", "40 MiB") compare as numbers, others as text ignoring case; a missing
// cell sorts first. The selection stays on the same row.
TableSort :: proc(rows: [][]string, state: ^TableState) {
    state.sorted = false
    column, ok := state.sort.?
    if !ok || len(rows) == 0 {
        return
    }
    selected: rawptr
    if state.selected >= 0 && state.selected < len(rows) {
        selected = raw_data(rows[state.selected])
    }
    SortKey :: struct {
        column: int,
        descending: bool,
    }
    key: SortKey = {column, state.descending}
    saved: rawptr = context.user_ptr
    context.user_ptr = &key
    slice.stable_sort_by(rows, proc(a: []string, b: []string) -> bool {
        key: ^SortKey = (^SortKey)(context.user_ptr)
        x: string = a[key.column] if key.column < len(a) else ""
        y: string = b[key.column] if key.column < len(b) else ""
        order: int = TableCompareCells(x, y)
        return order > 0 if key.descending else order < 0
    })
    context.user_ptr = saved
    for row, index in rows {
        if selected != nil && raw_data(row) == selected {
            state.selected = index
            break
        }
    }
}

// -1, 0 or 1: as numbers when both start with one, else as text without regard to case.
@(private)
TableCompareCells :: proc(a: string, b: string) -> int {
    x, count_x, ok_x := strconv.parse_f64_prefix(a)
    y, count_y, ok_y := strconv.parse_f64_prefix(b)
    if ok_x && ok_y && count_x > 0 && count_y > 0 {
        switch {
        case x < y:
            return -1
        case x > y:
            return 1
        }
        return 0
    }
    left: string = a
    right: string = b
    for len(left) > 0 && len(right) > 0 {
        character_a, size_a := utf8.decode_rune_in_string(left)
        character_b, size_b := utf8.decode_rune_in_string(right)
        lower_a: rune = unicode.to_lower(character_a)
        lower_b: rune = unicode.to_lower(character_b)
        if lower_a != lower_b {
            return -1 if lower_a < lower_b else 1
        }
        left = left[size_a:]
        right = right[size_b:]
    }
    switch {
    case len(left) == len(right):
        return 0
    case len(left) < len(right):
        return -1
    }
    return 1
}

@(private)
TableSortBy :: proc(ui: ^Ui, state: ^TableState, column: int) {
    if current, ok := state.sort.?; ok && current == column {
        state.descending = !state.descending
    } else {
        state.sort, state.descending = column, false
    }
    state.sorted = true
    ui.animating = true                                  // the rows are sorted before the next frame's table
}

@(private)
TableScreenX :: proc(positions: ^[TABLE_COLUMNS_MAX]int, column: int, frozen: int, scroll: int, x0: int) -> int {
    return x0 + positions[column] - (scroll if column >= frozen else 0)
}

// Splits `total` cells over the columns: cells and percents first, the fill columns share the rest by weight (largest remainder first, so
// the widths add up).
@(private)
TableSplit :: proc(total: int, gap: int, columns: []TableColumn, positions: ^[TABLE_COLUMNS_MAX]int, widths: ^[TABLE_COLUMNS_MAX]int) {
    count: int = len(columns)
    available: int = max(total - gap * (count - 1), 0)
    remaining: int = available
    weights: [TABLE_COLUMNS_MAX]int
    fill_weight: int
    for column, index in columns {
        want: int
        switch width in column.width {
        case int:
            want = max(width, 0)
        case TablePercent:
            want = available * clamp(width.value, 0, 100) / 100
        case TableFill:
            weights[index] = max(width.weight, 1)
            fill_weight += weights[index]
            continue
        case nil:
            weights[index] = 1
            fill_weight += 1
            continue
        }
        widths[index] = min(want, remaining)
        remaining -= widths[index]
    }
    if fill_weight > 0 {
        fractions: [TABLE_COLUMNS_MAX]int
        given: int
        for index in 0 ..< count {
            if weights[index] > 0 {
                widths[index] = remaining * weights[index] / fill_weight
                fractions[index] = remaining * weights[index] % fill_weight
                given += widths[index]
            }
        }
        for _ in 0 ..< remaining - given {
            best: int = -1
            for index in 0 ..< count {
                if weights[index] > 0 && (best < 0 || fractions[index] > fractions[best]) {
                    best = index
                }
            }
            widths[best] += 1
            fractions[best] = -1
        }
    }
    x: int
    for index in 0 ..< count {
        positions[index] = x
        x += widths[index] + gap
    }
}

@(test)
TableScriptTest :: proc(t: ^testing.T) {
    Program :: struct {
        columns: []TableColumn,
        rows: [][]string,
        state: TableState,
        activated: int,
    }
    program: ^Program = new(Program)
    defer free(program)
    program.columns = {{title = "Name", width = 10}, {title = "Size", align = .RIGHT}}
    program.rows = {{"apple", "30"}, {"Banana", "5"}, {"cherry", "12"}, {"date", "100"}, {"elder", "7"}}

    draw :: proc(ui: ^Ui, data: rawptr) {
        program: ^Program = cast(^Program)data
        if program.state.sorted {
            TableSort(program.rows, &program.state)
        }
        Table(ui, {0, 0, 20, 4}, program.columns, program.rows, &program.state, {sortable = true, name = "files"})
        if program.state.activated {
            program.activated += 1
        }
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 10)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            return ThingShown(c, .TABLE, "files") && ThingShown(c, .LIST_ITEM, "cherry") && !ThingShown(c, .LIST_ITEM, "date")
        }, "the table and the rows in view are listed"),
        ClickOn(.LIST_ITEM, "Banana"),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, _ := UiAccessFind(c.ui, .LIST_ITEM, "Banana")
            return (cast(^Program)c.data).state.selected == 1 && node.selected && IsFocused(c, .TABLE, "files")
        }, "a click on a row by its first cell selects it"),
        Key(.DOWN),
        Key(.DOWN),
        Key(.DOWN),
        Key(.ENTER),
        Wait(1),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            node, ok := UiAccessFind(c.ui, .TABLE, "files")
            return program.state.selected == 4 && program.activated == 1 && ok && node.value == 1 && ThingShown(c, .LIST_ITEM, "elder")
        }, "the keys move the selection and scroll, Enter activates"),
        Click(12, 0),
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            program: ^Program = cast(^Program)c.data
            for node in UiAccessNodes(c.ui) {
                if node.role == .LIST_ITEM {
                    return node.name == "cherry" && program.state.sort == 1 && TextShown(c, 0, "Size")
                }
            }
            return false
        }, "a header click sorts the rows by the number"),
    }
    report: Report = ScriptRun(rig, script, draw, program)
    for index in 0 ..< report.failure_count {
        failure: Failure = report.failures[index]
        testing.expectf(t, false, "step %d frame %d: %s", failure.step, failure.frame, FailureMessage(&failure))
    }
    testing.expect(t, report.ok && report.finished)
}

@(test)
TableTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 10)
    defer UiRigDestroy(rig)

    columns: []TableColumn = {
        {title = "Name", width = TableFill{}},
        {title = "Size", width = 6, align = .RIGHT},
    }
    rows: [][]string = {
        {"cherry", "12"},
        {"apple", "9"},
        {"Banana", "100"},
        {"date", "-3"},
        {"elder", "7"},
    }
    state: TableState
    area: tui.Rect = {0, 0, 16, 4}
    frame :: proc(rig: ^UiRig, area: tui.Rect, columns: []TableColumn, rows: [][]string, state: ^TableState, options: TableOptions = {}) -> bool {
        UiRigBegin(rig)
        changed: bool = Table(&rig.ui, area, columns, rows, state, options)
        UiRigEnd(rig)
        return changed
    }

    // header, rows, alignment; the selected row is filled over the whole width
    UiFocus(&rig.ui, &state)
    testing.expect(t, !frame(rig, area, columns, rows, &state))
    testing.expect_value(t, UiRigRow(rig, 0), "Name        Size")
    testing.expect_value(t, UiRigRow(rig, 1), "cherry        12")
    testing.expect_value(t, UiRigRow(rig, 2), "apple          9")
    testing.expect_value(t, UiRigRow(rig, 3), "Banana       100")
    testing.expect_value(t, UiRigRow(rig, 4), "")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, tui.COLOR_CYAN)
    testing.expect(t, .BOLD in UiRigCell(rig, 0, 0).style.attrs)
    testing.expect_value(t, UiRigCell(rig, 15, 1).style.bg, tui.COLOR_CYAN)
    testing.expect_value(t, UiRigCell(rig, 15, 2).style.bg, tui.Color{})

    // selection keys, PageDown (height 3: pages of 2), the view follows
    UiRigKey(rig, .DOWN)
    testing.expect(t, frame(rig, area, columns, rows, &state))
    testing.expect_value(t, state.selected, 1)
    UiRigKey(rig, .PAGE_DOWN)
    frame(rig, area, columns, rows, &state)
    testing.expect_value(t, state.selected, 3)
    testing.expect_value(t, state.offset, 1)
    testing.expect_value(t, UiRigRow(rig, 3), "date          -3")
    UiRigKey(rig, .END)
    frame(rig, area, columns, rows, &state)
    testing.expect_value(t, state.selected, 4)
    UiRigKey(rig, .PAGE_UP)
    UiRigKey(rig, .HOME)
    frame(rig, area, columns, rows, &state)
    testing.expect_value(t, state.selected, 0)
    UiRigKey(rig, .ENTER)
    frame(rig, area, columns, rows, &state)
    testing.expect(t, state.activated)

    // a click on a row selects it, a click on the header does nothing without sortable; the wheel scrolls
    UiRigMouse(rig, .PRESS, 3, 2)
    frame(rig, area, columns, rows, &state)
    testing.expect_value(t, state.selected, 1)
    UiRigMouse(rig, .PRESS, 3, 0)
    frame(rig, area, columns, rows, &state)
    testing.expect_value(t, state.selected, 1)
    testing.expect(t, !state.sorted)
    UiRigMouse(rig, .WHEEL_DOWN, 3, 2)
    frame(rig, area, columns, rows, &state)
    testing.expect_value(t, state.offset, 2)

    // sorting: a header click, again for the other way, the arrow, the numbers compare as numbers
    state = {}
    UiRigMouse(rig, .PRESS, 14, 0)
    frame(rig, area, columns, rows, &state, {sortable = true})
    testing.expect(t, state.sorted)
    testing.expect_value(t, state.sort, 1)
    testing.expect_value(t, UiRigRow(rig, 0), "Name      ▲ Size")
    state.selected = 4
    TableSort(rows, &state)
    testing.expect(t, !state.sorted)
    testing.expect_value(t, rows[0][0], "date")
    testing.expect_value(t, rows[1][0], "elder")
    testing.expect_value(t, rows[2][0], "apple")
    testing.expect_value(t, rows[3][0], "cherry")
    testing.expect_value(t, rows[4][0], "Banana")
    testing.expect_value(t, state.selected, 1)              // elder moved from 4 to 1: the selection followed
    UiRigMouse(rig, .PRESS, 14, 0)
    frame(rig, area, columns, rows, &state, {sortable = true})
    testing.expect(t, state.descending)
    TableSort(rows, &state)
    testing.expect_value(t, rows[0][0], "Banana")
    testing.expect_value(t, rows[4][0], "date")
    testing.expect_value(t, UiRigRow(rig, 0), "Name      ▼ Size")

    // < > move the sort column, I reverses; text ignores case
    UiFocus(&rig.ui, &state)
    UiRigType(rig, "<")
    frame(rig, area, columns, rows, &state, {sortable = true})
    testing.expect_value(t, state.sort, 0)
    testing.expect(t, !state.descending)
    TableSort(rows, &state)
    testing.expect_value(t, rows[0][0], "apple")
    testing.expect_value(t, rows[1][0], "Banana")
    UiRigType(rig, "I")
    frame(rig, area, columns, rows, &state, {sortable = true})
    TableSort(rows, &state)
    testing.expect_value(t, rows[0][0], "elder")
    UiRigType(rig, ">")
    frame(rig, area, columns, rows, &state, {sortable = true})
    testing.expect_value(t, state.sort, 1)
    // a missing cell sorts first, a state without sort leaves the rows
    short: [][]string = {{"x", "5"}, {"y"}, {"z", "1"}}
    TableSort(short, &state)
    testing.expect_value(t, short[0][0], "y")
    state.sort = nil
    TableSort(short, &state)
    testing.expect_value(t, short[0][0], "y")

    // too many columns for the area: the least widths, scrolling sideways, a frozen first column
    wide_columns: []TableColumn = {{title = "Name", width = 6}, {title = "Alpha", width = 8}, {title = "Beta", width = 8}}
    wide_rows: [][]string = {{"one", "aaaaaaaa", "bbbbbbbb"}, {"two", "cccccccc", "dddddddd"}}
    state = {}
    UiFocus(&rig.ui, &state)
    frame(rig, {0, 0, 14, 4}, wide_columns, wide_rows, &state, {frozen = 1})
    testing.expect_value(t, UiRigRow(rig, 0), "Name   Alpha")
    UiRigKey(rig, .RIGHT)
    frame(rig, {0, 0, 14, 4}, wide_columns, wide_rows, &state, {frozen = 1})
    testing.expect_value(t, state.scroll_x, TABLE_SCROLL_STEP)
    testing.expect_value(t, UiRigRow(rig, 0), "Name   a    Be")
    testing.expect_value(t, UiRigRow(rig, 1), "one    aaaa bb")
    UiRigMouse(rig, .WHEEL_RIGHT, 3, 1)
    UiRigMouse(rig, .WHEEL_RIGHT, 3, 1)
    UiRigMouse(rig, .WHEEL_RIGHT, 3, 1)
    frame(rig, {0, 0, 14, 4}, wide_columns, wide_rows, &state, {frozen = 1})
    testing.expect_value(t, state.scroll_x, 10)
    UiRigKey(rig, .LEFT)
    frame(rig, {0, 0, 14, 4}, wide_columns, wide_rows, &state, {frozen = 1, hscrollbar = true})
    testing.expect_value(t, state.scroll_x, 6)
    testing.expect_value(t, UiRigCell(rig, 7, 3).character == '━' || UiRigCell(rig, 7, 3).character == '─', true)
    // a table that fits ignores Left and Right
    state = {}
    UiRigKey(rig, .RIGHT)
    frame(rig, area, columns, rows, &state)
    testing.expect_value(t, state.scroll_x, 0)

    // a read only grid: nothing is selected, the keys are left to the program
    state = {}
    UiRigKey(rig, .DOWN)
    UiRigMouse(rig, .PRESS, 2, 2)
    frame(rig, area, columns, rows, &state, {no_selection = true})
    testing.expect_value(t, state.selected, 0)
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.bg, tui.Color{})

    // the scrollbar, wide characters and text wider than the cell, a percent column
    rows = {{"日本語日本語日本語", "1"}, {"abcdefghijklmnopqrstuvwxyz", "2"}}
    columns = {{title = "[b]Name[/]", width = TablePercent{50}}, {title = "N", width = TableFill{}}}
    state = {}
    frame(rig, {0, 0, 21, 3}, columns, rows, &state, {scrollbar = true})
    testing.expect_value(t, UiRigRow(rig, 0), "Name       N")
    testing.expect_value(t, UiRigRow(rig, 1), "日本語日…  1")
    testing.expect_value(t, UiRigRow(rig, 2), "abcdefghi… 2")

    // the scrollbar takes a column from the cells and sits under the header
    frame(rig, {0, 0, 21, 2}, columns, rows, &state, {scrollbar = true})
    testing.expect_value(t, UiRigRow(rig, 0), "Name      N")
    testing.expect_value(t, UiRigRow(rig, 1), "日本語日… 1         ┃")
    testing.expect_value(t, UiRigCell(rig, 20, 0).character, ' ')

    // empty rows, no columns, zero size
    testing.expect(t, !frame(rig, area, columns, nil, &state))
    testing.expect_value(t, UiRigRow(rig, 0), "Name    N")
    testing.expect_value(t, UiRigRow(rig, 1), "")
    testing.expect(t, !frame(rig, area, nil, rows, &state))
    testing.expect(t, !frame(rig, {0, 0, 0, 4}, columns, rows, &state))
    testing.expect(t, !frame(rig, {0, 0, 10, 0}, columns, rows, &state))
    testing.expect(t, !frame(rig, {0, 0, 10, 1}, columns, rows, &state))
    testing.expect_value(t, rig.screen.clip_count, 0)
}
