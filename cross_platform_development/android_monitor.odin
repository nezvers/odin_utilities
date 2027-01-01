#+build !js
package cross_dev

// The health of a phone (uptime, processor, memory, temperature, battery) through adb, with `device_monitoring`: one `adb shell` round trip runs the probe script and the
// parsers of that library read it. `AndroidMonitor` is the `data` of the runner; a program that watches a phone keeps a `device_monitor.History` of its own.

import "core:fmt"
import dm "../device_monitoring"

Android_Monitor :: struct {
    adb: string,
    serial: string,
}

// A `device_monitor.Runner` for a phone: `data` is a `^Android_Monitor`
AndroidMonitorRunner :: proc(data: rawptr, script: string) -> (output: string, ok: bool) {
    monitor: ^Android_Monitor = cast(^Android_Monitor)data
    return AndroidRun(monitor.adb, monitor.serial, "shell", script)
}

// One look at the phone; `ok` is false when it does not answer (or answered with nothing the probe knows)
AndroidSample :: proc(adb: string, device: Android_Device, time_s: f64 = 0) -> (sample: dm.Sample, ok: bool) {
    monitor: Android_Monitor = {adb = adb, serial = device.serial}
    return dm.RunnerSample(AndroidMonitorRunner, &monitor, time_s)
}

// A phone this hot throttles its processor and graphics chip: frame times measured then say more about the heat than about the page. The battery thermistor is read
// (`dumpsys battery`), it is what the phone's own limits use, and it stays well below the chip.
PHONE_WARM_C :: 40

// "" when the phone is cool or does not answer, else a note for the end of a report
AndroidWarmNote :: proc(adb: string, device: Android_Device) -> string {
    sample, ok := AndroidSample(adb, device)
    if !ok { return "" }
    if .BATTERY_TEMPERATURE in sample.known && sample.battery_temperature_c >= PHONE_WARM_C {
        return fmt.tprintf(" (the phone is warm, %.1f C: a slow frame may be the heat)", sample.battery_temperature_c)
    }
    if .TEMPERATURE in sample.known && sample.temperature_c >= dm.LIMITS_DEFAULT.temperature_c {
        return fmt.tprintf(" (the phone is hot, %.1f C: a slow frame may be the heat)", sample.temperature_c)
    }
    return ""
}
