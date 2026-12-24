package widgets

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import tui ".."

Bar :: struct {
    label: string,                                       // under the bar (vertical) or left of it (horizontal); may be empty
    value: f64,                                          // negative values draw as 0
}

BarChartOptions :: struct {
    name: string,                                        // what a screen reader calls the chart; "" is "Bar chart"
    max_value: f64,                                      // value that fills the length; 0: the largest value
    horizontal: bool,                                    // bars grow to the right, labels on the left
    bar_width: int,                                      // cells across a bar; 0: vertical shares the width, horizontal is 1 row
    gap: Maybe(int),                                     // cells between bars; nil: 1 vertical, 0 horizontal
    gradient: []tui.Color,                               // colors from the base of a bar to its tip; empty: theme.accent
    colors: []tui.Style,                                 // colors[i] for bar i, patched over theme.accent (bars past its end use the gradient)
    format: string,                                      // fmt format for the values, "%.0f°C"; "": "42" or "3.5"
    hide_values: bool,
}

// Bars with labels and values, next to gauge / sparkline / graph. The tip of each bar is drawn in eighths of a cell. Vertical bars go left to
// right with their value above and label below; horizontal ones top to bottom with the label on the left and the value after the tip. Bars
// that do not fit are left out.
//
//   BarChart(ui, area, {{"Cairo", 31}, {"Lima", 27}}, {format = "%.0f°"})
BarChart :: proc(ui: ^Ui, area: tui.Rect, bars: []Bar, options: BarChartOptions = {}) {
    if area.width <= 0 || area.height <= 0 || len(bars) == 0 {
        return
    }
    top: f64 = options.max_value
    if top <= 0 {
        for bar in bars {
            top = max(top, bar.value)
        }
    }
    if top <= 0 {
        top = 1
    }
    UiAccess(ui, {role = .CHART, name = options.name if options.name != "" else "Bar chart", text = fmt.tprintf("%d bars", len(bars)), rect = area})
    if options.horizontal {
        BarChartHorizontal(ui, area, bars, top, options)
    } else {
        BarChartVertical(ui, area, bars, top, options)
    }
}

@(private = "file")
BarChartVertical :: proc(ui: ^Ui, area: tui.Rect, bars: []Bar, top: f64, options: BarChartOptions) {
    count: int = len(bars)
    gap: int = max(options.gap.? or_else 1, 0)
    bar_width: int = options.bar_width
    if bar_width <= 0 {
        bar_width = max((area.width + gap) / count - gap, 1)
    }
    has_labels: bool
    for bar in bars {
        has_labels ||= bar.label != ""
    }

    // Rows: the value row on top (so the value of the tallest bar fits), the bars, the label row at the bottom.
    value_rows: int = 0 if options.hide_values else 1
    label_rows: int = 1 if has_labels else 0
    bar_height: int = area.height - value_rows - label_rows
    if bar_height <= 0 {
        value_rows, label_rows = 0, 0
        bar_height = area.height
    }
    base: int = area.y + value_rows + bar_height - 1     // the bottom row of the bars

    text: [48]byte
    for bar, index in bars {
        x: int = area.x + index * (bar_width + gap)
        if x + bar_width > area.x + area.width {
            break
        }
        levels: int = int(math.round(clamp(bar.value / top, 0, 1) * f64(bar_height * 8)))
        if bar.value > 0 && levels == 0 {
            levels = 1                                   // anything not zero is visible
        }
        for row in 0 ..< bar_height {
            level: int = clamp(levels - row * 8, 0, 8)
            if level == 0 {
                break
            }
            style: tui.Style = BarChartStyle(ui, index, options, (f64(row) + 0.5) / f64(bar_height))
            for column in 0 ..< bar_width {
                tui.TuiPut(ui.t, x + column, base - row, SPARK_LEVEL[level], style)
            }
        }
        // A number cut short would be a wrong number: it is left out instead.
        value: string = ChartNumber(text[:], bar.value, options.format)
        UiAccess(ui, {role = .LIST_ITEM, name = bar.label, text = strings.clone(value, context.temp_allocator), value = f32(clamp(bar.value / top, 0, 1)), rect = {x, area.y, bar_width, area.height}})
        if value_rows > 0 && TextCells(value) <= bar_width {
            BarChartCentered(ui, x, base - (levels + 7) / 8, bar_width, value, ui.theme.text)
        }
        if label_rows > 0 {
            BarChartCentered(ui, x, base + 1, bar_width, bar.label, ui.theme.muted)
        }
    }
}

@(private = "file")
BarChartHorizontal :: proc(ui: ^Ui, area: tui.Rect, bars: []Bar, top: f64, options: BarChartOptions) {
    gap: int = max(options.gap.? or_else 0, 0)
    bar_height: int = max(options.bar_width, 1)
    text: [48]byte

    // Columns: the labels (as wide as the widest, up to a third of the area), the bars, then room for the widest value after the longest bar.
    label_width, value_width: int
    for bar in bars {
        label_width = max(label_width, TextCells(bar.label))
        if !options.hide_values {
            value_width = max(value_width, TextCells(ChartNumber(text[:], bar.value, options.format)))
        }
    }
    label_width = min(label_width, area.width / 3)
    x0: int = area.x + (label_width + 1 if label_width > 0 else 0)
    bar_width: int = area.x + area.width - x0 - (value_width + 1 if value_width > 0 else 0)
    if bar_width <= 0 {
        return
    }

    for bar, index in bars {
        y: int = area.y + index * (bar_height + gap)
        if y + bar_height > area.y + area.height {
            break
        }
        eighths: int = int(math.round(clamp(bar.value / top, 0, 1) * f64(bar_width * 8)))
        if bar.value > 0 && eighths == 0 {
            eighths = 1
        }
        full: int = eighths / 8
        part: int = eighths % 8
        tip: int = full + (1 if part > 0 else 0)
        for row in y ..< y + bar_height {
            for column in 0 ..< tip {
                character: rune = '█' if column < full else PARTIAL_BLOCK[part]
                tui.TuiPut(ui.t, x0 + column, row, character, BarChartStyle(ui, index, options, (f64(column) + 0.5) / f64(bar_width)))
            }
        }
        middle: int = y + bar_height / 2 if bar_height > 1 else y
        UiAccess(ui, {role = .LIST_ITEM, name = bar.label, text = strings.clone(ChartNumber(text[:], bar.value, options.format), context.temp_allocator), value = f32(clamp(bar.value / top, 0, 1)), rect = {area.x, y, area.width, bar_height}})
        if label_width > 0 {
            TextDrawEllipsis(ui.t, area.x, middle, bar.label, ui.theme.muted, label_width)
        }
        if value_width > 0 {
            TextDraw(ui.t, x0 + tip + 1, middle, ChartNumber(text[:], bar.value, options.format), ui.theme.text, value_width)
        }
    }
}

// The style of bar `index` at `t` (0 is the base, 1 the tip of a full length bar).
@(private = "file")
BarChartStyle :: proc(ui: ^Ui, index: int, options: BarChartOptions, t: f64) -> tui.Style {
    if index < len(options.colors) {
        return StylePatch(ui.theme.accent, options.colors[index])
    }
    if len(options.gradient) > 0 {
        return {fg = ChartGradient(options.gradient, t)}
    }
    return ui.theme.accent
}

// `text` centered in the `width` cells from x; cut off when it is wider.
@(private = "file")
BarChartCentered :: proc(ui: ^Ui, x: int, y: int, width: int, text: string, style: tui.Style) {
    if text == "" {
        return
    }
    cells: int = min(TextCells(text), width)
    TextDraw(ui.t, x + (width - cells) / 2, y, text, style, width)
}

@(test)
BarChartTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 30, 8)
    defer UiRigDestroy(rig)

    // vertical: value above each bar, label under it, the tallest fills the bar rows (6 here), half of it is 3 rows
    UiRigBegin(rig)
    BarChart(&rig.ui, {0, 0, 7, 8}, {{"a", 4}, {"b", 2}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), " 4")
    testing.expect_value(t, UiRigRow(rig, 1), "███")
    testing.expect_value(t, UiRigRow(rig, 3), "███  2")
    testing.expect_value(t, UiRigRow(rig, 4), "███ ███")
    testing.expect_value(t, UiRigRow(rig, 6), "███ ███")
    testing.expect_value(t, UiRigRow(rig, 7), " a   b")
    testing.expect_value(t, UiRigCell(rig, 0, 6).style.fg, rig.ui.theme.accent.fg)

    // a small value is still seen (one eighth), a zero value is not
    UiRigBegin(rig)
    BarChart(&rig.ui, {10, 0, 9, 4}, {{"", 1000}, {"", 1}, {"", 0}}, {hide_values = true, bar_width = 1, gap = 1})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 3), "          █ ▁")

    // horizontal: labels left, bars growing right, the value after the tip; tips are in eighths
    UiRigBegin(rig)
    BarChart(&rig.ui, {0, 0, 20, 2}, {{"cpu", 8}, {"mem", 4}}, {horizontal = true, max_value = 8})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "cpu ██████████████ 8")
    testing.expect_value(t, UiRigRow(rig, 1), "mem ███████ 4")

    // colors per bar and a gradient with RGB stops
    UiRigBegin(rig)
    BarChart(&rig.ui, {0, 0, 4, 3}, {{"", 1}, {"", 1}}, {hide_values = true, bar_width = 1, gap = 1,
        colors = {{fg = tui.COLOR_RED}}, gradient = {tui.TuiColorRgb(0, 0, 0), tui.TuiColorRgb(200, 100, 0)}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigCell(rig, 0, 2).style.fg, tui.COLOR_RED)
    top_color: tui.Color = UiRigCell(rig, 2, 0).style.fg
    testing.expect_value(t, top_color.kind, tui.ColorKind.RGB)
    testing.expect(t, top_color.r > 100)                  // near the tip of the gradient

    // a value text wider than its bar is left out, a label wider is cut
    UiRigBegin(rig)
    BarChart(&rig.ui, {0, 0, 3, 4}, {{"abcdef", 12345}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "")
    testing.expect_value(t, UiRigRow(rig, 3), "abc")

    // bars past the right edge, an empty list, zero size
    UiRigBegin(rig)
    BarChart(&rig.ui, {0, 0, 5, 3}, {{"a", 1}, {"b", 1}, {"c", 1}}, {bar_width = 2, hide_values = true})
    BarChart(&rig.ui, {0, 5, 5, 3}, {})
    BarChart(&rig.ui, {0, 5, 0, 3}, {{"a", 1}})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "██ ██")
    testing.expect_value(t, UiRigRow(rig, 2), "a  b")
    testing.expect_value(t, UiRigRow(rig, 5), "")
}

@(test)
BarChartScriptTest :: proc(t: ^testing.T) {
    draw :: proc(ui: ^Ui, data: rawptr) {
        bars: [2]Bar = {{"Cairo", 10}, {"Lima", 5}}
        BarChart(ui, {0, 0, 24, 6}, bars[:], {name = "Cities", bar_width = 6})
        BarChart(ui, {0, 8, 24, 2}, bars[:], {horizontal = true})
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 24, 10)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool { return ThingShown(c, .CHART, "Cities") && ThingShown(c, .CHART, "Bar chart") }, "both charts list themselves"),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .LIST_ITEM, "Lima")
            return ok && node.value == 0.5 && node.text == "5"
        }, "a bar lists its label, value and share of the largest"),
        Expect(proc(c: ^ScriptContext) -> bool { return TextShown(c, 0, "Cairo") && RowHas(c, 0, "10") }, "the label and the value are drawn"),
    }
    report: Report = ScriptRun(rig, script, draw)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
