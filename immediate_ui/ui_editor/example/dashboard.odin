package ui_editor_example

// A layout with widgets of the families: a chart, dates and a color. Their types are fields of the state; the editor shows sample values for them.

import ui "../.."
import ui_chart "../../widgets/chart"
import ui_color "../../widgets/color"
import ui_date "../../widgets/date"

DashboardState :: struct {
    since: ui_date.Date,
    until: ui_date.Date,
    sales: []ui_chart.ChartSeries,
    sales_view: ui_chart.ChartView,     // the program starts it with ui_chart.ChartViewInit
    months: []string,
    hit: ui_chart.ChartHit,
    picked: bool,
    tint: [3]f32,
}

//ui:style
@(rodata)
BOARD := ui.BoxStyle{padding = {14, 14, 14, 14}, gap = 10, width = {kind = .GROW}}

//ui:style
@(rodata)
BOARD_LINE := ui.BoxStyle{direction = .HORIZONTAL, align_y = .CENTER, gap = 8, width = {kind = .GROW}}

//ui:layout
DashboardLayout :: proc(ctx: ^ui.Context, s: ^DashboardState) {
    if ui.UiContainer(ctx, "board", &BOARD) {
        if ui.UiContainer(ctx, "dates", &BOARD_LINE) {
            ui.UiText(ctx, "from", "From")
            ui_date.UiDateField(ctx, "since", &s.since)
            ui.UiText(ctx, "to", "to")
            ui_date.UiDateField(ctx, "until", &s.until)
            if s.until.year < s.since.year { ui.UiText(ctx, "wrong", "The end is before the start") }
        }
        s.hit, s.picked = ui_chart.UiChart(ctx, "sales", &s.sales_view, s.sales, .BAR, s.months, {ui.Grow(), ui.Fixed(160)})
        ui_color.UiColorPicker(ctx, "tint", &s.tint, size = 120)
    }
}
