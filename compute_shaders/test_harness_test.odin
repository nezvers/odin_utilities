#+build !js
package compute

// What every device test needs, so a test is its kernel and its reference and not 40 lines of setup: `TestBegin` / `TestEnd` (the device under the
// package's lock, SKIPPED without an adapter, the wgpu error count checked at the end), `TestRandom` and `TestUpload` (reproducible inputs),
// `TestRun` (one graph, one result buffer read back) and `TestNear` (the largest difference against a tolerance, with the case in the message).

import "core:fmt"
import "core:sync"
import "core:testing"

// Locks the package's one device lock and opens the device. False (with the SKIPPED line) when there is no adapter: `return` then, and `TestEnd`
// is not needed. Use it as `if !TestBegin(&d) { return }` then `defer TestEnd(t, &d)`.
TestBegin :: proc(d: ^Device) -> bool {
    sync.mutex_lock(&gpu_test_lock)
    if !DeviceInit(d) {
        fmt.println("SKIPPED: no GPU adapter")
        sync.mutex_unlock(&gpu_test_lock)
        return false
    }
    return true
}

// Fails the test when wgpu reported errors, closes the device and unlocks.
TestEnd :: proc(t: ^testing.T, d: ^Device) {
    errors, last := DeviceErrors(d)
    testing.expectf(t, errors == 0, "wgpu reported %d errors, the last: %s", errors, last)
    DeviceFinit(d)
    sync.mutex_unlock(&gpu_test_lock)
}

// `n` numbers from a xorshift generator in [-1, 1] * scale + offset; `state` is the generator (seed it from the case so a failure repeats).
TestRandom :: proc(state: ^u32, n: int, scale: f32 = 1, offset: f32 = 0) -> []f32 {
    host := make([]f32, n)
    for &e in host {
        state^ ~= state^ << 13; state^ ~= state^ >> 17; state^ ~= state^ << 5
        e = (f32(state^ % 2001) / 1000 - 1) * scale + offset
    }
    return host
}

// A buffer holding `host`. The test finishes it (`BufferFinit`).
TestUpload :: proc(d: ^Device, host: []f32) -> Buffer {
    b, ok := BufferInit(d, u64(len(host)) * 4)
    assert(ok)
    BufferWriteSlice(d, b, 0, host)
    return b
}

// Runs the graph once and copies the first `len(out)` floats of `source` into `out`. False (and a failed test) when the ring or the submit refused.
TestRun :: proc(t: ^testing.T, d: ^Device, g: Graph, source: Buffer, out: []f32) -> bool {
    ring: Ring
    slots: [1]Slot
    bytes := u64(len(out)) * 4
    if !testing.expect(t, RingInit(d, &ring, slots[:], bytes)) { return false }
    defer RingFinit(&ring)
    _, submitted := RingSubmit(&ring, g, source, bytes)
    if !testing.expect(t, submitted) { return false }
    slot, ready := RingPoll(&ring, true)
    if !testing.expect(t, ready) { return false }
    copy(out, (cast([^]f32)raw_data(RingData(&ring, slot)))[:len(out)])
    RingRelease(&ring, slot)
    return true
}

// The largest difference between `got` and `want`, which must not pass `tolerance`; `what` (a format with its arguments) names the case in the failure.
TestNear :: proc(t: ^testing.T, got, want: []f32, tolerance: f32, what: string, args: ..any) -> f32 {
    assert(len(got) == len(want))
    worst: f32
    for i in 0 ..< len(want) { worst = max(worst, abs(got[i] - want[i])) }
    testing.expectf(t, worst <= tolerance, "%s: largest difference %g over %g", fmt.tprintf(what, ..args), worst, tolerance)
    return worst
}
