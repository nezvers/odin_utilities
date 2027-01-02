#+build !js
package compute

// Buffers of a size the caller gives; nothing grows. A storage buffer is what kernels read and write; the host fills it with
// `BufferWrite` (a copy made by the queue) and gets results back through a `Ring`, never by mapping it.

import "vendor:wgpu"

Buffer :: struct {
    handle: wgpu.Buffer,
    size:   u64,
}

// A storage buffer that can be written from the host and copied from. `size` is a multiple of 4.
BufferInit :: proc(d: ^Device, size: u64) -> (b: Buffer, ok: bool) {
    assert(size > 0 && size % 4 == 0, "a buffer size is a multiple of 4")
    if size > d.caps.max_buffer { return {}, false }
    handle := wgpu.DeviceCreateBuffer(d.device, &{usage = {.Storage, .CopyDst, .CopySrc, .Indirect}, size = size})
    return {handle, size}, handle != nil
}

BufferFinit :: proc(b: ^Buffer) {
    if b.handle != nil { wgpu.BufferRelease(b.handle) }
    b^ = {}
}

// Copies `data` into the buffer at `offset` (both multiples of 4). Ordered with the submissions that follow it.
BufferWrite :: proc(d: ^Device, b: Buffer, offset: u64, data: []byte) {
    assert(offset % 4 == 0 && len(data) % 4 == 0 && offset + u64(len(data)) <= b.size, "a write stays inside the buffer, in words")
    wgpu.QueueWriteBuffer(d.queue, b.handle, offset, raw_data(data), uint(len(data)))
}

BufferWriteSlice :: proc(d: ^Device, b: Buffer, offset: u64, data: []$T) {
    BufferWrite(d, b, offset, ([^]byte)(raw_data(data))[:len(data) * size_of(T)])
}
