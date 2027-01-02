#+build !js
package compute

// Tests run the kernels on the adapter of the machine and compare with the CPU reference. Without an adapter they say SKIPPED.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:time"

ADD_WGSL :: `
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read_write> c: array<f32>;
@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x < arrayLength(&c)) { c[id.x] = a[id.x] + b[id.x]; }
}
`

// One device at a time in the whole package: the test runner runs tests on several threads, and now and then a run stood for good with a
// worker spinning in the runner's event channel while the driver's threads waited (three times in one day, at the end of a test run on a busy PC);
// making and dropping wgpu devices on several threads at once is the suspect, and the lock makes the package take 3.4 s instead of 1.3.
gpu_test_lock: sync.Mutex

@(test)
test_device_chain_and_ring_match_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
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
test_device_buffer_views_bind_parts_of_one_buffer :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: Kernel
    testing.expect(t, KernelInit(&d, &k, ADD_WGSL, "main", {.Read, .Read, .Read_Write}))
    defer KernelFinit(&k)
    N :: 1000 // the views are 4 000 bytes: not a multiple of any alignment, the shader's arrayLength is the size of the view
    state: u32 = 88172645
    ha, hb := TestRandom(&state, N), TestRandom(&state, N)
    defer { delete(ha); delete(hb) }
    // a at 0, b after it at the next aligned offset, both in one buffer; the sum goes to a piece of another buffer, not at its start.
    at_b := StorageAlign(&d, N * 4)
    inputs, ok := BufferInit(&d, at_b + N * 4)
    testing.expect(t, ok)
    defer BufferFinit(&inputs)
    BufferWriteSlice(&d, inputs, 0, ha)
    BufferWriteSlice(&d, inputs, at_b, hb)
    at_c := StorageAlign(&d, 16)
    output, ok2 := BufferInit(&d, at_c + N * 4 + 256)
    testing.expect(t, ok2)
    defer BufferFinit(&output)
    s: Step
    testing.expect(t, StepInitViews(&d, &s, k, {View(inputs, 0, N * 4), View(inputs, at_b, N * 4), View(output, at_c, N * 4)}, (N + 63) / 64))
    defer StepFinit(&s)
    steps: [1]Step
    g: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, GraphAdd(&g, s))
    // Read back the whole output buffer up to the end of the piece: what lies before and after the view must stay untouched (zero).
    floats := int(at_c) / 4 + N + 64
    got := make([]f32, floats)
    defer delete(got)
    if TestRun(t, &d, g, output, got) {
        want := make([]f32, N)
        defer delete(want)
        for i in 0 ..< N { want[i] = ha[i] + hb[i] }
        TestNear(t, got[int(at_c) / 4:][:N], want, 0, "sum through views")
        for v, i in got[:int(at_c) / 4] { testing.expectf(t, v == 0, "a word before the view was written (%d)", i) }
        for v, i in got[int(at_c) / 4 + N:] { testing.expectf(t, v == 0, "a word after the view was written (%d)", i) }
    }
}

COUNT_WGSL :: `
@group(0) @binding(0) var<storage, read> flags: array<u32>;
@group(0) @binding(1) var<storage, read_write> args: array<u32>;
@group(0) @binding(2) var<storage, read_write> cnt: array<u32>;
var<workgroup> total: atomic<u32>;
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>) {
    if (lid.x == 0u) { atomicStore(&total, 0u); }
    workgroupBarrier();
    var mine = 0u;
    for (var i = lid.x; i < arrayLength(&flags); i += 256u) { mine += select(0u, 1u, flags[i] != 0u); }
    atomicAdd(&total, mine);
    workgroupBarrier();
    if (lid.x == 0u) {
        let c = atomicLoad(&total);
        cnt[0] = c;
        args[1] = (c + 63u) / 64u;
        args[2] = 1u;
        args[3] = 1u;
    }
}
`

MARK_WGSL :: `
@group(0) @binding(0) var<storage, read> cnt: array<u32>;
@group(0) @binding(1) var<storage, read_write> out: array<f32>;
@compute @workgroup_size(64)
fn main(@builtin(global_invocation_id) id: vec3<u32>) {
    if (id.x < cnt[0]) { out[id.x] = f32(id.x + 1u); }
}
`

@(test)
test_device_indirect_dispatch_follows_a_count_the_gpu_made :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    count, mark: Kernel
    testing.expect(t, KernelInit(&d, &count, COUNT_WGSL, "main", {.Read, .Read_Write, .Read_Write}))
    testing.expect(t, KernelInit(&d, &mark, MARK_WGSL, "main", {.Read, .Read_Write}))
    defer KernelFinit(&count)
    defer KernelFinit(&mark)
    N :: 1000
    flags, ok1 := BufferInit(&d, N * 4)
    args, ok2 := BufferInit(&d, 16) // counts at offset 4 (not the start of the buffer)
    cnt, ok3 := BufferInit(&d, 16)
    out, ok4 := BufferInit(&d, 1024 * 4)
    testing.expect(t, ok1 && ok2 && ok3 && ok4)
    defer { BufferFinit(&flags); BufferFinit(&args); BufferFinit(&cnt); BufferFinit(&out) }
    a, b: Step
    testing.expect(t, StepInit(&d, &a, count, {flags, args, cnt}, 1))
    testing.expect(t, StepInitIndirect(&d, &b, mark, {cnt, out}, args, 4))
    defer { StepFinit(&a); StepFinit(&b) }
    steps: [2]Step
    g: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, GraphAdd(&g, a) && GraphAdd(&g, b))
    // The same graph, submitted again with other data, gives other sizes: no step is rebuilt. 0 is a dispatch of no workgroups.
    for flagged in ([]int{130, 0, 1000, 64, 1}) {
        host := make([]u32, N)
        defer delete(host)
        for i in 0 ..< flagged { host[i * N / flagged] = 1 }
        BufferWriteSlice(&d, flags, 0, host)
        zeros := make([]u32, 1024)
        defer delete(zeros)
        BufferWriteSlice(&d, out, 0, zeros)
        got := make([]f32, 1024)
        defer delete(got)
        if !TestRun(t, &d, g, out, got) { continue }
        for v, i in got {
            want := i < flagged ? f32(i + 1) : 0
            if v != want { testing.expectf(t, false, "%d flagged: out[%d] = %v, want %v", flagged, i, v, want); break }
        }
    }
}

DOUBLE_WGSL :: `
@group(0) @binding(0) var<storage, read> count: array<u32>;
@group(0) @binding(1) var<storage, read> kept: array<u32>;
@group(0) @binding(2) var<storage, read_write> res: array<u32>;
@compute @workgroup_size(64)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let i = (wid.y * 4096u + wid.x) * 64u + lid.x;
    if (i < count[0]) { res[i] = kept[i] * 2u; }
}
`

@(test)
test_device_compaction_keeps_the_flagged_values_in_order :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    ck: CompactKernel
    testing.expect(t, CompactKernelInit(&d, &ck))
    defer CompactKernelFinit(&ck)
    double: Kernel
    testing.expect(t, KernelInit(&d, &double, DOUBLE_WGSL, "main", {.Read, .Read, .Read_Write}))
    defer KernelFinit(&double)
    // Block edges, the second and the third scan level; none, a tenth and all flagged; flags 0 and 1 or any nonzero word.
    for n in ([]int{1, 2, 511, 513, 100_000, 1 << 20, 1 << 24 + 5}) {
        for percent in ([]u32{0, 10, 100}) {
            for binary in ([]bool{false, true}) {
                flags_host := make([]u32, n)
                values := make([]u32, n)
                want := make([]u32, n)
                defer { delete(flags_host); delete(values); delete(want) }
                x: u32 = u32(n) * 2654435761 + percent
                for i in 0 ..< n {
                    x = x * 1664525 + 1013904223
                    if (x >> 20) % 100 < percent { flags_host[i] = binary ? 1 : (x | 1) }
                    values[i] = u32(i) * 3 + 1
                }
                kept := CompactCpu(flags_host, values, want)
                flags, ok1 := BufferInit(&d, u64(n) * 4)
                vals, ok2 := BufferInit(&d, u64(n) * 4)
                out, ok3 := BufferInit(&d, u64(n) * 4)
                count, ok4 := BufferInit(&d, 16)
                args, ok5 := BufferInit(&d, 16)
                res, ok6 := BufferInit(&d, u64(n) * 4)
                testing.expect(t, ok1 && ok2 && ok3 && ok4 && ok5 && ok6)
                defer { BufferFinit(&flags); BufferFinit(&vals); BufferFinit(&out); BufferFinit(&count); BufferFinit(&args); BufferFinit(&res) }
                BufferWriteSlice(&d, flags, 0, flags_host)
                BufferWriteSlice(&d, vals, 0, values)
                c: Compact
                testing.expect(t, CompactInit(&d, &c, ck, p, flags, vals, out, count, args, n, 64, binary, 4))
                defer CompactFinit(&c)
                use: Step
                testing.expect(t, StepInitIndirect(&d, &use, double, {count, out, res}, args, 4))
                defer StepFinit(&use)
                steps: [COMPACT_STEPS_MAX + 1]Step
                g: Graph
                GraphInit(&g, steps[:])
                testing.expect(t, CompactAdd(&g, c) && GraphAdd(&g, use))
                got_count: [1]f32
                if !TestRun(t, &d, g, count, got_count[:]) { continue }
                testing.expectf(t, transmute(u32)got_count[0] == u32(kept), "n %d, %d%%: count %d, want %d", n, percent, transmute(u32)got_count[0], kept)
                got := make([]f32, n)
                defer delete(got)
                if !TestRun(t, &d, g, res, got) { continue }
                for j in 0 ..< n {
                    w := j < kept ? want[j] * 2 : 0
                    if transmute(u32)got[j] != w {
                        testing.expectf(t, false, "n %d, %d%%, binary %v: element %d is %d, want %d", n, percent, binary, j, transmute(u32)got[j], w)
                        break
                    }
                }
            }
        }
    }
}

@(test)
test_device_reduce_and_scan_match_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)

    // Around the block size (512), the second level (513 .. 262 144) and the third (262 145 up).
    for n in ([]int{1, 2, 5, 511, 512, 513, 1000, 1024, 100_000, 262_144, 262_145, 1 << 22 + 7, 1 << 24}) {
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
}

@(test)
test_device_radix_sort_is_stable_and_matches_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    k: SortKernels
    testing.expect(t, SortKernelsInit(&d, &k))
    defer SortKernelsFinit(&k)

    Case :: struct { n, key_bits: int, modulo: u32 }
    // Full range keys, few distinct keys (stability: equal keys keep the order of their values), 8 and 16 bit keys, tile edges.
    for c in ([]Case{{1, 32, 0}, {7, 32, 0}, {511, 32, 0}, {512, 32, 0}, {513, 32, 0}, {5000, 32, 0}, {5000, 32, 5}, {100_000, 32, 0}, {100_000, 16, 0}, {70_000, 8, 0}, {1 << 20 + 3, 32, 0}, {1 << 20 + 3, 32, 3}}) {
        keys, values: Buffer
        ok: bool
        keys, ok = BufferInit(&d, u64(c.n) * 4); testing.expect(t, ok)
        values, ok = BufferInit(&d, u64(c.n) * 4); testing.expect(t, ok)
        host_keys := make([]u32, c.n)
        host_values := make([]u32, c.n)
        scratch_keys := make([]u32, c.n)
        scratch_values := make([]u32, c.n)
        x := u32(c.n) * 2654435761 + 1
        for i in 0 ..< c.n {
            x ~= x << 13; x ~= x >> 17; x ~= x << 5
            host_keys[i] = c.modulo > 0 ? x % c.modulo : x
            host_values[i] = u32(i)
        }
        BufferWriteSlice(&d, keys, 0, host_keys)
        BufferWriteSlice(&d, values, 0, host_values)
        SortPairsCpu(host_keys, host_values, scratch_keys, scratch_values, c.key_bits)

        s: SortPairs
        testing.expect(t, SortPairsInit(&d, &s, p, k, keys, values, c.n, c.key_bits))
        steps := make([]Step, SortPairsSteps(s))
        g: Graph
        GraphInit(&g, steps)
        testing.expect(t, SortPairsAdd(&g, s))
        ring_keys, ring_values: Ring
        slot_keys, slot_values: [1]Slot
        testing.expect(t, RingInit(&d, &ring_keys, slot_keys[:], u64(c.n) * 4))
        testing.expect(t, RingInit(&d, &ring_values, slot_values[:], u64(c.n) * 4))
        _, submitted := RingSubmit(&ring_keys, g, keys, u64(c.n) * 4)
        testing.expect(t, submitted)
        _, submitted = RingSubmit(&ring_values, {}, values, u64(c.n) * 4)
        testing.expect(t, submitted)
        slot, ready := RingPoll(&ring_keys, true)
        testing.expect(t, ready)
        got_keys := (cast([^]u32)raw_data(RingData(&ring_keys, slot)))[:c.n]
        slot, ready = RingPoll(&ring_values, true)
        testing.expect(t, ready)
        got_values := (cast([^]u32)raw_data(RingData(&ring_values, slot)))[:c.n]
        wrong := 0
        first := -1
        for i in 0 ..< c.n {
            if got_keys[i] != host_keys[i] || got_values[i] != host_values[i] {
                wrong += 1
                if first < 0 { first = i }
            }
        }
        testing.expectf(t, wrong == 0, "n = %d, %d bits, modulo %d: %d of the pairs differ, the first at %d", c.n, c.key_bits, c.modulo, wrong, first)

        RingFinit(&ring_keys)
        RingFinit(&ring_values)
        SortPairsFinit(&s)
        BufferFinit(&keys)
        BufferFinit(&values)
        delete(steps)
        delete(host_keys); delete(host_values); delete(scratch_keys); delete(scratch_values)
    }
}

// The CPU reference itself against the standard library's stable sort, so the GPU is not judged by a wrong judge.
@(test)
test_sort_pairs_cpu_is_a_stable_sort :: proc(t: ^testing.T) {
    N :: 3000
    Pair :: struct { key, value: u32 }
    keys, values, scratch_keys, scratch_values: [N]u32
    pairs: [N]Pair
    x: u32 = 12345
    for i in 0 ..< N {
        x ~= x << 13; x ~= x >> 17; x ~= x << 5
        keys[i] = x % 40
        values[i] = u32(i)
        pairs[i] = {keys[i], values[i]}
    }
    slice.stable_sort_by(pairs[:], proc(a, b: Pair) -> bool { return a.key < b.key })
    SortPairsCpu(keys[:], values[:], scratch_keys[:], scratch_values[:])
    for i in 0 ..< N {
        testing.expectf(t, keys[i] == pairs[i].key && values[i] == pairs[i].value, "pair %d differs", i) or_break
    }
}

@(test)
test_device_step_timestamps_time_each_step :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    st: StepTimer
    if !StepTimerInit(&d, &st, 2 * LEVELS_MAX) {
        fmt.println("SKIPPED: the adapter has no timestamp queries inside a pass")
        return
    }
    defer StepTimerFinit(&st)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    N :: 1 << 20
    input, _ := BufferInit(&d, N * 4)
    output, _ := BufferInit(&d, N * 4)
    defer { BufferFinit(&input); BufferFinit(&output) }
    scan: Scan
    testing.expect(t, ScanInit(&d, &scan, p, input, output, N))
    defer ScanFinit(&scan)
    steps: [2 * LEVELS_MAX]Step
    g: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, ScanAdd(&g, scan))
    testing.expect(t, g.count > 1)
    ms: [2 * LEVELS_MAX]f64
    for _ in 0 ..< 3 {
        GraphSubmitStepTimed(&d, g, &st)
        count := StepTimerRead(&st, ms[:])
        testing.expect_value(t, count, g.count)
        total: f64
        for i in 0 ..< count {
            testing.expectf(t, ms[i] > 0 && ms[i] < 1000, "step %d took %v ms", i, ms[i])
            total += ms[i]
        }
        // The scan reads and writes a million numbers: the first step is the big one, not a rounding error.
        testing.expectf(t, total > 0.001, "the steps add up to %v ms", total)
    }
}

@(test)
test_device_timestamps_measure_the_pass :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    timer: Timer
    if !TimerInit(&d, &timer) {
        fmt.println("SKIPPED: the adapter has no timestamp queries")
        return
    }
    defer TimerFinit(&timer)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    N :: 1 << 20
    input, output: Buffer
    ok: bool
    input, ok = BufferInit(&d, N * 4); testing.expect(t, ok)
    output, ok = BufferInit(&d, N * 4); testing.expect(t, ok)
    defer { BufferFinit(&input); BufferFinit(&output) }
    scan: Scan
    testing.expect(t, ScanInit(&d, &scan, p, input, output, N))
    defer ScanFinit(&scan)
    steps: [2 * LEVELS_MAX]Step
    g: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, ScanAdd(&g, scan))
    wall, gpu: [20]f64
    MeasureGraph(&d, g, &timer, 5, wall[:], gpu[:])
    w, s := StatsOf(wall[:]), StatsOf(gpu[:])
    // The GPU time is positive and cannot be longer than the wall time of the same runs (by more than a clock granule).
    testing.expectf(t, s.median > 0 && s.median <= w.median + 0.01, "GPU median %v ms, wall median %v ms", s.median, w.median)
}

@(test)
test_device_realtime_run_counts_every_block :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    input, output: Buffer
    ok: bool
    input, ok = BufferInit(&d, 256 * 4); testing.expect(t, ok)
    output, ok = BufferInit(&d, 256 * 4); testing.expect(t, ok)
    defer { BufferFinit(&input); BufferFinit(&output) }
    scan: Scan
    testing.expect(t, ScanInit(&d, &scan, p, input, output, 256))
    defer ScanFinit(&scan)
    steps: [2 * LEVELS_MAX]Step
    g, none: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, ScanAdd(&g, scan))
    ring: Ring
    slots: [1]Slot
    testing.expect(t, RingInit(&d, &ring, slots[:], 256 * 4))
    defer RingFinit(&ring)
    latencies: [40]f64
    // A deadline of an hour is never missed, one of a nanosecond always is: the counter has to tell them apart.
    relaxed := RealtimeRun(&d, &ring, g, output, 256 * 4, none, {period_ms = 1, deadline_ms = 3_600_000, blocks = 40}, latencies[:])
    testing.expect_value(t, relaxed.misses, 0)
    testing.expect_value(t, relaxed.first_miss, -1)
    testing.expect_value(t, relaxed.latency.count, 40)
    strict := RealtimeRun(&d, &ring, g, output, 256 * 4, none, {period_ms = 1, deadline_ms = 0.000001, blocks = 40}, latencies[:])
    testing.expect_value(t, strict.misses, 40)
    testing.expect_value(t, strict.first_miss, 0)
}

@(test)
test_device_fft_matches_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: FftKernel
    testing.expect(t, FftKernelInit(&d, &k))
    defer FftKernelFinit(&k)
    for n in ([]int{2, 4, 8, 64, 256, 512, 1024, 2048}) {
        for inverse in ([]bool{false, true}) {
            BATCH :: 3
            data, ok := BufferInit(&d, u64(n * BATCH) * 8)
            testing.expect(t, ok)
            host := make([][2]f32, n * BATCH)
            x: u32 = u32(n) * 7919 + 1
            for &v in host {
                x ~= x << 13; x ~= x >> 17; x ~= x << 5
                v[0] = f32(x % 2001) / 1000 - 1
                x ~= x << 13; x ~= x >> 17; x ~= x << 5
                v[1] = f32(x % 2001) / 1000 - 1
            }
            BufferWriteSlice(&d, data, 0, host)
            want := make([][2]f32, n * BATCH)
            copy(want, host)
            for b in 0 ..< BATCH { FftCpu(want[b * n:(b + 1) * n], inverse) }

            f: Fft
            testing.expect(t, FftInit(&d, &f, k, data, n, BATCH, inverse))
            steps: [1]Step
            g: Graph
            GraphInit(&g, steps[:])
            testing.expect(t, FftAdd(&g, f))
            ring: Ring
            slots: [1]Slot
            testing.expect(t, RingInit(&d, &ring, slots[:], u64(n * BATCH) * 8))
            _, submitted := RingSubmit(&ring, g, data, u64(n * BATCH) * 8)
            testing.expect(t, submitted)
            slot, ready := RingPoll(&ring, true)
            testing.expect(t, ready)
            got := (cast([^][2]f32)raw_data(RingData(&ring, slot)))[:n * BATCH]
            // Relative to the largest magnitude of the transform: f32 arithmetic of log2 n passes.
            scale: f32
            for v in want { scale = max(scale, abs(v[0]), abs(v[1])) }
            worst: f32
            for i in 0 ..< n * BATCH { worst = max(worst, abs(got[i][0] - want[i][0]), abs(got[i][1] - want[i][1])) }
            testing.expectf(t, worst <= scale * 2e-5, "n = %d, inverse %v: largest error %v of %v", n, inverse, worst, scale)

            RingFinit(&ring)
            FftFinit(&f)
            BufferFinit(&data)
            delete(host)
            delete(want)
        }
    }
}

@(test)
test_device_fft_reads_and_writes_strided_views :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: FftKernel
    testing.expect(t, FftKernelInit(&d, &k))
    defer FftKernelFinit(&k)
    N :: 64
    BATCH :: 3
    PITCH_SRC :: 80 // rows of a padded matrix
    PITCH_DST :: 72
    // Views start 4 complex values (32 bytes, the alignment every adapter has) into their buffers.
    lead := int(StorageAlign(&d, 8) / 8)
    src_values := lead + (BATCH - 1) * PITCH_SRC + N + 5
    dst_values := lead + (BATCH - 1) * PITCH_DST + N + 5
    src_host := make([][2]f32, src_values)
    dst_host := make([][2]f32, dst_values)
    defer delete(src_host)
    defer delete(dst_host)
    x: u32 = 12345
    for &v in src_host {
        x ~= x << 13; x ~= x >> 17; x ~= x << 5
        v[0] = f32(x % 2001) / 1000 - 1
        x ~= x << 13; x ~= x >> 17; x ~= x << 5
        v[1] = f32(x % 2001) / 1000 - 1
    }
    for &v in dst_host { v = {7, 7} }
    src, ok1 := BufferInit(&d, u64(src_values) * 8)
    dst, ok2 := BufferInit(&d, u64(dst_values) * 8)
    testing.expect(t, ok1 && ok2)
    defer BufferFinit(&src)
    defer BufferFinit(&dst)
    BufferWriteSlice(&d, src, 0, src_host)
    BufferWriteSlice(&d, dst, 0, dst_host)
    f: Fft
    testing.expect(t, FftInitViews(&d, &f, k, View(src, u64(lead) * 8), View(dst, u64(lead) * 8), N, BATCH, PITCH_SRC, PITCH_DST))
    defer FftFinit(&f)
    steps: [1]Step
    g: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, FftAdd(&g, f))
    ring: Ring
    slots: [1]Slot
    testing.expect(t, RingInit(&d, &ring, slots[:], u64(dst_values) * 8))
    defer RingFinit(&ring)
    _, submitted := RingSubmit(&ring, g, dst, u64(dst_values) * 8)
    testing.expect(t, submitted)
    slot, ready := RingPoll(&ring, true)
    testing.expect(t, ready)
    got := (cast([^][2]f32)raw_data(RingData(&ring, slot)))[:dst_values]
    // Each row matches the CPU transform of the matching source row; every other value of the destination is as it was.
    touched := make([]bool, dst_values)
    defer delete(touched)
    for b in 0 ..< BATCH {
        row := make([][2]f32, N)
        defer delete(row)
        copy(row, src_host[lead + b * PITCH_SRC:][:N])
        FftCpu(row)
        for i in 0 ..< N {
            at := lead + b * PITCH_DST + i
            touched[at] = true
            testing.expectf(t, abs(got[at][0] - row[i][0]) < 1e-3 && abs(got[at][1] - row[i][1]) < 1e-3, "row %d value %d: %v, want %v", b, i, got[at], row[i])
        }
    }
    for i in 0 ..< dst_values {
        if !touched[i] { testing.expectf(t, got[i] == [2]f32{7, 7}, "value %d outside the rows was written: %v", i, got[i]) }
    }
}

@(test)
test_device_throughput_run_finishes_every_job :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    input, output: Buffer
    ok: bool
    input, ok = BufferInit(&d, 1024 * 4); testing.expect(t, ok)
    output, ok = BufferInit(&d, 1024 * 4); testing.expect(t, ok)
    defer { BufferFinit(&input); BufferFinit(&output) }
    ones: [1024]u32
    for &v in ones { v = 1 }
    BufferWriteSlice(&d, input, 0, ones[:])
    scan: Scan
    testing.expect(t, ScanInit(&d, &scan, p, input, output, 1024))
    defer ScanFinit(&scan)
    steps: [2 * LEVELS_MAX]Step
    g: Graph
    GraphInit(&g, steps[:])
    testing.expect(t, ScanAdd(&g, scan))
    latencies: [50]f64
    for in_flight in 1 ..= 4 {
        ring: Ring
        slots: [4]Slot
        testing.expect(t, RingInit(&d, &ring, slots[:in_flight], 1024 * 4))
        r := ThroughputRun(&ring, g, output, 1024 * 4, 50, in_flight, latencies[:])
        testing.expect_value(t, r.jobs, 50)
        testing.expect_value(t, r.latency.count, 50)
        testing.expect_value(t, ring.in_use, 0)
        testing.expect(t, r.jobs_per_s > 0 && r.latency.min > 0)
        RingFinit(&ring)
    }
    // The last result is a real one: the exclusive scan of ones is 0, 1, 2 ...
    ring: Ring
    slots: [1]Slot
    testing.expect(t, RingInit(&d, &ring, slots[:], 1024 * 4))
    defer RingFinit(&ring)
    slot, submitted := RingSubmit(&ring, g, output, 1024 * 4)
    testing.expect(t, submitted)
    slot, _ = RingPoll(&ring, true)
    got := (cast([^]u32)raw_data(RingData(&ring, slot)))[:1024]
    testing.expect_value(t, got[1023], 1023)
}

@(test)
test_device_batcher_returns_each_jobs_own_result :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    // Two jobs that differ: the exclusive scan of ones ends in 1023, of twos in 2046.
    inputs, outputs: [2]Buffer
    scans: [2]Scan
    graphs: [2]Graph
    storage: [2][2 * LEVELS_MAX]Step
    fill: [1024]u32
    for i in 0 ..< 2 {
        inputs[i], _ = BufferInit(&d, 1024 * 4)
        outputs[i], _ = BufferInit(&d, 1024 * 4)
        for &v in fill { v = u32(i + 1) }
        BufferWriteSlice(&d, inputs[i], 0, fill[:])
        testing.expect(t, ScanInit(&d, &scans[i], p, inputs[i], outputs[i], 1024))
        GraphInit(&graphs[i], storage[i][:])
        testing.expect(t, ScanAdd(&graphs[i], scans[i]))
    }
    defer for i in 0 ..< 2 { ScanFinit(&scans[i]); BufferFinit(&inputs[i]); BufferFinit(&outputs[i]) }
    ring: Ring
    slots: [2]Slot
    testing.expect(t, RingInit(&d, &ring, slots[:], 4 * 1024 * 4))
    defer RingFinit(&ring)
    steps: [4 * 2 * LEVELS_MAX]Step
    b: Batcher
    BatcherInit(&b, &ring, steps[:], 1024 * 4, 4, 1000)

    // Idle GPU: a lone job goes at once, and a fifth job does not fit a batch of four.
    for i in 0 ..< 5 {
        _, ok := BatcherAdd(&b, graphs[i % 2], outputs[i % 2])
        testing.expect_value(t, ok, i < 4)
    }
    // Four waiting jobs and two free slots: two batches of two, not one of four.
    testing.expect(t, BatcherPump(&b))
    testing.expect_value(t, ring.in_use, 2)
    slot: int
    batch: Batch
    data: []byte
    ready: bool
    for first in ([]int{0, 2}) {
        slot, batch, data, ready = BatcherPoll(&b, true)
        testing.expect(t, ready)
        testing.expect_value(t, batch, Batch{first, 2})
        got := (cast([^]u32)raw_data(data))[:2 * 1024]
        for j in 0 ..< 2 {
            testing.expect_value(t, got[j * 1024 + 1023], u32(1023 * ((first + j) % 2 + 1)))
        }
        BatcherRelease(&b, slot)
    }

    // Busy GPU: a second batch waits for the budget (1 s here) unless it is full.
    _, _ = BatcherAdd(&b, graphs[0], outputs[0])
    testing.expect(t, BatcherPump(&b)) // idle: goes at once
    _, _ = BatcherAdd(&b, graphs[1], outputs[1])
    testing.expect(t, !BatcherPump(&b))
    slot, _, _, ready = BatcherPoll(&b, true)
    testing.expect(t, ready)
    BatcherRelease(&b, slot)
    testing.expect(t, BatcherPump(&b)) // idle again
    slot, batch, data, ready = BatcherPoll(&b, true)
    testing.expect_value(t, batch, Batch{5, 1})
    testing.expect_value(t, (cast([^]u32)raw_data(data))[1023], 2046)
    BatcherRelease(&b, slot)

    // A short budget for the run: with 1 s a partial batch behind a busy GPU waits a second each time round, which is slow, not wrong.
    b.budget = 200 * time.Microsecond
    latencies: [200]f64
    for copies in ([]int{1, 2, 4}) {
        r := BatcherRun(&b, graphs[0], outputs[0], 200, copies * 4, latencies[:])
        testing.expect_value(t, r.latency.count, 200)
        testing.expect_value(t, ring.in_use, 0)
        testing.expect(t, r.jobs_per_s > 0 && r.latency.min > 0)
    }
}

@(test)
test_device_batcher_keeps_results_on_the_gpu_for_the_next_job :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    p: Primitives
    testing.expect(t, PrimitivesInit(&d, &p))
    defer PrimitivesFinit(&p)
    buffers: [3]Buffer
    for &b in buffers { ok: bool; b, ok = BufferInit(&d, 1024 * 4); testing.expect(t, ok) }
    defer for &b in buffers { BufferFinit(&b) }
    ones: [1024]u32
    for &v in ones { v = 1 }
    BufferWriteSlice(&d, buffers[0], 0, ones[:])
    // Job 1 scans the ones into buffers[1]; job 2 scans that into buffers[2]. Neither result is copied out by the batcher.
    scans: [2]Scan
    graphs: [2]Graph
    storage: [2][2 * LEVELS_MAX]Step
    testing.expect(t, ScanInit(&d, &scans[0], p, buffers[0], buffers[1], 1024))
    testing.expect(t, ScanInit(&d, &scans[1], p, buffers[1], buffers[2], 1024))
    defer for &s in scans { ScanFinit(&s) }
    for i in 0 ..< 2 {
        GraphInit(&graphs[i], storage[i][:])
        testing.expect(t, ScanAdd(&graphs[i], scans[i]))
    }
    ring: Ring
    slots: [2]Slot
    testing.expect(t, RingInit(&d, &ring, slots[:], 4))
    defer RingFinit(&ring)
    steps: [2 * 2 * LEVELS_MAX]Step
    b: Batcher
    BatcherInit(&b, &ring, steps[:], 0, 2)
    for i in 0 ..< 2 {
        _, ok := BatcherAdd(&b, graphs[i], Buffer{})
        testing.expect(t, ok)
    }
    testing.expect(t, BatcherPump(&b))
    for ring.in_use > 0 {
        slot, batch, data, ready := BatcherPoll(&b, true)
        testing.expect(t, ready)
        testing.expect_value(t, len(data), 0)
        testing.expect(t, batch.count >= 1)
        BatcherRelease(&b, slot)
    }
    // Read the last buffer back through a ring: the scan of the scan of ones, i * (i - 1) / 2.
    back: Ring
    back_slots: [1]Slot
    testing.expect(t, RingInit(&d, &back, back_slots[:], 1024 * 4))
    defer RingFinit(&back)
    empty: Graph
    slot, submitted := RingSubmit(&back, empty, buffers[2], 1024 * 4)
    testing.expect(t, submitted)
    slot, _ = RingPoll(&back, true)
    got := (cast([^]u32)raw_data(RingData(&back, slot)))[:1024]
    testing.expect_value(t, got[1023], u32(1023 * 1022 / 2))
    testing.expect_value(t, got[2], u32(1))
    RingRelease(&back, slot)
}

@(test)
test_device_matmul_matches_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: MatmulKernel
    testing.expect(t, MatmulKernelInit(&d, &k))
    defer MatmulKernelFinit(&k)
    Case :: struct { m, n, k: int, bias: bool, act: Activation }
    cases := []Case{
        {64, 64, 16, false, .None}, {1, 1, 1, false, .None}, {3, 5, 7, true, .Relu}, {65, 130, 17, true, .None},
        {100, 70, 33, true, .Gelu}, {128, 96, 200, false, .Tanh}, {1, 300, 64, true, .Relu}, {300, 1, 64, false, .None},
    }
    for cs in cases {
        x: u32 = u32(cs.m * 31 + cs.n * 7 + cs.k) + 88172645
        ha, hb, hbias := TestRandom(&x, cs.m * cs.k), TestRandom(&x, cs.k * cs.n), TestRandom(&x, cs.n)
        a, b, bias := TestUpload(&d, ha), TestUpload(&d, hb), TestUpload(&d, hbias)
        c, _ := BufferInit(&d, u64(cs.m * cs.n) * 4)
        want, got := make([]f32, cs.m * cs.n), make([]f32, cs.m * cs.n)
        MatmulCpu(ha, hb, hbias, want, cs.m, cs.n, cs.k, cs.bias, cs.act)
        mm: Matmul
        testing.expect(t, MatmulInit(&d, &mm, k, a, b, bias, c, cs.m, cs.n, cs.k, cs.bias, cs.act))
        steps: [1]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, MatmulAdd(&g, mm))
        if TestRun(t, &d, g, c, got) {
            // f32 sums of k products of values under 1: the error grows with k, so the tolerance does too.
            TestNear(t, got, want, 1e-5 * f32(cs.k), "%d x %d x %d", cs.m, cs.n, cs.k)
        }
        MatmulFinit(&mm)
        BufferFinit(&a); BufferFinit(&b); BufferFinit(&bias); BufferFinit(&c)
        delete(ha); delete(hb); delete(hbias); delete(want); delete(got)
    }
}

@(test)
test_device_gemv_matches_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    // The kernels are generated for a number of rows a workgroup: the default and two others, every one against the same reference.
    for rows in ([]int{GEMV_ROWS_GROUP, 4, 12}) {
    k: GemvKernel
    testing.expect(t, GemvKernelInit(&d, &k, rows))
        Case :: struct { m, n, k: int, bias: bool, act: Activation }
        cases := []Case{
            {1, 1, 1, false, .None}, {1, 1024, 1024, true, .Relu}, {3, 33, 17, true, .None}, {4, 1000, 300, false, .Tanh},
            {5, 64, 4096, true, .Gelu}, {8, 257, 513, true, .Relu}, {1, 5000, 64, false, .None}, {2, 32, 2048, true, .None},
            {6, 128, 300, true, .Relu}, {7, 100, 33, false, .None}, {8, 4096, 257, true, .Tanh}, {2, 4, 5, true, .None},
            {9, 100, 70, true, .Relu}, {16, 1024, 300, true, .None}, {17, 260, 129, false, .Tanh}, {24, 64, 1000, true, .Gelu}, {32, 2048, 256, true, .Relu}, {31, 33, 17, true, .None},
        }
        for cs in cases {
          for path in ([]GemvPath{.Scalar, .Wide, .Half, .Int8, .Int4}) {
            if (path == .Half || path == .Int8 || path == .Int4) && cs.n % 4 != 0 { continue }
            if path == .Int4 && cs.k % 2 != 0 { continue }
            x, _ := BufferInit(&d, u64(cs.m * cs.k) * 4)
            w, _ := BufferInit(&d, path == .Int4 ? u64(cs.k * cs.n) / 2 : u64(cs.k * cs.n) * (path == .Int8 ? 1 : path == .Half ? 2 : 4))
            scales: Buffer
            bias, _ := BufferInit(&d, u64(cs.n) * 4)
            y, _ := BufferInit(&d, u64(cs.m * cs.n) * 4)
            hx, hw, hbias := make([]f32, cs.m * cs.k), make([]f32, cs.k * cs.n), make([]f32, cs.n)
            s: u32 = u32(cs.m * 31 + cs.n * 7 + cs.k) + 88172645
            next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
            for &v in hx { v = next(&s) }
            for &v in hw { v = next(&s) }
            for &v in hbias { v = next(&s) }
            BufferWriteSlice(&d, x, 0, hx)
            if path == .Half {
                // The reference sees the weights the kernel sees: rounded to half precision.
                for &v in hw { v = f32(f16(v)) }
                packed := make([]f32, cs.k * cs.n / 2)
                GemvPackWeights(hw, packed, cs.n, cs.k)
                BufferWriteSlice(&d, w, 0, packed)
                delete(packed)
            } else if path == .Int8 {
                // Bytes and a scale a column: the reference sees the weights the kernel sees.
                packed, hs := make([]f32, cs.k * cs.n / 4), make([]f32, cs.n)
                GemvPackInt8(hw, packed, hs, hw, cs.n, cs.k)
                BufferWriteSlice(&d, w, 0, packed)
                scales, _ = BufferInit(&d, u64(cs.n) * 4)
                BufferWriteSlice(&d, scales, 0, hs)
                delete(packed); delete(hs)
            } else if path == .Int4 {
                packed, hs := make([]f32, cs.k * cs.n / 8), make([]f32, cs.n)
                GemvPackInt4(hw, packed, hs, hw, cs.n, cs.k)
                BufferWriteSlice(&d, w, 0, packed)
                scales, _ = BufferInit(&d, u64(cs.n) * 4)
                BufferWriteSlice(&d, scales, 0, hs)
                delete(packed); delete(hs)
            } else {
                BufferWriteSlice(&d, w, 0, hw)
            }
            BufferWriteSlice(&d, bias, 0, hbias)
            want := make([]f32, cs.m * cs.n)
            MatmulCpu(hx, hw, hbias, want, cs.m, cs.n, cs.k, cs.bias, cs.act)
            gv: Gemv
            testing.expect(t, GemvInit(&d, &gv, k, x, w, bias, y, cs.m, cs.n, cs.k, cs.bias, cs.act, path, scales))
            steps: [2]Step
            g: Graph
            GraphInit(&g, steps[:])
            testing.expect(t, GemvAdd(&g, gv))
            got := make([]f32, cs.m * cs.n)
            if TestRun(t, &d, g, y, got) { TestNear(t, got, want, 1e-5 * f32(cs.k), "%v %d x %d x %d", path, cs.m, cs.n, cs.k) }
            delete(got)
            GemvFinit(&gv)
            BufferFinit(&x); BufferFinit(&w); BufferFinit(&bias); BufferFinit(&y); BufferFinit(&scales)
            delete(hx); delete(hw); delete(hbias); delete(want)
          }
        }
    GemvKernelFinit(&k)
    }
}

gruRun :: proc(t: ^testing.T, d: ^Device, weights: GruWeights) {
    k: GruKernel
    testing.expect(t, GruKernelInit(d, &k, weights))
    defer GruKernelFinit(&k)
    for h in ([]int{1, 8, 33, 64, 128, 256}) {
        STREAMS :: 3
        T :: 16
        gx, _ := BufferInit(d, u64(STREAMS * T * 3 * h) * 4)
        wh, _ := BufferInit(d, u64(GruWeightWords(h, weights)) * 4)
        bh, _ := BufferInit(d, u64(3 * h) * 4)
        state, _ := BufferInit(d, u64(STREAMS * h) * 4)
        out, _ := BufferInit(d, u64(STREAMS * T * h) * 4)
        hgx, hwh, hbh := make([]f32, STREAMS * T * 3 * h), make([]f32, 3 * h * h), make([]f32, 3 * h)
        hstate, hout := make([]f32, STREAMS * h), make([]f32, STREAMS * T * h)
        s: u32 = u32(h) * 2654435761 + 12345
        next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
        scale := 1 / math.sqrt(f32(h))
        for &v in hgx { v = next(&s) }
        for &v in hwh { v = next(&s) * scale * 2 }
        for &v in hbh { v = next(&s) * 0.2 }
        for &v in hstate { v = next(&s) * 0.5 }
        BufferWriteSlice(d, gx, 0, hgx)
        packed := make([]f32, GruWeightWords(h, weights))
        if weights == .F16 { GruRoundWeights(hwh) }
        GruPackWeights(hwh, packed, h, weights)
        BufferWriteSlice(d, wh, 0, packed)
        delete(packed)
        BufferWriteSlice(d, bh, 0, hbh)
        BufferWriteSlice(d, state, 0, hstate)
        gru: Gru
        testing.expect(t, GruInit(d, &gru, k, gx, wh, bh, state, out, h, T, STREAMS))
        steps: [1]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, GruAdd(&g, gru))
        ring: Ring
        slots: [1]Slot
        testing.expect(t, RingInit(d, &ring, slots[:], u64(STREAMS * T * h) * 4))
        defer RingFinit(&ring)
        // Two blocks in a row over the same gx: the second starts from the state the first left, in the buffer.
        for block in 0 ..< 2 {
            want := make([]f32, len(hout))
            GruCpu(hgx, hwh, hbh, hstate, want, h, T, STREAMS)
            _, submitted := RingSubmit(&ring, g, out, u64(STREAMS * T * h) * 4)
            testing.expect(t, submitted)
            slot, ready := RingPoll(&ring, true)
            testing.expect(t, ready)
            got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:len(want)]
            worst: f32
            for i in 0 ..< len(want) { worst = max(worst, abs(got[i] - want[i])) }
            testing.expectf(t, worst <= 2e-4, "h %d block %d: largest difference %g", h, block, worst)
            RingRelease(&ring, slot)
            delete(want)
        }
        GruFinit(&gru)
        BufferFinit(&gx); BufferFinit(&wh); BufferFinit(&bh); BufferFinit(&state); BufferFinit(&out)
        delete(hgx); delete(hwh); delete(hbh); delete(hstate); delete(hout)
    }
}

@(test)
test_device_gru_block_matches_the_cpu_reference_and_continues_across_blocks :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    for weights in GruWeights {
        gruRun(t, &d, weights)
    }
}

lstmRun :: proc(t: ^testing.T, d: ^Device, weights: GruWeights) {
    k: LstmKernel
    testing.expect(t, LstmKernelInit(d, &k, weights))
    defer LstmKernelFinit(&k)
    for h in ([]int{1, 8, 33, 64, 128, 256}) {
        STREAMS :: 3
        T :: 16
        gx, _ := BufferInit(d, u64(STREAMS * T * 4 * h) * 4)
        wh, _ := BufferInit(d, u64(LstmWeightWords(h, weights)) * 4)
        bh, _ := BufferInit(d, u64(4 * h) * 4)
        state, _ := BufferInit(d, u64(STREAMS * 2 * h) * 4)
        out, _ := BufferInit(d, u64(STREAMS * T * h) * 4)
        hgx, hwh, hbh := make([]f32, STREAMS * T * 4 * h), make([]f32, 4 * h * h), make([]f32, 4 * h)
        hstate, hout := make([]f32, STREAMS * 2 * h), make([]f32, STREAMS * T * h)
        s: u32 = u32(h) * 2654435761 + 12345
        next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
        scale := 1 / math.sqrt(f32(h))
        for &v in hgx { v = next(&s) }
        for &v in hwh { v = next(&s) * scale * 2 }
        for &v in hbh { v = next(&s) * 0.2 }
        for &v in hstate { v = next(&s) * 0.5 }
        BufferWriteSlice(d, gx, 0, hgx)
        packed := make([]f32, LstmWeightWords(h, weights))
        if weights == .F16 { GruRoundWeights(hwh) }
        LstmPackWeights(hwh, packed, h, weights)
        BufferWriteSlice(d, wh, 0, packed)
        delete(packed)
        BufferWriteSlice(d, bh, 0, hbh)
        BufferWriteSlice(d, state, 0, hstate)
        lstm: Lstm
        testing.expect(t, LstmInit(d, &lstm, k, gx, wh, bh, state, out, h, T, STREAMS))
        steps: [1]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, LstmAdd(&g, lstm))
        ring: Ring
        slots: [1]Slot
        testing.expect(t, RingInit(d, &ring, slots[:], u64(STREAMS * T * h) * 4))
        defer RingFinit(&ring)
        // Two blocks in a row over the same gx: the second starts from the state the first left, in the buffer.
        for block in 0 ..< 2 {
            want := make([]f32, len(hout))
            LstmCpu(hgx, hwh, hbh, hstate, want, h, T, STREAMS)
            _, submitted := RingSubmit(&ring, g, out, u64(STREAMS * T * h) * 4)
            testing.expect(t, submitted)
            slot, ready := RingPoll(&ring, true)
            testing.expect(t, ready)
            got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:len(want)]
            worst: f32
            for i in 0 ..< len(want) { worst = max(worst, abs(got[i] - want[i])) }
            testing.expectf(t, worst <= 2e-4, "h %d block %d: largest difference %g", h, block, worst)
            RingRelease(&ring, slot)
            delete(want)
        }
        LstmFinit(&lstm)
        BufferFinit(&gx); BufferFinit(&wh); BufferFinit(&bh); BufferFinit(&state); BufferFinit(&out)
        delete(hgx); delete(hwh); delete(hbh); delete(hstate); delete(hout)
    }
}

@(test)
test_device_lstm_block_matches_the_cpu_reference_and_continues_across_blocks :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    for weights in GruWeights {
        lstmRun(t, &d, weights)
    }
}

@(test)
test_device_softmax_and_norms_match_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: NormKernel
    testing.expect(t, NormKernelInit(&d, &k))
    defer NormKernelFinit(&k)
    Shape :: struct { rows, n: int }
    shapes := []Shape{{1, 1}, {3, 7}, {4, 255}, {2, 256}, {5, 257}, {2, 1000}, {7, 4096}, {1, 20000}, {9, 32}, {21, 33}, {10, 64}, {13, 100}, {100, 128}, {9, 129}}
    for sh in shapes {
        for mode in NormMode {
            for affine in ([]bool{false, true}) {
                if mode == .Softmax && affine { continue }
                x, _ := BufferInit(&d, u64(sh.rows * sh.n) * 4)
                gamma, _ := BufferInit(&d, u64(sh.n) * 4)
                beta, _ := BufferInit(&d, u64(sh.n) * 4)
                y, _ := BufferInit(&d, u64(sh.rows * sh.n) * 4)
                hx, hg, hb := make([]f32, sh.rows * sh.n), make([]f32, sh.n), make([]f32, sh.n)
                s: u32 = u32(sh.rows * 131 + sh.n * 7) + u32(mode) * 977 + 88172645
                next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
                // A large offset and spread: a softmax must not overflow and a layer norm must not lose the variance to the mean.
                for &v in hx { v = next(&s) * 5 + 3 }
                for &v in hg { v = 1 + next(&s) * 0.5 }
                for &v in hb { v = next(&s) }
                BufferWriteSlice(&d, x, 0, hx)
                BufferWriteSlice(&d, gamma, 0, hg)
                BufferWriteSlice(&d, beta, 0, hb)
                scale: f32 = mode == .Softmax ? 0.37 : 1
                want := make([]f32, len(hx))
                NormCpu(hx, hg, hb, want, sh.rows, sh.n, mode, affine, 1e-5, scale)
                nm: Norm
                testing.expect(t, NormInit(&d, &nm, k, mode, x, gamma, beta, y, sh.rows, sh.n, affine, 1e-5, scale))
                steps: [1]Step
                g: Graph
                GraphInit(&g, steps[:])
                testing.expect(t, NormAdd(&g, nm))
                ring: Ring
                slots: [1]Slot
                bytes := u64(sh.rows * sh.n) * 4
                testing.expect(t, RingInit(&d, &ring, slots[:], bytes))
                _, submitted := RingSubmit(&ring, g, y, bytes)
                testing.expect(t, submitted)
                slot, ready := RingPoll(&ring, true)
                testing.expect(t, ready)
                got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:len(want)]
                worst: f32
                for i in 0 ..< len(want) { worst = max(worst, abs(got[i] - want[i])) }
                testing.expectf(t, worst <= 2e-5 * max(f32(sh.n) / 256, 1) + 1e-4, "%v affine %v %d x %d: largest difference %g", mode, affine, sh.rows, sh.n, worst)
                RingRelease(&ring, slot)
                RingFinit(&ring)
                NormFinit(&nm)
                BufferFinit(&x); BufferFinit(&gamma); BufferFinit(&beta); BufferFinit(&y)
                delete(hx); delete(hg); delete(hb); delete(want)
            }
        }
    }
}

@(test)
test_device_batched_and_transposed_matmul_match_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: MatmulKernel
    testing.expect(t, MatmulKernelInit(&d, &k))
    defer MatmulKernelFinit(&k)
    Case :: struct { m, n, k: int, opts: MatmulOptions, bias: bool }
    cases := []Case{
        {m = 10, n = 20, k = 30, opts = {batch = 3}},
        {m = 70, n = 65, k = 17, opts = {trans_a = true}},
        {m = 70, n = 65, k = 17, opts = {trans_b = true}, bias = true},
        {m = 33, n = 100, k = 64, opts = {trans_a = true, trans_b = true}},
        {m = 64, n = 64, k = 64, opts = {batch = 8, trans_b = true, alpha = 0.125}},
        {m = 5, n = 9, k = 3, opts = {batch = 4, stride_a = 20, stride_b = 40, stride_c = 50, trans_a = true}, bias = true},
        {m = 128, n = 128, k = 32, opts = {batch = 2, trans_a = true, trans_b = true, alpha = 2}},
        {m = 128, n = 96, k = 1000, opts = {split_k = 4}, bias = true},
        {m = 7, n = 65, k = 333, opts = {split_k = 5, batch = 3, trans_b = true, alpha = 0.5}, bias = true},
        {m = 64, n = 64, k = 2048, opts = {split_k = 16, trans_a = true}},
        {m = 30, n = 20, k = 100, opts = {split_k = 64}},
    }
    for cs in cases {
        batch := max(cs.opts.batch, 1)
        sa, sb, sc := cs.opts.stride_a > 0 ? cs.opts.stride_a : cs.m * cs.k, cs.opts.stride_b > 0 ? cs.opts.stride_b : cs.k * cs.n, cs.opts.stride_c > 0 ? cs.opts.stride_c : cs.m * cs.n
        na, nb, nc := (batch - 1) * sa + cs.m * cs.k, (batch - 1) * sb + cs.k * cs.n, (batch - 1) * sc + cs.m * cs.n
        a, _ := BufferInit(&d, u64(na) * 4)
        b, _ := BufferInit(&d, u64(nb) * 4)
        bias, _ := BufferInit(&d, u64(cs.n) * 4)
        c, _ := BufferInit(&d, u64(nc) * 4)
        ha, hb, hbias := make([]f32, na), make([]f32, nb), make([]f32, cs.n)
        x: u32 = u32(cs.m * 31 + cs.n * 7 + cs.k) + 88172645
        next := proc(x: ^u32) -> f32 { x^ ~= x^ << 13; x^ ~= x^ >> 17; x^ ~= x^ << 5; return f32(x^ % 2001) / 1000 - 1 }
        for &v in ha { v = next(&x) }
        for &v in hb { v = next(&x) }
        for &v in hbias { v = next(&x) }
        BufferWriteSlice(&d, a, 0, ha)
        BufferWriteSlice(&d, b, 0, hb)
        BufferWriteSlice(&d, bias, 0, hbias)
        want := make([]f32, nc)
        MatmulCpu(ha, hb, hbias, want, cs.m, cs.n, cs.k, cs.bias, .None, cs.opts)
        mm: Matmul
        testing.expect(t, MatmulInit(&d, &mm, k, a, b, bias, c, cs.m, cs.n, cs.k, cs.bias, .None, cs.opts))
        steps: [2]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, MatmulAdd(&g, mm))
        ring: Ring
        slots: [1]Slot
        bytes := u64(nc) * 4
        testing.expect(t, RingInit(&d, &ring, slots[:], bytes))
        _, submitted := RingSubmit(&ring, g, c, bytes)
        testing.expect(t, submitted)
        slot, ready := RingPoll(&ring, true)
        testing.expect(t, ready)
        got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:nc]
        tolerance := 1e-5 * f32(cs.k) * max(cs.opts.alpha, 1)
        worst: f32
        // Only the floats a product writes count: the gaps between padded strides stay as they were (zero in the buffer, and in the reference).
        for z in 0 ..< batch {
            for i in 0 ..< cs.m * cs.n { worst = max(worst, abs(got[z * sc + i] - want[z * sc + i])) }
        }
        testing.expectf(t, worst <= tolerance, "%d x %d x %d %v: largest difference %g over %g", cs.m, cs.n, cs.k, cs.opts, worst, tolerance)
        RingRelease(&ring, slot)
        RingFinit(&ring)
        MatmulFinit(&mm)
        BufferFinit(&a); BufferFinit(&b); BufferFinit(&bias); BufferFinit(&c)
        delete(ha); delete(hb); delete(hbias); delete(want)
    }
}

@(test)
test_device_attention_matches_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: AttentionKernel
    testing.expect(t, AttentionKernelInit(&d, &k))
    defer AttentionKernelFinit(&k)
    Case :: struct { heads, tokens, dim: int }
    for cs in ([]Case{{1, 1, 1}, {2, 7, 5}, {4, 64, 32}, {3, 100, 64}, {8, 129, 16}, {2, 300, 48}}) {
      for causal in ([]bool{false, true}) {
        n := cs.heads * cs.tokens * cs.dim
        q, _ := BufferInit(&d, u64(n) * 4)
        kb, _ := BufferInit(&d, u64(n) * 4)
        v, _ := BufferInit(&d, u64(n) * 4)
        out, _ := BufferInit(&d, u64(n) * 4)
        hq, hk, hv := make([]f32, n), make([]f32, n), make([]f32, n)
        s: u32 = u32(cs.heads * 131 + cs.tokens * 7 + cs.dim) + 88172645
        next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
        for &e in hq { e = next(&s) * 2 }
        for &e in hk { e = next(&s) * 2 }
        for &e in hv { e = next(&s) }
        BufferWriteSlice(&d, q, 0, hq)
        BufferWriteSlice(&d, kb, 0, hk)
        BufferWriteSlice(&d, v, 0, hv)
        want := make([]f32, n)
        AttentionCpu(hq, hk, hv, want, cs.heads, cs.tokens, cs.dim, causal)
        at: Attention
        testing.expect(t, AttentionInit(&d, &at, k, q, kb, v, out, cs.heads, cs.tokens, cs.dim, causal))
        steps: [ATTENTION_STEPS]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, AttentionAdd(&g, at))
        ring: Ring
        slots: [1]Slot
        testing.expect(t, RingInit(&d, &ring, slots[:], u64(n) * 4))
        _, submitted := RingSubmit(&ring, g, out, u64(n) * 4)
        testing.expect(t, submitted)
        slot, ready := RingPoll(&ring, true)
        testing.expect(t, ready)
        got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:n]
        worst: f32
        for i in 0 ..< n { worst = max(worst, abs(got[i] - want[i])) }
        testing.expectf(t, worst <= 2e-4, "%d heads x %d tokens x %d causal %v: largest difference %g", cs.heads, cs.tokens, cs.dim, causal, worst)
        RingRelease(&ring, slot)
        RingFinit(&ring)
        AttentionFinit(&at)
        BufferFinit(&q); BufferFinit(&kb); BufferFinit(&v); BufferFinit(&out)
        delete(hq); delete(hk); delete(hv); delete(want)
      }
    }
}

// Cross attention (other key count than queries) and a key value cache: one graph replayed while the number of valid keys grows.
@(test)
test_device_attention_with_keys_and_a_cache :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: AttentionKernel
    testing.expect(t, AttentionKernelInit(&d, &k))
    defer AttentionKernelFinit(&k)
    Case :: struct { heads, tokens, keys, dim: int }
    for cs in ([]Case{{2, 3, 40, 16}, {1, 1, 64, 32}, {4, 1, 129, 8}, {2, 70, 9, 24}}) {
        nq, nk := cs.heads * cs.tokens * cs.dim, cs.heads * cs.keys * cs.dim
        q, _ := BufferInit(&d, u64(nq) * 4)
        kb, _ := BufferInit(&d, u64(nk) * 4)
        v, _ := BufferInit(&d, u64(nk) * 4)
        out, _ := BufferInit(&d, u64(nq) * 4)
        hq, hk, hv := make([]f32, nq), make([]f32, nk), make([]f32, nk)
        s: u32 = u32(cs.heads * 131 + cs.tokens * 7 + cs.keys * 3 + cs.dim) + 88172645
        next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
        for &e in hq { e = next(&s) * 2 }
        for &e in hk { e = next(&s) * 2 }
        for &e in hv { e = next(&s) }
        BufferWriteSlice(&d, q, 0, hq)
        BufferWriteSlice(&d, kb, 0, hk)
        BufferWriteSlice(&d, v, 0, hv)
        want := make([]f32, nq)
        at: Attention
        testing.expect(t, AttentionInit(&d, &at, k, q, kb, v, out, cs.heads, cs.tokens, cs.dim, false, cs.keys))
        steps: [ATTENTION_STEPS]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, AttentionAdd(&g, at))
        ring: Ring
        slots: [1]Slot
        testing.expect(t, RingInit(&d, &ring, slots[:], u64(nq) * 4))
        for visible in ([]int{0, 1, cs.keys / 2, cs.keys}) {
            AttentionSetKeys(&d, at, visible)
            AttentionCpu(hq, hk, hv, want, cs.heads, cs.tokens, cs.dim, false, cs.keys, visible)
            _, submitted := RingSubmit(&ring, g, out, u64(nq) * 4)
            testing.expect(t, submitted)
            slot, ready := RingPoll(&ring, true)
            testing.expect(t, ready)
            got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:nq]
            worst: f32
            for i in 0 ..< nq { worst = max(worst, abs(got[i] - want[i])) }
            testing.expectf(t, worst <= 2e-4, "%d heads x %d queries x %d keys x %d, %d visible: largest difference %g", cs.heads, cs.tokens, cs.keys, cs.dim, visible, worst)
            RingRelease(&ring, slot)
        }
        RingFinit(&ring)
        AttentionFinit(&at)
        BufferFinit(&q); BufferFinit(&kb); BufferFinit(&v); BufferFinit(&out)
        delete(hq); delete(hk); delete(hv); delete(want)
    }
}

@(test)
test_device_transformer_block_matches_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: TransformerKernel
    testing.expect(t, TransformerKernelInit(&d, &k))
    defer TransformerKernelFinit(&k)
    Case :: struct { heads, dim, ff, tokens: int }
    for cs in ([]Case{{1, 4, 8, 3}, {2, 16, 48, 17}, {4, 8, 64, 50}, {8, 8, 128, 70}, {3, 20, 100, 33}}) {
      for causal in ([]bool{false, true}) {
        model := cs.heads * cs.dim
        s: u32 = u32(cs.heads * 131 + cs.dim * 7 + cs.ff + cs.tokens) + 88172645
        next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
        make_w :: proc(d: ^Device, s: ^u32, next: proc(s: ^u32) -> f32, n: int, scale, offset: f32) -> ([]f32, Buffer) {
            h := make([]f32, n)
            for &e in h { e = next(s) * scale + offset }
            b, _ := BufferInit(d, u64(n) * 4)
            BufferWriteSlice(d, b, 0, h)
            return h, b
        }
        ws := 1 / math.sqrt(f32(model))
        host: TransformerHost
        w: TransformerWeights
        host.ln1_gamma, w.ln1_gamma = make_w(&d, &s, next, model, 0.2, 1)
        host.ln1_beta, w.ln1_beta = make_w(&d, &s, next, model, 0.1, 0)
        host.wq, w.wq = make_w(&d, &s, next, cs.heads * model * cs.dim, ws, 0)
        host.wk, w.wk = make_w(&d, &s, next, cs.heads * model * cs.dim, ws, 0)
        host.wv, w.wv = make_w(&d, &s, next, cs.heads * model * cs.dim, ws, 0)
        host.wo, w.wo = make_w(&d, &s, next, model * model, ws, 0)
        host.bo, w.bo = make_w(&d, &s, next, model, 0.1, 0)
        host.ln2_gamma, w.ln2_gamma = make_w(&d, &s, next, model, 0.2, 1)
        host.ln2_beta, w.ln2_beta = make_w(&d, &s, next, model, 0.1, 0)
        host.w1, w.w1 = make_w(&d, &s, next, model * cs.ff, ws, 0)
        host.b1, w.b1 = make_w(&d, &s, next, cs.ff, 0.1, 0)
        host.w2, w.w2 = make_w(&d, &s, next, cs.ff * model, 1 / math.sqrt(f32(cs.ff)), 0)
        host.b2, w.b2 = make_w(&d, &s, next, model, 0.1, 0)
        hx, x := make_w(&d, &s, next, cs.tokens * model, 1, 0.5)
        y, _ := BufferInit(&d, u64(cs.tokens * model) * 4)
        want := make([]f32, cs.tokens * model)
        TransformerCpu(host, hx, want, cs.heads, cs.dim, cs.ff, cs.tokens, causal)
        tf: Transformer
        testing.expect(t, TransformerInit(&d, &tf, k, w, x, y, cs.heads, cs.dim, cs.ff, cs.tokens, causal))
        steps: [TRANSFORMER_STEPS]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, TransformerAdd(&g, tf))
        ring: Ring
        slots: [1]Slot
        bytes := u64(cs.tokens * model) * 4
        testing.expect(t, RingInit(&d, &ring, slots[:], bytes))
        _, submitted := RingSubmit(&ring, g, y, bytes)
        testing.expect(t, submitted)
        slot, ready := RingPoll(&ring, true)
        testing.expect(t, ready)
        got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:len(want)]
        worst: f32
        for i in 0 ..< len(want) { worst = max(worst, abs(got[i] - want[i])) }
        testing.expectf(t, worst <= 1e-3, "%d heads x %d x ff %d x %d tokens causal %v: largest difference %g", cs.heads, cs.dim, cs.ff, cs.tokens, causal, worst)
        RingRelease(&ring, slot)
        RingFinit(&ring)
        TransformerFinit(&tf)
        for b in ([]^Buffer{&w.ln1_gamma, &w.ln1_beta, &w.wq, &w.wk, &w.wv, &w.wo, &w.bo, &w.ln2_gamma, &w.ln2_beta, &w.w1, &w.b1, &w.w2, &w.b2, &x, &y}) { BufferFinit(b) }
        for h in ([][]f32{host.ln1_gamma, host.ln1_beta, host.wq, host.wk, host.wv, host.wo, host.bo, host.ln2_gamma, host.ln2_beta, host.w1, host.b1, host.w2, host.b2, hx, want}) { delete(h) }
      }
    }
}

@(test)
test_device_decode_attention_matches_the_cpu_reference :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: DecodeAttentionKernel
    testing.expect(t, DecodeAttentionKernelInit(&d, &k))
    defer DecodeAttentionKernelFinit(&k)
    Case :: struct { heads, keys, dim: int }
    for cs in ([]Case{{1, 1, 4}, {2, 40, 16}, {4, 129, 8}, {12, 1000, 64}, {3, 300, 100}, {8, 64, 256}, {2, 2048, 1024}}) {
        nq, nk := cs.heads * cs.dim, cs.heads * cs.keys * cs.dim
        q, _ := BufferInit(&d, u64(nq) * 4)
        kb, _ := BufferInit(&d, u64(nk) * 4)
        v, _ := BufferInit(&d, u64(nk) * 4)
        out, _ := BufferInit(&d, u64(nq) * 4)
        hq, hk, hv := make([]f32, nq), make([]f32, nk), make([]f32, nk)
        s: u32 = u32(cs.heads * 131 + cs.keys * 3 + cs.dim) + 88172645
        next := proc(s: ^u32) -> f32 { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; return f32(s^ % 2001) / 1000 - 1 }
        for &e in hq { e = next(&s) * 2 }
        for &e in hk { e = next(&s) * 2 }
        for &e in hv { e = next(&s) }
        BufferWriteSlice(&d, q, 0, hq)
        BufferWriteSlice(&d, kb, 0, hk)
        BufferWriteSlice(&d, v, 0, hv)
        want := make([]f32, nq)
        da: DecodeAttention
        testing.expect(t, DecodeAttentionInit(&d, &da, k, q, kb, v, out, cs.heads, cs.keys, cs.dim))
        steps: [DECODE_ATTENTION_STEPS]Step
        g: Graph
        GraphInit(&g, steps[:])
        testing.expect(t, DecodeAttentionAdd(&g, da))
        ring: Ring
        slots: [1]Slot
        testing.expect(t, RingInit(&d, &ring, slots[:], u64(nq) * 4))
        for visible in ([]int{0, 1, cs.keys / 2, cs.keys}) {
            DecodeAttentionSetKeys(&d, da, visible)
            AttentionCpu(hq, hk, hv, want, cs.heads, 1, cs.dim, false, cs.keys, visible)
            _, submitted := RingSubmit(&ring, g, out, u64(nq) * 4)
            testing.expect(t, submitted)
            slot, ready := RingPoll(&ring, true)
            testing.expect(t, ready)
            got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:nq]
            worst: f32
            for i in 0 ..< nq { worst = max(worst, abs(got[i] - want[i])) }
            testing.expectf(t, worst <= 2e-4, "%d heads x %d keys x %d, %d visible: largest difference %g", cs.heads, cs.keys, cs.dim, visible, worst)
            RingRelease(&ring, slot)
        }
        RingFinit(&ring)
        DecodeAttentionFinit(&da)
        BufferFinit(&q); BufferFinit(&kb); BufferFinit(&v); BufferFinit(&out)
        delete(hq); delete(hk); delete(hv); delete(want)
    }
}

// A sequence one token at a time through a stack of blocks with caches equals the causal blocks over the whole sequence one after the other, row by row.
// With half weights the reference sees the weights rounded to halves.
@(test)
test_device_token_stack_matches_the_causal_transformer :: proc(t: ^testing.T) {
    d: Device
    if !TestBegin(&d) { return }
    defer TestEnd(t, &d)
    k: TokenKernel
    testing.expect(t, TokenKernelInit(&d, &k))
    defer TokenKernelFinit(&k)
    Case :: struct { heads, dim, ff, tokens, capacity, layers: int }
    fill := proc(s: ^u32, n: int, scale, offset: f32) -> []f32 {
        h := make([]f32, n)
        for &e in h { s^ ~= s^ << 13; s^ ~= s^ >> 17; s^ ~= s^ << 5; e = (f32(s^ % 2001) / 1000 - 1) * scale + offset }
        return h
    }
    up := proc(d: ^Device, h: []f32) -> Buffer {
        b, _ := BufferInit(d, u64(len(h)) * 4)
        BufferWriteSlice(d, b, 0, h)
        return b
    }
    pack := proc(d: ^Device, plain: []f32, n, kk: int, kind: TokenWeightKind, scales: ^Buffer) -> Buffer {
        src := plain
        if kind == .Int8 {
            // Bytes and a scale a column; `plain` is rounded to what the kernel sees.
            packed, hs := make([]f32, n * kk / 4), make([]f32, n)
            GemvPackInt8(plain, packed, hs, plain, n, kk)
            scales^, _ = BufferInit(d, u64(n) * 4)
            BufferWriteSlice(d, scales^, 0, hs)
            b, _ := BufferInit(d, u64(len(packed)) * 4)
            BufferWriteSlice(d, b, 0, packed)
            delete(packed); delete(hs)
            return b
        }
        if kind == .Half {
            packed := make([]f32, n * kk / 2)
            GemvPackWeights(plain, packed, n, kk)
            src = packed
        }
        b, _ := BufferInit(d, u64(len(src)) * 4)
        BufferWriteSlice(d, b, 0, src)
        if kind == .Half { delete(src) }
        return b
    }
    for cs in ([]Case{{2, 4, 16, 6, 8, 1}, {4, 16, 64, 20, 32, 1}, {3, 8, 48, 33, 40, 1}, {2, 8, 32, 12, 16, 3}, {4, 16, 64, 10, 16, 4}}) {
      for kind in ([]TokenWeightKind{.F32, .Half, .Int8}) {
        half := kind == .Half
        model := cs.heads * cs.dim
        s: u32 = u32(model * 17 + cs.ff + cs.tokens + cs.layers) + 88172645
        hosts := make([]TransformerHost, cs.layers)
        weights := make([]TokenWeights, cs.layers)
        for l in 0 ..< cs.layers {
            hosts[l] = TransformerHost{
                ln1_gamma = fill(&s, model, 0.2, 1), ln1_beta = fill(&s, model, 0.1, 0),
                wq = fill(&s, cs.heads * model * cs.dim, 2 / f32(model), 0), wk = fill(&s, cs.heads * model * cs.dim, 2 / f32(model), 0), wv = fill(&s, cs.heads * model * cs.dim, 2 / f32(model), 0),
                wo = fill(&s, model * model, 2 / f32(model), 0), bo = fill(&s, model, 0.1, 0),
                ln2_gamma = fill(&s, model, 0.2, 1), ln2_beta = fill(&s, model, 0.1, 0),
                w1 = fill(&s, model * cs.ff, 2 / f32(model), 0), b1 = fill(&s, cs.ff, 0.1, 0),
                w2 = fill(&s, cs.ff * model, 2 / f32(cs.ff), 0), b2 = fill(&s, model, 0.1, 0),
            }
            h := hosts[l]
            if half {
                for m in ([][]f32{h.wq, h.wk, h.wv, h.wo, h.w1, h.w2}) { for &e in m { e = f32(f16(e)) } }
            }
            wqkv := make([]f32, model * 3 * model)
            TokenPackWeights(h.wq, h.wk, h.wv, wqkv, cs.heads, cs.dim)
            sq, so, s1, s2: Buffer
            weights[l] = TokenWeights{
                ln1_gamma = up(&d, h.ln1_gamma), ln1_beta = up(&d, h.ln1_beta), wqkv = pack(&d, wqkv, 3 * model, model, kind, &sq), wo = pack(&d, h.wo, model, model, kind, &so), bo = up(&d, h.bo),
                ln2_gamma = up(&d, h.ln2_gamma), ln2_beta = up(&d, h.ln2_beta), w1 = pack(&d, h.w1, cs.ff, model, kind, &s1), b1 = up(&d, h.b1), w2 = pack(&d, h.w2, model, cs.ff, kind, &s2), b2 = up(&d, h.b2),
                scale_qkv = sq, scale_o = so, scale_1 = s1, scale_2 = s2,
            }
            if kind == .Int8 {
                // wqkv was rounded in place: the reference takes the rounded values back into the per head layout.
                for hd in 0 ..< cs.heads { for i in 0 ..< model { for e in 0 ..< cs.dim {
                    at := hd * model * cs.dim + i * cs.dim + e
                    col := hd * cs.dim + e
                    h.wq[at] = wqkv[i * 3 * model + col]
                    h.wk[at] = wqkv[i * 3 * model + model + col]
                    h.wv[at] = wqkv[i * 3 * model + 2 * model + col]
                } } }
            }
            delete(wqkv)
        }
        xs := fill(&s, cs.tokens * model, 2, 0.5)
        want := make([]f32, cs.tokens * model)
        cur := make([]f32, cs.tokens * model)
        copy(cur, xs)
        for l in 0 ..< cs.layers {
            TransformerCpu(hosts[l], cur, want, cs.heads, cs.dim, cs.ff, cs.tokens, true)
            copy(cur, want)
        }
        x, _ := BufferInit(&d, u64(model) * 4)
        y, _ := BufferInit(&d, u64(model) * 4)
        blocks := make([]TokenBlock, cs.layers)
        mids := make([]Buffer, cs.layers - 1)
        ts: TokenStack
        testing.expect(t, TokenStackInit(&d, &ts, k, weights, blocks, mids, x, y, cs.heads, cs.dim, cs.ff, cs.capacity, kind))
        steps := make([]Step, cs.layers * TOKEN_STEPS)
        g: Graph
        GraphInit(&g, steps)
        testing.expect(t, TokenStackAdd(&g, ts))
        ring: Ring
        slots: [1]Slot
        testing.expect(t, RingInit(&d, &ring, slots[:], u64(model) * 4))
        worst: f32
        for pos in 0 ..< cs.tokens {
            BufferWriteSlice(&d, x, 0, xs[pos * model:(pos + 1) * model])
            TokenStackSetPosition(&d, ts, pos)
            _, submitted := RingSubmit(&ring, g, y, u64(model) * 4)
            testing.expect(t, submitted)
            slot, ready := RingPoll(&ring, true)
            testing.expect(t, ready)
            got := (cast([^]f32)raw_data(RingData(&ring, slot)))[:model]
            for i in 0 ..< model { worst = max(worst, abs(got[i] - want[pos * model + i])) }
            RingRelease(&ring, slot)
        }
        testing.expectf(t, worst <= 2e-3, "%d heads x %d, ff %d, %d tokens, %d layers, %v: largest difference %g", cs.heads, cs.dim, cs.ff, cs.tokens, cs.layers, kind, worst)
        RingFinit(&ring)
        TokenStackFinit(&ts)
        BufferFinit(&x); BufferFinit(&y)
        for &w in weights {
            for b in ([]^Buffer{&w.ln1_gamma, &w.ln1_beta, &w.wqkv, &w.wo, &w.bo, &w.ln2_gamma, &w.ln2_beta, &w.w1, &w.b1, &w.w2, &w.b2, &w.scale_qkv, &w.scale_o, &w.scale_1, &w.scale_2}) { BufferFinit(b) }
        }
        for h in hosts { for m in ([][]f32{h.ln1_gamma, h.ln1_beta, h.wq, h.wk, h.wv, h.wo, h.bo, h.ln2_gamma, h.ln2_beta, h.w1, h.b1, h.w2, h.b2}) { delete(m) } }
        delete(hosts); delete(weights); delete(blocks); delete(mids); delete(steps); delete(xs); delete(want); delete(cur)
      }
    }
}
