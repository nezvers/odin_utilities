package widgets

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import tui ".."

// A horizontal progress bar filling `area` (any height), with sub-cell precision: the leading edge is drawn in eighths of a cell. `label`
// defaults to the percentage; it is centered and drawn inverted where it sits on the filled part.
Gauge :: proc(ui: ^Ui, area: tui.Rect, ratio: f64, label: Maybe(string) = nil) {
    width: int = area.width
    if width <= 0 || area.height <= 0 {
        return
    }
    clamped: f64 = clamp(ratio, 0, 1) if !math.is_nan(ratio) else 0
    eighths: int = int(math.round(clamped * f64(width * 8)))
    shown_label, labelled := label.?
    UiAccess(ui, {role = .GAUGE, name = shown_label if labelled && shown_label != "" else "Gauge", text = shown_label if labelled else fmt.tprintf("%d%%", int(math.round(clamped * 100))), value = f32(clamped), rect = area})
    full: int = eighths / 8
    part: int = eighths % 8

    fill_color: tui.Color = ui.theme.gauge_filled.fg
    track_color: tui.Color = ui.theme.gauge_empty.bg
    bar: tui.Style = {fg = fill_color, bg = track_color}
    for y in area.y ..< area.y + area.height {
        for column in 0 ..< width {
            character: rune = ' '
            switch {
            case column < full:
                character = '█'
            case column == full && part > 0:
                character = PARTIAL_BLOCK[part]
            }
            tui.TuiPut(ui.t, area.x + column, y, character, bar)
        }
    }

    text_buffer: [16]byte
    text: string = label.? or_else fmt.bprintf(text_buffer[:], "%d%%", int(math.round(clamped * 100)))
    text_width: int = min(TextCells(text), width)
    column: int = (width - text_width) / 2
    y: int = area.y + area.height / 2
    // Where the bar has a color the label takes the track color on it (dark on the bar); without one it is inverted.
    on_fill: tui.Style = {fg = track_color if track_color.kind != .DEFAULT else tui.COLOR_BLACK, bg = fill_color, attrs = {.BOLD}}
    if fill_color.kind == .DEFAULT {
        on_fill.attrs += {.REVERSE}
    }
    on_track: tui.Style = {fg = ui.theme.text.fg, bg = track_color, attrs = {.BOLD}}
    rest: string = text
    for len(rest) > 0 {
        bytes, cells := TextCluster(rest)
        character, _ := utf8.decode_rune_in_string(rest)
        rest = rest[bytes:]
        if cells == 0 {
            continue
        }
        if column + cells > width {
            break
        }
        tui.TuiPut(ui.t, area.x + column, y, character, on_fill if column < full else on_track)
        column += cells
    }
}

@(test)
GaugeTest :: proc(t: ^testing.T) {
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 4)
    defer UiRigDestroy(rig)

    // half of 10 cells is 5 full cells; the label sits in the middle and is dark on the bar, light on the track
    UiRigBegin(rig)
    Gauge(&rig.ui, {0, 0, 10, 1}, 0.5)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "███50%")
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.fg, rig.ui.theme.gauge_filled.fg)
    testing.expect_value(t, UiRigCell(rig, 0, 0).style.bg, rig.ui.theme.gauge_empty.bg)
    testing.expect_value(t, UiRigCell(rig, 4, 0).style.bg, rig.ui.theme.gauge_filled.fg)   // the "0" is on the bar
    testing.expect_value(t, UiRigCell(rig, 5, 0).style.bg, rig.ui.theme.gauge_empty.bg)    // the "%" is on the track
    testing.expect(t, .BOLD in UiRigCell(rig, 5, 0).style.attrs)

    // a part of a cell is an eighth block: 0.3 of 4 cells is 9.6 eighths, rounded to 10: one full and a quarter
    UiRigBegin(rig)
    Gauge(&rig.ui, {0, 1, 4, 1}, 0.3, "")
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 1), "█▎")

    // out of range ratios are clamped, NaN is empty, any height is filled, the label goes to the middle row
    UiRigBegin(rig)
    Gauge(&rig.ui, {0, 0, 6, 3}, 2.0, "ok")
    Gauge(&rig.ui, {10, 0, 4, 1}, math.nan_f64())
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "██████     0%")
    testing.expect_value(t, UiRigRow(rig, 1), "██ok██")
    testing.expect_value(t, UiRigRow(rig, 2), "██████")

    // a label wider than the bar is cut, a zero size draws nothing
    UiRigBegin(rig)
    Gauge(&rig.ui, {0, 0, 3, 1}, 0, "abcdef")
    Gauge(&rig.ui, {0, 2, 0, 1}, 1)
    Gauge(&rig.ui, {0, 3, 5, 0}, 1)
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "abc")
    testing.expect_value(t, UiRigRow(rig, 2), "")
    testing.expect_value(t, UiRigRow(rig, 3), "")

    // a wide character takes two cells of the label
    UiRigBegin(rig)
    Gauge(&rig.ui, {0, 0, 4, 1}, 0, "世界x")
    UiRigEnd(rig)
    testing.expect_value(t, UiRigRow(rig, 0), "世界")
}

@(test)
GaugeScriptTest :: proc(t: ^testing.T) {
    draw :: proc(ui: ^Ui, data: rawptr) {
        Gauge(ui, {2, 1, 10, 1}, 0.5, "Load")
        Gauge(ui, {2, 3, 10, 1}, 0.25)
    }
    rig: ^UiRig = new(UiRig)
    defer free(rig)
    UiRigInit(rig, 20, 5)
    defer UiRigDestroy(rig)

    script := []Step{
        Wait(2),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .GAUGE, "Load")
            return ok && node.value == 0.5 && node.text == "Load" && node.rect == tui.Rect{2, 1, 10, 1}
        }, "the labelled gauge lists its name, label and ratio"),
        Expect(proc(c: ^ScriptContext) -> bool {
            node, ok := UiAccessFind(c.ui, .GAUGE, "Gauge")
            return ok && node.value == 0.25 && node.text == "25%"
        }, "a gauge without a label lists the percentage"),
        Expect(proc(c: ^ScriptContext) -> bool {
            buffer: [256]u8
            return strings.contains(UiAccessDescribe(c.ui, buffer[:]), `gauge "Gauge" = "25%"`)
        }, "the description says gauge Gauge 25%"),
        Expect(proc(c: ^ScriptContext) -> bool { return RowHas(c, 3, "25%") }, "the percentage is drawn"),
    }
    report: Report = ScriptRun(rig, script, draw)
    for index in 0 ..< report.failure_count {
        testing.expectf(t, false, "step %d: %s", report.failures[index].step, FailureMessage(&report.failures[index]))
    }
    testing.expect(t, report.ok && report.finished)
}
