#+build !js
package device_monitor

import "core:fmt"
import "core:strings"
import "core:testing"

@(test)
test_the_parsers_read_what_a_linux_phone_prints :: proc(t: ^testing.T) {
    uptime, uptime_ok := ParseUptime("12345.67 54321.00\n")
    testing.expect(t, uptime_ok)
    testing.expect_value(t, uptime, 12345.67)
    _, bad_ok := ParseUptime("garbage")
    testing.expect(t, !bad_ok)

    busy, total, cpu_ok := ParseCpuTimes("cpu  100 10 50 800 20 5 5 10 0 0\ncpu0 1 1 1 1 1 1 1 1\nintr 5\n")
    testing.expect(t, cpu_ok)
    testing.expect_value(t, total, u64(1000))
    testing.expect_value(t, busy, u64(1000 - 800 - 20))

    total_kb, available_kb, mem_ok := ParseMemInfo("MemTotal:        3000 kB\nMemFree:          100 kB\nMemAvailable:    1200 kB\nCached: 5 kB\n")
    testing.expect(t, mem_ok)
    testing.expect_value(t, total_kb, i64(3000))
    testing.expect_value(t, available_kb, i64(1200))
    _, old_kernel, _ := ParseMemInfo("MemTotal: 1000 kB\nMemFree: 100 kB\nBuffers: 50 kB\nCached: 150 kB\n")
    testing.expect_value(t, old_kernel, i64(300))

    load, load_ok := ParseLoadAvg("0.52 0.58 0.59 1/345 6789\n")
    testing.expect(t, load_ok)
    testing.expect_value(t, load, f32(0.52))
}

@(test)
test_the_hottest_zone_wins_and_dead_sensors_are_left_out :: proc(t: ^testing.T) {
    hottest, ok := ParseTemperatures("41500\n38000\n0\n-274000\n52300\n")
    testing.expect(t, ok)
    testing.expect_value(t, hottest, f32(52.3))
    whole, whole_ok := ParseTemperatures("47\n39\n")
    testing.expect(t, whole_ok)
    testing.expect_value(t, whole, f32(47))
    _, none_ok := ParseTemperatures("0\n\n")
    testing.expect(t, !none_ok)
}

@(test)
test_the_battery_is_read_from_dumpsys_and_from_sysfs :: proc(t: ^testing.T) {
    sample: Sample
    ParseBatteryDumpsys("Current Battery Service state:\n  AC powered: false\n  status: 3\n  level: 93\n  temperature: 282\n", &sample)
    testing.expect_value(t, sample.battery_percent, f32(93))
    testing.expect_value(t, sample.battery_temperature_c, f32(28.2))
    testing.expect_value(t, sample.charging, Charging.DISCHARGING)
    testing.expect(t, sample.known >= {.BATTERY, .BATTERY_TEMPERATURE, .CHARGING})

    linux: Sample
    ParsePowerSupply("/sys/class/power_supply/BAT1/capacity:87\n/sys/class/power_supply/BAT1/status:Charging\n", &linux)
    testing.expect_value(t, linux.battery_percent, f32(87))
    testing.expect_value(t, linux.charging, Charging.CHARGING)
}

@(test)
test_a_probe_text_becomes_a_sample_and_back :: proc(t: ^testing.T) {
    sim: Simulated
    SimulatedInit(&sim)
    sim.load = 0.5
    SimulatedStep(&sim, 30)
    original, _ := SimulatedSample(&sim)
    parsed: Sample = ParseProbe(ProbeText(original), original.time_s)
    testing.expect(t, parsed.known >= {.UPTIME, .CPU, .MEMORY, .LOAD, .TEMPERATURE, .BATTERY, .CHARGING}, "every section is found")
    testing.expect_value(t, parsed.uptime_s, f64(30))
    testing.expect_value(t, parsed.cpu_busy, original.cpu_busy)
    testing.expect_value(t, parsed.cpu_total, original.cpu_total)
    testing.expect_value(t, parsed.memory_total_kb, original.memory_total_kb)
    testing.expect(t, abs(parsed.temperature_c - original.temperature_c) < 0.01)
    testing.expect_value(t, parsed.battery_percent, f32(int(original.battery_percent)))

    // a device without thermal zones or a battery: those numbers are unknown, the rest is there
    bare: Sample = ParseProbe("##uptime\n10.0 5.0\n##thermal\n##dumpsys\n##power\n")
    testing.expect_value(t, bare.known, Fields{.UPTIME})
}

@(test)
test_the_power_supply_is_not_read_when_dumpsys_has_the_battery :: proc(t: ^testing.T) {
    sample: Sample = ParseProbe("##dumpsys\n  level: 50\n  status: 2\n##power\n/sys/class/power_supply/BAT0/capacity:10\n")
    testing.expect_value(t, sample.battery_percent, f32(50))
}

@(test)
test_the_history_works_out_the_cpu_percent_from_two_samples :: proc(t: ^testing.T) {
    buffer: [8]Sample
    history: History
    HistoryInit(&history, buffer[:])
    HistoryAdd(&history, {time_s = 0, known = {.CPU}, cpu_busy = 100, cpu_total = 1000})
    HistoryAdd(&history, {time_s = 1, known = {.CPU}, cpu_busy = 400, cpu_total = 1400})
    last, _ := HistoryLast(&history)
    testing.expect(t, .CPU_PERCENT in last.known)
    testing.expect_value(t, last.cpu_percent, f32(75))
    first: Sample = HistoryGet(&history, 0)
    testing.expect(t, .CPU_PERCENT not_in first.known, "the first sample has nothing to compare with")
}

@(test)
test_a_drop_of_the_uptime_is_a_restart_and_gives_no_cpu_percent :: proc(t: ^testing.T) {
    buffer: [8]Sample
    history: History
    HistoryInit(&history, buffer[:])
    HistoryAdd(&history, {time_s = 0, known = {.UPTIME, .CPU}, uptime_s = 500, cpu_busy = 100, cpu_total = 1000})
    events: Events = HistoryAdd(&history, {time_s = 5, known = {.UPTIME, .CPU}, uptime_s = 4, cpu_busy = 2, cpu_total = 20})
    testing.expect(t, .RESTARTED in events)
    last, _ := HistoryLast(&history)
    testing.expect(t, .CPU_PERCENT not_in last.known)
    testing.expect_value(t, history.total[.RESTARTED], 1)
    // the uptime going up a little is no restart
    later: Events = HistoryAdd(&history, {time_s = 10, known = {.UPTIME}, uptime_s = 9})
    testing.expect(t, .RESTARTED not_in later)
}

@(test)
test_the_limits_raise_hot_battery_and_memory_events :: proc(t: ^testing.T) {
    buffer: [4]Sample
    history: History
    HistoryInit(&history, buffer[:], {temperature_c = 50, battery_low_percent = 20, memory_low_share = 0.1, misses = 2})
    cool: Events = HistoryAdd(&history, {known = {.TEMPERATURE, .BATTERY, .CHARGING, .MEMORY}, temperature_c = 40, battery_percent = 60, charging = .DISCHARGING, memory_total_kb = 1000, memory_available_kb = 500})
    testing.expect_value(t, cool, Events{})
    hot: Events = HistoryAdd(&history, {known = {.TEMPERATURE}, temperature_c = 50})
    testing.expect_value(t, hot, Events{.HOT})
    low: Events = HistoryAdd(&history, {known = {.BATTERY, .CHARGING, .MEMORY}, battery_percent = 15, charging = .DISCHARGING, memory_total_kb = 1000, memory_available_kb = 50})
    testing.expect_value(t, low, Events{.BATTERY_LOW, .MEMORY_LOW})
    plugged: Events = HistoryAdd(&history, {known = {.BATTERY, .CHARGING}, battery_percent = 15, charging = .CHARGING})
    testing.expect(t, plugged == Events{}, "a low battery that charges is no event")
}

@(test)
test_a_device_that_stops_answering_is_unreachable_once_and_then_answers_again :: proc(t: ^testing.T) {
    buffer: [4]Sample
    history: History
    HistoryInit(&history, buffer[:], {temperature_c = 60, battery_low_percent = 10, memory_low_share = 0.05, misses = 3})
    testing.expect_value(t, HistoryMiss(&history), Events{})
    testing.expect_value(t, HistoryMiss(&history), Events{})
    testing.expect_value(t, HistoryMiss(&history), Events{.UNREACHABLE})
    testing.expect(t, HistoryMiss(&history) == Events{}, "said once, not at every poll")
    testing.expect_value(t, HistoryAdd(&history, {known = {.UPTIME}, uptime_s = 1}), Events{.REACHABLE_AGAIN})
    testing.expect_value(t, HistoryAdd(&history, {known = {.UPTIME}, uptime_s = 2}), Events{})
    // a short dropout that never reached the limit says nothing either way
    HistoryMiss(&history)
    testing.expect_value(t, HistoryAdd(&history, {known = {.UPTIME}, uptime_s = 3}), Events{})
}

@(test)
test_the_ring_keeps_the_newest_samples_in_order :: proc(t: ^testing.T) {
    buffer: [3]Sample
    history: History
    HistoryInit(&history, buffer[:])
    for i in 0 ..< 5 { HistoryAdd(&history, {time_s = f64(i), known = {.TEMPERATURE}, temperature_c = f32(20 + i)}) }
    testing.expect_value(t, history.count, 3)
    testing.expect_value(t, HistoryGet(&history, 0).time_s, f64(2))
    testing.expect_value(t, HistoryGet(&history, 2).time_s, f64(4))

    points: [8][2]f32
    count: int = HistoryPoints(&history, .TEMPERATURE, points[:])
    testing.expect_value(t, count, 3)
    testing.expect_value(t, points[0], [2]f32{-2, 22})
    testing.expect_value(t, points[2], [2]f32{0, 24})
    testing.expect_value(t, HistoryPoints(&history, .BATTERY_PERCENT, points[:]), 0)
}

@(test)
test_the_summary_has_the_extremes_and_a_text :: proc(t: ^testing.T) {
    buffer: [8]Sample
    history: History
    HistoryInit(&history, buffer[:])
    HistoryAdd(&history, {time_s = 0, known = {.TEMPERATURE, .BATTERY, .MEMORY}, temperature_c = 30, battery_percent = 90, memory_total_kb = 4_000_000, memory_available_kb = 2_000_000})
    HistoryAdd(&history, {time_s = 1, known = {.TEMPERATURE, .BATTERY, .MEMORY}, temperature_c = 48, battery_percent = 88, memory_total_kb = 4_000_000, memory_available_kb = 1_000_000})
    HistoryMiss(&history)
    summary: Summary = HistorySummary(&history)
    testing.expect_value(t, summary.temperature_peak_c, f32(48))
    testing.expect_value(t, summary.battery_first_percent, f32(90))
    testing.expect_value(t, summary.battery_last_percent, f32(88))
    testing.expect_value(t, summary.memory_available_min_kb, i64(1_000_000))
    testing.expect_value(t, summary.misses_total, 1)
    text: [160]u8
    line: string = SummaryText(summary, text[:])
    testing.expect_value(t, line, "2 samples, 1 polls without an answer, restarts 0, 48.0 C at most, battery 90 -> 88 %, 1.0 GB memory available at least")
}

@(test)
test_the_simulated_device_heats_under_load_and_cools_down :: proc(t: ^testing.T) {
    sim: Simulated
    SimulatedInit(&sim)
    start: f32 = sim.temperature_c
    sim.load = 1
    for _ in 0 ..< 120 { SimulatedStep(&sim, 1) }
    testing.expect(t, sim.temperature_c > start + 30, fmt.tprintf("heated to %.1f", sim.temperature_c))
    hot: f32 = sim.temperature_c
    sim.load = 0
    for _ in 0 ..< 120 { SimulatedStep(&sim, 1) }
    testing.expect(t, sim.temperature_c < hot - 25, "cooled")
}

@(test)
test_a_poll_through_the_runner_sees_a_restart_and_a_dropout :: proc(t: ^testing.T) {
    sim: Simulated
    SimulatedInit(&sim)
    buffer: [16]Sample
    history: History
    HistoryInit(&history, buffer[:], {temperature_c = 60, battery_low_percent = 10, memory_low_share = 0.05, misses = 2})
    sim.load = 0.5
    for _ in 0 ..< 5 {
        SimulatedStep(&sim, 1)
        testing.expect_value(t, MonitorPoll(&history, SimulatedRunner, &sim, sim.time_s), Events{})
    }
    last, _ := HistoryLast(&history)
    testing.expect(t, .CPU_PERCENT in last.known)
    testing.expect(t, abs(last.cpu_percent - 50) < 1, fmt.tprintf("cpu %.1f", last.cpu_percent))

    SimulatedRestart(&sim)
    SimulatedStep(&sim, 1)
    testing.expect_value(t, MonitorPoll(&history, SimulatedRunner, &sim, sim.time_s), Events{.RESTARTED})

    sim.reachable = false
    MonitorPoll(&history, SimulatedRunner, &sim, sim.time_s)
    testing.expect_value(t, MonitorPoll(&history, SimulatedRunner, &sim, sim.time_s), Events{.UNREACHABLE})
    sim.reachable = true
    SimulatedStep(&sim, 1)
    testing.expect_value(t, MonitorPoll(&history, SimulatedRunner, &sim, sim.time_s), Events{.REACHABLE_AGAIN})
}

@(test)
test_a_shell_that_prints_nothing_known_is_no_answer :: proc(t: ^testing.T) {
    silent :: proc(data: rawptr, script: string) -> (string, bool) { return "error: device offline\n", true }
    buffer: [4]Sample
    history: History
    HistoryInit(&history, buffer[:])
    MonitorPoll(&history, silent, nil, 0)
    testing.expect_value(t, history.count, 0)
    testing.expect_value(t, history.misses, 1)
}

@(test)
test_this_computer_can_be_sampled :: proc(t: ^testing.T) {
    first, ok := LocalSample(0)
    if !ok {
        fmt.println("SKIPPED: this system has no local sample")
        return
    }
    testing.expect(t, .UPTIME in first.known)
    testing.expect(t, first.uptime_s > 0)
    testing.expect(t, .MEMORY in first.known && first.memory_total_kb > 0 && first.memory_available_kb <= first.memory_total_kb)
    // an app on Android may not read /proc/stat: the processor counters are there where the system lets the program read them
    if .CPU not_in first.known { fmt.println("SKIPPED: this system does not let the program read the processor counters (/proc/stat)") }
}

@(test)
test_the_probe_script_always_ends_well :: proc(t: ^testing.T) {
    // a phone without sysfs batteries: grep finds no file and exits 1, and adb would report that as a failed run
    testing.expect(t, strings.has_suffix(PROBE_SCRIPT, "; true"))
}

@(test)
test_a_warm_battery_counts_as_hot_when_the_zones_cannot_be_read :: proc(t: ^testing.T) {
    buffer: [4]Sample
    history: History
    HistoryInit(&history, buffer[:])
    testing.expect_value(t, HistoryAdd(&history, {known = {.BATTERY_TEMPERATURE}, battery_temperature_c = 30}), Events{})
    testing.expect_value(t, HistoryAdd(&history, {known = {.BATTERY_TEMPERATURE}, battery_temperature_c = 46}), Events{.HOT})
    // a limit of 0 is no limit
    HistoryInit(&history, buffer[:], {temperature_c = 60, misses = 3})
    testing.expect_value(t, HistoryAdd(&history, {known = {.BATTERY_TEMPERATURE}, battery_temperature_c = 80}), Events{})
}

@(test)
test_the_summary_keeps_the_peaks_of_samples_the_ring_has_dropped :: proc(t: ^testing.T) {
    buffer: [3]Sample
    history: History
    HistoryInit(&history, buffer[:])
    HistoryAdd(&history, {time_s = 0, known = {.BATTERY_TEMPERATURE, .BATTERY}, battery_temperature_c = 44, battery_percent = 90})
    for i in 1 ..< 8 { HistoryAdd(&history, {time_s = f64(i), known = {.BATTERY_TEMPERATURE, .BATTERY}, battery_temperature_c = 30, battery_percent = 90 - f32(i)}) }
    summary: Summary = HistorySummary(&history)
    testing.expect_value(t, summary.samples, 8)
    testing.expect_value(t, summary.battery_temperature_peak_c, f32(44))
    testing.expect_value(t, summary.battery_first_percent, f32(90))
    testing.expect_value(t, summary.battery_last_percent, f32(83))
}

@(test)
test_the_processor_frequency_is_read_from_cpufreq_lines :: proc(t: ^testing.T) {
    sample: Sample
    ParseCpuFrequency("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq:1200000\n/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq:2002000\n", &sample)
    testing.expect(t, .CPU_FREQUENCY in sample.known)
    testing.expect_value(t, sample.cpu_mhz, f32(1200))
    testing.expect_value(t, sample.cpu_max_mhz, f32(2002))
    lone: Sample
    ParseCpuFrequency("/x/scaling_cur_freq:1200000\n", &lone)
    testing.expect(t, .CPU_FREQUENCY not_in lone.known, "a current frequency without a maximum says nothing about throttling")
}

@(test)
test_the_graphics_chip_is_read_from_the_formats_of_amd_qualcomm_and_devfreq :: proc(t: ^testing.T) {
    amd: Sample
    ParseGpu("/sys/class/drm/card0/device/gpu_busy_percent:37\n/sys/class/drm/card0/device/pp_dpm_sclk:0: 200Mhz \n/sys/class/drm/card0/device/pp_dpm_sclk:1: 1600Mhz *\n", &amd)
    testing.expect_value(t, amd.gpu_percent, f32(37))
    testing.expect_value(t, amd.gpu_mhz, f32(1600))
    adreno: Sample
    ParseGpu("/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage:12 %\n/sys/class/kgsl/kgsl-3d0/gpuclk:587000000\n", &adreno)
    testing.expect(t, .GPU_LOAD in adreno.known && .GPU_FREQUENCY in adreno.known)
    testing.expect_value(t, adreno.gpu_mhz, f32(587))
    mali: Sample
    ParseGpu("/sys/class/devfreq/11400000.mali/cur_freq:450000000\n", &mali)
    testing.expect_value(t, mali.gpu_mhz, f32(450))
    none: Sample
    ParseGpu("", &none)
    testing.expect_value(t, none.known, Fields{})
}

@(test)
test_a_busy_processor_far_under_its_top_frequency_is_throttled :: proc(t: ^testing.T) {
    buffer: [4]Sample
    history: History
    HistoryInit(&history, buffer[:], LIMITS_DEFAULT)
    HistoryAdd(&history, {time_s = 0, known = {.CPU, .CPU_FREQUENCY}, cpu_busy = 0, cpu_total = 100, cpu_mhz = 2000, cpu_max_mhz = 2000})
    slow_idle: Events = HistoryAdd(&history, {time_s = 1, known = {.CPU, .CPU_FREQUENCY}, cpu_busy = 10, cpu_total = 200, cpu_mhz = 500, cpu_max_mhz = 2000})
    testing.expect(t, .THROTTLED not_in slow_idle, "a low clock at rest is the governor saving power")
    slow_busy: Events = HistoryAdd(&history, {time_s = 2, known = {.CPU, .CPU_FREQUENCY}, cpu_busy = 190, cpu_total = 300, cpu_mhz = 800, cpu_max_mhz = 2000})
    testing.expect(t, .THROTTLED in slow_busy)
    fast_busy: Events = HistoryAdd(&history, {time_s = 3, known = {.CPU, .CPU_FREQUENCY}, cpu_busy = 290, cpu_total = 400, cpu_mhz = 2000, cpu_max_mhz = 2000})
    testing.expect(t, .THROTTLED not_in fast_busy)
}

@(test)
test_a_hot_simulated_device_is_throttled_and_its_frequency_survives_the_probe_text :: proc(t: ^testing.T) {
    sim: Simulated
    SimulatedInit(&sim)
    buffer: [8]Sample
    history: History
    HistoryInit(&history, buffer[:], LIMITS_DEFAULT)
    sim.load = 1
    for _ in 0 ..< 120 {
        SimulatedStep(&sim, 1)
        MonitorPoll(&history, SimulatedRunner, &sim, sim.time_s)
    }
    testing.expect(t, history.total[.THROTTLED] > 0, "a device held back by heat says so")
    last, ok := HistoryLast(&history)
    testing.expect(t, ok && .CPU_FREQUENCY in last.known && last.cpu_mhz < last.cpu_max_mhz)
    testing.expect(t, .GPU_LOAD in last.known)
}

// What PROBE_SCRIPT printed on a real AMD handheld (Linux, GPU through amdgpu): the formats are those of the machine, not of a guess
AMD_HANDHELD_PROBE :: #load("testdata/amd_handheld_probe.txt", string)

@(test)
test_the_probe_text_of_a_real_amd_handheld_gives_clock_and_graphics_numbers :: proc(t: ^testing.T) {
    sample: Sample = ParseProbe(AMD_HANDHELD_PROBE)
    testing.expect(t, .CPU_FREQUENCY in sample.known)
    testing.expect_value(t, sample.cpu_max_mhz, f32(3501.25))
    testing.expect(t, sample.cpu_mhz > 0 && sample.cpu_mhz <= sample.cpu_max_mhz)
    testing.expect(t, .GPU_LOAD in sample.known)
    testing.expect_value(t, sample.gpu_percent, f32(0))
    testing.expect(t, .GPU_FREQUENCY in sample.known)
    testing.expect_value(t, sample.gpu_mhz, f32(200))      // the starred line of pp_dpm_sclk
    testing.expect(t, .BATTERY in sample.known && .TEMPERATURE in sample.known && .MEMORY in sample.known)
}

@(test)
test_the_thermal_status_of_android_is_read_and_moderate_is_throttled :: proc(t: ^testing.T) {
    sample: Sample
    ParseThermalStatus("Thermal Status: 0\n", &sample)
    testing.expect(t, .THERMAL_STATUS in sample.known && sample.thermal_status == 0)
    buffer: [4]Sample
    history: History
    HistoryInit(&history, buffer[:], LIMITS_DEFAULT)
    calm: Events = HistoryAdd(&history, {known = {.THERMAL_STATUS}, thermal_status = 1})
    testing.expect(t, .THROTTLED not_in calm)
    held: Events = HistoryAdd(&history, {known = {.THERMAL_STATUS}, thermal_status = 2})
    testing.expect(t, .THROTTLED in held)
    parsed: Sample = ParseProbe("##thermalstatus\nThermal Status: 3\n")
    testing.expect_value(t, parsed.thermal_status, 3)
}
