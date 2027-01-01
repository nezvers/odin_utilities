#+private file
package demo_common

// A made up device (a phone that heats under load, drains its battery, restarts and stops answering on command) watched through the same runner, parsers and history that
// a real device uses. The controls: heat the device, restart it, cut the connection, plug it in. Charts of the processor, the temperature, the battery and the memory, the
// events the history found in a list. The script does what the person does and looks at the events.

import dm ".."
import kit "../../demo_kit"
import ui "../../immediate_ui"

@(private="package")
demo_simulated: kit.Demo = {
    name = "simulated device",
    init = init,
    update = update,
    draw = draw,
    script = script,
}

STEP_S :: 0.5           // device seconds that pass in a frame: a minute of history in a second, so that heating and a battery show
LIMITS :: dm.Limits{temperature_c = 60, battery_low_percent = 15, memory_low_share = 0.05, misses = 3, throttled_share = 0.7, throttled_busy_percent = 50}

screen: Screen
sim: dm.Simulated
buffer: [HISTORY_LENGTH]dm.Sample
history: dm.History
events_log: EventLog
panels: [4]Panel
heat: bool              // the controls
cut: bool
plugged: bool
restart_asked: bool
status_buffer: [160]u8
ids: struct { heat, restart, cut, plug: ui.Id }

init :: proc(ctx: ^kit.Context) {
    screen_init(&screen)
    dm.SimulatedInit(&sim)
    dm.HistoryInit(&history, buffer[:], LIMITS)
    events_log = {}
    for &panel in panels { panel_init(&panel) }
    heat, cut, plugged, restart_asked = false, false, false, false
    ctx.background = {17, 19, 21, 255}        // the background of the dark theme
}

update :: proc(ctx: ^kit.Context) {
    sim.load = 1 if heat else 0.15
    sim.charging = plugged
    sim.reachable = !cut
    if restart_asked {
        dm.SimulatedRestart(&sim)
        restart_asked = false
    }
    dm.SimulatedStep(&sim, STEP_S)
    events: dm.Events = dm.MonitorPoll(&history, dm.SimulatedRunner, &sim, sim.time_s)
    event_log_add(&events_log, sim.time_s, events)
}

draw :: proc(ctx: ^kit.Context) {
    screen_begin(&screen, ctx)
    c: ^ui.Context = &screen.ctx
    if ui.UiWindow(c, "Device monitor", {0, 0}, {ui.Grow(), ui.Grow()}, {padding = ui.PaddingAll(8)}) {
        if ui.UiRow(c, {size = {ui.Grow(), ui.Grow()}, gap = 12}) {
            if ui.UiColumn(c, {size = {ui.Fixed(330), ui.Grow()}, gap = 8}) {
                ui.UiLabel(c, "A phone that is made up")
                ids.heat = ui.UiId(c, "Heat the device")
                ui.UiToggle(c, "Heat the device", &heat)
                ids.plug = ui.UiId(c, "Plug in the charger")
                ui.UiToggle(c, "Plug in the charger", &plugged)
                ids.cut = ui.UiId(c, "Cut the connection")
                ui.UiToggle(c, "Cut the connection", &cut)
                ids.restart = ui.UiId(c, "Restart the device")
                if ui.UiButton(c, "Restart the device") { restart_asked = true }
                ui.UiSeparator(c)
                ui.UiLabel(c, "What the history found", .WORDS)
                for index in 0 ..< EVENT_LINES {
                    line: string = event_log_line(&events_log, index)
                    ui.UiLabelDim(c, line if line != "" else " ")
                }
                ui.UiSeparator(c)
                ui.UiLabelDim(c, status_line(status_buffer[:], &history), .WORDS)
            }
            if ui.UiColumn(c, {size = {ui.Grow(), ui.Grow()}, gap = 8}) {
                if ui.UiRow(c, {size = {ui.Grow(), ui.Grow()}, gap = 8}) {
                    panel_draw(c, &panels[0], &history, .CPU_PERCENT, "Processor %", 300)
                    panel_draw(c, &panels[1], &history, .TEMPERATURE, "Temperature C", 300)
                }
                if ui.UiRow(c, {size = {ui.Grow(), ui.Grow()}, gap = 8}) {
                    panel_draw(c, &panels[2], &history, .BATTERY_PERCENT, "Battery %", 300)
                    panel_draw(c, &panels[3], &history, .MEMORY_USED_PERCENT, "Memory used %", 300)
                }
            }
        }
    }
    screen_end(&screen)
}

script: []kit.Step = {
    kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return history.count >= 5 && history.total[.HOT] == 0 && history.total[.RESTARTED] == 0 }, "a resting device shows history and no event"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { ui.UiFocus(&screen.ctx, ids.heat); return true }, "focus the heat toggle"),
    kit.Wait(2), kit.Tap(.SPACE), kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return heat && history.total[.HOT] >= 1 && sim.temperature_c > 55 }, "a device under load gets hot and the history says so"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        sample, _ := dm.HistoryLast(&history)
        return .CPU_PERCENT in sample.known && sample.cpu_percent > 90
    }, "the processor chart shows the load the counters gave"),
    kit.Wait(40),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return history.total[.THROTTLED] >= 1 }, "a hot device that is held back is called throttled"),
    kit.Capture("heated_device"),
    kit.Wait(1),        // input of the same frame would be in the picture
    kit.Check(proc(ctx: ^kit.Context) -> bool { ui.UiFocus(&screen.ctx, ids.restart); return true }, "focus the restart button"),
    kit.Wait(2), kit.Tap(.SPACE), kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return history.total[.RESTARTED] == 1 }, "a restart is found from the uptime going down"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { ui.UiFocus(&screen.ctx, ids.cut); return true }, "focus the connection toggle"),
    kit.Wait(2), kit.Tap(.SPACE), kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return cut && history.total[.UNREACHABLE] == 1 }, "polls without an answer make the device unreachable"),
    kit.Tap(.SPACE), kit.Wait(6),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !cut && history.total[.REACHABLE_AGAIN] == 1 }, "an answer after that says it is back"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return event_log_line(&events_log, 0) != "" && events_log.count >= 4 }, "the events are in the list"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { ui.UiFocus(&screen.ctx, ids.heat); return true }, "focus the heat toggle again"),
    kit.Wait(2), kit.Tap(.SPACE), kit.Wait(200),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !heat && sim.temperature_c < 40 }, "the device cools down when the load goes"),
}
