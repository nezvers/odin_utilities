#+build !js
package compute

// y[m x n] = act(x[m x k] * W[k x n] + bias[n]) for a few rows (m of 1 to 8: one sample, or a small batch, through a layer). With so few rows
// every weight is read once and used m times, so the work is bandwidth bound, and the 64 x 64 tile kernel of `matmul.odin` (16 workgroups for a
// 1024 wide layer, 26 GB/s) leaves the memory system idle. Here a workgroup is 32 columns by 8 slices of k, so a row of the weights is read
// coalesced by 32 neighbours, k is also cut into chunks over the grid's second axis (enough workgroups to fill the GPU), and a second dispatch
// adds the chunks and applies the bias and the activation. The weights are the same row major k x n matrix `Matmul` takes as B.

GEMV_ROWS_MAX :: 8
GEMV_TARGET_WORKGROUPS :: 256

GemvKernel :: struct {
    partial: Kernel, // x (read), w (read), partial (read_write), params (read)
    reduce:  Kernel, // partial (read), bias (read), y (read_write), params (read)
}

GemvKernelInit :: proc(d: ^Device, k: ^GemvKernel) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= 8192, "the adapter is too small for the GEMV")
    if !KernelInit(d, &k.partial, GEMV_WGSL, "partial_main", {.Read, .Read, .Read_Write, .Read}) { return false }
    if !KernelInit(d, &k.reduce, GEMV_WGSL, "reduce_main", {.Read, .Read, .Read_Write, .Read}) { GemvKernelFinit(k); return false }
    return true
}

GemvKernelFinit :: proc(k: ^GemvKernel) {
    KernelFinit(&k.partial)
    KernelFinit(&k.reduce)
}

Gemv :: struct {
    params:  Buffer,
    partial: Buffer, // chunks * m * n floats
    steps:   [2]Step,
}

// `bias` is read only with `use_bias` (pass `x` otherwise). `y` is a buffer of its own.
GemvInit :: proc(d: ^Device, gv: ^Gemv, k: GemvKernel, x, w, bias, y: Buffer, m, n, kk: int, use_bias: bool = false, act: Activation = .None) -> bool {
    assert(m >= 1 && m <= GEMV_ROWS_MAX && n > 0 && kk > 0)
    assert(x.size >= u64(m * kk) * 4 && w.size >= u64(kk * n) * 4 && y.size >= u64(m * n) * 4 && (!use_bias || bias.size >= u64(n) * 4))
    columns := (n + 31) / 32
    want := clamp((GEMV_TARGET_WORKGROUPS + columns - 1) / columns, 1, max((kk + 63) / 64, 1))
    chunk := (kk + want - 1) / want
    chunks := (kk + chunk - 1) / chunk
    assert(u32(columns) <= d.caps.max_workgroups && u32(chunks) <= d.caps.max_workgroups)
    gv^ = {}
    ok: bool
    gv.params, ok = BufferInit(d, 32)
    if !ok { return false }
    gv.partial, ok = BufferInit(d, u64(chunks * m * n) * 4)
    if !ok { GemvFinit(gv); return false }
    words := [8]u32{u32(m), u32(n), u32(kk), use_bias ? 1 : 0, u32(act), u32(chunk), u32(chunks), 0}
    BufferWriteSlice(d, gv.params, 0, words[:])
    if !StepInit(d, &gv.steps[0], k.partial, {x, w, gv.partial, gv.params}, u32(columns), u32(chunks)) { GemvFinit(gv); return false }
    if !StepInit(d, &gv.steps[1], k.reduce, {gv.partial, bias, y, gv.params}, u32((m * n + 63) / 64)) { GemvFinit(gv); return false }
    return true
}

GemvFinit :: proc(gv: ^Gemv) {
    StepFinit(&gv.steps[0])
    StepFinit(&gv.steps[1])
    BufferFinit(&gv.params)
    BufferFinit(&gv.partial)
    gv^ = {}
}

GemvAdd :: proc(g: ^Graph, gv: Gemv) -> bool {
    return GraphAdd(g, gv.steps[0]) && GraphAdd(g, gv.steps[1])
}

@(private)
GEMV_WGSL :: ACTIVATION_WGSL + `
struct Params { m: u32, n: u32, k: u32, use_bias: u32, act: u32, chunk: u32, chunks: u32 }
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read_write> c: array<f32>;
@group(0) @binding(3) var<storage, read> p: Params;
// [half][slice][column]: the partial sums of rows 0 to 3 and 4 to 7.
var<workgroup> red: array<vec4<f32>, 512>;
fn xrow(r: u32, kk: u32) -> f32 { return a[min(r, p.m - 1u) * p.k + kk]; }
@compute @workgroup_size(32, 8)
fn partial_main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let col = wid.x * 32u + lid.x;
    let begin = wid.y * p.chunk;
    let end = min(begin + p.chunk, p.k);
    var a0 = vec4<f32>(0.0);
    var a1 = vec4<f32>(0.0);
    if (col < p.n) {
        for (var kk = begin + lid.y; kk < end; kk += 8u) {
            let wv = b[kk * p.n + col];
            a0 += vec4<f32>(xrow(0u, kk), xrow(1u, kk), xrow(2u, kk), xrow(3u, kk)) * wv;
            if (p.m > 4u) { a1 += vec4<f32>(xrow(4u, kk), xrow(5u, kk), xrow(6u, kk), xrow(7u, kk)) * wv; }
        }
    }
    red[lid.y * 32u + lid.x] = a0;
    red[(8u + lid.y) * 32u + lid.x] = a1;
    workgroupBarrier();
    if (lid.y == 0u && col < p.n) {
        var s0 = vec4<f32>(0.0);
        var s1 = vec4<f32>(0.0);
        for (var t = 0u; t < 8u; t++) {
            s0 += red[t * 32u + lid.x];
            s1 += red[(8u + t) * 32u + lid.x];
        }
        for (var r = 0u; r < p.m; r++) {
            c[(wid.y * p.m + r) * p.n + col] = select(s0[r], s1[r - 4u], r >= 4u);
        }
    }
}
// Here a is the partial sums, b the bias, c the result.
@compute @workgroup_size(64)
fn reduce_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i >= p.m * p.n) { return; }
    let r = i / p.n;
    let col = i % p.n;
    var v = 0.0;
    for (var kc = 0u; kc < p.chunks; kc++) { v += a[(kc * p.m + r) * p.n + col]; }
    if (p.use_bias != 0u) { v += b[col]; }
    c[i] = activate(v, p.act);
}
`
