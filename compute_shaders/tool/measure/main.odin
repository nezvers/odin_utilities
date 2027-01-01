package main

// `odin run tool/measure -o:speed [-- --runs 50 --sizes 65536,1048576,16777216 reduce scan sort]`: the compute library's primitives timed
// on this machine, as `[MEASURE]` lines: the wall clock of a submit and a wait, and the GPU's own time from timestamps where the adapter
// has them. Medians and tails, a warm GPU (warm-up runs first). Say which device the numbers came from when they are written down.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import compute "../.."

main :: proc() {
    runs := 50
    sizes := []int{1 << 16, 1 << 20, 1 << 24}
    want: [3]bool // reduce, scan, sort
    realtime := false
    any_case := false
    i := 1
    for i < len(os.args) {
        switch os.args[i] {
        case "--runs":
            i += 1
            runs, _ = strconv.parse_int(os.args[i])
        case "--sizes":
            i += 1
            parts := strings.split(os.args[i], ",", context.temp_allocator)
            sizes = make([]int, len(parts), context.temp_allocator)
            for part, j in parts { sizes[j], _ = strconv.parse_int(part) }
        case "reduce": want[0], any_case = true, true
        case "scan": want[1], any_case = true, true
        case "sort": want[2], any_case = true, true
        case "realtime": realtime, any_case = true, true
        case:
            fmt.eprintln("usage: measure [--runs N] [--sizes a,b,c] [reduce] [scan] [sort]")
            os.exit(2)
        }
        i += 1
    }
    if !any_case { want = {true, true, true} }
    if realtime && !want[0] && !want[1] && !want[2] { sizes = sizes[:0] }

    d: compute.Device
    if !compute.DeviceInit(&d) {
        fmt.eprintln("no GPU adapter")
        os.exit(1)
    }
    defer compute.DeviceFinit(&d)
    fmt.printfln("device: %s (%v, %v), timestamps %v", compute.DeviceName(&d), d.caps.backend, d.caps.adapter_type, d.caps.timestamps)
    timer: compute.Timer
    timed := compute.TimerInit(&d, &timer)
    defer if timed { compute.TimerFinit(&timer) }
    p: compute.Primitives
    sk: compute.SortKernels
    assert(compute.PrimitivesInit(&d, &p) && compute.SortKernelsInit(&d, &sk))

    if realtime { measureRealtime(&d, p, runs) }
    wall := make([]f64, runs)
    gpu := make([]f64, runs)
    for n in sizes {
        input, _ := compute.BufferInit(&d, u64(n) * 4)
        output, _ := compute.BufferInit(&d, u64(n) * 4)
        values, _ := compute.BufferInit(&d, u64(n) * 4)
        host := make([]u32, n)
        x: u32 = 2463534242
        for &v in host {
            x ~= x << 13; x ~= x >> 17; x ~= x << 5
            v = x
        }
        compute.BufferWriteSlice(&d, input, 0, host)
        compute.BufferWriteSlice(&d, values, 0, host)
        steps := make([]compute.Step, 256)
        g: compute.Graph

        run :: proc(d: ^compute.Device, g: compute.Graph, timer: ^compute.Timer, timed: bool, runs: int, wall, gpu: []f64, name: string, n: int) {
            compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall[:runs], gpu[:runs])
            compute.MeasureReport(fmt.tprintf("%s n %d wall", name, n), compute.StatsOf(wall[:runs]), f64(n))
            if timed { compute.MeasureReport(fmt.tprintf("%s n %d gpu", name, n), compute.StatsOf(gpu[:runs]), f64(n)) }
        }

        if want[0] {
            r: compute.Reduce
            assert(compute.ReduceInit(&d, &r, p, input, n))
            compute.GraphInit(&g, steps)
            assert(compute.ReduceAdd(&g, r))
            run(&d, g, &timer, timed, runs, wall, gpu, "reduce", n)
            compute.ReduceFinit(&r)
        }
        if want[1] {
            s: compute.Scan
            assert(compute.ScanInit(&d, &s, p, input, output, n))
            compute.GraphInit(&g, steps)
            assert(compute.ScanAdd(&g, s))
            run(&d, g, &timer, timed, runs, wall, gpu, "scan", n)
            compute.ScanFinit(&s)
        }
        if want[2] {
            s: compute.SortPairs
            assert(compute.SortPairsInit(&d, &s, p, sk, input, values, n))
            compute.GraphInit(&g, steps)
            assert(compute.SortPairsSteps(s) <= len(steps) && compute.SortPairsAdd(&g, s))
            run(&d, g, &timer, timed, runs, wall, gpu, "sort pairs", n)
            compute.SortPairsFinit(&s)
        }
        errors, last := compute.DeviceErrors(&d)
        if errors > 0 { fmt.eprintfln("wgpu reported %d errors: %s", errors, last) }
        delete(steps)
        delete(host)
        compute.BufferFinit(&input); compute.BufferFinit(&output); compute.BufferFinit(&values)
    }
}

// A stand-in audio job (a scan of a block of samples, 4 bytes each) every block period, with and without keep warm work, at the block sizes
// and sample rates that matter. The misses against the period are the number an audio kernel has to beat.
measureRealtime :: proc(d: ^compute.Device, p: compute.Primitives, blocks: int) {
    Case :: struct { samples: int, rate: f64 }
    for c in ([]Case{{64, 96000}, {64, 48000}, {128, 48000}, {256, 48000}, {512, 48000}}) {
        period := f64(c.samples) / c.rate * 1000
        input, _ := compute.BufferInit(d, u64(c.samples) * 4)
        output, _ := compute.BufferInit(d, u64(c.samples) * 4)
        tiny_in, _ := compute.BufferInit(d, 64 * 4)
        tiny_out, _ := compute.BufferInit(d, 64 * 4)
        job: compute.Scan
        tiny: compute.Scan
        assert(compute.ScanInit(d, &job, p, input, output, c.samples) && compute.ScanInit(d, &tiny, p, tiny_in, tiny_out, 64))
        steps: [16]compute.Step
        warm_steps: [16]compute.Step
        g, warm: compute.Graph
        compute.GraphInit(&g, steps[:])
        compute.GraphInit(&warm, warm_steps[:])
        assert(compute.ScanAdd(&g, job) && compute.ScanAdd(&warm, tiny))
        ring: compute.Ring
        slots: [1]compute.Slot
        assert(compute.RingInit(d, &ring, slots[:], u64(c.samples) * 4))
        n := max(blocks, 500)
        latencies := make([]f64, n)
        for warm_ms in ([]f64{0, 0.25, 1}) {
            for _ in 0 ..< 200 { compute.GraphSubmit(d, g); compute.DeviceWait(d) }
            cfg := compute.RealtimeConfig{period_ms = period, deadline_ms = period, blocks = n, warm_ms = warm_ms}
            r := compute.RealtimeRun(d, &ring, g, output, u64(c.samples) * 4, warm, cfg, latencies)
            fmt.printfln("[MEASURE] realtime block %d at %.0f Hz (%.3f ms), keep warm %s: latency median %.3f, p99 %.3f, p99.9 %.3f, max %.3f ms, missed %d of %d",
                c.samples, c.rate, period, warm_ms > 0 ? fmt.tprintf("every %v ms", warm_ms) : "off", r.latency.median, r.latency.p99, r.latency.p999, r.latency.max, r.misses, n)
        }
        delete(latencies)
        compute.RingFinit(&ring)
        compute.ScanFinit(&job); compute.ScanFinit(&tiny)
        compute.BufferFinit(&input); compute.BufferFinit(&output); compute.BufferFinit(&tiny_in); compute.BufferFinit(&tiny_out)
    }
}
