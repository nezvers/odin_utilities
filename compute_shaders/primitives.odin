#+build !js
package compute

// The kernels of the data parallel primitives (u32, sum), made once per device. They need 256 invocations and 2 KB of workgroup memory
// (`PrimitivesInit` asserts it) and no subgroups: every adapter runs them. A block is 512 elements, one workgroup; bigger inputs
// are reduced in levels, each level's block sums the input of the next (reduce then scan, as vello does).

BLOCK :: 512
LEVELS_MAX :: 4
PRIMITIVE_N_MAX :: 1 << 25 // the blocks of the first level stay under the 65 535 workgroups per dimension (65 535 * 512 = 33.5 M)

Primitives :: struct {
    reduce:  Kernel, // input (read), sums (read_write), params (read)
    scan:    Kernel, // input (read), output (read_write), sums (read_write), params (read)
    offsets: Kernel, // output (read_write), offsets (read), params (read)
}

PrimitivesInit :: proc(d: ^Device, p: ^Primitives) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= BLOCK * 4, "the adapter is too small for the primitives")
    ok := KernelInit(d, &p.reduce, REDUCE_WGSL, "main", {.Read, .Read_Write, .Read})
    ok &&= KernelInit(d, &p.scan, SCAN_WGSL, "main", {.Read, .Read_Write, .Read_Write, .Read})
    ok &&= KernelInit(d, &p.offsets, OFFSETS_WGSL, "main", {.Read_Write, .Read, .Read})
    if !ok { PrimitivesFinit(p) }
    return ok
}

PrimitivesFinit :: proc(p: ^Primitives) {
    KernelFinit(&p.reduce)
    KernelFinit(&p.scan)
    KernelFinit(&p.offsets)
}

// Element counts of the levels for `n` elements: counts[0] = n, counts[l + 1] = blocks of counts[l]; `levels` is the number of
// levels that have more than one block plus the top one (the last count is at most BLOCK).
@(private)
levelCounts :: proc(n: int) -> (counts: [LEVELS_MAX + 1]int, levels: int) {
    assert(n > 0 && n <= 65535 * BLOCK, "too many elements for one dispatch dimension")
    counts[0] = n
    for counts[levels] > BLOCK {
        counts[levels + 1] = (counts[levels] + BLOCK - 1) / BLOCK
        levels += 1
    }
    counts[levels + 1] = 1
    return counts, levels + 1
}

// A one word storage buffer holding `n`, for the kernels' bounds.
@(private)
paramsMake :: proc(d: ^Device, n: int) -> (b: Buffer, ok: bool) {
    b, ok = BufferInit(d, 16)
    if ok {
        words: [4]u32 = {u32(n), 0, 0, 0}
        BufferWriteSlice(d, b, 0, words[:])
    }
    return
}

@(private)
REDUCE_WGSL :: `
struct Params { n: u32 }
@group(0) @binding(0) var<storage, read> input: array<u32>;
@group(0) @binding(1) var<storage, read_write> sums: array<u32>;
@group(0) @binding(2) var<storage, read> p: Params;
var<workgroup> tmp: array<u32, 256>;
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let t = lid.x;
    let i0 = wid.x * 512u + t;
    let i1 = i0 + 256u;
    tmp[t] = select(0u, input[i0], i0 < p.n) + select(0u, input[i1], i1 < p.n);
    for (var s = 128u; s > 0u; s = s >> 1u) {
        workgroupBarrier();
        if (t < s) { tmp[t] += tmp[t + s]; }
    }
    if (t == 0u) { sums[wid.x] = tmp[0]; }
}
`

@(private)
SCAN_WGSL :: `
struct Params { n: u32 }
@group(0) @binding(0) var<storage, read> input: array<u32>;
@group(0) @binding(1) var<storage, read_write> output: array<u32>;
@group(0) @binding(2) var<storage, read_write> sums: array<u32>;
@group(0) @binding(3) var<storage, read> p: Params;
var<workgroup> tmp: array<u32, 512>;
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let t = lid.x;
    let i0 = wid.x * 512u + 2u * t;
    let i1 = i0 + 1u;
    tmp[2u * t] = select(0u, input[i0], i0 < p.n);
    tmp[2u * t + 1u] = select(0u, input[i1], i1 < p.n);
    var offset = 1u;
    for (var d = 256u; d > 0u; d = d >> 1u) {
        workgroupBarrier();
        if (t < d) {
            let ai = offset * (2u * t + 1u) - 1u;
            let bi = offset * (2u * t + 2u) - 1u;
            tmp[bi] += tmp[ai];
        }
        offset = offset << 1u;
    }
    if (t == 0u) { sums[wid.x] = tmp[511]; tmp[511] = 0u; }
    for (var d = 1u; d < 512u; d = d << 1u) {
        offset = offset >> 1u;
        workgroupBarrier();
        if (t < d) {
            let ai = offset * (2u * t + 1u) - 1u;
            let bi = offset * (2u * t + 2u) - 1u;
            let x = tmp[ai];
            tmp[ai] = tmp[bi];
            tmp[bi] += x;
        }
    }
    workgroupBarrier();
    if (i0 < p.n) { output[i0] = tmp[2u * t]; }
    if (i1 < p.n) { output[i1] = tmp[2u * t + 1u]; }
}
`

@(private)
OFFSETS_WGSL :: `
struct Params { n: u32 }
@group(0) @binding(0) var<storage, read_write> output: array<u32>;
@group(0) @binding(1) var<storage, read> offsets: array<u32>;
@group(0) @binding(2) var<storage, read> p: Params;
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let off = offsets[wid.x];
    let i0 = wid.x * 512u + lid.x;
    let i1 = i0 + 256u;
    if (i0 < p.n) { output[i0] += off; }
    if (i1 < p.n) { output[i1] += off; }
}
`
