#+build !js
package compute

// Results come back on a ring of staging buffers, one per job in flight. `RingSubmit` runs a graph, copies a buffer into the next free
// slot and asks for it to be mapped; the GPU does the rest while the caller works. `RingPoll` says when the oldest job is done
// (`wait` blocks), `RingData` is that slot's bytes, `RingRelease` gives the slot back. A full ring refuses (false): the caller is
// behind, and that is a deadline miss to count, not a queue that grows.

import "core:fmt"
import "core:time"
import "vendor:wgpu"

Slot :: struct {
    staging: wgpu.Buffer,
    state:   enum u8 { Free, In_Flight, Done, Failed },
    bytes:   u64,
}

RING_WAIT_LIMIT :: 30 * time.Second

Ring :: struct {
    slots:    []Slot, // caller storage
    size:     u64,    // bytes of each slot
    submit:   int,    // next slot to fill
    oldest:   int,    // next slot to come back
    in_use:   int,
    spin:     bool,   // wait by polling in a loop (the default) or by blocking in the driver
    device:   ^Device,
}

// `spin`: a wait polls the device in a loop instead of blocking in it. Blocking costs about 40 microseconds a job (the thread is put to sleep
// and woken again, and the encode and submit after it run slower for it): spinning raised small jobs from 6 900 to 11 500 a second and lowered
// the latency of a block. It holds a core for as long as the job runs, so a job of many milliseconds on a shared machine should block.
RingInit :: proc(d: ^Device, r: ^Ring, storage: []Slot, slot_size: u64, spin: bool = true) -> bool {
    assert(len(storage) > 0 && slot_size > 0 && slot_size % 4 == 0)
    r^ = {slots = storage, size = slot_size, device = d, spin = spin}
    for &s in r.slots {
        s = {staging = wgpu.DeviceCreateBuffer(d.device, &{usage = {.MapRead, .CopyDst}, size = slot_size})}
        if s.staging == nil { RingFinit(r); return false }
    }
    return true
}

RingFinit :: proc(r: ^Ring) {
    for &s in r.slots {
        if s.staging == nil { continue }
        if s.state != .Free { wgpu.DevicePoll(r.device.device, true) }
        if s.state == .Done && s.bytes > 0 { wgpu.BufferUnmap(s.staging) }
        wgpu.BufferRelease(s.staging)
    }
    r^ = {}
}

// Runs `g`, then copies the first `bytes` of `source` into a slot. Returns the slot, or false when every slot is in use.
RingSubmit :: proc(r: ^Ring, g: Graph, source: Buffer, bytes: u64) -> (slot: int, ok: bool) {
    one := [1]Buffer{source}
    return RingSubmitMany(r, g, one[:], bytes)
}

// As `RingSubmit` with one copy per source: the first `bytes` of `sources[i]` land at `i * bytes` of the slot (the `Batcher` does this, one result
// per job). With no source (or `bytes` 0) the results stay on the GPU: the slot only says the work is done (the queue's work done callback)
// and `RingData` is empty.
RingSubmitMany :: proc(r: ^Ring, g: Graph, sources: []Buffer, bytes: u64) -> (slot: int, ok: bool) {
    total := bytes * u64(len(sources))
    assert(total <= r.size && bytes % 4 == 0)
    if r.in_use == len(r.slots) { return -1, false }
    slot = r.submit
    s := &r.slots[slot]
    s.state, s.bytes = .In_Flight, total
    encoder := wgpu.DeviceCreateCommandEncoder(r.device.device)
    graphEncode(encoder, g)
    for src, i in sources {
        if bytes == 0 { break }
        assert(bytes <= src.size)
        wgpu.CommandEncoderCopyBufferToBuffer(encoder, src.handle, 0, s.staging, u64(i) * bytes, bytes)
    }
    cb := wgpu.CommandEncoderFinish(encoder)
    wgpu.QueueSubmit(r.device.queue, {cb})
    wgpu.CommandBufferRelease(cb)
    wgpu.CommandEncoderRelease(encoder)
    if total == 0 {
        wgpu.QueueOnSubmittedWorkDone(r.device.queue, {mode = .AllowSpontaneos, callback = onWorkDone, userdata1 = s})
    } else {
        wgpu.BufferMapAsync(s.staging, {.Read}, 0, uint(total), {mode = .AllowSpontaneos, callback = onMap, userdata1 = s})
    }
    r.submit = (r.submit + 1) % len(r.slots)
    r.in_use += 1
    return slot, true
}

// The oldest slot that has come back. With `wait` the call blocks until it has (or the map failed: then `ok` is false and the slot is released).
RingPoll :: proc(r: ^Ring, wait: bool) -> (slot: int, ok: bool) {
    if r.in_use == 0 { return -1, false }
    s := &r.slots[r.oldest]
    begin := time.tick_now()
    for s.state == .In_Flight {
        wgpu.DevicePoll(r.device.device, b32(wait && !r.spin))
        if !wait { break }
        // A job that never comes back (a lost device, a GPU another program holds) would hang a test run for good; a message is better.
        if time.tick_since(begin) > RING_WAIT_LIMIT {
            errors, last := DeviceErrors(r.device)
            panic(fmt.tprintf("a GPU job did not finish in %v (wgpu errors: %d, the last: %s)", RING_WAIT_LIMIT, errors, last))
        }
    }
    switch s.state {
    case .Done:
        slot = r.oldest
        r.oldest = (r.oldest + 1) % len(r.slots)
        return slot, true
    case .Failed:
        s.state = .Free
        r.oldest = (r.oldest + 1) % len(r.slots)
        r.in_use -= 1
        return -1, false
    case .Free, .In_Flight:
    }
    return -1, false
}

// The bytes of a slot that `RingPoll` returned, valid until `RingRelease`.
RingData :: proc(r: ^Ring, slot: int) -> []byte {
    s := r.slots[slot]
    assert(s.state == .Done)
    if s.bytes == 0 { return nil }
    return wgpu.BufferGetConstMappedRange(s.staging, 0, uint(s.bytes))
}

RingRelease :: proc(r: ^Ring, slot: int) {
    s := &r.slots[slot]
    assert(s.state == .Done)
    if s.bytes > 0 { wgpu.BufferUnmap(s.staging) }
    s.state = .Free
    r.in_use -= 1
}

@(private)
onMap :: proc "c" (status: wgpu.MapAsyncStatus, message: string, u1, u2: rawptr) {
    s := cast(^Slot)u1
    s.state = status == .Success ? .Done : .Failed
}

@(private)
onWorkDone :: proc "c" (status: wgpu.QueueWorkDoneStatus, message: wgpu.StringView, u1, u2: rawptr) {
    s := cast(^Slot)u1
    s.state = status == .Success ? .Done : .Failed
}
