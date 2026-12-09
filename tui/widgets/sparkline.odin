package widgets

import "core:math"
import "core:testing"
import tui ".."

// Bars for the most recent values of `data`, newest on the right, one column each, scaled so `max_value` (default: the largest value shown)
// fills the area's height. Each row adds 8 levels of resolution. `style` is patched over theme.accent.
Sparkline :: proc(ui: ^Ui, area: tui.Rect, data: []f64, max_value: f64 = 0, style: tui.Style = {}) {
    width, height: int = area.width, area.height
    if width <= 0 || height <= 0 || len(data) == 0 {
        return
    }
    shown: []f64 = data[max(len(data) - width, 0):]
    top: f64 = max_value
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
    bar: tui.Style = StylePatch(ui.theme.accent, style)
    x0: int = area.x + width - len(shown)                // right aligned while there is less data than width
    for value, index in shown {
        if math.is_nan(value) {
            continue
        }
        levels: int = int(math.round(clamp(value / top, 0, 1) * f64(height * 8)))
        for row in 0 ..< height {
            level: int = clamp(levels - row * 8, 0, 8)
            if level == 0 {
                break
            }
            tui.TuiPut(ui.t, x0 + index, area.y + height - 1 - row, SPARK_LEVEL[level], bar)
        }
    }
}

@(test)
SparklineTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 4)
    defer UiRigDestroy(rig)

    // one row: the largest value is a full block, half is the middle level, zero is blank; fewer values than width sit on the right
    UiRigBegin(rig)
    Sparkline(&rig.ui, {0, 0, 8, 1}, {0, 4, 8, 2})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "     ▄█▂")
    testing.expect_value(t, UiRigCell(rig, 7, 0).style.fg, rig.ui.theme.accent.fg)

    // more data than columns: the newest values are shown
    UiRigBegin(rig)
    Sparkline(&rig.ui, {0, 0, 3, 1}, {8, 8, 8, 1, 4, 8}, 8)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "▁▄█")

    // two rows have sixteen levels: 12 of 16 is a full cell under a half cell; an own style is patched over the accent
    UiRigBegin(rig)
    Sparkline(&rig.ui, {0, 0, 2, 2}, {12, 16}, 16, {fg = tui.COLOR_RED})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "▄█")
    testing.expect_value(t, UiRigRow(rig, 1), "██")
    testing.expect_value(t, UiRigCell(rig, 0, 1).style.fg, tui.COLOR_RED)
    // 12 of 16 in two rows: bottom full, top half of the cell
    UiRigBegin(rig)
    Sparkline(&rig.ui, {0, 0, 1, 2}, {12}, 16)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "▄")
    testing.expect_value(t, UiRigRow(rig, 1), "█")

    // empty data, an all zero series, NaN and a zero size draw nothing wrong
    UiRigBegin(rig)
    Sparkline(&rig.ui, {0, 0, 5, 1}, {})
    Sparkline(&rig.ui, {0, 1, 5, 1}, {0, 0, 0})
    Sparkline(&rig.ui, {0, 2, 5, 1}, {math.nan_f64(), 1})
    Sparkline(&rig.ui, {0, 3, 0, 1}, {1, 2})
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "")
    testing.expect_value(t, UiRigRow(rig, 1), "")
    testing.expect_value(t, UiRigRow(rig, 2), "    █")
    testing.expect_value(t, UiRigRow(rig, 3), "")
}
