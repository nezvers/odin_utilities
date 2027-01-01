package main

// What the run did to this computer, from `device_monitoring`: a thread takes a sample every few seconds while the packages run, and the end of the run prints one line
// (the processor and memory peaks). The PC is shared with the user and other agents (the machine load rule of AGENTS.md): a run that takes most of it shows here.
// The line is the whole machine, so a run of 4 jobs on 32 processors reads about 12 % and the rest is what the others use.

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import dm "../../device_monitoring"

MACHINE_EVERY :: 2 * time.Second
MACHINE_MIN_SECONDS :: 20            // a shorter run has too few samples to say anything

Machine_Watch :: struct {
    thread: ^thread.Thread,
    stop: bool,                      // atomic
    buffer: [64]dm.Sample,           // the last ones, for the percent of two neighbours; the extremes are kept on their own
    history: dm.History,
    started: time.Tick,
    peak_cpu: f32,
    peak_cpu_known: bool,
    min_free_kb: i64,
    total_kb: i64,
    memory_known: bool,
    samples: int,
}

machineStart :: proc(watch: ^Machine_Watch) {
    watch.started = time.tick_now()
    dm.HistoryInit(&watch.history, watch.buffer[:])
    watch.thread = thread.create_and_start_with_data(watch, machineLoop)
}

@(private = "file")
machineLoop :: proc(data: rawptr) {
    watch: ^Machine_Watch = cast(^Machine_Watch)data
    for !sync.atomic_load(&watch.stop) {
        machineTake(watch)
        // sleep in short pieces so that the end of the run is not held up
        for waited: time.Duration; waited < MACHINE_EVERY && !sync.atomic_load(&watch.stop); waited += 100 * time.Millisecond {
            time.sleep(100 * time.Millisecond)
        }
    }
}

@(private = "file")
machineTake :: proc(watch: ^Machine_Watch) {
    time_s: f64 = time.duration_seconds(time.tick_since(watch.started))
    dm.LocalPoll(&watch.history, time_s)
    sample, ok := dm.HistoryLast(&watch.history)
    if !ok { return }
    watch.samples += 1
    if .CPU_PERCENT in sample.known && (!watch.peak_cpu_known || sample.cpu_percent > watch.peak_cpu) {
        watch.peak_cpu = sample.cpu_percent
        watch.peak_cpu_known = true
    }
    if .MEMORY in sample.known && (!watch.memory_known || sample.memory_available_kb < watch.min_free_kb) {
        watch.min_free_kb = sample.memory_available_kb
        watch.total_kb = sample.memory_total_kb
        watch.memory_known = true
    }
}

// Stops the sampling and prints the line when the run was long enough. `seconds`: how long the run took.
machineEnd :: proc(watch: ^Machine_Watch, seconds: f64) {
    sync.atomic_store(&watch.stop, true)
    thread.join(watch.thread)
    thread.destroy(watch.thread)
    if seconds < MACHINE_MIN_SECONDS || watch.samples < 3 { return }
    text: [160]u8
    fmt.printfln("machine during the run: %s", machineText(watch, text[:]))
}

machineText :: proc(watch: ^Machine_Watch, buffer: []u8) -> string {
    summary: dm.Summary
    if watch.peak_cpu_known { summary.known += {.CPU_PERCENT}; summary.cpu_peak_percent = watch.peak_cpu }
    if watch.memory_known { summary.known += {.MEMORY}; summary.memory_available_min_kb = watch.min_free_kb }
    at: int
    if .CPU_PERCENT in summary.known { at += len(fmt.bprintf(buffer[at:], "processor peak %.0f %%", summary.cpu_peak_percent)) }
    if .MEMORY in summary.known {
        at += len(fmt.bprintf(buffer[at:], "%smemory free at least %.1f of %.1f GB", ", " if at > 0 else "", f64(watch.min_free_kb) / 1048576, f64(watch.total_kb) / 1048576))
    }
    return string(buffer[:at])
}

@(test)
test_the_machine_line_names_the_peaks :: proc(t: ^testing.T) {
    watch: Machine_Watch = {peak_cpu = 37.4, peak_cpu_known = true, min_free_kb = 8 * 1048576, total_kb = 32 * 1048576, memory_known = true}
    text: [160]u8
    testing.expect_value(t, machineText(&watch, text[:]), "processor peak 37 %, memory free at least 8.0 of 32.0 GB")
    none: Machine_Watch
    testing.expect_value(t, machineText(&none, text[:]), "")
}
