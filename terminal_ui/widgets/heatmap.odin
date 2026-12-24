package widgets

import "core:fmt"
import "core:math"
import "core:testing"
import tui ".."

HeatmapOptions :: struct {
    name: string,                                        // what a screen reader calls the map; "" is "Heatmap"
    min_value, max_value: Maybe(f64),                    // the ends of the scale; nil: the smallest / largest value
    gradient: []tui.Color,                               // colors from min to max; empty: a built in cold to hot one
    cell_width: int,                                     // cells across one value; 0: 2, which looks about square
    half_blocks: bool,                                   // two rows of values per terminal row (▀), for dense data
    row_labels: []string,                                // left of each row (with half_blocks: of each terminal row)
    col_labels: []string,                                // above each column; one that would overlap the previous is left out
    legend: bool,                                        // a row under the last row: min, the gradient, max
    format: string,                                      // fmt format for the values of the legend; "": "42" or "3.5"
}

// From cold to hot, for when `HeatmapOptions.gradient` is empty.
@(rodata)
HEATMAP_GRADIENT := [6]tui.Color{
    {kind = .RGB, r = 0x14, g = 0x21, b = 0x3d}, {kind = .RGB, r = 0x2a, g = 0x6f, b = 0x97}, {kind = .RGB, r = 0x61, g = 0xa5, b = 0xc2},
    {kind = .RGB, r = 0xf9, g = 0xc7, b = 0x4f}, {kind = .RGB, r = 0xf3, g = 0x72, b = 0x2c}, {kind = .RGB, r = 0xd6, g = 0x28, b = 0x28},
}

HEATMAP_LEGEND_MAX :: 24                                 // cells of the gradient bar of the legend

// A grid of values drawn as colored cells. `values` is row-major with `columns` values per row; a NaN is a missing value, drawn as a muted `·`
// (blank with half_blocks). Rows and columns past the edge of `area` are left out.
//
//   Heatmap(ui, area, load[:], 24, {col_labels = hours, row_labels = days, legend = true})
Heatmap :: proc(ui: ^Ui, area: tui.Rect, values: []f64, columns: int, options: HeatmapOptions = {}) {
    if area.width <= 0 || area.height <= 0 || columns <= 0 || len(values) == 0 {
        return
    }
    rows: int = (len(values) + columns - 1) / columns
    cell_width: int = options.cell_width if options.cell_width > 0 else 2
    UiAccess(ui, {role = .CHART, name = options.name if options.name != "" else "Heatmap", text = fmt.tprintf("%d rows, %d columns", rows, columns), rect = area})
    stops: []tui.Color = options.gradient if len(options.gradient) > 0 else HEATMAP_GRADIENT[:]

    low, high: f64 = math.INF_F64, math.NEG_INF_F64
    for value in values {
        if math.is_nan(value) {
            continue
        }
        low, high = min(low, value), max(high, value)
    }
    low = options.min_value.? or_else low
    high = options.max_value.? or_else high

    grid: tui.Rect = area
    legend: bool = options.legend && grid.height > 1 && !math.is_inf(low)
    if legend {
        grid.height -= 1                                 // a row kept for it, under the last row drawn
    }
    label_width: int
    for label in options.row_labels {
        label_width = max(label_width, TextCells(label))
    }
    if label_width > 0 {
        label_width = min(label_width + 1, grid.width)
    }
    if len(options.col_labels) > 0 && grid.height > 1 {
        next_free: int = grid.x + label_width
        for label, column in options.col_labels {
            x: int = grid.x + label_width + column * cell_width
            if x >= grid.x + grid.width {
                break
            }
            if label == "" || x < next_free {
                continue
            }
            next_free = x + TextDraw(ui.t, x, grid.y, label, ui.theme.muted, grid.x + grid.width - x) + 1
        }
        grid.y += 1
        grid.height -= 1
    }

    per_row: int = 2 if options.half_blocks else 1
    drawn: int = min(grid.height, (rows + per_row - 1) / per_row)
    if legend {
        legend_x: int = grid.x + label_width
        HeatmapLegend(ui, {legend_x, grid.y + drawn, grid.x + grid.width - legend_x, 1}, low, high, stops, options.format)
    }
    for terminal_row in 0 ..< drawn {
        row: int = terminal_row * per_row
        y: int = grid.y + terminal_row
        if terminal_row < len(options.row_labels) && label_width > 0 {
            TextDraw(ui.t, grid.x, y, options.row_labels[terminal_row], ui.theme.muted, label_width - 1)
        }
        for column in 0 ..< columns {
            x: int = grid.x + label_width + column * cell_width
            width: int = min(cell_width, grid.x + grid.width - x)
            if width <= 0 {
                break
            }
            top, has_top: = HeatmapColor(HeatmapValue(values, columns, row, column), low, high, stops)
            if !options.half_blocks {
                if !has_top {
                    tui.TuiPut(ui.t, x + (width - 1) / 2, y, '·', ui.theme.muted)
                } else {
                    tui.TuiFill(ui.t, {x, y, width, 1}, ' ', {bg = top})
                }
                continue
            }
            bottom: tui.Color
            has_bottom: bool
            if row + 1 < rows {
                bottom, has_bottom = HeatmapColor(HeatmapValue(values, columns, row + 1, column), low, high, stops)
            }
            for dx in 0 ..< width {
                switch {
                case has_top:
                    tui.TuiPut(ui.t, x + dx, y, '▀', {fg = top, bg = bottom if has_bottom else tui.COLOR_DEFAULT})
                case has_bottom:
                    tui.TuiPut(ui.t, x + dx, y, '▄', {fg = bottom})
                }
            }
        }
    }
}

@(private = "file")
HeatmapValue :: proc(values: []f64, columns: int, row: int, column: int) -> f64 {
    index: int = row * columns + column
    return values[index] if index < len(values) else math.nan_f64()
}

@(private = "file")
HeatmapColor :: proc(value: f64, low: f64, high: f64, stops: []tui.Color) -> (color: tui.Color, ok: bool) {
    if math.is_nan(value) {
        return {}, false
    }
    t: f64 = 0.5 if high <= low else (value - low) / (high - low)
    return ChartGradient(stops, t), true
}

// `lo ████ hi`: the scale, as wide as there is room for, up to 24 cells.
@(private = "file")
HeatmapLegend :: proc(ui: ^Ui, area: tui.Rect, low: f64, high: f64, stops: []tui.Color, format: string) {
    low_buffer, high_buffer: [32]byte
    low_text: string = ChartNumber(low_buffer[:], low, format)
    high_text: string = ChartNumber(high_buffer[:], high, format)
    bar_width: int = min(HEATMAP_LEGEND_MAX, area.width - TextCells(low_text) - TextCells(high_text) - 2)
    if bar_width < 2 {
        return
    }
    x: int = area.x + TextDraw(ui.t, area.x, area.y, low_text, ui.theme.muted) + 1
    for index in 0 ..< bar_width {
        t: f64 = f64(index) / f64(bar_width - 1)
        tui.TuiPut(ui.t, x + index, area.y, ' ', {bg = ChartGradient(stops, t)})
    }
    TextDraw(ui.t, x + bar_width + 1, area.y, high_text, ui.theme.muted)
}

@(test)
HeatmapTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 40, 10)
    defer UiRigDestroy(rig)

    red: tui.Color = tui.TuiColorRgb(255, 0, 0)
    blue: tui.Color = tui.TuiColorRgb(0, 0, 255)
    stops: [2]tui.Color = {blue, red}

    // 2x3 values, 2 cells per value: the lowest is the first stop, the highest the last; blanks keep their text
    values: [6]f64 = {0, 5, 10, 10, 5, 0}
    UiRigBegin(rig)
    Heatmap(&rig.ui, {0, 0, 6, 2}, values[:], 3, {gradient = stops[:]})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.bg, blue)
    testing.expect_value(t, UiRigCell(rig, 1, 0).style.bg, blue)
    testing.expect_value(t, UiRigCell(rig, 4, 0).style.bg, red)
    middle: tui.Color = UiRigCell(rig, 2, 0).style.bg
    testing.expect(t, middle.r > 100 && middle.r < 160 && middle.b > 100 && middle.b < 160)
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.bg, red)
    testing.expect_value(t, UiRigRow(rig, 0), "")

    // a NaN is a muted dot in the middle of its cells; a value outside min/max is clamped
    nan_values: [2]f64 = {math.nan_f64(), 100}
    UiRigBegin(rig)
    Heatmap(&rig.ui, {0, 3, 8, 1}, nan_values[:], 2, {gradient = stops[:], cell_width = 3, max_value = 10, min_value = 0})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), " ·")
    testing.expect_value(t, UiRigCell(rig, 1, 3).style.fg, rig.ui.theme.muted.fg)
    testing.expect_value(t, UiRigCell(rig, 3, 3).style.bg, red)

    // labels: rows on the left, columns above (an overlapping one is dropped), the legend under the rows
    labels_rows: [2]string = {"mon", "tue"}
    labels_cols: [3]string = {"a", "b", "c"}
    UiRigBegin(rig)
    Heatmap(&rig.ui, {0, 5, 20, 5}, values[:], 3, {gradient = stops[:], row_labels = labels_rows[:], col_labels = labels_cols[:], legend = true, cell_width = 1})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 5), "    a c")
    testing.expect_value(t, UiRigRow(rig, 6), "mon")
    testing.expect_value(t, UiRigRow(rig, 7), "tue")
    testing.expect_value(t, UiRigCell(rig, 4, 6).style.bg, blue)
    testing.expect_value(t, UiRigRow(rig, 8), "    0             10")

    // half blocks: two value rows per terminal row (top as the glyph color, bottom as the background); a missing top shows the bottom
    half: [4]f64 = {0, 10, math.nan_f64(), 10}
    UiRigBegin(rig)
    Heatmap(&rig.ui, {20, 0, 4, 2}, half[:], 2, {gradient = stops[:], half_blocks = true, cell_width = 1})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "                    ▀▀")
    testing.expect_value(t, UiRigCell(rig, 20, 0).character, '▀')
    testing.expect_value(t, UiRigCell(rig, 20, 0).style.fg, blue)
    testing.expect_value(t, UiRigCell(rig, 20, 0).style.bg, tui.COLOR_DEFAULT)      // the row under it is missing: NaN
    testing.expect_value(t, UiRigCell(rig, 21, 0).style.fg, red)
    testing.expect_value(t, UiRigCell(rig, 21, 0).style.bg, red)

    // empty values, zero columns, zero size and a legend with no room draw nothing
    UiRigBegin(rig)
    Heatmap(&rig.ui, {0, 0, 10, 3}, {}, 3)
    Heatmap(&rig.ui, {0, 0, 10, 3}, values[:], 0)
    Heatmap(&rig.ui, {0, 0, 0, 3}, values[:], 3)
    Heatmap(&rig.ui, {0, 0, 10, 1}, values[:], 3, {legend = true})   // one row: the legend is not asked for
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "")
}

@(test)
HeatmapScriptTest :: proc(t: ^testing.T) {
    draw :: proc(ui: ^Ui, data: rawptr) {
        values: [6]f64 = {1, 2, 3, 4, 5, 6}
        Heatmap(ui, {0, 0, 12, 3}, values[:], 3)
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 12, 4)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .CHART, "Heatmap")
            return ok && node.text == "2 rows, 3 columns"
        }, "the heat map lists its size"),
    }
    report: Report = ScriptRun(rig, script, draw)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
