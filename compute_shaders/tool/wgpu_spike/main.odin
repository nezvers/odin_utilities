package main

// `odin run tool/wgpu_spike [-- --n 1024 --rounds 2000]`: feasibility spike of `vendor:wgpu` (wgpu-native) as the compute backend. Headless:
// one adapter, one device, a WGSL kernel that adds two vectors, a dispatch and a read back. Prints the adapter, its limits and features,
// then the round trip (submit to the mapped result) as median and tail, a chain of dispatches in one submission against one submission
// each, and the round trip after the device idled. The numbers answer questions 1 to 3 of `docs/DESIGN.md`. Throwaway code: the library
// gets its own `Device` and `Kernel` once the numbers are in.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:time"
import "vendor:wgpu"

KERNEL :: `
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read_write> c: array<f32>;
@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x < arrayLength(&c)) { c[id.x] = a[id.x] + b[id.x]; }
}
`

Gpu :: struct {
    instance: wgpu.Instance,
    adapter:  wgpu.Adapter,
    device:   wgpu.Device,
    queue:    wgpu.Queue,
    pipeline: wgpu.ComputePipeline,
    group:    wgpu.BindGroup,
    a, b, c:  wgpu.Buffer,
    staging:  wgpu.Buffer,
    n:        int,
    mapped:   bool,
    map_ok:   bool,
}

onAdapter :: proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: string, u1, u2: rawptr) {
    gpu := cast(^Gpu)u1
    if status == .Success { gpu.adapter = adapter }
}

onDevice :: proc "c" (status: wgpu.RequestDeviceStatus, device: wgpu.Device, message: string, u1, u2: rawptr) {
    gpu := cast(^Gpu)u1
    if status == .Success { gpu.device = device }
}

onMap :: proc "c" (status: wgpu.MapAsyncStatus, message: string, u1, u2: rawptr) {
    gpu := cast(^Gpu)u1
    gpu.mapped = true
    gpu.map_ok = status == .Success
}

onError :: proc "c" (device: ^wgpu.Device, type: wgpu.ErrorType, message: string, u1, u2: rawptr) {
    context = {}
    fmt.eprintln("wgpu error:", type, message)
}

ms :: proc(d: time.Duration) -> f64 {
    return f64(d) / 1e6
}

Setup :: proc(gpu: ^Gpu, n: int) -> bool {
    gpu.n = n
    gpu.instance = wgpu.CreateInstance()
    wgpu.InstanceRequestAdapter(gpu.instance, &{powerPreference = .HighPerformance}, {mode = .AllowSpontaneos, callback = onAdapter, userdata1 = gpu})
    if gpu.adapter == nil { fmt.eprintln("no adapter"); return false }
    info, _ := wgpu.AdapterGetInfo(gpu.adapter)
    limits, _ := wgpu.AdapterGetLimits(gpu.adapter)
    fmt.printfln("adapter: %s (%s) backend %v type %v, subgroups %d..%d", info.description, info.vendor, info.backendType, info.adapterType, info.subgroupMinSize, info.subgroupMaxSize)
    fmt.printfln("limits: workgroup storage %d B, invocations %d, size %d x %d x %d, workgroups/dim %d, storage binding %d MiB, buffer %d MiB, storage buffers/stage %d",
        limits.maxComputeWorkgroupStorageSize, limits.maxComputeInvocationsPerWorkgroup, limits.maxComputeWorkgroupSizeX, limits.maxComputeWorkgroupSizeY, limits.maxComputeWorkgroupSizeZ,
        limits.maxComputeWorkgroupsPerDimension, limits.maxStorageBufferBindingSize >> 20, limits.maxBufferSize >> 20, limits.maxStorageBuffersPerShaderStage)
    features := wgpu.AdapterGetFeatures(gpu.adapter)
    fmt.printf("features:")
    for f in features.features[:features.featureCount] { fmt.printf(" %v", f) }
    fmt.println()
    fmt.printfln("timestamps %v, f16 %v, subgroups %v", wgpu.AdapterHasFeature(gpu.adapter, .TimestampQuery), wgpu.AdapterHasFeature(gpu.adapter, .ShaderF16), wgpu.AdapterHasFeature(gpu.adapter, .Subgroups))

    wgpu.AdapterRequestDevice(gpu.adapter, &{uncapturedErrorCallbackInfo = {callback = onError}}, {mode = .AllowSpontaneos, callback = onDevice, userdata1 = gpu})
    if gpu.device == nil { fmt.eprintln("no device"); return false }
    gpu.queue = wgpu.DeviceGetQueue(gpu.device)

    module := wgpu.DeviceCreateShaderModule(gpu.device, &{nextInChain = &wgpu.ShaderSourceWGSL{sType = .ShaderSourceWGSL, code = KERNEL}})
    bytes := u64(n * size_of(f32))
    gpu.a = wgpu.DeviceCreateBuffer(gpu.device, &{usage = {.Storage, .CopyDst}, size = bytes})
    gpu.b = wgpu.DeviceCreateBuffer(gpu.device, &{usage = {.Storage, .CopyDst}, size = bytes})
    gpu.c = wgpu.DeviceCreateBuffer(gpu.device, &{usage = {.Storage, .CopySrc}, size = bytes})
    gpu.staging = wgpu.DeviceCreateBuffer(gpu.device, &{usage = {.MapRead, .CopyDst}, size = bytes})
    data := make([]f32, n)
    defer delete(data)
    for i in 0 ..< n { data[i] = f32(i) }
    wgpu.QueueWriteBuffer(gpu.queue, gpu.a, 0, raw_data(data), uint(bytes))
    wgpu.QueueWriteBuffer(gpu.queue, gpu.b, 0, raw_data(data), uint(bytes))

    entries := [3]wgpu.BindGroupLayoutEntry{
        {binding = 0, visibility = {.Compute}, buffer = {type = .ReadOnlyStorage}},
        {binding = 1, visibility = {.Compute}, buffer = {type = .ReadOnlyStorage}},
        {binding = 2, visibility = {.Compute}, buffer = {type = .Storage}},
    }
    layout := wgpu.DeviceCreateBindGroupLayout(gpu.device, &{entryCount = 3, entries = raw_data(entries[:])})
    pl := wgpu.DeviceCreatePipelineLayout(gpu.device, &{bindGroupLayoutCount = 1, bindGroupLayouts = &layout})
    gpu.pipeline = wgpu.DeviceCreateComputePipeline(gpu.device, &{layout = pl, compute = {module = module, entryPoint = "main"}})
    be := [3]wgpu.BindGroupEntry{{binding = 0, buffer = gpu.a, size = bytes}, {binding = 1, buffer = gpu.b, size = bytes}, {binding = 2, buffer = gpu.c, size = bytes}}
    gpu.group = wgpu.DeviceCreateBindGroup(gpu.device, &{layout = layout, entryCount = 3, entries = raw_data(be[:])})
    return true
}

// Records `dispatches` dispatches into one pass, copies the result to the staging buffer and submits.
Record :: proc(gpu: ^Gpu, dispatches: int, copy: bool) {
    enc := wgpu.DeviceCreateCommandEncoder(gpu.device)
    pass := wgpu.CommandEncoderBeginComputePass(enc)
    wgpu.ComputePassEncoderSetPipeline(pass, gpu.pipeline)
    wgpu.ComputePassEncoderSetBindGroup(pass, 0, gpu.group)
    groups := u32((gpu.n + 63) / 64)
    for _ in 0 ..< dispatches { wgpu.ComputePassEncoderDispatchWorkgroups(pass, groups, 1, 1) }
    wgpu.ComputePassEncoderEnd(pass)
    wgpu.ComputePassEncoderRelease(pass)
    if copy { wgpu.CommandEncoderCopyBufferToBuffer(enc, gpu.c, 0, gpu.staging, 0, u64(gpu.n * size_of(f32))) }
    cb := wgpu.CommandEncoderFinish(enc)
    wgpu.QueueSubmit(gpu.queue, {cb})
    wgpu.CommandBufferRelease(cb)
    wgpu.CommandEncoderRelease(enc)
}

// Waits until the staging buffer is mapped, reads the last element and unmaps. Polls with a wait, as `mapAsync` needs the device polled.
Readback :: proc(gpu: ^Gpu) -> f32 {
    gpu.mapped = false
    wgpu.BufferMapAsync(gpu.staging, {.Read}, 0, uint(gpu.n * size_of(f32)), {mode = .AllowSpontaneos, callback = onMap, userdata1 = gpu})
    for spins := 0; !gpu.mapped; spins += 1 {
        wgpu.DevicePoll(gpu.device, true)
        assert(spins < 1_000_000, "map never completed")
    }
    assert(gpu.map_ok)
    view := wgpu.BufferGetConstMappedRangeSlice(gpu.staging, 0, uint(gpu.n), f32)
    last := view[gpu.n - 1]
    wgpu.BufferUnmap(gpu.staging)
    return last
}

Stats :: proc(label: string, samples: []f64) {
    slice.sort(samples)
    at :: proc(s: []f64, q: f64) -> f64 { return s[min(len(s) - 1, int(q * f64(len(s))))] }
    fmt.printfln("%-34s median %7.3f  p99 %7.3f  p99.9 %7.3f  max %7.3f ms  (%d runs)", label, at(samples, 0.5), at(samples, 0.99), at(samples, 0.999), samples[len(samples) - 1], len(samples))
}

main :: proc() {
    n:      int = 1024
    rounds: int = 2000
    for i := 1; i + 1 < len(os.args); i += 1 {
        if os.args[i] == "--n" { n, _ = strconv.parse_int(os.args[i + 1]) }
        if os.args[i] == "--rounds" { rounds, _ = strconv.parse_int(os.args[i + 1]) }
    }
    gpu: Gpu
    if !Setup(&gpu, n) { os.exit(1) }
    fmt.printfln("kernel: c = a + b over %d floats (%d workgroups of 64)", n, (n + 63) / 64)

    Record(&gpu, 1, true)
    result := Readback(&gpu)
    fmt.printfln("first result: last element %v (expect %v)", result, f32(n - 1) * 2)
    if result != f32(n - 1) * 2 { fmt.eprintln("WRONG RESULT"); os.exit(1) }
    for _ in 0 ..< 200 { Record(&gpu, 1, true); Readback(&gpu) }

    samples := make([]f64, rounds)
    defer delete(samples)
    for i in 0 ..< rounds {
        t := time.tick_now()
        Record(&gpu, 1, true)
        Readback(&gpu)
        samples[i] = ms(time.tick_since(t))
    }
    Stats("round trip, 1 dispatch", samples)

    for i in 0 ..< rounds {
        t := time.tick_now()
        Record(&gpu, 1, true)
        wgpu.DevicePoll(gpu.device, true)
        samples[i] = ms(time.tick_since(t))
    }
    Stats("submit + device poll, no readback", samples)

    for k in ([]int{8, 32}) {
        for i in 0 ..< rounds {
            t := time.tick_now()
            Record(&gpu, k, true)
            Readback(&gpu)
            samples[i] = ms(time.tick_since(t))
        }
        Stats(fmt.tprintf("%d dispatches, one submission", k), samples)
        for i in 0 ..< rounds {
            t := time.tick_now()
            for _ in 0 ..< k - 1 { Record(&gpu, 1, false) }
            Record(&gpu, 1, true)
            Readback(&gpu)
            samples[i] = ms(time.tick_since(t))
        }
        Stats(fmt.tprintf("%d dispatches, %d submissions", k, k), samples)
    }

    idle := make([]f64, 20)
    defer delete(idle)
    for i in 0 ..< len(idle) {
        time.sleep(500 * time.Millisecond)
        t := time.tick_now()
        Record(&gpu, 1, true)
        Readback(&gpu)
        idle[i] = ms(time.tick_since(t))
    }
    Stats("round trip after 500 ms idle", idle)
}
