package device_monitor

// A made up device for tests and the demo: it heats under load and cools down, drains its battery, and can restart or stop answering on command, so the events of
// a History are reached without hardware. The numbers are simple physics (a temperature that follows its target with a time constant), deterministic, no clock of
// its own: the program steps it with a time.

import "core:fmt"
import "core:math"
import "core:strings"

SIMULATED_CORES :: 4
SIMULATED_JIFFIES :: 100                // per second and processor, as /proc/stat counts

Simulated :: struct {
    time_s: f64,                        // the clock of the program
    boot_s: f64,                        // when it booted
    load: f32,                          // 0 .. 1 what the processors are asked for
    temperature_c: f32,
    battery_percent: f32,
    charging: bool,
    memory_total_kb: i64,
    memory_used_share: f32,
    reachable: bool,
    cpu_busy: f64,                      // jiffies, kept as floats so a small step adds up
    cpu_total: f64,
}

SIMULATED_AMBIENT_C :: 26
SIMULATED_HEAT_C :: 44                  // the rise at full load
SIMULATED_COOLING_S :: 25               // time constant of the temperature
SIMULATED_MAX_MHZ :: 2000
SIMULATED_THROTTLE_C :: 55              // above this the simulated governor holds the processor back, as a hot phone does

SimulatedInit :: proc(sim: ^Simulated) {
    sim^ = {
        temperature_c = SIMULATED_AMBIENT_C + 2,
        battery_percent = 93,
        memory_total_kb = 3 * 1024 * 1024,
        memory_used_share = 0.45,
        reachable = true,
    }
}

// Time passes by `dt` seconds with the load the program set
SimulatedStep :: proc(sim: ^Simulated, dt: f64) {
    sim.time_s += dt
    target: f32 = SIMULATED_AMBIENT_C + SIMULATED_HEAT_C * sim.load
    sim.temperature_c += (target - sim.temperature_c) * f32(1 - math.exp(-dt / SIMULATED_COOLING_S))
    // a percent of the battery in 5 s at full load, 20 s at rest (made fast so that a demo shows it), and the other way round when plugged in
    per_second: f64 = 0.05 + 0.15 * f64(sim.load)
    sim.battery_percent = clamp(sim.battery_percent + f32((per_second if sim.charging else -per_second) * dt), 0, 100)
    sim.memory_used_share = 0.45 + 0.3 * sim.load
    jiffies: f64 = SIMULATED_JIFFIES * SIMULATED_CORES * dt
    sim.cpu_total += jiffies
    sim.cpu_busy += jiffies * f64(sim.load)
}

// The device boots again: the uptime starts over and the counters with it (load and temperature stay: it is the same device)
SimulatedRestart :: proc(sim: ^Simulated) {
    sim.boot_s = sim.time_s
    sim.cpu_busy = 0
    sim.cpu_total = 0
}

// What a poll gets: nothing while the device does not answer
SimulatedSample :: proc(sim: ^Simulated) -> (sample: Sample, ok: bool) {
    if !sim.reachable { return }
    total: i64 = sim.memory_total_kb
    sample = {
        time_s = sim.time_s,
        known = {.UPTIME, .CPU, .LOAD, .MEMORY, .TEMPERATURE, .BATTERY, .CHARGING, .CPU_FREQUENCY, .GPU_LOAD},
        uptime_s = sim.time_s - sim.boot_s,
        cpu_busy = u64(sim.cpu_busy),
        cpu_total = u64(sim.cpu_total),
        load_1 = sim.load * SIMULATED_CORES,
        memory_total_kb = total,
        memory_available_kb = i64(f32(total) * (1 - sim.memory_used_share)),
        temperature_c = sim.temperature_c,
        battery_percent = sim.battery_percent,
        charging = .CHARGING if sim.charging else .DISCHARGING,
        cpu_max_mhz = SIMULATED_MAX_MHZ,
        cpu_mhz = SIMULATED_MAX_MHZ * (0.5 if sim.temperature_c > SIMULATED_THROTTLE_C else (0.4 + 0.6 * sim.load)),
        gpu_percent = sim.load * 80,
    }
    return sample, true
}

// A `Runner` that answers with the text PROBE_SCRIPT would print, so that the parsers and the poll are tried on the same path as a real device (data is ^Simulated)
SimulatedRunner :: proc(data: rawptr, script: string) -> (output: string, ok: bool) {
    sim: ^Simulated = cast(^Simulated)data
    sample, reachable := SimulatedSample(sim)
    if !reachable { return }
    return ProbeText(sample), true
}

// A sample as the text PROBE_SCRIPT prints on Android: the reverse of ParseProbe, for the simulated runner and the tests of the parsers (temp allocator)
ProbeText :: proc(sample: Sample) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    if .UPTIME in sample.known { fmt.sbprintf(&builder, "##uptime\n%.2f 0.00\n", sample.uptime_s) }
    if .CPU in sample.known {
        // user gets the busy time, idle the rest
        fmt.sbprintf(&builder, "##stat\ncpu  %d 0 0 %d 0 0 0 0 0 0\n", sample.cpu_busy, sample.cpu_total - sample.cpu_busy)
    }
    if .MEMORY in sample.known {
        fmt.sbprintf(&builder, "##mem\nMemTotal:       %d kB\nMemFree:         1 kB\nMemAvailable:   %d kB\n", sample.memory_total_kb, sample.memory_available_kb)
    }
    if .LOAD in sample.known { fmt.sbprintf(&builder, "##load\n%.2f 0.50 0.40 1/200 999\n", sample.load_1) }
    if .TEMPERATURE in sample.known { fmt.sbprintf(&builder, "##thermal\n%d\n0\n", int(sample.temperature_c * 1000)) }
    if .BATTERY in sample.known {
        status: int = 3
        #partial switch sample.charging {
        case .CHARGING: status = 2
        case .FULL: status = 5
        }
        fmt.sbprintf(&builder, "##dumpsys\nCurrent Battery Service state:\n  status: %d\n  level: %d\n  temperature: %d\n", status, int(sample.battery_percent), int(sample.battery_temperature_c * 10) if .BATTERY_TEMPERATURE in sample.known else 300)
    }
    if .CPU_FREQUENCY in sample.known {
        fmt.sbprintf(&builder, "##cpufreq\n/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq:%d\n/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq:%d\n", int(sample.cpu_mhz * 1000), int(sample.cpu_max_mhz * 1000))
    }
    if .GPU_LOAD in sample.known { fmt.sbprintf(&builder, "##gpu\n/sys/class/drm/card0/device/gpu_busy_percent:%d\n", int(sample.gpu_percent)) }
    return strings.to_string(builder)
}
