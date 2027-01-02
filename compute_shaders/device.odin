#+build !js
package compute

// The device: one adapter, one queue, headless. What the adapter can do is data (`Caps`), a kernel asks before it uses a feature.
// Errors wgpu reports while no call can return them (validation, device lost) are counted and the last message is kept, so a test or
// a host checks `DeviceErrors` instead of the program going on with a broken pipeline.

import "vendor:wgpu"

NAME_MAX :: 96
ERROR_MAX :: 256

Caps :: struct {
    name:                 [NAME_MAX]u8,
    name_length:          int,
    backend:              wgpu.BackendType,
    adapter_type:         wgpu.AdapterType,
    subgroup_min:         u32, // 0 when the adapter does not say
    subgroup_max:         u32,
    subgroups:            bool,
    f16:                  bool,
    timestamps:           bool,
    step_timestamps:      bool, // a timestamp between two dispatches of one pass (`StepTimer`); wgpu-native's own feature
    cooperative_matrix:   bool,
    max_invocations:      u32, // per workgroup
    max_workgroup_size:   [3]u32,
    max_workgroup_memory: u32, // bytes of `var<workgroup>`
    max_workgroups:       u32, // per dimension
    max_storage_binding:  u64, // bytes one binding can see
    max_buffer:           u64,
    max_storage_buffers:  u32, // per stage
    storage_offset_align: u32, // bytes: the offset of a `BufferView` is a multiple of it
}

Device :: struct {
    instance:     wgpu.Instance,
    adapter:      wgpu.Adapter,
    device:       wgpu.Device,
    queue:        wgpu.Queue,
    caps:         Caps,
    error_count:  int,
    error_text:   [ERROR_MAX]u8,
    error_length: int,
}

// Makes the device on the best adapter (`high_performance`: the discrete GPU). False when there is no adapter or device; the caller
// then runs the CPU reference. `d` must not move after this (wgpu keeps a pointer to it for its error callback).
DeviceInit :: proc(d: ^Device, high_performance: bool = true) -> bool {
    d^ = {}
    d.instance = wgpu.CreateInstance()
    if d.instance == nil { return false }
    options := wgpu.RequestAdapterOptions{powerPreference = high_performance ? .HighPerformance : .LowPower}
    wgpu.InstanceRequestAdapter(d.instance, &options, {mode = .AllowSpontaneos, callback = onAdapter, userdata1 = d})
    if d.adapter == nil { DeviceFinit(d); return false }

    info, _ := wgpu.AdapterGetInfo(d.adapter)
    limits, _ := wgpu.AdapterGetLimits(d.adapter)
    caps := &d.caps
    caps.name_length = min(len(info.description), NAME_MAX)
    copy(caps.name[:], info.description[:caps.name_length])
    caps.backend = info.backendType
    caps.adapter_type = info.adapterType
    caps.subgroup_min = info.subgroupMinSize
    caps.subgroup_max = info.subgroupMaxSize
    caps.subgroups = bool(wgpu.AdapterHasFeature(d.adapter, .Subgroups) || wgpu.AdapterHasFeature(d.adapter, .Subgroup))
    caps.f16 = bool(wgpu.AdapterHasFeature(d.adapter, .ShaderF16))
    caps.timestamps = bool(wgpu.AdapterHasFeature(d.adapter, .TimestampQuery))
    caps.step_timestamps = caps.timestamps && bool(wgpu.AdapterHasFeature(d.adapter, .TimestampQueryInsidePasses))
    caps.cooperative_matrix = bool(wgpu.AdapterHasFeature(d.adapter, .CooperativeMatrix))
    caps.max_invocations = limits.maxComputeInvocationsPerWorkgroup
    caps.max_workgroup_size = {limits.maxComputeWorkgroupSizeX, limits.maxComputeWorkgroupSizeY, limits.maxComputeWorkgroupSizeZ}
    caps.max_workgroup_memory = limits.maxComputeWorkgroupStorageSize
    caps.max_workgroups = limits.maxComputeWorkgroupsPerDimension
    caps.max_storage_binding = limits.maxStorageBufferBindingSize
    caps.max_buffer = limits.maxBufferSize
    caps.max_storage_buffers = limits.maxStorageBuffersPerShaderStage
    caps.storage_offset_align = limits.minStorageBufferOffsetAlignment

    // The adapter's own limits are asked for, so a kernel is not held to the WebGPU defaults (16 KB of workgroup memory, 128 MiB bindings).
    features: [2]wgpu.FeatureName = {.TimestampQuery, .TimestampQueryInsidePasses}
    descriptor := wgpu.DeviceDescriptor{requiredLimits = &limits, uncapturedErrorCallbackInfo = {callback = onError, userdata1 = d}}
    if caps.timestamps { descriptor.requiredFeatureCount, descriptor.requiredFeatures = caps.step_timestamps ? 2 : 1, raw_data(features[:]) }
    wgpu.AdapterRequestDevice(d.adapter, &descriptor, {mode = .AllowSpontaneos, callback = onDevice, userdata1 = d})
    if d.device == nil { DeviceFinit(d); return false }
    d.queue = wgpu.DeviceGetQueue(d.device)
    return true
}

DeviceFinit :: proc(d: ^Device) {
    if d.queue != nil { wgpu.QueueRelease(d.queue) }
    if d.device != nil { wgpu.DeviceRelease(d.device) }
    if d.adapter != nil { wgpu.AdapterRelease(d.adapter) }
    if d.instance != nil { wgpu.InstanceRelease(d.instance) }
    d.queue, d.device, d.adapter, d.instance = nil, nil, nil, nil
}

DeviceName :: proc(d: ^Device) -> string {
    return string(d.caps.name[:d.caps.name_length])
}

// The count of errors wgpu reported and the text of the last one.
DeviceErrors :: proc(d: ^Device) -> (count: int, last: string) {
    return d.error_count, string(d.error_text[:d.error_length])
}

// Waits until every submitted job has run. For a chain that has no read back and for timing.
DeviceWait :: proc(d: ^Device) {
    wgpu.DevicePoll(d.device, true)
}

@(private)
onAdapter :: proc "c" (status: wgpu.RequestAdapterStatus, adapter: wgpu.Adapter, message: string, u1, u2: rawptr) {
    if status == .Success { (cast(^Device)u1).adapter = adapter }
}

@(private)
onDevice :: proc "c" (status: wgpu.RequestDeviceStatus, device: wgpu.Device, message: string, u1, u2: rawptr) {
    if status == .Success { (cast(^Device)u1).device = device }
}

@(private)
onError :: proc "c" (device: ^wgpu.Device, type: wgpu.ErrorType, message: string, u1, u2: rawptr) {
    d := cast(^Device)u1
    d.error_count += 1
    d.error_length = min(len(message), ERROR_MAX)
    copy(d.error_text[:], message[:d.error_length])
}
