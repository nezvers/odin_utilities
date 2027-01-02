#+build !js
package compute

// GPU timestamps around a graph, and the numbers of many runs. The wall clock of a submit and a wait includes the driver and the
// operating system (the tail of a shared desktop GPU shows there); the timestamps are the time the GPU spent in the pass, so the
// two together say whether a slow run was the GPU or the way to it. Timestamps are there when `Caps.timestamps` is set.

import "core:fmt"
import "core:slice"
import "core:time"
import "vendor:wgpu"

Timer :: struct {
    queries: wgpu.QuerySet,
    resolve: wgpu.Buffer, // two u64 ticks
    staging: wgpu.Buffer,
    period:  f32,         // nanoseconds a tick
    mapped:  bool,
    device:  ^Device,
}

TimerInit :: proc(d: ^Device, t: ^Timer) -> bool {
    t^ = {}
    if !d.caps.timestamps { return false }
    t.device = d
    t.queries = wgpu.DeviceCreateQuerySet(d.device, &{type = .Timestamp, count = 2})
    t.resolve = wgpu.DeviceCreateBuffer(d.device, &{usage = {.QueryResolve, .CopySrc}, size = 16})
    t.staging = wgpu.DeviceCreateBuffer(d.device, &{usage = {.MapRead, .CopyDst}, size = 16})
    t.period = wgpu.QueueGetTimestampPeriod(d.queue)
    return t.queries != nil && t.resolve != nil && t.staging != nil
}

TimerFinit :: proc(t: ^Timer) {
    if t.queries != nil { wgpu.QuerySetRelease(t.queries) }
    if t.resolve != nil { wgpu.BufferRelease(t.resolve) }
    if t.staging != nil { wgpu.BufferRelease(t.staging) }
    t^ = {}
}

// Like `GraphSubmit`, with a timestamp at the start and the end of the pass; `TimerRead` gives the time.
GraphSubmitTimed :: proc(d: ^Device, g: Graph, t: ^Timer) {
    writes := wgpu.PassTimestampWrites{querySet = t.queries, beginningOfPassWriteIndex = 0, endOfPassWriteIndex = 1}
    encoder := wgpu.DeviceCreateCommandEncoder(d.device)
    graphEncode(encoder, g, &writes)
    wgpu.CommandEncoderResolveQuerySet(encoder, t.queries, 0, 2, t.resolve, 0)
    wgpu.CommandEncoderCopyBufferToBuffer(encoder, t.resolve, 0, t.staging, 0, 16)
    cb := wgpu.CommandEncoderFinish(encoder)
    wgpu.QueueSubmit(d.queue, {cb})
    wgpu.CommandBufferRelease(cb)
    wgpu.CommandEncoderRelease(encoder)
}

// Waits for the submission of `GraphSubmitTimed` and returns the milliseconds the pass took on the GPU.
TimerRead :: proc(t: ^Timer) -> f64 {
    t.mapped = false
    wgpu.BufferMapAsync(t.staging, {.Read}, 0, 16, {mode = .AllowSpontaneos, callback = onTimerMap, userdata1 = t})
    begin := time.tick_now()
    for !t.mapped {
        wgpu.DevicePoll(t.device.device, true)
        // On Windows a blocking poll with nothing to wait for returns at once, so a read that never completes burns a core for good (two test
        // threads did for 9 minutes): fail with the wgpu errors after the same limit as `RingPoll`.
        if time.tick_since(begin) > RING_WAIT_LIMIT {
            errors, last := DeviceErrors(t.device)
            panic(fmt.tprintf("a timestamp read did not finish in %v (wgpu errors: %d, the last: %s)", RING_WAIT_LIMIT, errors, last))
        }
    }
    ticks := (cast([^]u64)raw_data(wgpu.BufferGetConstMappedRange(t.staging, 0, 16)))[:2]
    elapsed := ticks[1] - ticks[0]
    wgpu.BufferUnmap(t.staging)
    return f64(elapsed) * f64(t.period) / 1e6
}

@(private)
onTimerMap :: proc "c" (status: wgpu.MapAsyncStatus, message: string, u1, u2: rawptr) {
    (cast(^Timer)u1).mapped = true
}

// A timestamp between every two steps of a graph: the GPU time of each step, to see where a graph's time goes (its total is not the time of
// the graph in `Timer`: a timestamp between dispatches costs a little and a step's time includes the wait for the one before it). Needs
// `Caps.step_timestamps`; `max_steps` is the longest graph it can time.
StepTimer :: struct {
    queries:   wgpu.QuerySet,
    resolve:   wgpu.Buffer,
    staging:   wgpu.Buffer,
    period:    f32,
    max_steps: int,
    count:     int, // steps of the last submit
    mapped:    bool,
    device:    ^Device,
}

StepTimerInit :: proc(d: ^Device, t: ^StepTimer, max_steps: int) -> bool {
    t^ = {}
    if !d.caps.step_timestamps || max_steps < 1 { return false }
    t.device, t.max_steps = d, max_steps
    bytes := u64(max_steps + 1) * 8
    t.queries = wgpu.DeviceCreateQuerySet(d.device, &{type = .Timestamp, count = u32(max_steps + 1)})
    t.resolve = wgpu.DeviceCreateBuffer(d.device, &{usage = {.QueryResolve, .CopySrc}, size = bytes})
    t.staging = wgpu.DeviceCreateBuffer(d.device, &{usage = {.MapRead, .CopyDst}, size = bytes})
    t.period = wgpu.QueueGetTimestampPeriod(d.queue)
    return t.queries != nil && t.resolve != nil && t.staging != nil
}

StepTimerFinit :: proc(t: ^StepTimer) {
    if t.queries != nil { wgpu.QuerySetRelease(t.queries) }
    if t.resolve != nil { wgpu.BufferRelease(t.resolve) }
    if t.staging != nil { wgpu.BufferRelease(t.staging) }
    t^ = {}
}

// Like `GraphSubmit` with a timestamp before the first step and after each one; `StepTimerRead` waits and gives the times.
GraphSubmitStepTimed :: proc(d: ^Device, g: Graph, t: ^StepTimer) {
    assert(g.count <= t.max_steps, "the graph has more steps than the step timer was made for")
    t.count = g.count
    encoder := wgpu.DeviceCreateCommandEncoder(d.device)
    pass := wgpu.CommandEncoderBeginComputePass(encoder, &{})
    wgpu.ComputePassEncoderWriteTimestamp(pass, t.queries, 0)
    for s, i in g.steps[:g.count] {
        wgpu.ComputePassEncoderSetPipeline(pass, s.pipeline)
        wgpu.ComputePassEncoderSetBindGroup(pass, 0, s.group)
        wgpu.ComputePassEncoderDispatchWorkgroups(pass, s.x, s.y, s.z)
        wgpu.ComputePassEncoderWriteTimestamp(pass, t.queries, u32(i + 1))
    }
    wgpu.ComputePassEncoderEnd(pass)
    wgpu.ComputePassEncoderRelease(pass)
    bytes := u64(g.count + 1) * 8
    wgpu.CommandEncoderResolveQuerySet(encoder, t.queries, 0, u32(g.count + 1), t.resolve, 0)
    wgpu.CommandEncoderCopyBufferToBuffer(encoder, t.resolve, 0, t.staging, 0, bytes)
    cb := wgpu.CommandEncoderFinish(encoder)
    wgpu.QueueSubmit(d.queue, {cb})
    wgpu.CommandBufferRelease(cb)
    wgpu.CommandEncoderRelease(encoder)
}

// Waits for the submission and writes the milliseconds of each step into `ms` (at least as long as the graph); returns the number of steps.
StepTimerRead :: proc(t: ^StepTimer, ms: []f64) -> int {
    assert(len(ms) >= t.count)
    bytes := u64(t.count + 1) * 8
    t.mapped = false
    wgpu.BufferMapAsync(t.staging, {.Read}, 0, uint(bytes), {mode = .AllowSpontaneos, callback = onStepTimerMap, userdata1 = t})
    begin := time.tick_now()
    for !t.mapped {
        wgpu.DevicePoll(t.device.device, true)
        if time.tick_since(begin) > RING_WAIT_LIMIT {
            errors, last := DeviceErrors(t.device)
            panic(fmt.tprintf("a step timestamp read did not finish in %v (wgpu errors: %d, the last: %s)", RING_WAIT_LIMIT, errors, last))
        }
    }
    ticks := (cast([^]u64)raw_data(wgpu.BufferGetConstMappedRange(t.staging, 0, uint(bytes))))[:t.count + 1]
    for i in 0 ..< t.count { ms[i] = f64(ticks[i + 1] - ticks[i]) * f64(t.period) / 1e6 }
    wgpu.BufferUnmap(t.staging)
    return t.count
}

@(private)
onStepTimerMap :: proc "c" (status: wgpu.MapAsyncStatus, message: string, u1, u2: rawptr) {
    (cast(^StepTimer)u1).mapped = true
}

Stats :: struct {
    min, median, p99, p999, max: f64,
    count:                       int,
}

// Sorts `samples` (in place) and returns the numbers a report needs.
StatsOf :: proc(samples: []f64) -> Stats {
    assert(len(samples) > 0)
    slice.sort(samples)
    at :: proc(s: []f64, q: f64) -> f64 { return s[min(len(s) - 1, int(q * f64(len(s))))] }
    return {samples[0], at(samples, 0.5), at(samples, 0.99), at(samples, 0.999), samples[len(samples) - 1], len(samples)}
}

// The repository's report line: `[MEASURE] label: median .. ms ...`. `work` (items a run handles, 0 for none) adds a rate in millions a second.
MeasureReport :: proc(label: string, s: Stats, work: f64 = 0) {
    if work > 0 {
        fmt.printfln("[MEASURE] %s: median %.3f ms (%.0f M/s), min %.3f, p99 %.3f, p99.9 %.3f, max %.3f (%d runs)", label, s.median, work / s.median / 1e3, s.min, s.p99, s.p999, s.max, s.count)
    } else {
        fmt.printfln("[MEASURE] %s: median %.3f ms, min %.3f, p99 %.3f, p99.9 %.3f, max %.3f (%d runs)", label, s.median, s.min, s.p99, s.p999, s.max, s.count)
    }
}

// Runs `g` `warmup` times (clocks ramp up, pipelines compile), then `len(wall)` times, each a submit and a wait. `wall` gets the milliseconds of
// each run by the clock; with a `timer` `gpu` (same length) gets the GPU time of each. Both are the caller's storage.
MeasureGraph :: proc(d: ^Device, g: Graph, timer: ^Timer, warmup: int, wall, gpu: []f64) {
    assert(timer == nil || len(gpu) == len(wall))
    for _ in 0 ..< warmup {
        GraphSubmit(d, g)
        DeviceWait(d)
    }
    for i in 0 ..< len(wall) {
        start := time.tick_now()
        if timer != nil {
            GraphSubmitTimed(d, g, timer)
            gpu[i] = TimerRead(timer)
        } else {
            GraphSubmit(d, g)
            DeviceWait(d)
        }
        wall[i] = f64(time.tick_since(start)) / 1e6
    }
}
