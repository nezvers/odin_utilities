#+build !js
#+private file
package demo_common

// The computer the demo runs on: processor and memory (and temperature and battery where the system tells: a laptop on Linux), a sample every half second from what the
// system counts. Nothing to press: this is what `tool/monitor` prints, as charts.

import dm ".."
import kit "../../demo_kit"
import ui "../../immediate_ui"

@(private="package")
demo_computer: kit.Demo = {
    name = "this computer",
    init = init,
    update = update,
    draw = draw,
    script = script,
}

POLL_FRAMES :: 30

screen: Screen
buffer: [HISTORY_LENGTH]dm.Sample
history: dm.History
events_log: EventLog
panels: [4]Panel
frames: int
status_buffer: [160]u8

init :: proc(ctx: ^kit.Context) {
    screen_init(&screen)
    dm.HistoryInit(&history, buffer[:], {temperature_c = 85, battery_low_percent = 10, memory_low_share = 0.05, misses = 3, throttled_share = 0.7, throttled_busy_percent = 50})
    events_log = {}
    frames = 0
    for &panel in panels { panel_init(&panel) }
    ctx.background = {17, 19, 21, 255}
    poll()
}

// The clock of the chart is the frames: a test that plays faster than real time still gets a line of points in order
poll :: proc() {
    time_s: f64 = f64(frames) / 60
    event_log_add(&events_log, time_s, dm.LocalPoll(&history, time_s))
}

update :: proc(ctx: ^kit.Context) {
    frames += 1
    if frames % POLL_FRAMES == 0 { poll() }
}

draw :: proc(ctx: ^kit.Context) {
    screen_begin(&screen, ctx)
    c: ^ui.Context = &screen.ctx
    if ui.UiWindow(c, "This computer", {0, 0}, {ui.Grow(), ui.Grow()}, {padding = ui.PaddingAll(8)}) {
        if ui.UiColumn(c, {size = {ui.Grow(), ui.Grow()}, gap = 8}) {
            ui.UiLabel(c, "The computer this program runs on")
            ui.UiLabelDim(c, status_line(status_buffer[:], &history))
            if ui.UiRow(c, {size = {ui.Grow(), ui.Grow()}, gap = 8}) {
                panel_draw(c, &panels[0], &history, .CPU_PERCENT, "Processor %", 300)
                panel_draw(c, &panels[1], &history, .MEMORY_USED_PERCENT, "Memory used %", 300)
            }
            if ui.UiRow(c, {size = {ui.Grow(), ui.Grow()}, gap = 8}) {
                panel_draw(c, &panels[2], &history, .TEMPERATURE, "Temperature C (where the system tells)", 300)
                panel_draw(c, &panels[3], &history, .BATTERY_PERCENT, "Battery % (where there is one)", 300)
            }
            for index in 0 ..< EVENT_LINES {
                line: string = event_log_line(&events_log, index)
                if line != "" { ui.UiLabelDim(c, line) }
            }
        }
    }
    screen_end(&screen)
}

script: []kit.Step = {
    kit.Wait(130),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return history.count >= 4 }, "a sample every half second"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        sample, ok := dm.HistoryLast(&history)
        return ok && .UPTIME in sample.known && sample.uptime_s > 0
    }, "the computer says how long it is up"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        sample, ok := dm.HistoryLast(&history)
        return ok && .MEMORY in sample.known && sample.memory_available_kb <= sample.memory_total_kb
    }, "the memory is a share of the whole"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return history.total[.RESTARTED] == 0 }, "a computer that runs does not restart"),
}
