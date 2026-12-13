#+private file
package demo_common

// A table of a hundred thousand rows: only the rows in view are declared, so it costs what a table of twenty rows costs. A click on a header sorts (ascending, descending, back to the order of the data),
// the edge of a header is dragged to resize the column, a click selects a row, the keys, the wheel and the scrollbar move through the rows. The program sorts its own list of row numbers when the
// table says the sorting changed; the table only draws the rows it is told to.

import "core:fmt"
import "core:slice"
import ui ".."
import kit "../../demo_kit"

@(private="package")
demo_table: kit.Demo = {
    name = "table",
    init = init,
    draw = draw,
    script = script,
}

ROWS :: 100000

KINDS: [5]string = {"audio", "image", "text", "binary", "folder"}

State :: struct {
    app: UiDemo,
    table: ui.Table,
    order: [ROWS]int,
    activated_cell: int,
}

state: State
sorting_column: int
sorting_descending: bool

sizeOf :: proc(row: int) -> int {
    return (row * 7919) % 100000
}

keyOf :: proc(row: int, column: int) -> int {
    switch column {
    case 1: return sizeOf(row)
    case 2: return row % len(KINDS)
    }
    return row
}

init :: proc(ctx: ^kit.Context) {
    state = {}
    ui_demo_init(&state.app)
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme (ui_default.THEME_DARK)
    ui.TableInit(&state.table, {{name = "Name", width = 200}, {name = "Size", width = 120}, {name = "Kind", width = 140}, {name = "Path", width = 260}})
    state.table.reorderable = true
    for i in 0 ..< ROWS { state.order[i] = i }
    // type-ahead reads the text of the column the table says (Kind below: the Name column starts with "file_" in every row)
    state.table.type_column = 3
    state.table.list.labels = proc(row: int, column: int, data: rawptr) -> string {
        item: int = state.order[row]
        switch column {
        case 0: return fmt.tprintf("file_%06d.dat", item)
        case 1: return fmt.tprintf("%d", sizeOf(item))
        case 2: return KINDS[item % len(KINDS)]
        }
        return fmt.tprintf("/data/%s/file_%06d.dat", KINDS[item % len(KINDS)], item)
    }
}

sortRows :: proc() {
    sorting_column, sorting_descending = state.table.sort_column, state.table.sort_descending
    if sorting_column == ui.VIRTUAL_NONE {
        for i in 0 ..< ROWS { state.order[i] = i }
        return
    }
    slice.stable_sort_by(state.order[:], proc(a: int, b: int) -> bool {
        key_a, key_b: int = keyOf(a, sorting_column), keyOf(b, sorting_column)
        return key_a > key_b if sorting_descending else key_a < key_b
    })
}

// A double click on the edge of a header: the column gets as wide as its widest cell (every row is measured once: the table only declares the rows in view)
fitColumn :: proc(c: ^ui.Context, column: int) {
    widest: f32 = ui.UiTextWidth(c, state.table.columns[column].name) + 24          // the name and the arrow of the sorting
    buffer: [64]u8
    for row in 0 ..< ROWS {
        text: string
        switch column {
        case 0: text = fmt.bprintf(buffer[:], "file_%06d.dat", row)
        case 1: text = fmt.bprintf(buffer[:], "%d", sizeOf(row))
        case 2: text = KINDS[row % len(KINDS)]
        case 3: text = fmt.bprintf(buffer[:], "/data/%s/file_%06d.dat", KINDS[row % len(KINDS)], row)
        }
        widest = max(widest, ui.UiTextWidth(c, text))
    }
    ui.TableFit(&state.table, column, widest)
}

draw :: proc(ctx: ^kit.Context) {
    ui_demo_begin(&state.app, ctx)
    c: ^ui.Context = &state.app.ctx
    if ui.UiPanel(c, "table demo", {size = {ui.Fixed(640), ui.Fit()}, direction = .TOP_TO_BOTTOM, padding = ui.PaddingAll(10), gap = 8}) {
        if ui.UiTable(c, "Files", &state.table, ROWS, 24, {ui.Fixed(600), ui.Fixed(300)}) {
            if state.table.sort_changed { sortRows() }
            if state.table.fit != ui.VIRTUAL_NONE { fitColumn(c, state.table.fit) }
            for row in state.table.list.first ..< state.table.list.last {
                item: int = state.order[row]
                if ui.UiTableRow(c, &state.table, row) {
                    for place in 0 ..< state.table.column_count {
                        column: int = ui.TableColumnAt(&state.table, place)
                        switch column {
                        case 0: ui.UiTableText(c, &state.table, 0, ui.UiFormat(c, "file_%06d.dat", item))
                        case 1: ui.UiTableText(c, &state.table, 1, ui.UiFormat(c, "%d", sizeOf(item)))
                        case 2: ui.UiTableText(c, &state.table, 2, KINDS[item % len(KINDS)])
                        case 3: ui.UiTableText(c, &state.table, 3, ui.UiFormat(c, "/data/%s/file_%06d.dat", KINDS[item % len(KINDS)], item))
                        }
                    }
                }
            }
        }
        if state.table.cell_activated { state.activated_cell = state.table.cell }
        ui.UiLabelf(c, "%d rows, the table declares %d of them", ROWS, state.table.list.last - state.table.list.first)
    }
    ui_demo_end(&state.app)
}

// the table is at (10, 10): the header 28 high, the rows 24 high from y 38; the columns 200, 120, 140 wide
script: []kit.Step = {
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.table.list.first == 0 && state.table.list.last > 8 && state.table.list.last < 20
    }, "only the rows in view are declared"),
    kit.Click({240, 24}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.table.sort_column == 1 && sizeOf(state.order[0]) <= sizeOf(state.order[1]) && sizeOf(state.order[1]) <= sizeOf(state.order[ROWS - 1])
    }, "a click on Size sorted ascending"),
    kit.Click({240, 24}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return state.table.sort_descending && sizeOf(state.order[0]) >= sizeOf(state.order[1]) && sizeOf(state.order[0]) > sizeOf(state.order[ROWS - 1])
    }, "the second click: descending"),
    kit.Click({240, 24}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.sort_column == ui.VIRTUAL_NONE && state.order[0] == 0 && state.order[ROWS - 1] == ROWS - 1 }, "the third: the order of the data"),
    kit.Click({60, 24}),
    kit.Click({60, 24}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.sort_descending && state.order[0] == ROWS - 1 }, "Name descending: the last row is first"),
    kit.MoveTo({207, 24}),
    kit.Wait(3),
    kit.Drag({207, 24}, {247, 24}, 8),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.columns[0].width == 240 }, "the edge of the header made the column 40 pixels wider"),
    kit.Click({60, 38 + 24 * 3 + 6}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.list.selected == 3 }, "a click selected the fourth row"),
    // type-ahead: the list is given the kind of each row as its label, so a letter selects the next row of that kind ("binary"; the rows 4 and 5 are other kinds)
    kit.Type("b"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        selected: int = state.table.list.selected
        return selected == 6 && KINDS[state.order[selected] % len(KINDS)] == "binary"
    }, "typing b selected the next row of the kind binary"),
    kit.Type("b"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.list.selected == 11 }, "typing b again went to the next one, five rows on"),
    // without a chosen column type-ahead reads the sorted one: the table is sorted by Name, and every name starts with "f", so the letter goes one row on (a kind
    // would not start with it)
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.table.type_column = 0
        return state.table.sort_column == 0
    }, "the table is sorted by Name: type-ahead reads it now"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.app.ctx.type_idle = 10; return true }, "a pause: a new prefix"),
    kit.Type("f"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.list.selected == 12 }, "typing f went to the next row: the sorted column is read"),
    // sorted by Kind (the third header, x 370 to 510): the sorted column is Kind now, so "b" goes to the first binary row, after the audio, image and text ones
    kit.Click({440, 24}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.sort_column == 2 && !state.table.sort_descending }, "a click on Kind sorted by it"),
    kit.Click({60, 38 + 6}),                    // the click on the header took the focus: a row gives it back to the table
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.app.ctx.type_idle = 10; return true }, "a pause: a new prefix"),
    kit.Type("b"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        selected: int = state.table.list.selected
        return selected == ROWS / len(KINDS) * 3 && KINDS[state.order[selected] % len(KINDS)] == "binary"
    }, "typing b read the sorted Kind column: the first binary row (the kinds sort in the order of KINDS, binary is the fourth)"),
    // the sorting of the rest of the script again: Name descending
    kit.Click({60, 24}),
    kit.Click({60, 24}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.table.type_column = 3
        state.table.list.selected = 11
        state.table.list.reveal = true
        return state.table.sort_column == 0 && state.table.sort_descending
    }, "Name descending again, back to the Kind column for type-ahead"),
    kit.MoveTo({60, 150}),
    kit.Wait(3),
    kit.Scroll(-4),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.list.first > 0 }, "the wheel scrolled"),
    kit.Tap(.END),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.list.selected == ROWS - 1 && state.table.list.last == ROWS }, "End went to the last row and the view followed"),
    kit.Capture("table"),
    kit.Wait(1),
    // a header dragged to another place moves its column (and does not sort): Size goes first, then back
    kit.Drag({300, 24}, {60, 24}, 8),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return ui.TableColumnAt(&state.table, 0) == 1 && ui.TableColumnAt(&state.table, 1) == 0 && state.table.sort_column == 0
    }, "dragging the Size header to the left moved the column and kept the sorting"),
    kit.Drag({60, 24}, {300, 24}, 8),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.TableColumnAt(&state.table, 0) == 0 && ui.TableColumnAt(&state.table, 1) == 1 }, "and back"),
    kit.KeyDownStep(.LEFT_SHIFT),
    kit.Wait(1),
    kit.MoveTo({300, 150}),
    kit.Wait(2),
    kit.Scroll(-4),
    kit.Wait(3),
    kit.KeyUpStep(.LEFT_SHIFT),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        x: f32 = ui.UiTableScrollX(&state.app.ctx, &state.table)
        return x > 80 && state.table.content_width == 760
    }, "shift and the wheel scrolled the columns sideways"),
    kit.Capture("table_sideways"),
    kit.Wait(1),
    // a double click on the edge of a header fits the column to its widest cell: Size is 120 wide and its numbers are narrower
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        ui.UiTableScrollSet(&state.app.ctx, &state.table, 0)
        return true
    }, "scroll back to the first column"),
    kit.Wait(3),
    kit.MoveTo({367, 24}),
    kit.Wait(3),
    kit.Click({367, 24}),
    kit.Click({367, 24}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.columns[1].width < 100 && state.table.columns[1].width > 40 }, "a double click on the edge fitted the Size column to its cells"),
    // the keys inside of a row: the current cell is marked, left and right move it, Enter tells which cell (a program toggles or edits there)
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.table.cells = true
        return true
    }, "the cells of a row can be moved to"),
    kit.Wait(40),
    kit.Click({280, 98}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.list.selected == state.table.list.first + 2 && state.table.cell == 1 }, "a click selected the third row in view and set the cell under the pointer"),
    kit.Tap(.RIGHT),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.table.cell == 2 }, "right moved to the next cell"),
    kit.Capture("table_cells"),
    kit.Wait(1),
    kit.Tap(.ENTER),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.activated_cell == 2 }, "Enter activated the current cell"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return ui.UiProblems(&state.app.ctx) == {} }, "the frames had no problems"),
}
