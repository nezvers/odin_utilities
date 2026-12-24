package widgets

import "core:math"
import "core:testing"
import tui ".."

GraphOptions :: struct {
    name: string,                                        // what a screen reader calls the graph; "" is "Graph"
    max_value: f64,                                      // value that fills the height; 0: the largest value shown
    gradient: []tui.Color,                               // bottom to top colors; empty: theme.accent
    downward: bool,                                      // grows from the top edge (for mirrored graphs)
}

// An area chart of braille dots: a cell is 2 samples wide and 4 dots tall, so the resolution is 2x horizontally and 4x vertically compared to
// block characters. The newest sample is on the right. It draws the cells itself, no dot storage is needed (for other shapes see `Canvas`).
Graph :: proc(ui: ^Ui, area: tui.Rect, data: []f64, options: GraphOptions = {}) {
    width, height: int = area.width, area.height
    if width <= 0 || height <= 0 || len(data) == 0 {
        return
    }
    shown: []f64 = data[max(len(data) - width * 2, 0):]
    top: f64 = options.max_value
    if top <= 0 {
        for value in shown {
            if !math.is_nan(value) {
                top = max(top, value)
            }
        }
    }
    if top <= 0 {
        top = 1
    }
    start: int = width * 2 - len(shown)                  // right aligned while the history is short
    newest: f64 = shown[len(shown) - 1]
    UiAccess(ui, {role = .CHART, name = options.name if options.name != "" else "Graph", value = f32(clamp(newest / top, 0, 1)) if !math.is_nan(newest) else 0, rect = area})

    for row in 0 ..< height {
        style: tui.Style = ui.theme.accent
        if len(options.gradient) > 0 {
            from_bottom: f64 = (f64(height - 1 - row) + 0.5) / f64(height)
            style = {fg = ChartGradient(options.gradient, 1 - from_bottom if options.downward else from_bottom)}
        }
        for column in 0 ..< width {
            bits: u8
            for half in 0 ..< 2 {
                index: int = column * 2 + half - start
                if index < 0 {
                    continue
                }
                value: f64 = shown[index]
                if math.is_nan(value) {
                    continue
                }
                dots: int = int(math.round(clamp(value / top, 0, 1) * f64(height * 4)))
                if value > 0 && dots == 0 {
                    dots = 1                             // anything not zero is visible
                }
                for sub in 0 ..< 4 {
                    // the dot's distance from the base: the bottom edge, or the top edge when downward
                    distance: int = row * 4 + sub if options.downward else (height - 1 - row) * 4 + (3 - sub)
                    if distance < dots {
                        bits |= BRAILLE_BIT[sub][half]
                    }
                }
            }
            if bits != 0 {
                tui.TuiPut(ui.t, area.x + column, area.y + row, rune(0x2800) + rune(bits), style)
            }
        }
    }
}

@(test)
GraphTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 6)
    defer UiRigDestroy(rig)

    // one row, two samples per cell: left column of dots from the first sample, right from the second
    UiRigBegin(rig)
    Graph(&rig.ui, {0, 0, 2, 1}, {4, 1, 2, 4}, {max_value = 4})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⣇⣼")

    // short history sits on the right; two rows hold 8 dots: half of 8 is the lower row full, the upper empty
    UiRigBegin(rig)
    Graph(&rig.ui, {0, 1, 3, 2}, {4, 8}, {max_value = 8})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "  ⢸")
    testing.expect_value(t, UiRigRow(rig, 2), "  ⣿")

    // downward grows from the top edge
    UiRigBegin(rig)
    Graph(&rig.ui, {0, 0, 1, 1}, {2, 2}, {max_value = 4, downward = true})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⠛")

    // a tiny value is one dot, zero and NaN none; more data than columns shows the newest
    UiRigBegin(rig)
    Graph(&rig.ui, {0, 0, 2, 1}, {0.001, 100, 1, 1000, math.nan_f64(), 0}, {max_value = 1000})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⣸")
    UiRigBegin(rig)
    Graph(&rig.ui, {0, 0, 1, 1}, {1000, 1000, 0, 4}, {max_value = 4})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "⢸")

    // a gradient colors a row by its height: the top row is nearer the end of the stops
    UiRigBegin(rig)
    Graph(&rig.ui, {0, 0, 1, 2}, {8, 8}, {max_value = 8, gradient = {tui.TuiColorRgb(0, 0, 0), tui.TuiColorRgb(200, 0, 0)}})
    UiRigEnd(rig)
    testing.expect(t, UiRigCell(rig, 0, 0).style.fg.r > UiRigCell(rig, 0, 1).style.fg.r)

    // empty data and zero size
    UiRigBegin(rig)
    Graph(&rig.ui, {0, 0, 5, 3}, {})
    Graph(&rig.ui, {0, 0, 0, 3}, {1})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "")
}

@(test)
GraphScriptTest :: proc(t: ^testing.T) {
    draw :: proc(ui: ^Ui, data: rawptr) {
        values: [3]f64 = {1, 2, 4}
        Graph(ui, {0, 0, 10, 3}, values[:], {name = "CPU"})
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 12, 4)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .CHART, "CPU")
            return ok && node.value == 1 && node.rect == tui.Rect{0, 0, 10, 3}
        }, "the graph lists its name and the newest value"),
    }
    report: Report = ScriptRun(rig, script, draw)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
