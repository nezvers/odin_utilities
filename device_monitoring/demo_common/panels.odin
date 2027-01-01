package demo_common

// A chart of one series of a History and a line of text about the device, shared by the demos.

import "core:fmt"
import dm ".."
import ui "../../immediate_ui"
import ui_chart "../../immediate_ui/widgets/chart"

HISTORY_LENGTH :: 120

Panel :: struct {
    view: ui_chart.ChartView,
    points: [HISTORY_LENGTH][2]f32,
    series: [1]ui_chart.ChartSeries,
}

panel_init :: proc(panel: ^Panel) {
    ui_chart.ChartViewInit(&panel.view)
}

// The chart of `series` of the history, x in seconds before the newest sample. It keeps its points in the panel until the frame is drawn.
panel_draw :: proc(c: ^ui.Context, panel: ^Panel, history: ^dm.History, series: dm.Series, name: string, height: f32) {
    count: int = dm.HistoryPoints(history, series, panel.points[:])
    panel.series[0] = {name = name, points = panel.points[:count]}
    ui_chart.UiChart(c, name, &panel.view, panel.series[:], .AREA, nil, {ui.Grow(), ui.Fixed(height)})
}

// "up 63 s   cpu 45 %   52.3 C   battery 88 % (discharging)   memory 1.2 GB free": only what the device told
status_line :: proc(buffer: []u8, history: ^dm.History) -> string {
    sample, ok := dm.HistoryLast(history)
    if !ok { return "no answer yet" }
    return dm.SampleText(sample, buffer)
}

// The last events as text lines, newest last
EVENT_LINES :: 6

EventLog :: struct {
    lines: [EVENT_LINES][96]u8,
    lengths: [EVENT_LINES]int,
    count: int,                     // written since the start, the line of an event is count % EVENT_LINES
}

event_log_add :: proc(log: ^EventLog, time_s: f64, events: dm.Events) {
    if events == {} { return }
    words: [64]u8
    slot: int = log.count % EVENT_LINES
    text: string = fmt.bprintf(log.lines[slot][:], "t = %.0f s: %s", time_s, dm.EventsText(events, words[:]))
    log.lengths[slot] = len(text)
    log.count += 1
}

// The line `index` of the last ones, 0 the oldest still kept
event_log_line :: proc(log: ^EventLog, index: int) -> string {
    kept: int = min(log.count, EVENT_LINES)
    if index >= kept { return "" }
    slot: int = (log.count - kept + index) % EVENT_LINES
    return string(log.lines[slot][:log.lengths[slot]])
}
