package device_monitor

// The health of a machine that code is tried on (a phone, a handheld, an old PC, this computer) as numbers over time: uptime, processor load, memory, temperature,
// battery. Three parts, none of them allocates (the caller gives the buffers) and none of them needs a window or a framework:
//
//   1. parsers of what a shell prints (`/proc/uptime`, `/proc/stat`, `/proc/meminfo`, thermal zones, `dumpsys battery`, sysfs power supplies), pure text to numbers
//   2. `History`, a ring of the last samples that also says what happened (a restart, a hot device, a low battery, a device that stopped answering)
//   3. where a sample comes from: a `Runner` (a proc that runs a shell script on the device and gives its text back: adb, ssh, a local shell), `LocalSample` for the
//      computer the program runs on, and `Simulated` for tests and demos
//
//     history: device_monitor.History
//     device_monitor.HistoryInit(&history, buffer[:])
//     events := device_monitor.MonitorPoll(&history, runner, device, time_s)     // one sample, or a miss when the device did not answer
//     if .RESTARTED in events { ... }
//
// Limits: no sampling thread (the program polls when it wants a sample, a poll through adb takes 100 to 300 ms); temperature is the hottest thermal zone, not a
// named sensor; Windows gives no temperature; a CPU percent needs two samples.

import "core:fmt"
import "core:math"
import "core:strconv"
import "core:strings"

Field :: enum u8 {
    UPTIME,
    CPU,                    // the counters `cpu_busy` and `cpu_total`
    CPU_PERCENT,            // set by HistoryAdd from two samples with counters
    LOAD,
    MEMORY,
    TEMPERATURE,
    BATTERY,
    BATTERY_TEMPERATURE,
    CHARGING,
    CPU_FREQUENCY,          // `cpu_mhz` and `cpu_max_mhz` of the first processor
    GPU_LOAD,               // `gpu_percent`
    GPU_FREQUENCY,          // `gpu_mhz`
    THERMAL_STATUS,         // `thermal_status`
}
Fields :: bit_set[Field]

Charging :: enum u8 {
    UNKNOWN,
    DISCHARGING,
    CHARGING,
    FULL,
}

// One look at a device. Only what `known` says is set: a phone has a battery, a desktop has none, Windows has no thermal zones
Sample :: struct {
    time_s: f64,                    // on the clock of the program that polls, for the x axis of a chart
    known: Fields,
    uptime_s: f64,
    cpu_busy: u64,                  // counters in jiffies (1/100 s) since boot, a percent is the difference of two samples
    cpu_total: u64,
    cpu_percent: f32,
    load_1: f32,
    memory_total_kb: i64,
    memory_available_kb: i64,
    temperature_c: f32,             // the hottest thermal zone
    battery_percent: f32,
    battery_temperature_c: f32,
    charging: Charging,
    cpu_mhz: f32,                   // the first processor now, and the most it may run at: well under the maximum while it is busy is a throttled device
    cpu_max_mhz: f32,
    gpu_percent: f32,
    gpu_mhz: f32,
    thermal_status: int,            // Android's own verdict (0 none, 1 light, 2 moderate, 3 severe, ...): what the system does against heat, readable without root
}

// --- Parsers ---------------------------------------------------------------------------------------------------------------------------------------------

// `/proc/uptime`: "12345.67 54321.00"
ParseUptime :: proc(text: string) -> (uptime_s: f64, ok: bool) {
    fields: []string = strings.fields(text, context.temp_allocator)
    if len(fields) < 1 { return }
    value, parsed := strconv.parse_f64(fields[0])
    if !parsed || value < 0 { return }
    return value, true
}

// The first line of `/proc/stat` ("cpu  user nice system idle iowait irq softirq steal ..."): busy and total jiffies of all processors together
ParseCpuTimes :: proc(text: string) -> (busy: u64, total: u64, ok: bool) {
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        if !strings.has_prefix(line, "cpu ") { continue }
        fields: []string = strings.fields(line, context.temp_allocator)
        if len(fields) < 5 { return }
        idle: u64
        for i in 1 ..< min(len(fields), 9) {
            value, parsed := strconv.parse_u64(fields[i])
            if !parsed { return }
            total += value
            if i == 4 || i == 5 { idle += value }       // idle and iowait
        }
        return total - idle, total, true
    }
    return
}

// `/proc/meminfo`: the size of the memory and what can be had without swapping (MemAvailable, else free plus caches on an old kernel)
ParseMemInfo :: proc(text: string) -> (total_kb: i64, available_kb: i64, ok: bool) {
    free, buffers, cached: i64
    found_available: bool
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        colon: int = strings.index_byte(line, ':')
        if colon < 0 { continue }
        fields: []string = strings.fields(line[colon + 1:], context.temp_allocator)
        if len(fields) < 1 { continue }
        value, parsed := strconv.parse_i64(fields[0])
        if !parsed { continue }
        switch line[:colon] {
        case "MemTotal": total_kb = value
        case "MemAvailable": available_kb = value; found_available = true
        case "MemFree": free = value
        case "Buffers": buffers = value
        case "Cached": cached = value
        }
    }
    if !found_available { available_kb = free + buffers + cached }
    return total_kb, available_kb, total_kb > 0
}

// `/proc/loadavg`: "0.52 0.58 0.59 1/345 6789", the first number is the mean of the last minute
ParseLoadAvg :: proc(text: string) -> (load_1: f32, ok: bool) {
    fields: []string = strings.fields(text, context.temp_allocator)
    if len(fields) < 1 { return }
    value, parsed := strconv.parse_f32(fields[0])
    return value, parsed && value >= 0
}

// Thermal zones, one value per line (`cat /sys/class/thermal/thermal_zone*/temp`): thousandths of a degree on most kernels, whole degrees on some. A dead sensor
// (0, or -274000) is left out. The hottest zone is what counts: a phone that throttles says so there first.
ParseTemperatures :: proc(text: string) -> (hottest_c: f32, ok: bool) {
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        value, parsed := strconv.parse_f32(strings.trim_space(line))
        if !parsed { continue }
        celsius: f32 = value / 1000 if math.abs(value) >= 1000 else value
        if celsius < 1 || celsius > 150 { continue }
        if !ok || celsius > hottest_c { hottest_c = celsius }
        ok = true
    }
    return
}

// `dumpsys battery` of Android: "level: 93", "temperature: 280" (tenths of a degree), "status: 2" (2 charging, 3 discharging, 4 not charging, 5 full)
ParseBatteryDumpsys :: proc(text: string, sample: ^Sample) {
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        trimmed: string = strings.trim_space(line)
        colon: int = strings.index_byte(trimmed, ':')
        if colon < 0 { continue }
        value: string = strings.trim_space(trimmed[colon + 1:])
        switch trimmed[:colon] {
        case "level":
            number, parsed := strconv.parse_f32(value)
            if parsed && number >= 0 && number <= 100 { sample.battery_percent = number; sample.known += {.BATTERY} }
        case "temperature":
            number, parsed := strconv.parse_f32(value)
            if parsed && number > 0 { sample.battery_temperature_c = number / 10; sample.known += {.BATTERY_TEMPERATURE} }
        case "status":
            number, parsed := strconv.parse_int(value)
            if !parsed { continue }
            switch number {
            case 2: sample.charging = .CHARGING
            case 3, 4: sample.charging = .DISCHARGING
            case 5: sample.charging = .FULL
            case: continue
            }
            sample.known += {.CHARGING}
        }
    }
}

// The battery of a Linux machine (`grep -H . /sys/class/power_supply/BAT*/capacity /sys/class/power_supply/BAT*/status`): lines "<path>/capacity:87"
ParsePowerSupply :: proc(text: string, sample: ^Sample) {
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        trimmed: string = strings.trim_space(line)
        colon: int = strings.last_index_byte(trimmed, ':')
        slash: int = strings.last_index_byte(trimmed, '/')
        if colon < 0 || slash < 0 || slash > colon { continue }
        value: string = strings.trim_space(trimmed[colon + 1:])
        switch trimmed[slash + 1:colon] {
        case "capacity":
            number, parsed := strconv.parse_f32(value)
            if parsed && number >= 0 && number <= 100 { sample.battery_percent = number; sample.known += {.BATTERY} }
        case "status":
            switch value {
            case "Charging": sample.charging = .CHARGING
            case "Discharging", "Not charging": sample.charging = .DISCHARGING
            case "Full": sample.charging = .FULL
            case: continue
            }
            sample.known += {.CHARGING}
        }
    }
}

// `grep -H .` of the cpufreq files of the first processor: "<path>/scaling_cur_freq:2002000" (kHz) and "<path>/cpuinfo_max_freq:2002000". An Android shell reads the
// current one of cpu0 only.
ParseCpuFrequency :: proc(text: string, sample: ^Sample) {
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        name, value, ok := lastPathAndValue(line)
        if !ok { continue }
        number, parsed := strconv.parse_f32(value)
        if !parsed || number <= 0 { continue }
        switch name {
        case "scaling_cur_freq", "cpuinfo_cur_freq": sample.cpu_mhz = number / 1000; sample.known += {.CPU_FREQUENCY}
        case "cpuinfo_max_freq": sample.cpu_max_mhz = number / 1000
        }
    }
    if .CPU_FREQUENCY in sample.known && sample.cpu_max_mhz <= 0 { sample.known -= {.CPU_FREQUENCY} }
}

// "Thermal Status: 2" from `dumpsys thermalservice`
ParseThermalStatus :: proc(text: string, sample: ^Sample) {
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        trimmed: string = strings.trim_space(line)
        PREFIX :: "Thermal Status:"
        if !strings.has_prefix(trimmed, PREFIX) { continue }
        number, ok := strconv.parse_int(strings.trim_space(trimmed[len(PREFIX):]))
        if ok && number >= 0 { sample.thermal_status = number; sample.known += {.THERMAL_STATUS} }
        return
    }
}

// The graphics chip where the system says, whatever it is called: AMD (`gpu_busy_percent`, `pp_dpm_sclk` with a `*` at the clock in use), Qualcomm (`gpu_busy_percentage`,
// `gpuclk` in Hz), a devfreq node (`cur_freq` in Hz). Lines are "<path>:<value>" of `grep -H .`. Not seen on a real device by this library yet: the test phone keeps all of
// these from its shell (SELinux), so the parser is tried on text of the formats only.
ParseGpu :: proc(text: string, sample: ^Sample) {
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        name, value, ok := lastPathAndValue(line)
        if !ok { continue }
        switch name {
        case "gpu_busy_percent", "gpu_busy_percentage":
            number, parsed := strconv.parse_f32(strings.trim_space(strings.trim_right(value, "% ")))
            if parsed && number >= 0 && number <= 100 { sample.gpu_percent = number; sample.known += {.GPU_LOAD} }
        case "pp_dpm_sclk":
            // "1: 1600Mhz *": the star marks the clock in use. The line is "<path>:1: 1600Mhz *", so the value starts after the path's colon
            if !strings.has_suffix(strings.trim_space(value), "*") { continue }
            fields: []string = strings.fields(value, context.temp_allocator)
            for field in fields {
                if strings.has_suffix(strings.to_lower(field, context.temp_allocator), "mhz") {
                    number, parsed := strconv.parse_f32(field[:len(field) - 3])
                    if parsed { sample.gpu_mhz = number; sample.known += {.GPU_FREQUENCY} }
                }
            }
        case "gpuclk", "cur_freq":
            number, parsed := strconv.parse_f32(strings.trim_space(value))
            if !parsed || number <= 0 { continue }
            // Hz on these nodes; a node in kHz or MHz is told apart by its size
            sample.gpu_mhz = number / 1e6 if number >= 1e7 else (number / 1e3 if number >= 1e4 else number)
            sample.known += {.GPU_FREQUENCY}
        }
    }
}

// "<dir>/<name>:<value>" of a `grep -H .` line: the last path part and what follows the colon after it (the value may hold colons and spaces)
@(private)
lastPathAndValue :: proc(line: string) -> (name: string, value: string, ok: bool) {
    trimmed: string = strings.trim_space(line)
    slash: int = strings.last_index_byte(trimmed, '/')
    if slash < 0 { return }
    colon: int = strings.index_byte(trimmed[slash:], ':')
    if colon < 0 { return }
    return trimmed[slash + 1:slash + colon], strings.trim_space(trimmed[slash + colon + 1:]), true
}

// What a `Runner` runs on the device: one shell script, so one round trip through adb or ssh gives a whole sample. The sections are cut at the `##` lines; a command
// that the device lacks prints nothing and its section is left out of `known`. It ends with `true`: adb gives back the exit code of the last command.
PROBE_SCRIPT :: "echo '##uptime'; cat /proc/uptime; " +
    "echo '##stat'; head -1 /proc/stat; " +
    "echo '##mem'; cat /proc/meminfo; " +
    "echo '##load'; cat /proc/loadavg; " +
    "echo '##thermal'; cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null; " +
    "echo '##dumpsys'; dumpsys battery 2>/dev/null; " +
    "echo '##power'; grep -H . /sys/class/power_supply/BAT*/capacity /sys/class/power_supply/BAT*/status 2>/dev/null; " +
    "echo '##cpufreq'; grep -H . /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq 2>/dev/null; " +
    "echo '##gpu'; grep -H . /sys/class/drm/card*/device/gpu_busy_percent /sys/class/drm/card*/device/pp_dpm_sclk /sys/class/kgsl/kgsl-3d0/gpu_busy_percentage /sys/class/kgsl/kgsl-3d0/gpuclk /sys/class/devfreq/*mali*/cur_freq /sys/class/devfreq/*gpu*/cur_freq 2>/dev/null; " +
    "echo '##thermalstatus'; dumpsys thermalservice 2>/dev/null | grep -m1 'Thermal Status'; " +
    "true"       // the exit code of the last command is the one adb gives back: a phone without sysfs batteries (grep finds no file) would count as a failed run

// The text that PROBE_SCRIPT printed as a sample
ParseProbe :: proc(text: string, time_s: f64 = 0) -> Sample {
    sample: Sample = {time_s = time_s}
    section: string
    start: int
    apply :: proc(sample: ^Sample, name: string, body: string) {
        switch name {
        case "uptime":
            if value, ok := ParseUptime(body); ok { sample.uptime_s = value; sample.known += {.UPTIME} }
        case "stat":
            if busy, total, ok := ParseCpuTimes(body); ok { sample.cpu_busy = busy; sample.cpu_total = total; sample.known += {.CPU} }
        case "mem":
            if total, available, ok := ParseMemInfo(body); ok { sample.memory_total_kb = total; sample.memory_available_kb = available; sample.known += {.MEMORY} }
        case "load":
            if value, ok := ParseLoadAvg(body); ok { sample.load_1 = value; sample.known += {.LOAD} }
        case "thermal":
            if value, ok := ParseTemperatures(body); ok { sample.temperature_c = value; sample.known += {.TEMPERATURE} }
        case "dumpsys":
            ParseBatteryDumpsys(body, sample)
        case "power":
            // Android has both: the numbers of dumpsys win
            if .BATTERY not_in sample.known { ParsePowerSupply(body, sample) }
        case "cpufreq":
            ParseCpuFrequency(body, sample)
        case "gpu":
            ParseGpu(body, sample)
        case "thermalstatus":
            ParseThermalStatus(body, sample)
        }
    }
    offset: int
    remaining: string = text
    for line in strings.split_lines_iterator(&remaining) {
        line_start: int = int(uintptr(raw_data(line)) - uintptr(raw_data(text)))
        if strings.has_prefix(line, "##") {
            if section != "" { apply(&sample, section, text[start:line_start]) }
            section = strings.trim_space(line[2:])
            start = line_start + len(line)
        }
        offset = line_start + len(line)
    }
    if section != "" { apply(&sample, section, text[start:offset]) }
    return sample
}

// --- History ---------------------------------------------------------------------------------------------------------------------------------------------

Event :: enum u8 {
    RESTARTED,              // the uptime went down: the device booted again (a panic, a watchdog, a reboot)
    HOT,                    // the hottest zone is over the limit
    BATTERY_LOW,            // under the limit and not charging
    MEMORY_LOW,             // the available share of the memory is under the limit
    THROTTLED,              // the processor runs well under its top frequency while it is busy: heat or the battery saver holds it back
    UNREACHABLE,            // `misses` polls in a row got no answer
    REACHABLE_AGAIN,        // an answer after UNREACHABLE
}
Events :: bit_set[Event]

Limits :: struct {
    temperature_c: f32,
    battery_temperature_c: f32,     // 0: no limit. A phone whose shell cannot read the thermal zones (Android 9: SELinux) still tells the battery's temperature
    battery_low_percent: f32,
    memory_low_share: f32,          // of the whole memory
    misses: int,                    // polls in a row without an answer before UNREACHABLE
    throttled_share: f32,           // 0: no check. THROTTLED when the frequency is under this share of the top one while the processor is over `throttled_busy_percent`
    throttled_busy_percent: f32,
}

// Good for a phone in a test run: a phone throttles from about 45 °C at the battery and 70 °C inside, a computer is hotter (pass its own limits)
LIMITS_DEFAULT :: Limits{temperature_c = 60, battery_temperature_c = 45, battery_low_percent = 15, memory_low_share = 0.05, misses = 3, throttled_share = 0.7, throttled_busy_percent = 50}

// The last samples in a ring the caller owns (`buffer`), the limits and a count of every event since the start
History :: struct {
    samples: []Sample,
    count: int,                     // samples in the ring
    head: int,                      // where the next one goes
    limits: Limits,
    misses: int,                    // polls in a row without an answer now
    total: [Event]int,              // how often each event happened since HistoryInit
    polls: int,                     // samples plus misses
    answered: int,                  // samples kept since the start (the ring holds only the last ones)
    extremes: Summary,              // the peaks since the start, so a run longer than the ring still has them
}

HistoryInit :: proc(history: ^History, buffer: []Sample, limits: Limits = LIMITS_DEFAULT) {
    assert(len(buffer) >= 2, "a history needs room for two samples to tell a restart")
    history^ = {samples = buffer, limits = limits}
}

// Forget the samples and the counts, keep the buffer and the limits
HistoryClear :: proc(history: ^History) {
    history^ = {samples = history.samples, limits = history.limits}
}

// The sample `index` places after the oldest one in the ring
HistoryGet :: proc(history: ^History, index: int) -> Sample {
    assert(index >= 0 && index < history.count)
    first: int = (history.head - history.count + len(history.samples) * 2) % len(history.samples)
    return history.samples[(first + index) % len(history.samples)]
}

HistoryLast :: proc(history: ^History) -> (sample: Sample, ok: bool) {
    if history.count == 0 { return }
    return HistoryGet(history, history.count - 1), true
}

// Keeps a sample and says what it shows. The percent of the processor is worked out here from the counters of the sample before.
HistoryAdd :: proc(history: ^History, sample: Sample) -> (events: Events) {
    added: Sample = sample
    previous, has_previous := HistoryLast(history)
    if has_previous && .CPU in sample.known && .CPU in previous.known && sample.cpu_total > previous.cpu_total {
        busy: f32 = f32(sample.cpu_busy - min(sample.cpu_busy, previous.cpu_busy))
        added.cpu_percent = clamp(100 * busy / f32(sample.cpu_total - previous.cpu_total), 0, 100)
        added.known += {.CPU_PERCENT}
    }

    // the counters start again at a boot, so no percent over a restart
    restarted: bool = has_previous && .UPTIME in sample.known && .UPTIME in previous.known && sample.uptime_s < previous.uptime_s - 1
    if restarted {
        events += {.RESTARTED}
        added.known -= {.CPU_PERCENT}
    }
    if history.misses >= history.limits.misses { events += {.REACHABLE_AGAIN} }
    history.misses = 0
    if .TEMPERATURE in sample.known && sample.temperature_c >= history.limits.temperature_c { events += {.HOT} }
    if history.limits.battery_temperature_c > 0 && .BATTERY_TEMPERATURE in sample.known && sample.battery_temperature_c >= history.limits.battery_temperature_c { events += {.HOT} }
    if .BATTERY in sample.known && sample.battery_percent <= history.limits.battery_low_percent && sample.charging != .CHARGING && sample.charging != .FULL { events += {.BATTERY_LOW} }
    if .MEMORY in sample.known && f32(sample.memory_available_kb) < history.limits.memory_low_share * f32(sample.memory_total_kb) { events += {.MEMORY_LOW} }
    // low frequency alone is the governor saving power: it counts only while the processor is busy
    if history.limits.throttled_share > 0 && .CPU_FREQUENCY in sample.known && .CPU_PERCENT in added.known && added.cpu_percent >= history.limits.throttled_busy_percent && sample.cpu_mhz < history.limits.throttled_share * sample.cpu_max_mhz { events += {.THROTTLED} }
    // the system itself says it holds the device back (moderate or worse), busy or not
    if history.limits.throttled_share > 0 && .THERMAL_STATUS in sample.known && sample.thermal_status >= 2 { events += {.THROTTLED} }

    historyExtremes(history, added)
    history.samples[history.head] = added
    history.head = (history.head + 1) % len(history.samples)
    history.count = min(history.count + 1, len(history.samples))
    history.polls += 1
    history.answered += 1
    historyCount(history, events)
    return
}

// A poll that got no answer. After `limits.misses` in a row the device counts as unreachable, once.
HistoryMiss :: proc(history: ^History) -> (events: Events) {
    history.misses += 1
    history.polls += 1
    if history.misses == history.limits.misses { events += {.UNREACHABLE} }
    historyCount(history, events)
    return
}

@(private)
historyCount :: proc(history: ^History, events: Events) {
    for event in events { history.total[event] += 1 }
}

// What a chart shows
Series :: enum u8 {
    CPU_PERCENT,
    MEMORY_USED_PERCENT,
    TEMPERATURE,
    BATTERY_PERCENT,
    LOAD,
    CPU_MHZ,
    GPU_PERCENT,
    GPU_MHZ,
}

// The points of one series for a chart, x in seconds before the newest sample (so x <= 0), samples without that number left out; returns how many were written
HistoryPoints :: proc(history: ^History, series: Series, points: [][2]f32) -> int {
    if history.count == 0 { return 0 }
    newest: f64 = HistoryGet(history, history.count - 1).time_s
    written: int
    for index in 0 ..< history.count {
        if written >= len(points) { break }
        sample: Sample = HistoryGet(history, index)
        value: f32
        switch series {
        case .CPU_PERCENT:
            if .CPU_PERCENT not_in sample.known { continue }
            value = sample.cpu_percent
        case .MEMORY_USED_PERCENT:
            if .MEMORY not_in sample.known || sample.memory_total_kb <= 0 { continue }
            value = 100 * (1 - f32(sample.memory_available_kb) / f32(sample.memory_total_kb))
        case .TEMPERATURE:
            if .TEMPERATURE not_in sample.known { continue }
            value = sample.temperature_c
        case .BATTERY_PERCENT:
            if .BATTERY not_in sample.known { continue }
            value = sample.battery_percent
        case .LOAD:
            if .LOAD not_in sample.known { continue }
            value = sample.load_1
        case .CPU_MHZ:
            if .CPU_FREQUENCY not_in sample.known { continue }
            value = sample.cpu_mhz
        case .GPU_PERCENT:
            if .GPU_LOAD not_in sample.known { continue }
            value = sample.gpu_percent
        case .GPU_MHZ:
            if .GPU_FREQUENCY not_in sample.known { continue }
            value = sample.gpu_mhz
        }
        points[written] = {f32(sample.time_s - newest), value}
        written += 1
    }
    return written
}

// The extremes since the start, for a line at the end of a test run
Summary :: struct {
    samples: int,
    polls: int,
    misses_total: int,
    restarts: int,
    cpu_peak_percent: f32,
    gpu_peak_percent: f32,
    temperature_peak_c: f32,
    battery_temperature_peak_c: f32,
    battery_first_percent: f32,
    battery_last_percent: f32,
    memory_available_min_kb: i64,
    known: Fields,                  // which of the numbers above mean something
}

// The peaks since the start (not only the samples still in the ring)
HistorySummary :: proc(history: ^History) -> (summary: Summary) {
    summary = history.extremes
    summary.samples = history.answered
    summary.polls = history.polls
    summary.restarts = history.total[.RESTARTED]
    summary.misses_total = history.polls - history.answered
    return
}

@(private)
historyExtremes :: proc(history: ^History, sample: Sample) {
    extremes: ^Summary = &history.extremes
    if .CPU_PERCENT in sample.known {
        extremes.cpu_peak_percent = max(extremes.cpu_peak_percent, sample.cpu_percent)
        extremes.known += {.CPU_PERCENT}
    }
    if .GPU_LOAD in sample.known {
        extremes.gpu_peak_percent = max(extremes.gpu_peak_percent, sample.gpu_percent)
        extremes.known += {.GPU_LOAD}
    }
    if .TEMPERATURE in sample.known {
        extremes.temperature_peak_c = max(extremes.temperature_peak_c, sample.temperature_c)
        extremes.known += {.TEMPERATURE}
    }
    if .BATTERY_TEMPERATURE in sample.known {
        extremes.battery_temperature_peak_c = max(extremes.battery_temperature_peak_c, sample.battery_temperature_c)
        extremes.known += {.BATTERY_TEMPERATURE}
    }
    if .BATTERY in sample.known {
        if .BATTERY not_in extremes.known { extremes.battery_first_percent = sample.battery_percent }
        extremes.battery_last_percent = sample.battery_percent
        extremes.known += {.BATTERY}
    }
    if .MEMORY in sample.known {
        extremes.memory_available_min_kb = sample.memory_available_kb if .MEMORY not_in extremes.known else min(extremes.memory_available_min_kb, sample.memory_available_kb)
        extremes.known += {.MEMORY}
    }
}

// One line: "12 samples, restarts 1, cpu peak 88 %, 52.0 °C at most, battery 93 -> 91 %, 1.2 GB memory at least"
SummaryText :: proc(summary: Summary, buffer: []u8) -> string {
    builder: strings.Builder = strings.builder_from_bytes(buffer)
    fmt.sbprintf(&builder, "%d samples", summary.samples)
    if summary.misses_total > 0 { fmt.sbprintf(&builder, ", %d polls without an answer", summary.misses_total) }
    fmt.sbprintf(&builder, ", restarts %d", summary.restarts)
    if .CPU_PERCENT in summary.known { fmt.sbprintf(&builder, ", cpu peak %.0f %%", summary.cpu_peak_percent) }
    if .GPU_LOAD in summary.known { fmt.sbprintf(&builder, ", gpu peak %.0f %%", summary.gpu_peak_percent) }
    if .TEMPERATURE in summary.known { fmt.sbprintf(&builder, ", %.1f C at most", summary.temperature_peak_c) }
    if .BATTERY_TEMPERATURE in summary.known { fmt.sbprintf(&builder, ", battery %.1f C at most", summary.battery_temperature_peak_c) }
    if .BATTERY in summary.known { fmt.sbprintf(&builder, ", battery %.0f -> %.0f %%", summary.battery_first_percent, summary.battery_last_percent) }
    if .MEMORY in summary.known { fmt.sbprintf(&builder, ", %.1f GB memory available at least", f64(summary.memory_available_min_kb) / 1048576) }
    return strings.to_string(builder)
}

// One line of what a sample knows: "up 63 s   cpu 45 %   52.3 C   battery 88 % (charging)   memory 1.2 GB free"
SampleText :: proc(sample: Sample, buffer: []u8) -> string {
    builder: strings.Builder = strings.builder_from_bytes(buffer)
    if .UPTIME in sample.known { fmt.sbprintf(&builder, "up %.0f s   ", sample.uptime_s) }
    if .CPU_PERCENT in sample.known { fmt.sbprintf(&builder, "cpu %.0f %%   ", sample.cpu_percent) }
    if .CPU_FREQUENCY in sample.known { fmt.sbprintf(&builder, "%.0f/%.0f MHz   ", sample.cpu_mhz, sample.cpu_max_mhz) }
    if .GPU_LOAD in sample.known { fmt.sbprintf(&builder, "gpu %.0f %%", sample.gpu_percent) }
    if .GPU_FREQUENCY in sample.known { fmt.sbprintf(&builder, " %.0f MHz", sample.gpu_mhz) }
    if .GPU_LOAD in sample.known || .GPU_FREQUENCY in sample.known { strings.write_string(&builder, "   ") }
    if .THERMAL_STATUS in sample.known && sample.thermal_status > 0 { fmt.sbprintf(&builder, "thermal status %d   ", sample.thermal_status) }
    if .TEMPERATURE in sample.known { fmt.sbprintf(&builder, "%.1f C   ", sample.temperature_c) }
    if .BATTERY in sample.known { fmt.sbprintf(&builder, "battery %.0f %%%s", sample.battery_percent, " (charging)" if sample.charging == .CHARGING else "") }
    if .BATTERY_TEMPERATURE in sample.known { fmt.sbprintf(&builder, " %.1f C", sample.battery_temperature_c) }
    if .BATTERY in sample.known { strings.write_string(&builder, "   ") }
    if .MEMORY in sample.known { fmt.sbprintf(&builder, "memory %.1f GB free", f64(sample.memory_available_kb) / 1048576) }
    return strings.trim_space(strings.to_string(builder))
}

EventText :: proc(event: Event) -> string {
    switch event {
    case .RESTARTED: return "restarted"
    case .HOT: return "hot"
    case .BATTERY_LOW: return "battery low"
    case .MEMORY_LOW: return "memory low"
    case .THROTTLED: return "throttled"
    case .UNREACHABLE: return "unreachable"
    case .REACHABLE_AGAIN: return "answers again"
    }
    return ""
}

// "restarted, hot"
EventsText :: proc(events: Events, buffer: []u8) -> string {
    builder: strings.Builder = strings.builder_from_bytes(buffer)
    first: bool = true
    for event in events {
        if !first { strings.write_string(&builder, ", ") }
        strings.write_string(&builder, EventText(event))
        first = false
    }
    return strings.to_string(builder)
}

// --- Where a sample comes from ---------------------------------------------------------------------------------------------------------------------------

// Runs a shell script on a device and gives what it printed. `data` is the program's own (the adb and the serial). The text may be in the temp allocator.
Runner :: #type proc(data: rawptr, script: string) -> (output: string, ok: bool)

// One sample of a device through its runner
RunnerSample :: proc(runner: Runner, data: rawptr, time_s: f64) -> (sample: Sample, ok: bool) {
    text, ran := runner(data, PROBE_SCRIPT)
    if !ran { return }
    sample = ParseProbe(text, time_s)
    // a shell that answered but printed nothing known is no answer: a phone that is booting does that
    return sample, sample.known != {}
}

// A poll: a sample into the history, or a miss
MonitorPoll :: proc(history: ^History, runner: Runner, data: rawptr, time_s: f64) -> Events {
    sample, ok := RunnerSample(runner, data, time_s)
    if !ok { return HistoryMiss(history) }
    return HistoryAdd(history, sample)
}
