#+build !js
package compute

// Tests run the kernels on the adapter of the machine and compare with the CPU reference. Without an adapter they say SKIPPED.

import "core:fmt"
import "core:testing"

ADD_WGSL :: `
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read_write> c: array<f32>;
@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x < arrayLength(&c)) { c[id.x] = a[id.x] + b[id.x]; }
}
`

@(test)
test_device_chain_and_ring_match_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !DeviceInit(&d) {
        fmt.println("SKIPPED: no GPU adapter")
        return
    }
    defer DeviceFinit(&d)
    testing.expect(t, d.caps.max_invocations >= 64, "the adapter runs workgroups of 64")

    N :: 1000 // not a multiple of the workgroup size: the shader's bounds check is tested too
    bytes := u64(N * size_of(f32))
    a, b, c, e: Buffer
    ok: bool
    a, ok = BufferInit(&d, bytes); testing.expect(t, ok)
    b, ok = BufferInit(&d, bytes); testing.expect(t, ok)
    c, ok = BufferInit(&d, bytes); testing.expect(t, ok)
    e, ok = BufferInit(&d, bytes); testing.expect(t, ok)
    defer { BufferFinit(&a); BufferFinit(&b); BufferFinit(&c); BufferFinit(&e) }

    k: Kernel
    testing.expect(t, KernelInit(&d, &k, ADD_WGSL, "main", {.Read, .Read, .Read_Write}))
    defer KernelFinit(&k)
    groups := u32((N + 63) / 64)
    s1, s2: Step
    testing.expect(t, StepInit(&d, &s1, k, {a, b, c}, groups)) // c = a + b
    testing.expect(t, StepInit(&d, &s2, k, {c, b, e}, groups)) // e = c + b = a + 2 b
    defer { StepFinit(&s1); StepFinit(&s2) }
    steps: [2]Step
    g: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, GraphAdd(&g, s1))
    testing.expect(t, GraphAdd(&g, s2))
    testing.expect(t, !GraphAdd(&g, s2), "a full graph refuses")

    ring: Ring
    slots: [3]Slot
    testing.expect(t, RingInit(&d, &ring, slots[:], bytes))
    defer RingFinit(&ring)

    host_a, host_b: [N]f32
    for i in 0 ..< N { host_b[i] = f32(i) * 0.5 }
    BufferWriteSlice(&d, b, 0, host_b[:])
    // Three jobs in flight, each with its own input: the ring gives them back in order.
    for job in 0 ..< 3 {
        for i in 0 ..< N { host_a[i] = f32(job * 1000 + i) }
        BufferWriteSlice(&d, a, 0, host_a[:])
        slot, submitted := RingSubmit(&ring, g, e, bytes)
        testing.expect(t, submitted)
        testing.expect_value(t, slot, job)
    }
    _, more := RingSubmit(&ring, g, e, bytes)
    testing.expect(t, !more, "a full ring refuses")

    for job in 0 ..< 3 {
        slot, ready := RingPoll(&ring, true)
        testing.expect(t, ready)
        testing.expect_value(t, slot, job)
        result := (cast([^]f32)raw_data(RingData(&ring, slot)))[:N]
        worst: f32
        for i in 0 ..< N {
            want := f32(job * 1000 + i) + 2 * host_b[i] // the CPU reference
            worst = max(worst, abs(result[i] - want))
        }
        testing.expectf(t, worst == 0, "job %d: largest difference %v (sums of small integers and halves are exact)", job, worst)
        RingRelease(&ring, slot)
    }
    _, nothing := RingPoll(&ring, false)
    testing.expect(t, !nothing, "nothing left in flight")
    errors, last := DeviceErrors(&d)
    testing.expectf(t, errors == 0, "wgpu reported %d errors, the last: %s", errors, last)
}

// Fills `data` with small pseudo random values (a fixed seed: the same numbers on every run).
@(private = "file")
testValues :: proc(data: []u32, seed: u32) {
    x := seed
    for &v in data {
        x = x * 1664525 + 1013904223
        v = (x >> 16) % 1000
    }
}

@(test)
test_device_reduce_and_scan_match_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !DeviceInit(&d) {
        fmt.println("SKIPPED: no GPU adapter")
        return
    }
    defer DeviceFinit(&d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)

    // Around the block size (512), the second level (513 .. 262 144) and the third (262 145 up).
    for n in ([]int{1, 2, 5, 511, 512, 513, 1000, 1024, 100_000, 262_144, 262_145, 1 << 22 + 7}) {
        input, output: Buffer
        ok: bool
        input, ok = BufferInit(&d, u64(n) * 4); testing.expect(t, ok)
        output, ok = BufferInit(&d, u64(n) * 4); testing.expect(t, ok)
        host := make([]u32, n)
        want := make([]u32, n)
        testValues(host, u32(n))
        ScanExclusiveCpu(host, want)
        want_sum := ReduceCpu(host)
        BufferWriteSlice(&d, input, 0, host)

        red: Reduce
        scan: Scan
        testing.expect(t, ReduceInit(&d, &red, p, input, n))
        testing.expect(t, ScanInit(&d, &scan, p, input, output, n))
        steps: [2 * LEVELS_MAX + LEVELS_MAX]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, ReduceAdd(&g, red))
        testing.expect(t, ScanAdd(&g, scan))

        // One ring for the sum (one word) and one for the scan (n words), both on the same submission.
        ring_sum, ring_scan: Ring
        slots_sum, slots_scan: [1]Slot
        testing.expect(t, RingInit(&d, &ring_sum, slots_sum[:], 4))
        testing.expect(t, RingInit(&d, &ring_scan, slots_scan[:], u64(n) * 4))
        _, submitted := RingSubmit(&ring_sum, g, ReduceResult(red), 4)
        testing.expect(t, submitted)
        _, submitted = RingSubmit(&ring_scan, {}, output, u64(n) * 4)
        testing.expect(t, submitted)
        slot, ready := RingPoll(&ring_sum, true)
        testing.expect(t, ready)
        got_sum := (cast([^]u32)raw_data(RingData(&ring_sum, slot)))[0]
        testing.expectf(t, got_sum == want_sum, "n = %d: sum %d, want %d", n, got_sum, want_sum)
        slot, ready = RingPoll(&ring_scan, true)
        testing.expect(t, ready)
        got := (cast([^]u32)raw_data(RingData(&ring_scan, slot)))[:n]
        wrong := 0
        first := -1
        for i in 0 ..< n {
            if got[i] != want[i] {
                wrong += 1
                if first < 0 { first = i }
            }
        }
        testing.expectf(t, wrong == 0, "n = %d: %d scan values differ, the first at %d (got %d, want %d)", n, wrong, first, first >= 0 ? got[first] : 0, first >= 0 ? want[first] : 0)

        RingFinit(&ring_sum)
        RingFinit(&ring_scan)
        ReduceFinit(&red)
        ScanFinit(&scan)
        BufferFinit(&input)
        BufferFinit(&output)
        delete(host)
        delete(want)
    }
    errors, last := DeviceErrors(&d)
    testing.expectf(t, errors == 0, "wgpu reported %d errors, the last: %s", errors, last)
}
