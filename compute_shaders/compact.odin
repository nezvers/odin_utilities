#+build !js
package compute

// Stream compaction: the elements of `values` whose flag is not zero, in their order, packed at the start of `out`; the count stays on the GPU in
// `count` (one u32) and `args` holds the workgroup counts of the consumer (`COMPACT_ROW` groups along x, so 2^25 elements stay under the limit per dimension: the consumer's element index is `(workgroup_id.y * 4096 + workgroup_id.x) * group + local_id.x`, and it compares it with `count`), so the next step is a
// `StepInitIndirect` over exactly the kept elements and nothing goes back to the host. Steps: the flags as 0 and 1 (skipped when the caller's
// flags are exactly 0 and 1: `binary`), the scan of them (`Scan`), one scatter that also writes the count and the counts of the dispatch.
// The elements are u32 (floats and other four byte payloads travel as bits). `out` holds n words: the words past the count are not written.

COMPACT_GROUP :: 256
COMPACT_ROW :: 4096 // workgroups along x: the grid is 2D so 2^25 elements stay under the 65 535 per dimension

CompactKernel :: struct {
    normalize: Kernel, // flags (read), ones (read_write), params (read)
    scatter:   Kernel, // flags, values, positions (read), out, count, args (read_write), params (read)
}

CompactKernelInit :: proc(d: ^Device, k: ^CompactKernel) -> bool {
    ok := KernelInit(d, &k.normalize, COMPACT_NORMALIZE_WGSL, "main", {.Read, .Read_Write, .Read})
    ok &&= KernelInit(d, &k.scatter, COMPACT_SCATTER_WGSL, "main", {.Read, .Read, .Read, .Read_Write, .Read_Write, .Read_Write, .Read})
    if !ok { CompactKernelFinit(k) }
    return ok
}

CompactKernelFinit :: proc(k: ^CompactKernel) {
    KernelFinit(&k.normalize)
    KernelFinit(&k.scatter)
}

Compact :: struct {
    ones:      Buffer, // the flags as 0 and 1 (the caller's own when `binary`)
    positions: Buffer,
    params:    Buffer,
    scan:      Scan,
    normalize: Step,
    scatter:   Step,
    binary:    bool,
}

// `flags` and `values` hold n words each, `out` n words, `count` at least 4 bytes, `args` at least 12 bytes at `args_offset` (a multiple of 4).
// `group` is the workgroup size of the kernel that will consume the kept elements. `binary`: every flag is 0 or 1 (saves a step).
// All of them are buffers of their own, none may be the same as another.
CompactInit :: proc(d: ^Device, c: ^Compact, k: CompactKernel, p: Primitives, flags, values, out, count, args: Buffer, n: int, group: int, binary := false, args_offset: u64 = 0) -> bool {
    assert(n > 0 && n <= PRIMITIVE_N_MAX, "too many elements")
    assert(u64(n) * 4 <= flags.size && u64(n) * 4 <= values.size && u64(n) * 4 <= out.size && count.size >= 4)
    assert(group > 0 && args_offset % 4 == 0 && args_offset + 12 <= args.size)
    c^ = {}
    c.binary = binary
    ok: bool
    c.positions, ok = BufferInit(d, u64(n) * 4)
    if !ok { return false }
    c.ones = flags
    if !binary {
        c.ones, ok = BufferInit(d, u64(n) * 4)
        if !ok { CompactFinit(c); return false }
    }
    c.params, ok = BufferInit(d, 16)
    if !ok { CompactFinit(c); return false }
    words := [4]u32{u32(n), u32(group), u32(args_offset / 4), 0}
    BufferWriteSlice(d, c.params, 0, words[:])
    groups := (n + COMPACT_GROUP - 1) / COMPACT_GROUP
    gx, gy := u32(min(groups, COMPACT_ROW)), u32((groups + COMPACT_ROW - 1) / COMPACT_ROW)
    if !binary && !StepInit(d, &c.normalize, k.normalize, {flags, c.ones, c.params}, gx, gy) { CompactFinit(c); return false }
    if !ScanInit(d, &c.scan, p, c.ones, c.positions, n) { CompactFinit(c); return false }
    if !StepInit(d, &c.scatter, k.scatter, {flags, values, c.positions, out, count, args, c.params}, gx, gy) { CompactFinit(c); return false }
    return true
}

CompactFinit :: proc(c: ^Compact) {
    StepFinit(&c.normalize)
    StepFinit(&c.scatter)
    ScanFinit(&c.scan)
    if !c.binary { BufferFinit(&c.ones) }
    BufferFinit(&c.positions)
    BufferFinit(&c.params)
    c^ = {}
}

// The most steps `CompactAdd` appends: size the graph with it.
COMPACT_STEPS_MAX :: 2 + 2 * LEVELS_MAX

CompactAdd :: proc(g: ^Graph, c: Compact) -> bool {
    if !c.binary && !GraphAdd(g, c.normalize) { return false }
    return ScanAdd(g, c.scan) && GraphAdd(g, c.scatter)
}

// The reference: returns the kept values in order.
CompactCpu :: proc(flags, values: []u32, out: []u32) -> int {
    kept := 0
    for f, i in flags {
        if f != 0 {
            out[kept] = values[i]
            kept += 1
        }
    }
    return kept
}

@(private)
COMPACT_NORMALIZE_WGSL :: `
struct Params { n: u32, group: u32, args_word: u32, pad: u32 }
@group(0) @binding(0) var<storage, read> flags: array<u32>;
@group(0) @binding(1) var<storage, read_write> ones: array<u32>;
@group(0) @binding(2) var<storage, read> p: Params;
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let i = (wid.y * 4096u + wid.x) * 256u + lid.x;
    if (i < p.n) { ones[i] = select(0u, 1u, flags[i] != 0u); }
}
`

@(private)
COMPACT_SCATTER_WGSL :: `
struct Params { n: u32, group: u32, args_word: u32, pad: u32 }
@group(0) @binding(0) var<storage, read> flags: array<u32>;
@group(0) @binding(1) var<storage, read> values: array<u32>;
@group(0) @binding(2) var<storage, read> positions: array<u32>;
@group(0) @binding(3) var<storage, read_write> out: array<u32>;
@group(0) @binding(4) var<storage, read_write> count: array<u32>;
@group(0) @binding(5) var<storage, read_write> args: array<u32>;
@group(0) @binding(6) var<storage, read> p: Params;
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let i = (wid.y * 4096u + wid.x) * 256u + lid.x;
    if (i >= p.n) { return; }
    let keep = flags[i] != 0u;
    if (keep) { out[positions[i]] = values[i]; }
    if (i == p.n - 1u) {
        let c = positions[i] + select(0u, 1u, keep);
        count[0] = c;
        let groups = (c + p.group - 1u) / p.group;
        args[p.args_word] = min(groups, 4096u);
        args[p.args_word + 1u] = (groups + 4095u) / 4096u;
        args[p.args_word + 2u] = 1u;
    }
}
`
