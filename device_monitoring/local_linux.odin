#+build linux
package device_monitor

import "core:fmt"
import "core:os"
import "core:sys/linux"

@(private)
localRead :: proc(path: string) -> string {
    data, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil { return "" }
    return string(data)
}

@(private)
localLinux :: proc(time_s: f64) -> (sample: Sample, ok: bool) {
    sample.time_s = time_s
    if value, parsed := ParseUptime(localRead("/proc/uptime")); parsed {
        sample.uptime_s = value
        sample.known += {.UPTIME}
    } else if boot, err := linux.clock_gettime(.BOOTTIME); err == nil {
        // an app on Android may not read /proc/uptime (nor /proc/stat and /proc/loadavg: only /proc/meminfo); the kernel's boot clock is open to everyone
        sample.uptime_s = f64(boot.time_sec) + f64(boot.time_nsec) / 1e9
        sample.known += {.UPTIME}
    }
    if busy, total, parsed := ParseCpuTimes(localRead("/proc/stat")); parsed { sample.cpu_busy = busy; sample.cpu_total = total; sample.known += {.CPU} }
    if total, available, parsed := ParseMemInfo(localRead("/proc/meminfo")); parsed { sample.memory_total_kb = total; sample.memory_available_kb = available; sample.known += {.MEMORY} }
    if value, parsed := ParseLoadAvg(localRead("/proc/loadavg")); parsed { sample.load_1 = value; sample.known += {.LOAD} }
    // the zones are numbered from 0: look at the first 32, a zone that is not there reads as empty
    for zone in 0 ..< 32 {
        value, parsed := ParseTemperatures(localRead(fmt.tprintf("/sys/class/thermal/thermal_zone%d/temp", zone)))
        if !parsed { continue }
        if .TEMPERATURE not_in sample.known || value > sample.temperature_c { sample.temperature_c = value }
        sample.known += {.TEMPERATURE}
    }
    for battery in 0 ..< 2 {
        text: string = fmt.tprintf("/sys/class/power_supply/BAT%d/capacity:%s/sys/class/power_supply/BAT%d/status:%s", battery, localRead(fmt.tprintf("/sys/class/power_supply/BAT%d/capacity", battery)), battery, localRead(fmt.tprintf("/sys/class/power_supply/BAT%d/status", battery)))
        ParsePowerSupply(text, &sample)
        if .BATTERY in sample.known { break }
    }
    return sample, sample.known != {}
}
