package monitor

// The health of this computer for a while, one line per sample and a summary: `odin run tool/monitor -- [seconds] [interval seconds] [--csv]`. The same numbers a test
// run prints at its end (`tool/test`), and what a phone gives with `cross_dev android monitor`. Exit 1 when the computer restarted during the run (a sample of an
// uptime that went down), which only happens on a machine that is being rebooted under the test.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:time"
import dm "../.."

main :: proc() {
    seconds: f64 = 10
    interval: f64 = 1
    numbers: int
    for argument in os.args[1:] {
        if value, ok := strconv.parse_f64(argument); ok {
            if numbers == 0 { seconds = value } else { interval = value }
            numbers += 1
        } else {
            fmt.eprintln("usage: odin run tool/monitor -- [seconds] [interval seconds]")
            os.exit(2)
        }
    }
    buffer: [512]dm.Sample
    history: dm.History
    dm.HistoryInit(&history, buffer[:], {temperature_c = 85, battery_temperature_c = 0, battery_low_percent = 10, memory_low_share = 0.05, misses = 3})
    started: time.Tick = time.tick_now()
    for {
        now: f64 = time.duration_seconds(time.tick_since(started))
        events: dm.Events = dm.LocalPoll(&history, now)
        line, words: [160]u8
        sample, has := dm.HistoryLast(&history)
        fmt.printfln("%6.1f s  %s%s", now, dm.SampleText(sample, line[:]) if has else "no answer", fmt.tprintf("   <- %s", dm.EventsText(events, words[:])) if events != {} else "")
        if now >= seconds { break }
        time.sleep(time.Duration(interval * f64(time.Second)))
    }
    summary: [200]u8
    fmt.println(dm.SummaryText(dm.HistorySummary(&history), summary[:]))
    if history.total[.RESTARTED] > 0 { os.exit(1) }
}
