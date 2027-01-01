package main

// The phone during an `--android` run, from `device_monitoring`: a thread asks it for a sample every few seconds (one `adb shell` round trip, beside the ssh of the tests) and
// keeps the events with the time they happened. The end of the run says what the phone did: a restart in the middle of a long run (2027-01-01: a kernel panic in the Mali
// driver ended a page check) is named with its time instead of showing up as an ssh error, and a phone that got warm says so, since a hot phone throttles and the tests
// after it measure the heat.

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import cross "../../cross_platform_development"
import dm "../../device_monitoring"

PHONE_WATCH_EVERY :: 10 * time.Second
PHONE_WATCH_EVENTS :: 24

Phone_Event :: struct {
    time_s: f64,
    events: dm.Events,
}

Phone_Watch :: struct {
    thread: ^thread.Thread,
    stop: bool,                      // atomic
    monitor: cross.Android_Monitor,
    buffer: [64]dm.Sample,
    history: dm.History,
    started: time.Tick,
    log: [PHONE_WATCH_EVENTS]Phone_Event,
    logged: int,
}

phoneWatchStart :: proc(watch: ^Phone_Watch, link: cross.Termux_Link) {
    watch.monitor = {adb = link.adb, serial = link.serial}
    watch.started = time.tick_now()
    dm.HistoryInit(&watch.history, watch.buffer[:])
    watch.thread = thread.create_and_start_with_data(watch, phoneWatchLoop)
}

@(private = "file")
phoneWatchLoop :: proc(data: rawptr) {
    watch: ^Phone_Watch = cast(^Phone_Watch)data
    for !sync.atomic_load(&watch.stop) {
        now: f64 = time.duration_seconds(time.tick_since(watch.started))
        events: dm.Events = dm.MonitorPoll(&watch.history, cross.AndroidMonitorRunner, &watch.monitor, now)
        if events != {} { phoneWatchNote(watch, now, events) }
        free_all(context.temp_allocator)
        for waited: time.Duration; waited < PHONE_WATCH_EVERY && !sync.atomic_load(&watch.stop); waited += 100 * time.Millisecond {
            time.sleep(100 * time.Millisecond)
        }
    }
}

// Only the thread that polls writes the log, and the main thread reads it after the join
phoneWatchNote :: proc(watch: ^Phone_Watch, time_s: f64, events: dm.Events) {
    if watch.logged >= PHONE_WATCH_EVENTS { return }
    watch.log[watch.logged] = {time_s, events}
    watch.logged += 1
}

// Stops the watch and prints what the phone did. Returns how many failures it adds: a restart in the middle of a run makes what ran around it worth little.
phoneWatchEnd :: proc(watch: ^Phone_Watch) -> (failures: int) {
    sync.atomic_store(&watch.stop, true)
    thread.join(watch.thread)
    thread.destroy(watch.thread)
    if watch.history.polls == 0 { return }
    text: [240]u8
    fmt.printfln("phone during the run: %s", dm.SummaryText(dm.HistorySummary(&watch.history), text[:]))
    for index in 0 ..< watch.logged {
        words: [96]u8
        fmt.printfln("  at %.0f s: %s", watch.log[index].time_s, dm.EventsText(watch.log[index].events, words[:]))
    }
    if watch.history.total[.RESTARTED] > 0 {
        fmt.printfln("FAIL the phone restarted %d time(s) during the run: the results around it are not to be trusted (`adb shell dumpsys dropbox --print SYSTEM_LAST_KMSG` has the kernel log)", watch.history.total[.RESTARTED])
        failures += 1
    }
    return
}

@(test)
test_a_restart_in_the_log_of_the_phone_watch_is_a_failure :: proc(t: ^testing.T) {
    watch: Phone_Watch
    dm.HistoryInit(&watch.history, watch.buffer[:])
    sim: dm.Simulated
    dm.SimulatedInit(&sim)
    dm.SimulatedStep(&sim, 10)
    sample, _ := dm.SimulatedSample(&sim)
    dm.HistoryAdd(&watch.history, sample)
    dm.SimulatedRestart(&sim)
    dm.SimulatedStep(&sim, 5)
    sample, _ = dm.SimulatedSample(&sim)
    events: dm.Events = dm.HistoryAdd(&watch.history, sample)
    phoneWatchNote(&watch, sim.time_s, events)
    testing.expect_value(t, watch.logged, 1)
    testing.expect(t, .RESTARTED in watch.log[0].events)
    testing.expect_value(t, watch.history.total[.RESTARTED], 1)
}
