package main

// `odin run tool/vulkan_spike [-- --n 1024 --rounds 2000]`: the same kernel and the same measurements as `tool/wgpu_spike`, straight on
// Vulkan through `vendor:vulkan`, so backend 1 (wgpu) has a number to be judged against. Host visible, coherent, persistently mapped
// buffers (no staging copy: the result is read where it was written), the command buffer recorded once and resubmitted, a fence wait.
// The shader is `add.comp` compiled by `glslc add.comp -o add.spv` (committed, `#load`ed). Throwaway code like the wgpu spike.

import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:time"
import vk "vendor:vulkan"

SPIRV :: #load("add.spv")

when ODIN_OS == .Windows { LIBRARY :: "vulkan-1.dll" } else when ODIN_OS == .Darwin { LIBRARY :: "libvulkan.dylib" } else { LIBRARY :: "libvulkan.so.1" }

Gpu :: struct {
    instance:  vk.Instance,
    physical:  vk.PhysicalDevice,
    device:    vk.Device,
    queue:     vk.Queue,
    family:    u32,
    pool:      vk.CommandPool,
    layout:    vk.PipelineLayout,
    pipeline:  vk.Pipeline,
    set:       vk.DescriptorSet,
    fence:     vk.Fence,
    memories:  [3]vk.DeviceMemory,
    buffers:   [3]vk.Buffer,
    mapped:    [3][^]f32,
    n:         int,
    cmds:      map[int]vk.CommandBuffer, // recorded once per dispatch count
}

check :: proc(result: vk.Result, what: string, loc := #caller_location) {
    if result != .SUCCESS {
        fmt.eprintfln("%s failed: %v (%v)", what, result, loc)
        os.exit(1)
    }
}

ms :: proc(d: time.Duration) -> f64 {
    return f64(d) / 1e6
}

Setup :: proc(gpu: ^Gpu, n: int) {
    gpu.n = n
    lib, ok := dynlib.load_library(LIBRARY)
    if !ok { fmt.eprintln("no Vulkan loader"); os.exit(1) }
    get, found := dynlib.symbol_address(lib, "vkGetInstanceProcAddr")
    if !found { fmt.eprintln("no vkGetInstanceProcAddr"); os.exit(1) }
    vk.load_proc_addresses_global(get)

    app := vk.ApplicationInfo{sType = .APPLICATION_INFO, apiVersion = vk.API_VERSION_1_1}
    check(vk.CreateInstance(&{sType = .INSTANCE_CREATE_INFO, pApplicationInfo = &app}, nil, &gpu.instance), "CreateInstance")
    vk.load_proc_addresses_instance(gpu.instance)

    count: u32
    check(vk.EnumeratePhysicalDevices(gpu.instance, &count, nil), "EnumeratePhysicalDevices")
    devices := make([]vk.PhysicalDevice, count)
    defer delete(devices)
    check(vk.EnumeratePhysicalDevices(gpu.instance, &count, raw_data(devices)), "EnumeratePhysicalDevices")
    for d in devices {
        props: vk.PhysicalDeviceProperties
        vk.GetPhysicalDeviceProperties(d, &props)
        if gpu.physical == nil || props.deviceType == .DISCRETE_GPU || (props.deviceType == .INTEGRATED_GPU && false) { gpu.physical = d }
    }
    props: vk.PhysicalDeviceProperties
    vk.GetPhysicalDeviceProperties(gpu.physical, &props)
    fmt.printfln("adapter: %s, type %v, api %d.%d.%d, max invocations %d, workgroup memory %d B",
        cstring(raw_data(props.deviceName[:])), props.deviceType, vk.API_VERSION_MAJOR(props.apiVersion), vk.API_VERSION_MINOR(props.apiVersion), vk.API_VERSION_PATCH(props.apiVersion),
        props.limits.maxComputeWorkGroupInvocations, props.limits.maxComputeSharedMemorySize)

    qcount: u32
    vk.GetPhysicalDeviceQueueFamilyProperties(gpu.physical, &qcount, nil)
    families := make([]vk.QueueFamilyProperties, qcount)
    defer delete(families)
    vk.GetPhysicalDeviceQueueFamilyProperties(gpu.physical, &qcount, raw_data(families))
    // A compute only family is the one an audio job would use beside graphics, so prefer it.
    gpu.family = max(u32)
    for f, i in families {
        if .COMPUTE in f.queueFlags && (gpu.family == max(u32) || .GRAPHICS not_in f.queueFlags) { gpu.family = u32(i) }
    }
    fmt.printfln("queue family %d flags %v (of %d families)", gpu.family, families[gpu.family].queueFlags, qcount)

    priority: f32 = 1
    qinfo := vk.DeviceQueueCreateInfo{sType = .DEVICE_QUEUE_CREATE_INFO, queueFamilyIndex = gpu.family, queueCount = 1, pQueuePriorities = &priority}
    check(vk.CreateDevice(gpu.physical, &{sType = .DEVICE_CREATE_INFO, queueCreateInfoCount = 1, pQueueCreateInfos = &qinfo}, nil, &gpu.device), "CreateDevice")
    vk.load_proc_addresses_device(gpu.device)
    vk.GetDeviceQueue(gpu.device, gpu.family, 0, &gpu.queue)

    memprops: vk.PhysicalDeviceMemoryProperties
    vk.GetPhysicalDeviceMemoryProperties(gpu.physical, &memprops)
    bytes := vk.DeviceSize(n * size_of(f32))
    for i in 0 ..< 3 {
        check(vk.CreateBuffer(gpu.device, &{sType = .BUFFER_CREATE_INFO, size = bytes, usage = {.STORAGE_BUFFER}, sharingMode = .EXCLUSIVE}, nil, &gpu.buffers[i]), "CreateBuffer")
        req: vk.MemoryRequirements
        vk.GetBufferMemoryRequirements(gpu.device, gpu.buffers[i], &req)
        want := vk.MemoryPropertyFlags{.HOST_VISIBLE, .HOST_COHERENT}
        index := max(u32)
        for t in 0 ..< memprops.memoryTypeCount {
            if req.memoryTypeBits & (1 << t) != 0 && want <= memprops.memoryTypes[t].propertyFlags {
                // Device local and host visible together (resizable BAR, unified memory) beats plain system memory.
                if index == max(u32) || .DEVICE_LOCAL in memprops.memoryTypes[t].propertyFlags { index = t }
            }
        }
        if i == 0 { fmt.printfln("buffer memory type %d flags %v", index, memprops.memoryTypes[index].propertyFlags) }
        check(vk.AllocateMemory(gpu.device, &{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = index}, nil, &gpu.memories[i]), "AllocateMemory")
        check(vk.BindBufferMemory(gpu.device, gpu.buffers[i], gpu.memories[i], 0), "BindBufferMemory")
        ptr: rawptr
        check(vk.MapMemory(gpu.device, gpu.memories[i], 0, vk.DeviceSize(vk.WHOLE_SIZE), {}, &ptr), "MapMemory")
        gpu.mapped[i] = cast([^]f32)ptr
    }
    for i in 0 ..< n { gpu.mapped[0][i] = f32(i); gpu.mapped[1][i] = f32(i) }

    module: vk.ShaderModule
    check(vk.CreateShaderModule(gpu.device, &{sType = .SHADER_MODULE_CREATE_INFO, codeSize = len(SPIRV), pCode = cast(^u32)raw_data(SPIRV)}, nil, &module), "CreateShaderModule")
    bindings: [3]vk.DescriptorSetLayoutBinding
    for i in 0 ..< 3 { bindings[i] = {binding = u32(i), descriptorType = .STORAGE_BUFFER, descriptorCount = 1, stageFlags = {.COMPUTE}} }
    set_layout: vk.DescriptorSetLayout
    check(vk.CreateDescriptorSetLayout(gpu.device, &{sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO, bindingCount = 3, pBindings = raw_data(bindings[:])}, nil, &set_layout), "CreateDescriptorSetLayout")
    check(vk.CreatePipelineLayout(gpu.device, &{sType = .PIPELINE_LAYOUT_CREATE_INFO, setLayoutCount = 1, pSetLayouts = &set_layout}, nil, &gpu.layout), "CreatePipelineLayout")
    stage := vk.PipelineShaderStageCreateInfo{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.COMPUTE}, module = module, pName = "main"}
    check(vk.CreateComputePipelines(gpu.device, 0, 1, &vk.ComputePipelineCreateInfo{sType = .COMPUTE_PIPELINE_CREATE_INFO, stage = stage, layout = gpu.layout}, nil, &gpu.pipeline), "CreateComputePipelines")

    psize := vk.DescriptorPoolSize{type = .STORAGE_BUFFER, descriptorCount = 3}
    dpool: vk.DescriptorPool
    check(vk.CreateDescriptorPool(gpu.device, &{sType = .DESCRIPTOR_POOL_CREATE_INFO, maxSets = 1, poolSizeCount = 1, pPoolSizes = &psize}, nil, &dpool), "CreateDescriptorPool")
    check(vk.AllocateDescriptorSets(gpu.device, &{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = dpool, descriptorSetCount = 1, pSetLayouts = &set_layout}, &gpu.set), "AllocateDescriptorSets")
    infos: [3]vk.DescriptorBufferInfo
    writes: [3]vk.WriteDescriptorSet
    for i in 0 ..< 3 {
        infos[i] = {buffer = gpu.buffers[i], range = vk.DeviceSize(vk.WHOLE_SIZE)}
        writes[i] = {sType = .WRITE_DESCRIPTOR_SET, dstSet = gpu.set, dstBinding = u32(i), descriptorCount = 1, descriptorType = .STORAGE_BUFFER, pBufferInfo = &infos[i]}
    }
    vk.UpdateDescriptorSets(gpu.device, 3, raw_data(writes[:]), 0, nil)

    check(vk.CreateCommandPool(gpu.device, &{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = gpu.family, flags = {.RESET_COMMAND_BUFFER}}, nil, &gpu.pool), "CreateCommandPool")
    check(vk.CreateFence(gpu.device, &{sType = .FENCE_CREATE_INFO}, nil, &gpu.fence), "CreateFence")
}

// The command buffer of `dispatches` dispatches in a row, recorded on first use and resubmitted after that (Vulkan keeps it, wgpu encodes again).
Recorded :: proc(gpu: ^Gpu, dispatches: int) -> vk.CommandBuffer {
    if dispatches in gpu.cmds { return gpu.cmds[dispatches] }
    cb: vk.CommandBuffer
    check(vk.AllocateCommandBuffers(gpu.device, &{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = gpu.pool, level = .PRIMARY, commandBufferCount = 1}, &cb), "AllocateCommandBuffers")
    check(vk.BeginCommandBuffer(cb, &{sType = .COMMAND_BUFFER_BEGIN_INFO}), "BeginCommandBuffer")
    vk.CmdBindPipeline(cb, .COMPUTE, gpu.pipeline)
    set := gpu.set
    vk.CmdBindDescriptorSets(cb, .COMPUTE, gpu.layout, 0, 1, &set, 0, nil)
    barrier := vk.MemoryBarrier{sType = .MEMORY_BARRIER, srcAccessMask = {.SHADER_WRITE}, dstAccessMask = {.SHADER_READ, .SHADER_WRITE}}
    for i in 0 ..< dispatches {
        vk.CmdDispatch(cb, u32((gpu.n + 63) / 64), 1, 1)
        if i + 1 < dispatches { vk.CmdPipelineBarrier(cb, {.COMPUTE_SHADER}, {.COMPUTE_SHADER}, {}, 1, &barrier, 0, nil, 0, nil) }
    }
    // Makes the writes visible to the host, as the wgpu copy to the staging buffer and its map do.
    host := vk.MemoryBarrier{sType = .MEMORY_BARRIER, srcAccessMask = {.SHADER_WRITE}, dstAccessMask = {.HOST_READ}}
    vk.CmdPipelineBarrier(cb, {.COMPUTE_SHADER}, {.HOST}, {}, 1, &host, 0, nil, 0, nil)
    check(vk.EndCommandBuffer(cb), "EndCommandBuffer")
    gpu.cmds[dispatches] = cb
    return cb
}

Submit :: proc(gpu: ^Gpu, dispatches: int, wait: bool) {
    cb := Recorded(gpu, dispatches)
    info := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &cb}
    check(vk.QueueSubmit(gpu.queue, 1, &info, wait ? gpu.fence : 0), "QueueSubmit")
    if wait {
        check(vk.WaitForFences(gpu.device, 1, &gpu.fence, true, max(u64)), "WaitForFences")
        check(vk.ResetFences(gpu.device, 1, &gpu.fence), "ResetFences")
    }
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
    Setup(&gpu, n)
    fmt.printfln("kernel: c = a + b over %d floats (%d workgroups of 64)", n, (n + 63) / 64)

    Submit(&gpu, 1, true)
    result := gpu.mapped[2][n - 1]
    fmt.printfln("first result: last element %v (expect %v)", result, f32(n - 1) * 2)
    if result != f32(n - 1) * 2 { fmt.eprintln("WRONG RESULT"); os.exit(1) }
    for _ in 0 ..< 200 { Submit(&gpu, 1, true) }

    samples := make([]f64, rounds)
    defer delete(samples)
    for i in 0 ..< rounds {
        t := time.tick_now()
        Submit(&gpu, 1, true)
        _ = gpu.mapped[2][n - 1]
        samples[i] = ms(time.tick_since(t))
    }
    Stats("round trip, 1 dispatch", samples)

    for k in ([]int{8, 32}) {
        for i in 0 ..< rounds {
            t := time.tick_now()
            Submit(&gpu, k, true)
            _ = gpu.mapped[2][n - 1]
            samples[i] = ms(time.tick_since(t))
        }
        Stats(fmt.tprintf("%d dispatches, one submission", k), samples)
        for i in 0 ..< rounds {
            t := time.tick_now()
            for _ in 0 ..< k - 1 { Submit(&gpu, 1, false) }
            Submit(&gpu, 1, true)
            _ = gpu.mapped[2][n - 1]
            samples[i] = ms(time.tick_since(t))
        }
        Stats(fmt.tprintf("%d dispatches, %d submissions", k, k), samples)
    }

    idle := make([]f64, 20)
    defer delete(idle)
    for i in 0 ..< len(idle) {
        time.sleep(500 * time.Millisecond)
        t := time.tick_now()
        Submit(&gpu, 1, true)
        _ = gpu.mapped[2][n - 1]
        idle[i] = ms(time.tick_since(t))
    }
    Stats("round trip after 500 ms idle", idle)
}
