package main

// `odin run tool/measure -o:speed [-- --runs 50 --sizes 65536,1048576,16777216 reduce scan sort]`: the compute library's primitives timed
// on this machine, as `[MEASURE]` lines: the wall clock of a submit and a wait, and the GPU's own time from timestamps where the adapter
// has them. Medians and tails, a warm GPU (warm-up runs first). Say which device the numbers came from when they are written down.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import compute "../.."

main :: proc() {
    runs := 50
    sizes := []int{1 << 16, 1 << 20, 1 << 24}
    want: [3]bool // reduce, scan, sort
    realtime := false
    throughput := false
    matmul := false
    network := false
    recurrent := false
    norm := false
    attention := false
    transformer := false
    steps := false
    compact := false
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
        case "throughput": throughput, any_case = true, true
        case "matmul": matmul, any_case = true, true
        case "network": network, any_case = true, true
        case "recurrent": recurrent, any_case = true, true
        case "norm": norm, any_case = true, true
        case "attention": attention, any_case = true, true
        case "transformer": transformer, any_case = true, true
        case "steps": steps, any_case = true, true
        case "compact": compact, any_case = true, true
        case:
            fmt.eprintln("usage: measure [--runs N] [--sizes a,b,c] [reduce] [scan] [sort]")
            os.exit(2)
        }
        i += 1
    }
    if !any_case { want = {true, true, true} }
    if (realtime || throughput || matmul || network || recurrent || norm || attention || transformer || steps || compact) && !want[0] && !want[1] && !want[2] { sizes = sizes[:0] }

    d: compute.Device
    if !compute.DeviceInit(&d) {
        fmt.eprintln("no GPU adapter")
        os.exit(1)
    }
    defer compute.DeviceFinit(&d)
    fmt.printfln("device: %s (%v, %v), timestamps %v, storage offset alignment %d bytes", compute.DeviceName(&d), d.caps.backend, d.caps.adapter_type, d.caps.timestamps, d.caps.storage_offset_align)
    timer: compute.Timer
    timed := compute.TimerInit(&d, &timer)
    defer if timed { compute.TimerFinit(&timer) }
    p: compute.Primitives
    sk: compute.SortKernels
    assert(compute.PrimitivesInit(&d, &p) && compute.SortKernelsInit(&d, &sk))

    if realtime { measureRealtime(&d, p, runs) }
    if throughput { measureThroughput(&d, p, sk, runs) }
    if recurrent { measureRecurrent(&d, &timer, timed, runs); measureLstm(&d, &timer, timed, runs) }
    if norm { measureNorm(&d, &timer, timed, runs) }
    if attention { measureAttention(&d, &timer, timed, runs); measureAttentionDecode(&d, &timer, timed, runs) }
    if transformer { measureTransformer(&d, &timer, timed, runs); measureToken(&d, &timer, timed, runs) }
    if steps { measureSteps(&d, &timer, timed, runs) }
    if compact { measureCompact(&d, p, &timer, timed, runs) }
    if network { measureNetwork(&d, &timer, timed, runs) }
    if matmul { measureMatmul(&d, &timer, timed, runs); measureMatmulVariants(&d, &timer, timed, runs); measureGemv(&d, &timer, timed, runs) }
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

// Jobs of three sizes, submitted with 1 to 4 in flight: how much of the GPU's own time survives the trip through the CPU. `efficiency` is
// the rate against one over the GPU time of a job alone (the timestamps), so 1.0 is a GPU that never waits.
measureThroughput :: proc(d: ^compute.Device, p: compute.Primitives, sk: compute.SortKernels, jobs: int) {
    timer: compute.Timer
    timed := compute.TimerInit(d, &timer)
    defer if timed { compute.TimerFinit(&timer) }
    Workload :: enum { Scan_64K, Sort_1M, Fft_256x1024 }
    fk: compute.FftKernel
    assert(compute.FftKernelInit(d, &fk))
    for w in Workload {
        n: int
        switch w {
        case .Scan_64K: n = 1 << 16
        case .Sort_1M: n = 1 << 20
        case .Fft_256x1024: n = 256 * 1024 * 2
        }
        a, _ := compute.BufferInit(d, u64(n) * 4)
        b, _ := compute.BufferInit(d, u64(n) * 4)
        host := make([]u32, n)
        x: u32 = 88172645
        for &v in host {
            x ~= x << 13; x ~= x >> 17; x ~= x << 5
            v = w == .Fft_256x1024 ? transmute(u32)(f32(x % 2001) / 1000 - 1) : x
        }
        compute.BufferWriteSlice(d, a, 0, host)
        compute.BufferWriteSlice(d, b, 0, host)
        steps := make([]compute.Step, 256)
        g: compute.Graph
        compute.GraphInit(&g, steps)
        scan: compute.Scan
        sort: compute.SortPairs
        fft: compute.Fft
        source := b
        switch w {
        case .Scan_64K:
            assert(compute.ScanInit(d, &scan, p, a, b, n) && compute.ScanAdd(&g, scan))
        case .Sort_1M:
            assert(compute.SortPairsInit(d, &sort, p, sk, a, b, n) && compute.SortPairsAdd(&g, sort))
            source = a
        case .Fft_256x1024:
            assert(compute.FftInit(d, &fft, fk, a, 1024, 256) && compute.FftAdd(&g, fft))
            source = a
        }
        // The read back is the first 64 KB: a result a job of this kind would hand on (a spectrum slice, the top of a sort).
        bytes := u64(64 * 1024)
        wall, gpu := make([]f64, 30), make([]f64, 30)
        alone: f64
        if timed {
            compute.MeasureGraph(d, g, &timer, 10, wall, gpu)
            alone = compute.StatsOf(gpu).median
        }
        latencies := make([]f64, jobs)
        for in_flight in 1 ..= 4 {
            ring: compute.Ring
            slots: [4]compute.Slot
            assert(compute.RingInit(d, &ring, slots[:in_flight], bytes))
            for _ in 0 ..< 20 { compute.ThroughputRun(&ring, g, source, bytes, 4, in_flight, latencies) }
            r := compute.ThroughputRun(&ring, g, source, bytes, jobs, in_flight, latencies)
            fmt.printfln("[MEASURE] throughput %v, %d in flight: %.0f jobs/s (%.3f ms a job), latency median %.3f p99 %.3f ms; GPU alone %.3f ms, efficiency %.2f",
                w, in_flight, r.jobs_per_s, r.total_ms / f64(r.jobs), r.latency.median, r.latency.p99, alone, alone > 0 ? r.jobs_per_s * alone / 1000 : 0)
            compute.RingFinit(&ring)
        }
        // Several jobs in one submission: the CPU cost of a submit, a map and a poll is paid once for the batch (two in flight).
        if w != .Sort_1M {
            for copies in ([]int{4, 16}) {
                batched: compute.Graph
                compute.GraphInit(&batched, steps)
                for _ in 0 ..< copies {
                    switch w {
                    case .Scan_64K: assert(compute.ScanAdd(&batched, scan))
                    case .Fft_256x1024: assert(compute.FftAdd(&batched, fft))
                    case .Sort_1M:
                    }
                }
                ring: compute.Ring
                slots: [2]compute.Slot
                assert(compute.RingInit(d, &ring, slots[:], bytes))
                for _ in 0 ..< 20 { compute.ThroughputRun(&ring, batched, source, bytes, 4, 2, latencies) }
                r := compute.ThroughputRun(&ring, batched, source, bytes, max(jobs / copies, 20), 2, latencies)
                rate := r.jobs_per_s * f64(copies)
                fmt.printfln("[MEASURE] throughput %v, %d jobs a submission, 2 in flight: %.0f jobs/s (%.3f ms a job), latency of a batch median %.3f p99 %.3f ms; efficiency %.2f",
                    w, copies, rate, 1000 / rate, r.latency.median, r.latency.p99, alone > 0 ? rate * alone / 1000 : 0)
                compute.RingFinit(&ring)
            }
        }
        // The batcher: jobs collected while the GPU is busy, a lone job goes at once. `outstanding` is how many jobs the caller has waiting.
        if w != .Sort_1M {
            for budget in ([]f64{0}) {
                in_flight := 2
                for outstanding in ([]int{2, 4, 8, 16, 64}) {
                    max_jobs := 16
                    ring: compute.Ring
                    slots: [4]compute.Slot
                    assert(compute.RingInit(d, &ring, slots[:in_flight], bytes * u64(max_jobs)))
                    bsteps := make([]compute.Step, max_jobs * 16)
                    bt: compute.Batcher
                    compute.BatcherInit(&bt, &ring, bsteps, bytes, max_jobs, budget, in_flight)
                    njobs := max(jobs, 1000)
                    lat := make([]f64, njobs)
                    for _ in 0 ..< 5 { compute.BatcherRun(&bt, g, source, 64, outstanding, lat) }
                    r := compute.BatcherRun(&bt, g, source, njobs, outstanding, lat)
                    fmt.printfln("[MEASURE] batcher %v, budget %.1f ms, %d outstanding: %.0f jobs/s (%.3f ms a job), latency median %.3f p99 %.3f ms; efficiency %.2f",
                        w, budget, outstanding, r.jobs_per_s, 1000 / r.jobs_per_s, r.latency.median, r.latency.p99, alone > 0 ? r.jobs_per_s * alone / 1000 : 0)
                    delete(lat); delete(bsteps)
                    compute.RingFinit(&ring)
                }
            }
        }
        // The same with the results left on the GPU (a job whose output the next job reads): no copy, no map, the queue's work done callback.
        if w != .Sort_1M {
            for outstanding in ([]int{2, 4, 16, 64}) {
                ring: compute.Ring
                slots: [2]compute.Slot
                assert(compute.RingInit(d, &ring, slots[:], 4))
                bsteps := make([]compute.Step, 16 * 16)
                bt: compute.Batcher
                compute.BatcherInit(&bt, &ring, bsteps, 0, 16)
                lat := make([]f64, 1000)
                for _ in 0 ..< 5 { compute.BatcherRun(&bt, g, source, 64, outstanding, lat) }
                r := compute.BatcherRun(&bt, g, source, 1000, outstanding, lat)
                fmt.printfln("[MEASURE] batcher resident %v, %d outstanding: %.0f jobs/s (%.3f ms a job), latency median %.3f p99 %.3f ms",
                    w, outstanding, r.jobs_per_s, 1000 / r.jobs_per_s, r.latency.median, r.latency.p99)
                delete(lat); delete(bsteps)
                compute.RingFinit(&ring)
            }
        }
        delete(latencies); delete(wall); delete(gpu)
        compute.ScanFinit(&scan); compute.SortPairsFinit(&sort); compute.FftFinit(&fft)
        compute.BufferFinit(&a); compute.BufferFinit(&b)
        delete(steps); delete(host)
    }
}

// Square sizes and the shapes of a network layer (a batch of 64 rows and one row through a 1024 wide layer), with the bias and Relu fused.
measureMatmul :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    k: compute.MatmulKernel
    assert(compute.MatmulKernelInit(d, &k))
    defer compute.MatmulKernelFinit(&k)
    Shape :: struct { m, n, k: int }
    shapes := []Shape{{128, 128, 128}, {256, 256, 256}, {512, 512, 512}, {1024, 1024, 1024}, {2048, 2048, 2048}, {64, 1024, 1024}, {1, 1024, 1024}, {1, 256, 256}}
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for sh in shapes {
        a, _ := compute.BufferInit(d, u64(sh.m * sh.k) * 4)
        b, _ := compute.BufferInit(d, u64(sh.k * sh.n) * 4)
        bias, _ := compute.BufferInit(d, u64(sh.n) * 4)
        c, _ := compute.BufferInit(d, u64(sh.m * sh.n) * 4)
        host := make([]f32, max(sh.m * sh.k, sh.k * sh.n))
        x: u32 = 88172645
        for &v in host { x ~= x << 13; x ~= x >> 17; x ~= x << 5; v = f32(x % 2001) / 1000 - 1 }
        compute.BufferWriteSlice(d, a, 0, host[:sh.m * sh.k])
        compute.BufferWriteSlice(d, b, 0, host[:sh.k * sh.n])
        compute.BufferWriteSlice(d, bias, 0, host[:sh.n])
        mm: compute.Matmul
        assert(compute.MatmulInit(d, &mm, k, a, b, bias, c, sh.m, sh.n, sh.k, true, .Relu))
        steps: [1]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, steps[:])
        assert(compute.MatmulAdd(&g, mm))
        compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
        flops := 2 * f64(sh.m) * f64(sh.n) * f64(sh.k)
        ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
        if timed {
            fmt.printfln("[MEASURE] matmul %d x %d x %d: GPU %.3f ms = %.0f GFLOP/s, wall %.3f ms = %.0f GFLOP/s, p99 wall %.3f ms", sh.m, sh.n, sh.k, gs.median, flops / gs.median / 1e6, ws.median, flops / ws.median / 1e6, ws.p99)
        } else {
            fmt.printfln("[MEASURE] matmul %d x %d x %d: wall %.3f ms = %.0f GFLOP/s, p99 %.3f ms", sh.m, sh.n, sh.k, ws.median, flops / ws.median / 1e6, ws.p99)
        }
        compute.MatmulFinit(&mm)
        compute.BufferFinit(&a); compute.BufferFinit(&b); compute.BufferFinit(&bias); compute.BufferFinit(&c)
        delete(host)
    }
}

// A few rows through a layer: the GEMV kernel against the tile kernel on the same shapes, in GB/s of weights read (the limit of both).
measureGemv :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    gk: compute.GemvKernel
    mk: compute.MatmulKernel
    assert(compute.GemvKernelInit(d, &gk) && compute.MatmulKernelInit(d, &mk))
    defer { compute.GemvKernelFinit(&gk); compute.MatmulKernelFinit(&mk) }
    // The same kernels with other row counts a workgroup (4, 12, 16), wide and half weights: rows 4 and 8 are the choice of `GemvKernelInit`.
    row_choices := [3]int{4, 12, 16}
    gks: [3]compute.GemvKernel
    for rows, i in row_choices { assert(compute.GemvKernelInit(d, &gks[i], rows)) }
    defer { for &g in gks { compute.GemvKernelFinit(&g) } }
    Shape :: struct { m, n, k: int }
    shapes := []Shape{{1, 256, 256}, {1, 1024, 1024}, {1, 4096, 4096}, {1, 512, 2048}, {1, 2048, 512}, {4, 1024, 1024}, {8, 1024, 1024}, {8, 4096, 4096}, {1, 64, 64}, {1, 128, 128}, {1, 8192, 1024}, {16, 1024, 1024}, {32, 1024, 1024}, {16, 4096, 4096}, {32, 4096, 4096}, {4, 4096, 4096}, {12, 4096, 4096}, {24, 4096, 4096}}
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for sh in shapes {
        x, _ := compute.BufferInit(d, u64(sh.m * sh.k) * 4)
        w, _ := compute.BufferInit(d, u64(sh.k * sh.n) * 4)
        bias, _ := compute.BufferInit(d, u64(sh.n) * 4)
        y, _ := compute.BufferInit(d, u64(sh.m * sh.n) * 4)
        host := make([]f32, sh.k * sh.n)
        v: u32 = 88172645
        for &e in host { v ~= v << 13; v ~= v >> 17; v ~= v << 5; e = f32(v % 2001) / 1000 - 1 }
        compute.BufferWriteSlice(d, x, 0, host[:sh.m * sh.k])
        compute.BufferWriteSlice(d, w, 0, host)
        compute.BufferWriteSlice(d, bias, 0, host[:sh.n])
        wh, _ := compute.BufferInit(d, u64(sh.k * sh.n) * 2)
        hp := make([]f32, sh.k * sh.n / 2)
        compute.GemvPackWeights(host, hp, sh.n, sh.k)
        compute.BufferWriteSlice(d, wh, 0, hp)
        delete(hp)
        wq, _ := compute.BufferInit(d, u64(sh.k * sh.n))
        sq, _ := compute.BufferInit(d, u64(sh.n) * 4)
        qp, qs := make([]f32, sh.k * sh.n / 4), make([]f32, sh.n)
        compute.GemvPackInt8(host, qp, qs, nil, sh.n, sh.k)
        compute.BufferWriteSlice(d, wq, 0, qp)
        compute.BufferWriteSlice(d, sq, 0, qs)
        delete(qp); delete(qs)
        w4, _ := compute.BufferInit(d, u64(sh.k * sh.n) / 2)
        qp, qs = make([]f32, sh.k * sh.n / 8), make([]f32, sh.n)
        compute.GemvPackInt4(host, qp, qs, nil, sh.n, sh.k)
        compute.BufferWriteSlice(d, w4, 0, qp)
        compute.BufferWriteSlice(d, sq, 0, qs)
        delete(qp); delete(qs)
        steps: [2]compute.Step
        g: compute.Graph
        gv: compute.Gemv
        mm: compute.Matmul
        bytes := f64(sh.k * sh.n) * 4
        for which in 0 ..< 12 {
            compute.GraphInit(&g, steps[:])
            if which == 11 {
                assert(compute.GemvInit(d, &gv, gk, x, w4, bias, y, sh.m, sh.n, sh.k, true, .Relu, .Int4, sq) && compute.GemvAdd(&g, gv))
            } else if which == 10 {
                assert(compute.GemvInit(d, &gv, gk, x, wq, bias, y, sh.m, sh.n, sh.k, true, .Relu, .Int8, sq) && compute.GemvAdd(&g, gv))
            } else if which >= 4 {
                i := (which - 4) / 2
                assert(compute.GemvInit(d, &gv, gks[i], x, which % 2 == 1 ? wh : w, bias, y, sh.m, sh.n, sh.k, true, .Relu, which % 2 == 1 ? .Half : .Wide) && compute.GemvAdd(&g, gv))
            } else if which < 3 {
                assert(compute.GemvInit(d, &gv, gk, x, which == 2 ? wh : w, bias, y, sh.m, sh.n, sh.k, true, .Relu, which == 0 ? .Scalar : which == 1 ? .Wide : .Half) && compute.GemvAdd(&g, gv))
            } else {
                assert(compute.MatmulInit(d, &mm, mk, x, w, bias, y, sh.m, sh.n, sh.k, true, .Relu) && compute.MatmulAdd(&g, mm))
            }
            compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
            ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
            name := which == 0 ? "gemv" : which == 1 ? "gemv4" : which == 2 ? "gemv16" : which == 3 ? "tile" : which == 10 ? "gemv8" : which == 11 ? "gemv4bit" : fmt.tprintf("%s rows %d", which % 2 == 1 ? "gemv16" : "gemv4", row_choices[(which - 4) / 2])
            if timed {
                fmt.printfln("[MEASURE] %s %d x %d x %d: GPU %.4f ms = %.0f GB/s, wall %.3f ms, p99 wall %.3f ms", name, sh.m, sh.n, sh.k, gs.median, bytes / gs.median / 1e6, ws.median, ws.p99)
            } else {
                fmt.printfln("[MEASURE] %s %d x %d x %d: wall %.3f ms = %.0f GB/s, p99 %.3f ms", name, sh.m, sh.n, sh.k, ws.median, bytes / ws.median / 1e6, ws.p99)
            }
            if which < 3 || which >= 4 { compute.GemvFinit(&gv) } else { compute.MatmulFinit(&mm) }
        }
        compute.BufferFinit(&x); compute.BufferFinit(&w); compute.BufferFinit(&wh); compute.BufferFinit(&bias); compute.BufferFinit(&y); compute.BufferFinit(&wq); compute.BufferFinit(&w4); compute.BufferFinit(&sq)
        delete(host)
    }
}

// A small network of three fully connected layers (Relu, Relu, none), one row through it, on the GPU as one graph of three GEMVs and on the CPU as
// plain loops on one thread (the audio thread's budget). The CPU loop is the obvious one, not RTNeural's tuned code: it says where the GPU's round
// trip stops mattering, not who wins against the best CPU library.
measureNetwork :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    gk: compute.GemvKernel
    assert(compute.GemvKernelInit(d, &gk))
    defer compute.GemvKernelFinit(&gk)
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for width in ([]int{32, 64, 128, 256, 512, 1024, 2048}) {
        LAYERS :: 3
        weights: [LAYERS]compute.Buffer
        biases: [LAYERS]compute.Buffer
        acts: [LAYERS + 1]compute.Buffer // input, two hidden, output
        host_w: [LAYERS][]f32
        host_b: [LAYERS][]f32
        v: u32 = 88172645
        next := proc(v: ^u32) -> f32 { v^ ~= v^ << 13; v^ ~= v^ >> 17; v^ ~= v^ << 5; return f32(v^ % 2001) / 1000 - 1 }
        scale := 1 / f32(width)
        for l in 0 ..< LAYERS {
            host_w[l] = make([]f32, width * width)
            host_b[l] = make([]f32, width)
            for &e in host_w[l] { e = next(&v) * scale * 2 }
            for &e in host_b[l] { e = next(&v) * 0.1 }
            weights[l], _ = compute.BufferInit(d, u64(width * width) * 4)
            biases[l], _ = compute.BufferInit(d, u64(width) * 4)
            compute.BufferWriteSlice(d, weights[l], 0, host_w[l])
            compute.BufferWriteSlice(d, biases[l], 0, host_b[l])
        }
        for &a in acts { a, _ = compute.BufferInit(d, u64(width) * 4) }
        input := make([]f32, width)
        for &e in input { e = next(&v) }
        compute.BufferWriteSlice(d, acts[0], 0, input)
        gemvs: [LAYERS]compute.Gemv
        steps: [2 * LAYERS]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, steps[:])
        for l in 0 ..< LAYERS {
            act: compute.Activation = l < LAYERS - 1 ? .Relu : .None
            assert(compute.GemvInit(d, &gemvs[l], gk, acts[l], weights[l], biases[l], acts[l + 1], 1, width, width, true, act) && compute.GemvAdd(&g, gemvs[l]))
        }
        compute.MeasureGraph(d, g, timed ? timer : nil, 20, wall, gpu)
        ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)

        // The CPU: y = relu(x * W + b) as an axpy per input, which the compiler vectorizes.
        cpu := make([]f64, runs)
        a, b := make([]f32, width), make([]f32, width)
        for r in 0 ..< runs + 20 {
            copy(a, input)
            start := time.tick_now()
            for l in 0 ..< LAYERS {
                copy(b, host_b[l])
                for kk in 0 ..< width {
                    xk := a[kk]
                    row := host_w[l][kk * width:(kk + 1) * width]
                    for j in 0 ..< width { b[j] += xk * row[j] }
                }
                if l < LAYERS - 1 { for j in 0 ..< width { b[j] = max(b[j], 0) } }
                a, b = b, a
            }
            if r >= 20 { cpu[r - 20] = f64(time.tick_since(start)) / 1e6 }
        }
        cs := compute.StatsOf(cpu)
        fmt.printfln("[MEASURE] network 3 x %d x %d, one row: GPU %.4f ms, GPU round trip %.3f ms (p99 %.3f), CPU one thread %.4f ms (p99 %.4f); %s",
            width, width, gs.median, ws.median, ws.p99, cs.median, cs.p99, ws.median < cs.median ? "GPU faster by the wall clock" : "CPU faster by the wall clock")
        delete(cpu); delete(a); delete(b); delete(input)
        for l in 0 ..< LAYERS {
            compute.GemvFinit(&gemvs[l])
            compute.BufferFinit(&weights[l]); compute.BufferFinit(&biases[l])
            delete(host_w[l]); delete(host_b[l])
        }
        for &x in acts { compute.BufferFinit(&x) }
    }
}

// A GRU over a block of 64 samples of one input (an audio block), `streams` independent streams at once: the GPU is the input projection (a matrix
// multiply over the whole block) and the recurrent kernel in one graph, the CPU is plain loops on one thread, stream after stream. The CPU loop is the
// obvious one (an axpy a weight row), not RTNeural's.
measureRecurrent :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    mk: compute.MatmulKernel
    assert(compute.MatmulKernelInit(d, &mk))
    defer compute.MatmulKernelFinit(&mk)
    gks: [compute.GruWeights]compute.GruKernel
    for w in compute.GruWeights { assert(compute.GruKernelInit(d, &gks[w], w)) }
    defer { for &k in gks { compute.GruKernelFinit(&k) } }
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    T :: 64
    for h in ([]int{16, 32, 64, 128, 256}) {
      for weights in compute.GruWeights {
        gk := gks[weights]
        for streams in ([]int{1, 8, 64}) {
            v: u32 = u32(h * 131 + streams) + 88172645
            next := proc(v: ^u32) -> f32 { v^ ~= v^ << 13; v^ ~= v^ >> 17; v^ ~= v^ << 5; return f32(v^ % 2001) / 1000 - 1 }
            scale := 2 / math.sqrt(f32(h))
            x_in := make([]f32, streams * T)
            wx := make([]f32, 3 * h)
            bx := make([]f32, 3 * h)
            wh_host := make([]f32, 3 * h * h)
            bh_host := make([]f32, 3 * h)
            for &e in x_in { e = next(&v) }
            for &e in wx { e = next(&v) }
            for &e in bx { e = next(&v) * 0.1 }
            for &e in wh_host { e = next(&v) * scale }
            for &e in bh_host { e = next(&v) * 0.1 }
            b_x, _ := compute.BufferInit(d, u64(streams * T) * 4)
            b_wx, _ := compute.BufferInit(d, u64(3 * h) * 4)
            b_bx, _ := compute.BufferInit(d, u64(3 * h) * 4)
            b_gx, _ := compute.BufferInit(d, u64(streams * T * 3 * h) * 4)
            b_wh, _ := compute.BufferInit(d, u64(compute.GruWeightWords(h, weights)) * 4)
            b_bh, _ := compute.BufferInit(d, u64(3 * h) * 4)
            b_state, _ := compute.BufferInit(d, u64(streams * h) * 4)
            b_out, _ := compute.BufferInit(d, u64(streams * T * h) * 4)
            compute.BufferWriteSlice(d, b_x, 0, x_in)
            compute.BufferWriteSlice(d, b_wx, 0, wx)
            compute.BufferWriteSlice(d, b_bx, 0, bx)
            wh_packed := make([]f32, compute.GruWeightWords(h, weights))
            if weights == .F16 { compute.GruRoundWeights(wh_host) }
            compute.GruPackWeights(wh_host, wh_packed, h, weights)
            compute.BufferWriteSlice(d, b_wh, 0, wh_packed)
            delete(wh_packed)
            compute.BufferWriteSlice(d, b_bh, 0, bh_host)
            mm: compute.Matmul
            gru: compute.Gru
            steps: [2]compute.Step
            g: compute.Graph
            compute.GraphInit(&g, steps[:])
            assert(compute.MatmulInit(d, &mm, mk, b_x, b_wx, b_bx, b_gx, streams * T, 3 * h, 1, true) && compute.MatmulAdd(&g, mm))
            assert(compute.GruInit(d, &gru, gk, b_gx, b_wh, b_bh, b_state, b_out, h, T, streams) && compute.GruAdd(&g, gru))
            compute.MeasureGraph(d, g, timed ? timer : nil, 20, wall, gpu)
            ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)

            cpu := make([]f64, runs)
            hs := make([]f32, h)
            ar, az, an := make([]f32, h), make([]f32, h), make([]f32, h)
            for r in 0 ..< runs + 10 {
                start := time.tick_now()
                for b in 0 ..< streams {
                    for u in 0 ..< h { hs[u] = 0 }
                    for st in 0 ..< T {
                        xv := x_in[b * T + st]
                        for u in 0 ..< h { ar[u] = bh_host[u]; az[u] = bh_host[h + u]; an[u] = bh_host[2 * h + u] }
                        for kk in 0 ..< h {
                            hk := hs[kk]
                            rr := wh_host[kk * h:(kk + 1) * h]
                            rz := wh_host[h * h + kk * h:h * h + (kk + 1) * h]
                            rn := wh_host[2 * h * h + kk * h:2 * h * h + (kk + 1) * h]
                            for u in 0 ..< h { ar[u] += rr[u] * hk; az[u] += rz[u] * hk; an[u] += rn[u] * hk }
                        }
                        for u in 0 ..< h {
                            rg := 1 / (1 + math.exp(-(xv * wx[u] + bx[u] + ar[u])))
                            zg := 1 / (1 + math.exp(-(xv * wx[h + u] + bx[h + u] + az[u])))
                            ng := math.tanh(xv * wx[2 * h + u] + bx[2 * h + u] + rg * an[u])
                            hs[u] = (1 - zg) * ng + zg * hs[u]
                        }
                    }
                }
                if r >= 10 { cpu[r - 10] = f64(time.tick_since(start)) / 1e6 }
            }
            cs := compute.StatsOf(cpu)
            fmt.printfln("[MEASURE] gru %v weights h %d, %d streams x %d samples: GPU %.4f ms, GPU round trip %.3f ms (p99 %.3f), CPU one thread %.4f ms (p99 %.4f); %s",
                weights, h, streams, T, gs.median, ws.median, ws.p99, cs.median, cs.p99, ws.median < cs.median ? "GPU faster by the wall clock" : "CPU faster by the wall clock")
            delete(cpu); delete(hs); delete(ar); delete(az); delete(an)
            compute.MatmulFinit(&mm); compute.GruFinit(&gru)
            for bf in ([]^compute.Buffer{&b_x, &b_wx, &b_bx, &b_gx, &b_wh, &b_bh, &b_state, &b_out}) { compute.BufferFinit(bf) }
            delete(x_in); delete(wx); delete(bx); delete(wh_host); delete(bh_host)
        }
      }
    }
}

// The recurrent kernels alone (no input projection), GRU and LSTM of one size side by side in the same run, 64 streams of 64 samples: the GPU clock of
// a PC moves the absolute times between runs, so only the pairs of one run say how much an LSTM costs more than a GRU.
measureLstm :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    T :: 64
    STREAMS :: 64
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for weights in compute.GruWeights {
        gk: compute.GruKernel
        lk: compute.LstmKernel
        assert(compute.GruKernelInit(d, &gk, weights) && compute.LstmKernelInit(d, &lk, weights))
        defer { compute.GruKernelFinit(&gk); compute.LstmKernelFinit(&lk) }
        for h in ([]int{64, 128, 256}) {
            for gates in ([]int{3, 4}) {
                b_gx, _ := compute.BufferInit(d, u64(STREAMS * T * gates * h) * 4)
                b_wh, _ := compute.BufferInit(d, u64(compute.GatesWeightWords(h, gates, weights)) * 4)
                b_bh, _ := compute.BufferInit(d, u64(gates * h) * 4)
                b_state, _ := compute.BufferInit(d, u64(STREAMS * 2 * h) * 4)
                b_out, _ := compute.BufferInit(d, u64(STREAMS * T * h) * 4)
                v: u32 = u32(h * 7 + gates) + 88172645
                host := make([]f32, max(STREAMS * T * gates * h, gates * h * h))
                for &e in host { v ~= v << 13; v ~= v >> 17; v ~= v << 5; e = (f32(v % 2001) / 1000 - 1) * 0.1 }
                compute.BufferWriteSlice(d, b_gx, 0, host[:STREAMS * T * gates * h])
                packed := make([]f32, compute.GatesWeightWords(h, gates, weights))
                compute.GatesPackWeights(host[:gates * h * h], packed, h, gates, weights)
                compute.BufferWriteSlice(d, b_wh, 0, packed)
                steps: [1]compute.Step
                g: compute.Graph
                compute.GraphInit(&g, steps[:])
                gru: compute.Gru
                lstm: compute.Lstm
                if gates == 3 {
                    assert(compute.GruInit(d, &gru, gk, b_gx, b_wh, b_bh, b_state, b_out, h, T, STREAMS) && compute.GruAdd(&g, gru))
                } else {
                    assert(compute.LstmInit(d, &lstm, lk, b_gx, b_wh, b_bh, b_state, b_out, h, T, STREAMS) && compute.LstmAdd(&g, lstm))
                }
                compute.MeasureGraph(d, g, timed ? timer : nil, 20, wall, gpu)
                ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
                fmt.printfln("[MEASURE] %s %v weights h %d, %d streams x %d samples, recurrent kernel alone: GPU %.4f ms, round trip %.3f ms",
                    gates == 3 ? "gru " : "lstm", weights, h, STREAMS, T, gs.median, ws.median)
                if gates == 3 { compute.GruFinit(&gru) } else { compute.LstmFinit(&lstm) }
                for bf in ([]^compute.Buffer{&b_gx, &b_wh, &b_bh, &b_state, &b_out}) { compute.BufferFinit(bf) }
                delete(host); delete(packed)
            }
        }
    }
}

// Softmax, layer norm and RMS norm over [rows][n]: one workgroup a row. GB/s counts the row once read and once written (the extra passes over a row
// come from the cache), so it is the lower bound of the traffic; 448 GB/s is the PC's memory.
measureNorm :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    k: compute.NormKernel
    assert(compute.NormKernelInit(d, &k))
    defer compute.NormKernelFinit(&k)
    Shape :: struct { rows, n: int }
    shapes := []Shape{{1, 1024}, {1, 4096}, {64, 64}, {64, 1024}, {256, 256}, {1024, 1024}, {4096, 1024}, {4096, 4096}, {16384, 64}}
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for sh in shapes {
        bytes := sh.rows * sh.n * 4
        x, _ := compute.BufferInit(d, u64(bytes))
        gamma, _ := compute.BufferInit(d, u64(sh.n) * 4)
        beta, _ := compute.BufferInit(d, u64(sh.n) * 4)
        y, _ := compute.BufferInit(d, u64(bytes))
        host := make([]f32, sh.rows * sh.n)
        v: u32 = 88172645
        for &e in host { v ~= v << 13; v ~= v >> 17; v ~= v << 5; e = f32(v % 2001) / 1000 - 1 }
        compute.BufferWriteSlice(d, x, 0, host)
        compute.BufferWriteSlice(d, gamma, 0, host[:sh.n])
        compute.BufferWriteSlice(d, beta, 0, host[:sh.n])
        for mode in compute.NormMode {
            steps: [1]compute.Step
            g: compute.Graph
            nm: compute.Norm
            compute.GraphInit(&g, steps[:])
            assert(compute.NormInit(d, &nm, k, mode, x, gamma, beta, y, sh.rows, sh.n, mode != .Softmax) && compute.NormAdd(&g, nm))
            compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
            ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
            ms := timed ? gs.median : ws.median
            fmt.printfln("[MEASURE] norm %v %d x %d: %s %.4f ms = %.0f GB/s (read and write once), wall %.3f ms", mode, sh.rows, sh.n, timed ? "GPU" : "wall", ms, f64(2 * bytes) / ms / 1e6, ws.median)
            compute.NormFinit(&nm)
        }
        compute.BufferFinit(&x); compute.BufferFinit(&gamma); compute.BufferFinit(&beta); compute.BufferFinit(&y)
        delete(host)
    }
}

// The plain, transposed and batched products side by side in one run (the GPU clock moves between runs): 1024 and 2048 cubed with every flag
// combination, and the two products of attention for 16 heads (Q K^T: the second matrix stored n x k, then the scores times V).
measureMatmulVariants :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    k: compute.MatmulKernel
    assert(compute.MatmulKernelInit(d, &k))
    defer compute.MatmulKernelFinit(&k)
    Case :: struct { name: string, m, n, kk: int, opts: compute.MatmulOptions }
    cases := []Case{
        {"plain", 1024, 1024, 1024, {}}, {"trans_a", 1024, 1024, 1024, {trans_a = true}}, {"trans_b", 1024, 1024, 1024, {trans_b = true}}, {"both", 1024, 1024, 1024, {trans_a = true, trans_b = true}},
        {"plain", 2048, 2048, 2048, {}}, {"trans_a", 2048, 2048, 2048, {trans_a = true}}, {"trans_b", 2048, 2048, 2048, {trans_b = true}}, {"both", 2048, 2048, 2048, {trans_a = true, trans_b = true}},
        {"16 x QK^T", 256, 256, 64, {batch = 16, trans_b = true, alpha = 0.125}}, {"16 x PV", 256, 64, 256, {batch = 16}},
        {"64 x QK^T", 128, 128, 64, {batch = 64, trans_b = true, alpha = 0.125}}, {"64 x PV", 128, 64, 128, {batch = 64}},
    }
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for cs in cases {
        batch := max(cs.opts.batch, 1)
        a, _ := compute.BufferInit(d, u64(batch * cs.m * cs.kk) * 4)
        b, _ := compute.BufferInit(d, u64(batch * cs.kk * cs.n) * 4)
        bias, _ := compute.BufferInit(d, u64(cs.n) * 4)
        c, _ := compute.BufferInit(d, u64(batch * cs.m * cs.n) * 4)
        host := make([]f32, batch * max(cs.m * cs.kk, cs.kk * cs.n))
        v: u32 = 88172645
        for &e in host { v ~= v << 13; v ~= v >> 17; v ~= v << 5; e = f32(v % 2001) / 1000 - 1 }
        compute.BufferWriteSlice(d, a, 0, host[:batch * cs.m * cs.kk])
        compute.BufferWriteSlice(d, b, 0, host[:batch * cs.kk * cs.n])
        mm: compute.Matmul
        assert(compute.MatmulInit(d, &mm, k, a, b, bias, c, cs.m, cs.n, cs.kk, false, .None, cs.opts))
        steps: [1]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, steps[:])
        assert(compute.MatmulAdd(&g, mm))
        compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
        flops := 2 * f64(batch) * f64(cs.m) * f64(cs.n) * f64(cs.kk)
        ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
        ms := timed ? gs.median : ws.median
        fmt.printfln("[MEASURE] matmul variant %s %d x %d x %d: %s %.4f ms = %.0f GFLOP/s", cs.name, cs.m, cs.n, cs.kk, timed ? "GPU" : "wall", ms, flops / ms / 1e6)
        compute.MatmulFinit(&mm)
        compute.BufferFinit(&a); compute.BufferFinit(&b); compute.BufferFinit(&bias); compute.BufferFinit(&c)
        delete(host)
    }
}

// Attention for several heads in one graph (Q K^T, softmax, times V). GFLOP/s counts the two products (4 heads tokens^2 dim); the softmax passes over
// the scores are why it is under the matmul's rate.
measureAttention :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    k: compute.AttentionKernel
    assert(compute.AttentionKernelInit(d, &k))
    defer compute.AttentionKernelFinit(&k)
    Shape :: struct { heads, tokens, dim: int }
    shapes := []Shape{{1, 64, 64}, {8, 64, 64}, {8, 128, 64}, {16, 256, 64}, {16, 512, 64}, {8, 1024, 64}, {12, 512, 64}, {4, 2048, 64}}
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for sh in shapes {
      for causal in ([]bool{false, true}) {
        n := sh.heads * sh.tokens * sh.dim
        q, _ := compute.BufferInit(d, u64(n) * 4)
        kb, _ := compute.BufferInit(d, u64(n) * 4)
        v, _ := compute.BufferInit(d, u64(n) * 4)
        out, _ := compute.BufferInit(d, u64(n) * 4)
        host := make([]f32, n)
        x: u32 = 88172645
        for &e in host { x ~= x << 13; x ~= x >> 17; x ~= x << 5; e = f32(x % 2001) / 1000 - 1 }
        compute.BufferWriteSlice(d, q, 0, host)
        compute.BufferWriteSlice(d, kb, 0, host)
        compute.BufferWriteSlice(d, v, 0, host)
        at: compute.Attention
        assert(compute.AttentionInit(d, &at, k, q, kb, v, out, sh.heads, sh.tokens, sh.dim, causal))
        steps: [compute.ATTENTION_STEPS]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, steps[:])
        assert(compute.AttentionAdd(&g, at))
        compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
        ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
        ms := timed ? gs.median : ws.median
        flops := 4 * f64(sh.heads) * f64(sh.tokens) * f64(sh.tokens) * f64(sh.dim)
        fmt.printfln("[MEASURE] attention %d heads x %d tokens x %d%s: %s %.4f ms = %.0f GFLOP/s, wall %.3f ms (p99 %.3f)", sh.heads, sh.tokens, sh.dim, causal ? " causal" : "", timed ? "GPU" : "wall", ms, flops / ms / 1e6, ws.median, ws.p99)
        compute.AttentionFinit(&at)
        compute.BufferFinit(&q); compute.BufferFinit(&kb); compute.BufferFinit(&v); compute.BufferFinit(&out)
        delete(host)
      }
    }
}

// One token at a time: one query per head against a key value cache of a fixed capacity, `AttentionSetKeys` to the length so far. The graph
// costs the same for every length (the products run over the capacity), so the row says what one generated token costs in attention.
measureAttentionDecode :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    k: compute.AttentionKernel
    assert(compute.AttentionKernelInit(d, &k))
    defer compute.AttentionKernelFinit(&k)
    dk: compute.DecodeAttentionKernel
    assert(compute.DecodeAttentionKernelInit(d, &dk))
    defer compute.DecodeAttentionKernelFinit(&dk)
    Shape :: struct { heads, keys, dim: int }
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for sh in ([]Shape{{4, 256, 16}, {8, 512, 64}, {12, 1024, 64}, {12, 4096, 64}}) {
        nq, nk := sh.heads * sh.dim, sh.heads * sh.keys * sh.dim
        q, _ := compute.BufferInit(d, u64(nq) * 4)
        kb, _ := compute.BufferInit(d, u64(nk) * 4)
        v, _ := compute.BufferInit(d, u64(nk) * 4)
        out, _ := compute.BufferInit(d, u64(nq) * 4)
        host := make([]f32, nk)
        x: u32 = 88172645
        for &e in host { x ~= x << 13; x ~= x >> 17; x ~= x << 5; e = f32(x % 2001) / 1000 - 1 }
        compute.BufferWriteSlice(d, q, 0, host[:nq])
        compute.BufferWriteSlice(d, kb, 0, host)
        compute.BufferWriteSlice(d, v, 0, host)
        at: compute.Attention
        assert(compute.AttentionInit(d, &at, k, q, kb, v, out, sh.heads, 1, sh.dim, false, sh.keys))
        compute.AttentionSetKeys(d, at, sh.keys / 2)
        steps: [compute.ATTENTION_STEPS]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, steps[:])
        assert(compute.AttentionAdd(&g, at))
        compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
        ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
        fmt.printfln("[MEASURE] attention decode %d heads x %d keys x %d: %s %.4f ms, wall %.3f ms (p99 %.3f)", sh.heads, sh.keys, sh.dim, timed ? "GPU" : "wall", timed ? gs.median : ws.median, ws.median, ws.p99)
        compute.AttentionFinit(&at)
        da: compute.DecodeAttention
        assert(compute.DecodeAttentionInit(d, &da, dk, q, kb, v, out, sh.heads, sh.keys, sh.dim))
        compute.DecodeAttentionSetKeys(d, da, sh.keys / 2)
        dsteps: [compute.DECODE_ATTENTION_STEPS]compute.Step
        dg: compute.Graph
        compute.GraphInit(&dg, dsteps[:])
        assert(compute.DecodeAttentionAdd(&dg, da))
        compute.MeasureGraph(d, dg, timed ? timer : nil, 10, wall, gpu)
        ws, gs = compute.StatsOf(wall), compute.StatsOf(gpu)
        bytes := 2 * f64(sh.heads * sh.keys / 2 * sh.dim) * 4
        ms := timed ? gs.median : ws.median
        fmt.printfln("[MEASURE] attention decode kernel %d heads x %d keys x %d: %s %.4f ms = %.0f GB/s of the valid half, wall %.3f ms (p99 %.3f)", sh.heads, sh.keys, sh.dim, timed ? "GPU" : "wall", ms, bytes / ms / 1e6, ws.median, ws.p99)
        compute.DecodeAttentionFinit(&da)
        compute.BufferFinit(&q); compute.BufferFinit(&kb); compute.BufferFinit(&v); compute.BufferFinit(&out)
        delete(host)
    }
}

// One token through a stack of blocks with a key value cache (17 steps a block, one graph, the position in the middle of the cache), f32 and half
// weights: the cost of a generated token. GB/s counts the weights, which every token reads once, and the valid half of the caches.
measureToken :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    k: compute.TokenKernel
    assert(compute.TokenKernelInit(d, &k))
    defer compute.TokenKernelFinit(&k)
    Case :: struct { name: string, heads, dim, ff, capacity, layers: int }
    cases := []Case{
        {"small audio model", 4, 16, 256, 64, 1}, {"small audio model", 4, 16, 256, 64, 4}, {"d 256", 4, 64, 1024, 512, 1}, {"d 256", 4, 64, 1024, 512, 6},
        {"base size", 12, 64, 3072, 1024, 1}, {"base size", 12, 64, 3072, 1024, 4}, {"base size", 12, 64, 3072, 1024, 12},
    }
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for cs in cases {
      for kind in ([]compute.TokenWeightKind{.F32, .Half, .Int8}) {
        model := cs.heads * cs.dim
        v: u32 = u32(model * 31 + cs.capacity) + 88172645
        fill :: proc(d: ^compute.Device, v: ^u32, n: int, scale, offset: f32, pack_n := 0, pack_k := 0, quant := compute.TokenWeightKind.Half, sc: ^compute.Buffer = nil) -> compute.Buffer {
            host := make([]f32, n)
            defer delete(host)
            for &e in host { v^ ~= v^ << 13; v^ ~= v^ >> 17; v^ ~= v^ << 5; e = (f32(v^ % 2001) / 1000 - 1) * scale + offset }
            if pack_n > 0 && quant == .Int8 {
                packed, hs := make([]f32, n / 4), make([]f32, pack_n)
                defer { delete(packed); delete(hs) }
                compute.GemvPackInt8(host, packed, hs, nil, pack_n, pack_k)
                b, _ := compute.BufferInit(d, u64(n / 4) * 4)
                compute.BufferWriteSlice(d, b, 0, packed)
                sc^, _ = compute.BufferInit(d, u64(pack_n) * 4)
                compute.BufferWriteSlice(d, sc^, 0, hs)
                return b
            }
            if pack_n > 0 {
                packed := make([]f32, n / 2)
                defer delete(packed)
                compute.GemvPackWeights(host, packed, pack_n, pack_k)
                b, _ := compute.BufferInit(d, u64(n / 2) * 4)
                compute.BufferWriteSlice(d, b, 0, packed)
                return b
            }
            b, _ := compute.BufferInit(d, u64(n) * 4)
            compute.BufferWriteSlice(d, b, 0, host)
            return b
        }
        weights := make([]compute.TokenWeights, cs.layers)
        blocks := make([]compute.TokenBlock, cs.layers)
        mids := make([]compute.Buffer, cs.layers - 1)
        steps := make([]compute.Step, cs.layers * compute.TOKEN_STEPS)
        defer { delete(weights); delete(blocks); delete(mids); delete(steps) }
        hn :: proc(kind: compute.TokenWeightKind, n, kk: int) -> (int, int) { return kind != .F32 ? n : 0, kind != .F32 ? kk : 0 }
        for &w in weights {
            a1, a2 := hn(kind, 3 * model, model)
            b1, b2 := hn(kind, model, model)
            c1, c2 := hn(kind, cs.ff, model)
            e1, e2 := hn(kind, model, cs.ff)
            sq, so, s1, s2: compute.Buffer
            w = compute.TokenWeights{
                ln1_gamma = fill(d, &v, model, 0.2, 1), ln1_beta = fill(d, &v, model, 0.1, 0), wqkv = fill(d, &v, model * 3 * model, 2 / f32(model), 0, a1, a2, kind, &sq),
                wo = fill(d, &v, model * model, 2 / f32(model), 0, b1, b2, kind, &so), bo = fill(d, &v, model, 0.1, 0), ln2_gamma = fill(d, &v, model, 0.2, 1), ln2_beta = fill(d, &v, model, 0.1, 0),
                w1 = fill(d, &v, model * cs.ff, 2 / f32(model), 0, c1, c2, kind, &s1), b1 = fill(d, &v, cs.ff, 0.1, 0), w2 = fill(d, &v, cs.ff * model, 2 / f32(cs.ff), 0, e1, e2, kind, &s2), b2 = fill(d, &v, model, 0.1, 0),
                scale_qkv = sq, scale_o = so, scale_1 = s1, scale_2 = s2,
            }
        }
        x := fill(d, &v, model, 1, 0)
        y, _ := compute.BufferInit(d, u64(model) * 4)
        ts: compute.TokenStack
        assert(compute.TokenStackInit(d, &ts, k, weights, blocks, mids, x, y, cs.heads, cs.dim, cs.ff, cs.capacity, kind))
        compute.TokenStackSetPosition(d, ts, cs.capacity / 2)
        g: compute.Graph
        compute.GraphInit(&g, steps)
        assert(compute.TokenStackAdd(&g, ts))
        compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
        ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
        ms := timed ? gs.median : ws.median
        bytes := (f64(4 * model * model + 2 * model * cs.ff) * (kind == .Half ? 0.5 : kind == .Int8 ? 0.25 : 1) + f64(cs.heads * cs.capacity * cs.dim)) * 4 * f64(cs.layers)
        fmt.printfln("[MEASURE] token stack %s x %d, %d heads x %d (d %d), ff %d, cache %d, %s weights: %s %.4f ms = %.0f GB/s, wall %.3f ms (p99 %.3f)", cs.name, cs.layers, cs.heads, cs.dim, model, cs.ff, cs.capacity, kind == .Half ? "half" : kind == .Int8 ? "int8" : "f32", timed ? "GPU" : "wall", ms, bytes / ms / 1e6, ws.median, ws.p99)
        compute.TokenStackFinit(&ts)
        compute.BufferFinit(&x); compute.BufferFinit(&y)
        for &w in weights {
            for b in ([]^compute.Buffer{&w.ln1_gamma, &w.ln1_beta, &w.wqkv, &w.wo, &w.bo, &w.ln2_gamma, &w.ln2_beta, &w.w1, &w.b1, &w.w2, &w.b2, &w.scale_qkv, &w.scale_o, &w.scale_1, &w.scale_2}) { compute.BufferFinit(b) }
        }
      }
    }
}

// One transformer block (14 steps, one graph) with random weights. GFLOP/s counts the matrix products: the q, k, v and output projections, the two
// MLP layers and the two attention products.
measureTransformer :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    k: compute.TransformerKernel
    assert(compute.TransformerKernelInit(d, &k))
    defer compute.TransformerKernelFinit(&k)
    Case :: struct { name: string, heads, dim, ff, tokens: int, causal: bool }
    cases := []Case{
        {"small audio model", 4, 16, 256, 64, true}, {"d 256", 4, 64, 1024, 128, false}, {"d 256", 4, 64, 1024, 512, false},
        {"d 512", 8, 64, 2048, 256, true}, {"base size", 12, 64, 3072, 128, false}, {"base size", 12, 64, 3072, 512, false}, {"base size causal", 12, 64, 3072, 512, true},
    }
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for cs in cases {
      for split in ([]bool{false, true}) {
        model := cs.heads * cs.dim
        v: u32 = u32(model * 31 + cs.tokens) + 88172645
        fill :: proc(d: ^compute.Device, v: ^u32, n: int, scale, offset: f32) -> compute.Buffer {
            host := make([]f32, n)
            defer delete(host)
            for &e in host { v^ ~= v^ << 13; v^ ~= v^ >> 17; v^ ~= v^ << 5; e = (f32(v^ % 2001) / 1000 - 1) * scale + offset }
            b, _ := compute.BufferInit(d, u64(n) * 4)
            compute.BufferWriteSlice(d, b, 0, host)
            return b
        }
        ws := 1 / math.sqrt(f32(model))
        w: compute.TransformerWeights
        w.ln1_gamma, w.ln1_beta, w.ln2_gamma, w.ln2_beta = fill(d, &v, model, 0.1, 1), fill(d, &v, model, 0.1, 0), fill(d, &v, model, 0.1, 1), fill(d, &v, model, 0.1, 0)
        w.wq, w.wk, w.wv = fill(d, &v, cs.heads * model * cs.dim, ws, 0), fill(d, &v, cs.heads * model * cs.dim, ws, 0), fill(d, &v, cs.heads * model * cs.dim, ws, 0)
        w.wo, w.bo = fill(d, &v, model * model, ws, 0), fill(d, &v, model, 0.1, 0)
        w.w1, w.b1 = fill(d, &v, model * cs.ff, ws, 0), fill(d, &v, cs.ff, 0.1, 0)
        w.w2, w.b2 = fill(d, &v, cs.ff * model, 1 / math.sqrt(f32(cs.ff)), 0), fill(d, &v, model, 0.1, 0)
        x := fill(d, &v, cs.tokens * model, 1, 0)
        y, _ := compute.BufferInit(d, u64(cs.tokens * model) * 4)
        tf: compute.Transformer
        assert(compute.TransformerInit(d, &tf, k, w, x, y, cs.heads, cs.dim, cs.ff, cs.tokens, cs.causal, split))
        steps: [compute.TRANSFORMER_STEPS]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, steps[:])
        assert(compute.TransformerAdd(&g, tf))
        compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
        ws2, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
        ms := timed ? gs.median : ws2.median
        t, dm := f64(cs.tokens), f64(model)
        flops := t * (8 * dm * dm + 4 * dm * f64(cs.ff)) + 4 * f64(cs.heads) * t * t * f64(cs.dim)
        fmt.printfln("[MEASURE] transformer block %s, %d heads x %d (d %d), ff %d, %d tokens%s%s: %s %.4f ms = %.0f GFLOP/s, wall %.3f ms (p99 %.3f)", cs.name, cs.heads, cs.dim, model, cs.ff, cs.tokens, cs.causal ? " causal" : "", split ? ", split k" : "", timed ? "GPU" : "wall", ms, flops / ms / 1e6, ws2.median, ws2.p99)
        compute.TransformerFinit(&tf)
        for b in ([]^compute.Buffer{&w.ln1_gamma, &w.ln1_beta, &w.wq, &w.wk, &w.wv, &w.wo, &w.bo, &w.ln2_gamma, &w.ln2_beta, &w.w1, &w.b1, &w.w2, &w.b2, &x, &y}) { compute.BufferFinit(b) }
      }
    }
}

// Where a graph's time goes, step by step (`steps`). Dispatch chains of a trivial kernel (4 workgroups of 64, one add) give the cost of a step as
// the chain grows: dependent (each step reads what the last wrote), independent (all read one buffer, each writes its own), and write after write (all
// read one buffer and write one). If wgpu put no barrier between independent steps they would cost less than dependent ones. Then a token block
// step by step (`StepTimer`: a timestamp between the dispatches, so each time includes the wait for the step before it).
measureSteps :: proc(d: ^compute.Device, timer: ^compute.Timer, timed: bool, runs: int) {
    if !timed {
        fmt.println("steps needs timestamps")
        return
    }
    SOURCE :: `
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read_write> b: array<f32>;
@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) g: vec3<u32>) { b[g.x] = a[g.x] + 1.0; }
`
    k: compute.Kernel
    assert(compute.KernelInit(d, &k, SOURCE, "main", {.Read, .Read_Write}))
    defer compute.KernelFinit(&k)
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    LENGTHS :: [5]int{1, 8, 32, 128, 512}
    for kind in 0 ..< 4 {
        for n in LENGTHS {
            bufs := make([]compute.Buffer, n + 2)
            steps := make([]compute.Step, n)
            for &b in bufs { b, _ = compute.BufferInit(d, 1024) }
            args, _ := compute.BufferInit(d, 16)
            counts := [4]u32{4, 1, 1, 0}
            compute.BufferWriteSlice(d, args, 0, counts[:])
            g: compute.Graph
            compute.GraphInit(&g, steps)
            for j in 0 ..< n {
                in_b, out_b: compute.Buffer
                switch kind {
                case 0: in_b, out_b = bufs[j % 2], bufs[(j + 1) % 2]
                case 1: in_b, out_b = bufs[0], bufs[2 + j % n]
                case 2: in_b, out_b = bufs[0], bufs[1]
                case 3: in_b, out_b = bufs[j % 2], bufs[(j + 1) % 2]
                }
                s: compute.Step
                if kind == 3 {
                    assert(compute.StepInitIndirect(d, &s, k, {in_b, out_b}, args))
                } else {
                    assert(compute.StepInit(d, &s, k, {in_b, out_b}, 4))
                }
                assert(compute.GraphAdd(&g, s))
            }
            compute.MeasureGraph(d, g, timer, 10, wall, gpu)
            ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
            fmt.printfln("[MEASURE] chain %s %d steps: GPU %.4f ms = %.2f us a step, wall %.3f ms", kind == 0 ? "dependent" : kind == 1 ? "independent" : kind == 2 ? "write after write" : "dependent indirect", n, gs.median, gs.median * 1000 / f64(n), ws.median)
            for i in 0 ..< n { compute.StepFinit(&steps[i]) }
            for &b in bufs { compute.BufferFinit(&b) }
            compute.BufferFinit(&args)
            delete(bufs); delete(steps)
        }
    }

    // Several independent chains in one graph, their steps interleaved (step j of every chain, then step j + 1): a barrier waits for everything before it, so
    // if the chains overlap the time grows slowly with their number.
    for chains in ([]int{1, 2, 4, 8, 16, 32}) {
        LEVELS :: 32
        bufs := make([]compute.Buffer, chains * 2)
        steps := make([]compute.Step, chains * LEVELS)
        for &b in bufs { b, _ = compute.BufferInit(d, 1024) }
        g: compute.Graph
        compute.GraphInit(&g, steps)
        for j in 0 ..< LEVELS {
            for c in 0 ..< chains {
                s: compute.Step
                assert(compute.StepInit(d, &s, k, {bufs[c * 2 + j % 2], bufs[c * 2 + (j + 1) % 2]}, 4))
                assert(compute.GraphAdd(&g, s))
            }
        }
        compute.MeasureGraph(d, g, timer, 10, wall, gpu)
        ws, gs := compute.StatsOf(wall), compute.StatsOf(gpu)
        fmt.printfln("[MEASURE] %d interleaved chains of %d dependent steps: GPU %.4f ms = %.2f us a level, %.2f us a step, wall %.3f ms", chains, LEVELS, gs.median, gs.median * 1000 / LEVELS, gs.median * 1000 / f64(chains * LEVELS), ws.median)
        for i in 0 ..< g.count { compute.StepFinit(&steps[i]) }
        for &b in bufs { compute.BufferFinit(&b) }
        delete(bufs); delete(steps)
    }

    // What a timestamp between dispatches costs: a dependent chain timed step by step, against the same chain in one pass.
    if d.caps.step_timestamps {
        bufs: [2]compute.Buffer
        for &b in bufs { b, _ = compute.BufferInit(d, 1024) }
        stp: [8]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, stp[:])
        for j in 0 ..< 8 {
            s: compute.Step
            assert(compute.StepInit(d, &s, k, {bufs[j % 2], bufs[(j + 1) % 2]}, 4))
            assert(compute.GraphAdd(&g, s))
        }
        st: compute.StepTimer
        assert(compute.StepTimerInit(d, &st, 8))
        one: [8]f64
        each := make([]f64, runs)
        for _ in 0 ..< 10 { compute.GraphSubmitStepTimed(d, g, &st); compute.StepTimerRead(&st, one[:]) }
        for r in 0 ..< runs {
            compute.GraphSubmitStepTimed(d, g, &st)
            compute.StepTimerRead(&st, one[:])
            sum: f64
            for e in one { sum += e }
            each[r] = sum / 8
        }
        compute.MeasureGraph(d, g, timer, 10, wall, gpu)
        fmt.printfln("[MEASURE] timestamp between dispatches: a trivial dependent step reads %.2f us with one, %.2f us in one pass without", compute.StatsOf(each).median * 1000, compute.StatsOf(gpu).median * 1000 / 8)
        delete(each)
        compute.StepTimerFinit(&st)
        for i in 0 ..< 8 { compute.StepFinit(&stp[i]) }
        for &b in bufs { compute.BufferFinit(&b) }
    }

    // Does a GEMV with no split of k (one workgroup adds up a whole column: the first step alone holds the result, no second step and no barrier) beat the
    // two steps of the split? GPU time of the two step graph against the first step alone with k cut into at most 1, 2, 4, 8 chunks.
    {
        gk: compute.GemvKernel
        assert(compute.GemvKernelInit(d, &gk))
        defer compute.GemvKernelFinit(&gk)
        Shape :: struct { kk, n: int }
        for sh in ([]Shape{{64, 192}, {64, 64}, {64, 256}, {256, 64}, {256, 768}, {256, 256}, {256, 1024}, {1024, 256}, {768, 2304}, {768, 768}, {768, 3072}, {3072, 768}}) {
            x, _ := compute.BufferInit(d, u64(sh.kk) * 4)
            w, _ := compute.BufferInit(d, u64(sh.kk * sh.n) * 4)
            y, _ := compute.BufferInit(d, u64(sh.n) * 4)
            line: [64]byte
            text := fmt.tprintf("[MEASURE] GEMV k %d n %d:", sh.kk, sh.n)
            for cap in ([]int{0, 1, 2, 4, 8}) {
                gv: compute.Gemv
                assert(compute.GemvInit(d, &gv, gk, x, w, x, y, 1, sh.n, sh.kk, false, .None, .Auto, {}, cap))
                steps: [2]compute.Step
                gr: compute.Graph
                compute.GraphInit(&gr, steps[:])
                if cap == 0 { assert(compute.GemvAdd(&gr, gv)) } else { assert(compute.GraphAdd(&gr, gv.steps[0])) }
                compute.MeasureGraph(d, gr, timer, 10, wall, gpu)
                text = fmt.tprintf("%s %s %.1f us", text, cap == 0 ? "split (two steps)" : fmt.tprintf("<= %d chunks (one step)", cap), compute.StatsOf(gpu).median * 1000)
                compute.GemvFinit(&gv)
            }
            _ = line
            fmt.println(text)
            compute.BufferFinit(&x); compute.BufferFinit(&w); compute.BufferFinit(&y)
        }
    }

    if !d.caps.step_timestamps {
        fmt.println("no timestamps between dispatches on this adapter: the token block steps are not timed")
        return
    }
    tk: compute.TokenKernel
    assert(compute.TokenKernelInit(d, &tk))
    defer compute.TokenKernelFinit(&tk)
    NAMES := [compute.TOKEN_STEPS]string{"layer norm + qkv partial", "qkv write q, k, v", "attention scores", "attention values", "attention sum", "out partial", "out residual + norm", "mlp1 partial", "mlp1 sum + gelu", "mlp2 partial", "mlp2 sum + residual"}
    Case :: struct { name: string, heads, dim, ff, capacity: int }
    for cs in ([]Case{{"small audio model", 4, 16, 256, 64}, {"d 256", 4, 64, 1024, 512}, {"base size", 12, 64, 3072, 1024}}) {
        model := cs.heads * cs.dim
        v: u32 = 88172645
        rnd :: proc(d: ^compute.Device, v: ^u32, n: int, scale, offset: f32) -> compute.Buffer {
            host := make([]f32, n)
            defer delete(host)
            for &e in host { v^ ~= v^ << 13; v^ ~= v^ >> 17; v^ ~= v^ << 5; e = (f32(v^ % 2001) / 1000 - 1) * scale + offset }
            b, _ := compute.BufferInit(d, u64(n) * 4)
            compute.BufferWriteSlice(d, b, 0, host)
            return b
        }
        w := compute.TokenWeights{
            ln1_gamma = rnd(d, &v, model, 0.2, 1), ln1_beta = rnd(d, &v, model, 0.1, 0), wqkv = rnd(d, &v, model * 3 * model, 2 / f32(model), 0),
            wo = rnd(d, &v, model * model, 2 / f32(model), 0), bo = rnd(d, &v, model, 0.1, 0), ln2_gamma = rnd(d, &v, model, 0.2, 1), ln2_beta = rnd(d, &v, model, 0.1, 0),
            w1 = rnd(d, &v, model * cs.ff, 2 / f32(model), 0), b1 = rnd(d, &v, cs.ff, 0.1, 0), w2 = rnd(d, &v, cs.ff * model, 2 / f32(cs.ff), 0), b2 = rnd(d, &v, model, 0.1, 0),
        }
        x := rnd(d, &v, model, 1, 0)
        y, _ := compute.BufferInit(d, u64(model) * 4)
        tb: compute.TokenBlock
        assert(compute.TokenInit(d, &tb, tk, w, x, y, cs.heads, cs.dim, cs.ff, cs.capacity))
        compute.TokenSetPosition(d, tb, cs.capacity / 2)
        stp: [compute.TOKEN_STEPS]compute.Step
        g: compute.Graph
        compute.GraphInit(&g, stp[:])
        assert(compute.TokenAdd(&g, tb) && g.count == compute.TOKEN_STEPS)
        compute.MeasureGraph(d, g, timer, 10, wall, gpu)
        total := compute.StatsOf(gpu).median
        st: compute.StepTimer
        assert(compute.StepTimerInit(d, &st, compute.TOKEN_STEPS))
        each: [compute.TOKEN_STEPS][]f64
        for &e in each { e = make([]f64, runs) }
        one: [compute.TOKEN_STEPS]f64
        for _ in 0 ..< 10 { compute.GraphSubmitStepTimed(d, g, &st); compute.StepTimerRead(&st, one[:]) }
        for r in 0 ..< runs {
            compute.GraphSubmitStepTimed(d, g, &st)
            compute.StepTimerRead(&st, one[:])
            for i in 0 ..< compute.TOKEN_STEPS { each[i][r] = one[i] }
        }
        // The most that removing barriers could give: the same graph without some steps (the result is wrong, the time is what a fused version could reach at best).
        // skip: the qkv scatter, the gelu step, the last sum; and all three.
        for skip in 0 ..< 5 {
            stp2: [compute.TOKEN_STEPS]compute.Step
            g2: compute.Graph
            compute.GraphInit(&g2, stp2[:])
            assert(compute.GraphAdd(&g2, tb.qkv_mv.steps[0]))
            if skip != 1 && skip != 4 { assert(compute.GraphAdd(&g2, tb.reduce_qkv)) }
            assert(compute.DecodeAttentionAdd(&g2, tb.attention))
            assert(compute.GraphAdd(&g2, tb.om.steps[0]) && compute.GraphAdd(&g2, tb.reduce_ln) && compute.GraphAdd(&g2, tb.mlp1.steps[0]))
            if skip != 2 && skip != 4 { assert(compute.GraphAdd(&g2, tb.mlp1.steps[1])) }
            assert(compute.GraphAdd(&g2, tb.mlp2.steps[0]))
            if skip != 3 && skip != 4 { assert(compute.GraphAdd(&g2, tb.reduce_out)) }
            compute.MeasureGraph(d, g2, timer, 10, wall, gpu)
            fmt.printfln("[MEASURE] token block %s without %s: %d steps, GPU %.1f us (the whole block %.1f)", cs.name, skip == 0 ? "nothing" : skip == 1 ? "the qkv scatter" : skip == 2 ? "the gelu sum" : skip == 3 ? "the last sum" : "all three", g2.count, compute.StatsOf(gpu).median * 1000, total * 1000)
        }
        sum: f64
        for i in 0 ..< compute.TOKEN_STEPS {
            med := compute.StatsOf(each[i]).median
            sum += med
            fmt.printfln("[MEASURE] token block %s, step %d %s: %.2f us", cs.name, i + 1, NAMES[i], med * 1000)
        }
        fmt.printfln("[MEASURE] token block %s: the steps add up to %.1f us, the pass as a whole (no timestamps between) takes %.1f us", cs.name, sum * 1000, total * 1000)
        for &e in each { delete(e) }
        compute.StepTimerFinit(&st)
        compute.TokenFinit(&tb)
        for b in ([]^compute.Buffer{&w.ln1_gamma, &w.ln1_beta, &w.wqkv, &w.wo, &w.bo, &w.ln2_gamma, &w.ln2_beta, &w.w1, &w.b1, &w.w2, &w.b2, &x, &y}) { compute.BufferFinit(b) }
    }
}

// Stream compaction against the scan it is built on (the same n): the flags as 0 and 1 in the caller's buffer (`binary`) or any nonzero word, at a tenth
// and a half kept. The difference to the scan is the scatter (and the normalise step).
measureCompact :: proc(d: ^compute.Device, p: compute.Primitives, timer: ^compute.Timer, timed: bool, runs: int) {
    ck: compute.CompactKernel
    assert(compute.CompactKernelInit(d, &ck))
    defer compute.CompactKernelFinit(&ck)
    wall, gpu := make([]f64, runs), make([]f64, runs)
    defer { delete(wall); delete(gpu) }
    for n in ([]int{1 << 16, 1 << 20, 1 << 24}) {
        flags, _ := compute.BufferInit(d, u64(n) * 4)
        values, _ := compute.BufferInit(d, u64(n) * 4)
        out, _ := compute.BufferInit(d, u64(n) * 4)
        count, _ := compute.BufferInit(d, 16)
        args, _ := compute.BufferInit(d, 16)
        ones, _ := compute.BufferInit(d, u64(n) * 4)
        scanned, _ := compute.BufferInit(d, u64(n) * 4)
        host := make([]u32, n)
        vals := make([]u32, n)
        for &v, i in vals { v = u32(i) }
        compute.BufferWriteSlice(d, values, 0, vals)
        steps := make([]compute.Step, compute.COMPACT_STEPS_MAX)
        for percent in ([]u32{10, 50}) {
            x: u32 = 2463534242
            for &v in host {
                x ~= x << 13; x ~= x >> 17; x ~= x << 5
                v = (x >> 8) % 100 < percent ? 1 : 0
            }
            compute.BufferWriteSlice(d, flags, 0, host)
            compute.BufferWriteSlice(d, ones, 0, host)
            for binary in ([]bool{true, false}) {
                c: compute.Compact
                assert(compute.CompactInit(d, &c, ck, p, flags, values, out, count, args, n, 256, binary))
                g: compute.Graph
                compute.GraphInit(&g, steps)
                assert(compute.CompactAdd(&g, c))
                compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
                st := compute.StatsOf(timed ? gpu : wall)
                fmt.printfln("[MEASURE] compact n %d, %d%% kept, %s flags: %.4f ms, %.0f M elements/s, %d steps", n, percent, binary ? "0/1" : "any", st.median, f64(n) / st.median / 1000, g.count)
                compute.CompactFinit(&c)
            }
        }
        sc: compute.Scan
        assert(compute.ScanInit(d, &sc, p, ones, scanned, n))
        g: compute.Graph
        compute.GraphInit(&g, steps)
        assert(compute.ScanAdd(&g, sc))
        compute.MeasureGraph(d, g, timed ? timer : nil, 10, wall, gpu)
        st := compute.StatsOf(timed ? gpu : wall)
        fmt.printfln("[MEASURE] scan alone n %d: %.4f ms, %.0f M elements/s (the control)", n, st.median, f64(n) / st.median / 1000)
        compute.ScanFinit(&sc)
        delete(steps); delete(host); delete(vals)
        for b in ([]^compute.Buffer{&flags, &values, &out, &count, &args, &ones, &scanned}) { compute.BufferFinit(b) }
    }
}
