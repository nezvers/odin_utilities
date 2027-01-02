#+build !js
package compute

// A kernel is a pipeline made once from WGSL; a `Step` binds buffers to it and says how many workgroups; a `Graph` is a list of steps
// (caller storage) that is submitted as one pass, so a chain of dispatches costs one submission (2 to 2.5 microseconds a dispatch on the
// measured PC, 25 for each submission of its own: `docs/DESIGN.md`). wgpu has no recorded compute, the list is encoded again at each submit.

import "vendor:wgpu"

BINDINGS_MAX :: 8

Access :: enum {
    Read,
    Read_Write,
}

Kernel :: struct {
    pipeline: wgpu.ComputePipeline,
    layout:   wgpu.BindGroupLayout,
    bindings: int,
}

// `access[i]` is how the shader uses `@group(0) @binding(i)`.
KernelInit :: proc(d: ^Device, k: ^Kernel, source: string, entry: string, access: []Access) -> bool {
    assert(len(access) > 0 && len(access) <= BINDINGS_MAX)
    k^ = {}
    errors_before := d.error_count
    module := wgpu.DeviceCreateShaderModule(d.device, &{nextInChain = &wgpu.ShaderSourceWGSL{sType = .ShaderSourceWGSL, code = source}})
    defer wgpu.ShaderModuleRelease(module)
    entries: [BINDINGS_MAX]wgpu.BindGroupLayoutEntry
    for a, i in access {
        entries[i] = {binding = u32(i), visibility = {.Compute}, buffer = {type = a == .Read ? .ReadOnlyStorage : .Storage}}
    }
    k.layout = wgpu.DeviceCreateBindGroupLayout(d.device, &{entryCount = uint(len(access)), entries = raw_data(entries[:])})
    pipeline_layout := wgpu.DeviceCreatePipelineLayout(d.device, &{bindGroupLayoutCount = 1, bindGroupLayouts = &k.layout})
    defer wgpu.PipelineLayoutRelease(pipeline_layout)
    k.pipeline = wgpu.DeviceCreateComputePipeline(d.device, &{layout = pipeline_layout, compute = {module = module, entryPoint = entry}})
    k.bindings = len(access)
    // A shader that does not compile gives a pipeline handle all the same and the error comes to the callback: wait for it, so a
    // broken kernel fails here and not at the first submit.
    DeviceWait(d)
    if k.pipeline == nil || d.error_count != errors_before {
        KernelFinit(k)
        return false
    }
    return true
}

KernelFinit :: proc(k: ^Kernel) {
    if k.pipeline != nil { wgpu.ComputePipelineRelease(k.pipeline) }
    if k.layout != nil { wgpu.BindGroupLayoutRelease(k.layout) }
    k^ = {}
}

Step :: struct {
    pipeline: wgpu.ComputePipeline,
    group:    wgpu.BindGroup,
    x, y, z:  u32, // workgroups
    args:     wgpu.Buffer, // not nil: the workgroup counts are three u32 in this buffer at `args_offset`, read when the step runs
    args_offset: u64,
}

// A part of a buffer, so one buffer can hold many tensors or signals and a kernel works on a piece of it without a copy. `offset` is a multiple of
// `Caps.storage_offset_align` (`StorageAlign` rounds a size up to one: lay the pieces out with it); `size` 0 means to the end of the buffer, else a multiple of 4.
// The shader sees the piece as the whole array (`arrayLength` is the size of the view). A buffer bound for writing in a step cannot be bound for reading
// in the same step, not even another part of it (wgpu's usage rule).
BufferView :: struct {
    buffer: Buffer,
    offset: u64,
    size:   u64,
}

View :: proc(b: Buffer, offset: u64 = 0, size: u64 = 0) -> BufferView {
    return {b, offset, size == 0 ? b.size - offset : size}
}

// `bytes` rounded up to the offset alignment of the adapter: the offset of the next piece.
StorageAlign :: proc(d: ^Device, bytes: u64) -> u64 {
    a := u64(max(d.caps.storage_offset_align, 4))
    return (bytes + a - 1) / a * a
}

// Binds `buffers` (the whole of each, in binding order) to the kernel. The step is valid while the kernel and the buffers live.
StepInit :: proc(d: ^Device, s: ^Step, k: Kernel, buffers: []Buffer, x: u32, y: u32 = 1, z: u32 = 1) -> bool {
    assert(len(buffers) == k.bindings, "one buffer for each binding of the kernel")
    views: [BINDINGS_MAX]BufferView
    for b, i in buffers { views[i] = View(b) }
    return StepInitViews(d, s, k, views[:len(buffers)], x, y, z)
}

// Like `StepInit` with a part of a buffer for each binding.
StepInitViews :: proc(d: ^Device, s: ^Step, k: Kernel, views: []BufferView, x: u32, y: u32 = 1, z: u32 = 1) -> bool {
    assert(len(views) == k.bindings, "one view for each binding of the kernel")
    assert(x <= d.caps.max_workgroups && y <= d.caps.max_workgroups && z <= d.caps.max_workgroups, "workgroup count over the limit")
    entries: [BINDINGS_MAX]wgpu.BindGroupEntry
    align := u64(max(d.caps.storage_offset_align, 1))
    for v, i in views {
        assert(v.size > 0 && v.offset + v.size <= v.buffer.size, "a view lies inside its buffer")
        assert(v.offset % align == 0, "the offset of a view is a multiple of Caps.storage_offset_align")
        assert(v.size <= d.caps.max_storage_binding, "a view is no bigger than a storage binding can be")
        entries[i] = {binding = u32(i), buffer = v.buffer.handle, offset = v.offset, size = v.size}
    }
    group := wgpu.DeviceCreateBindGroup(d.device, &{layout = k.layout, entryCount = uint(len(views)), entries = raw_data(entries[:])})
    s^ = {pipeline = k.pipeline, group = group, x = x, y = y, z = z}
    return group != nil
}

// A step whose workgroup counts (x, y, z as three u32, 12 bytes) are read from `args` at `offset` when it runs, so an earlier step of the graph
// can decide how much work there is (after a compaction, for a count the GPU produced) with no round trip to the host. `offset` is a multiple
// of 4. The counts must not exceed `Caps.max_workgroups` (wgpu validates and then runs nothing). The buffer is also a storage buffer: a kernel
// writes the counts, and it must not be bound in the indirect step itself.
StepInitIndirect :: proc(d: ^Device, s: ^Step, k: Kernel, buffers: []Buffer, args: Buffer, offset: u64 = 0) -> bool {
    assert(offset % 4 == 0 && offset + 12 <= args.size, "the counts lie inside the args buffer, aligned to 4")
    for b in buffers { assert(b.handle != args.handle, "the args buffer is not bound in the step that reads it") }
    if !StepInit(d, s, k, buffers, 1) { return false }
    s.args, s.args_offset = args.handle, offset
    return true
}

@(private)
stepDispatch :: proc(pass: wgpu.ComputePassEncoder, s: Step) {
    wgpu.ComputePassEncoderSetPipeline(pass, s.pipeline)
    wgpu.ComputePassEncoderSetBindGroup(pass, 0, s.group)
    if s.args != nil {
        wgpu.ComputePassEncoderDispatchWorkgroupsIndirect(pass, s.args, s.args_offset)
    } else {
        wgpu.ComputePassEncoderDispatchWorkgroups(pass, s.x, s.y, s.z)
    }
}

StepFinit :: proc(s: ^Step) {
    if s.group != nil { wgpu.BindGroupRelease(s.group) }
    s^ = {}
}

Graph :: struct {
    steps: []Step, // caller storage: the capacity is its length
    count: int,
}

GraphInit :: proc(g: ^Graph, storage: []Step) {
    g^ = {steps = storage}
}

// False when the storage is full.
GraphAdd :: proc(g: ^Graph, s: Step) -> bool {
    if g.count == len(g.steps) { return false }
    g.steps[g.count] = s
    g.count += 1
    return true
}

GraphClear :: proc(g: ^Graph) {
    g.count = 0
}

// Encodes the steps as one pass into `encoder`. Steps of one pass run in order, and wgpu puts the barriers between the ones that touch the same buffer.
@(private)
graphEncode :: proc(encoder: wgpu.CommandEncoder, g: Graph, writes: ^wgpu.PassTimestampWrites = nil) {
    pass := wgpu.CommandEncoderBeginComputePass(encoder, &{timestampWrites = writes})
    for s in g.steps[:g.count] {
        stepDispatch(pass, s)
    }
    wgpu.ComputePassEncoderEnd(pass)
    wgpu.ComputePassEncoderRelease(pass)
}

// One submission of the whole graph, no read back. `DeviceWait` or a `Ring` submit after it sees the result.
GraphSubmit :: proc(d: ^Device, g: Graph) {
    encoder := wgpu.DeviceCreateCommandEncoder(d.device)
    graphEncode(encoder, g)
    cb := wgpu.CommandEncoderFinish(encoder)
    wgpu.QueueSubmit(d.queue, {cb})
    wgpu.CommandBufferRelease(cb)
    wgpu.CommandEncoderRelease(encoder)
}
