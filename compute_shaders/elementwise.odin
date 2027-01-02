#+build !js
package compute

// The two small passes a transformer block needs between its matrix products: `y = a + b` (the residual connection) and the merge of the heads,
// [heads][tokens][dim] into [tokens][heads * dim] (what the output projection reads). Both read every float once and write it once, so they are
// bandwidth bound and a graph step each is all they need.

ElementwiseKernel :: struct {
    add:   Kernel, // a (read), b (read), y (read_write), params (read)
    merge: Kernel,
}

ElementwiseKernelInit :: proc(d: ^Device, k: ^ElementwiseKernel) -> bool {
    if !KernelInit(d, &k.add, ELEMENTWISE_WGSL, "add_main", {.Read, .Read, .Read_Write, .Read}) { return false }
    if !KernelInit(d, &k.merge, ELEMENTWISE_WGSL, "merge_main", {.Read, .Read, .Read_Write, .Read}) { ElementwiseKernelFinit(k); return false }
    return true
}

ElementwiseKernelFinit :: proc(k: ^ElementwiseKernel) {
    KernelFinit(&k.add)
    KernelFinit(&k.merge)
}

Elementwise :: struct {
    params: Buffer,
    step:   Step,
}

// y[i] = a[i] + b[i] for n floats. `y` is a buffer of its own.
AddInit :: proc(d: ^Device, e: ^Elementwise, k: ElementwiseKernel, a, b, y: Buffer, n: int) -> bool {
    assert(n > 0 && a.size >= u64(n) * 4 && b.size >= u64(n) * 4 && y.size >= u64(n) * 4)
    return elementwiseInit(d, e, k.add, a, b, y, {u32(n), 0, 0, 0}, u32((n + 255) / 256))
}

// y[t][h * dim + e] = a[h][t][e]. `b` is not read (pass `a`).
MergeHeadsInit :: proc(d: ^Device, e: ^Elementwise, k: ElementwiseKernel, a, y: Buffer, heads, tokens, dim: int) -> bool {
    n := heads * tokens * dim
    assert(n > 0 && a.size >= u64(n) * 4 && y.size >= u64(n) * 4)
    return elementwiseInit(d, e, k.merge, a, a, y, {u32(n), u32(heads), u32(tokens), u32(dim)}, u32((n + 255) / 256))
}

@(private)
elementwiseInit :: proc(d: ^Device, e: ^Elementwise, k: Kernel, a, b, y: Buffer, words: [4]u32, groups: u32) -> bool {
    assert(groups <= d.caps.max_workgroups)
    e^ = {}
    ok: bool
    e.params, ok = BufferInit(d, 16)
    if !ok { return false }
    w := words
    BufferWriteSlice(d, e.params, 0, w[:])
    if !StepInit(d, &e.step, k, {a, b, y, e.params}, groups) { ElementwiseFinit(e); return false }
    return true
}

ElementwiseFinit :: proc(e: ^Elementwise) {
    StepFinit(&e.step)
    BufferFinit(&e.params)
    e^ = {}
}

ElementwiseAdd :: proc(g: ^Graph, e: Elementwise) -> bool {
    return GraphAdd(g, e.step)
}

@(private)
ELEMENTWISE_WGSL :: `
struct Params { n: u32, heads: u32, tokens: u32, dim: u32 }
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read_write> y: array<f32>;
@group(0) @binding(3) var<storage, read> p: Params;
@compute @workgroup_size(256)
fn add_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i < p.n) { y[i] = a[i] + b[i]; }
}
@compute @workgroup_size(256)
fn merge_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i >= p.n) { return; }
    // i runs along the output row [tokens][heads * dim], so the writes are coalesced and the reads are runs of dim floats.
    let width = p.heads * p.dim;
    let t = i / width;
    let c = i % width;
    let h = c / p.dim;
    let e = c % p.dim;
    y[i] = a[(h * p.tokens + t) * p.dim + e];
}
`
