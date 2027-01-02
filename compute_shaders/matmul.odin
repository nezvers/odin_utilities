#+build !js
package compute

// Matrix multiply, the workhorse of neural networks: C[m x n] = act(A[m x k] * B[k x n] + bias[n]), row major f32, one dispatch. Tiles of 64 x 64
// outputs per workgroup of 256 threads, each thread holds a 4 x 4 block of them in registers and walks k in steps of 16 through workgroup memory,
// so every value read from global memory is used 64 times. The bias and the activation are fused into the store (one less pass over C, which
// is what a layer does next anyway). Any m, n, k: the edges of the tiles read zeros and are not stored.

import "core:math"

MATMUL_TILE :: 64

Activation :: enum u32 {
    None,
    Relu,
    Gelu, // the tanh form
    Tanh,
}

MatmulKernel :: struct {
    kernel: Kernel, // a (read), b (read), bias (read), c (read_write), params (read)
    reduce: Kernel, // the partial sums of a split k product (read), bias (read), c (read_write), params (read)
}

MatmulKernelInit :: proc(d: ^Device, k: ^MatmulKernel) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= 8192, "the adapter is too small for the matrix multiply")
    if !KernelInit(d, &k.kernel, MATMUL_WGSL, "main", {.Read, .Read, .Read, .Read_Write, .Read}) { return false }
    if !KernelInit(d, &k.reduce, MATMUL_REDUCE_WGSL, "reduce_main", {.Read, .Read, .Read_Write, .Read}) { KernelFinit(&k.kernel); return false }
    return true
}

MatmulKernelFinit :: proc(k: ^MatmulKernel) {
    KernelFinit(&k.kernel)
    KernelFinit(&k.reduce)
}

Matmul :: struct {
    params:  Buffer,
    partial: Buffer, // split k: the partial products, [batch][split][m][n]
    step:    Step,
    reduce:  Step, // split k: the sum of the partial products with the bias and the activation
    split:   int,
}

// How many pieces to cut k into so that the grid fills the GPU (0: no split). A product of few tiles (a 128 x 768 matrix is 24 of 64 x 64) leaves most
// compute units idle; each piece takes at least 128 of k, and a second small step adds the pieces. The caller's graph needs `MatmulSteps` steps.
MATMUL_TILES_TARGET :: 80

MatmulSplitFor :: proc(m, n, kk: int, batch: int = 1) -> int {
    tiles := (m + MATMUL_TILE - 1) / MATMUL_TILE * ((n + MATMUL_TILE - 1) / MATMUL_TILE) * max(batch, 1)
    if tiles >= MATMUL_TILES_TARGET { return 0 }
    split := min((MATMUL_TILES_TARGET + tiles - 1) / tiles, kk / 128)
    return split >= 2 ? split : 0
}

MatmulSteps :: proc(mm: Matmul) -> int {
    return mm.split > 1 ? 2 : 1
}

// Batched and transposed products (attention: one Q x K^T per head, weights stored n x k): `batch` products in one dispatch, the batch index the
// grid's z axis. A is m x k, or k x m stored when `trans_a`; B is k x n, or n x k stored when `trans_b`; a stride is the distance in floats between
// the matrices of two batch entries (0: the matrices follow each other). The bias is one row for every entry. `alpha` multiplies the product before
// the bias (the 1 / sqrt(d) of attention).
MatmulOptions :: struct {
    batch:    int,
    trans_a:  bool,
    trans_b:  bool,
    stride_a: int,
    stride_b: int,
    stride_c: int,
    alpha:    f32, // 0 means 1
    // Causal attention (m == n): `skip_upper_c` leaves the tiles of C that lie wholly above the diagonal unwritten (their values are never read: a
    // causal softmax ignores them), `lower_a` says A is zero above the diagonal, so the k loop of a row tile stops at the diagonal.
    skip_upper_c: bool,
    lower_a:      bool,
    // Every entry of the batch uses the same A (or B): one activation times the weights of each head.
    share_a: bool,
    share_b: bool,
    // Cut k into this many pieces computed by different workgroups (`MatmulSplitFor` suggests one): a second step sums them. Not with the causal flags.
    split_k: int,
}

// `bias` holds n floats; without `use_bias` it is not read and any buffer of the kernel's read kind will do (pass `a`). `c` must be a buffer of
// its own: a dispatch never reads and writes one buffer.
MatmulInit :: proc(d: ^Device, mm: ^Matmul, k: MatmulKernel, a, b, bias, c: Buffer, m, n, kk: int, use_bias: bool = false, act: Activation = .None, opts: MatmulOptions = {}) -> bool {
    assert(m > 0 && n > 0 && kk > 0)
    batch := max(opts.batch, 1)
    sa, sb, sc := opts.stride_a > 0 ? opts.stride_a : m * kk, opts.stride_b > 0 ? opts.stride_b : kk * n, opts.stride_c > 0 ? opts.stride_c : m * n
    if opts.share_a { sa = 0 }
    if opts.share_b { sb = 0 }
    assert(a.size >= u64((batch - 1) * sa + m * kk) * 4 && b.size >= u64((batch - 1) * sb + kk * n) * 4 && c.size >= u64((batch - 1) * sc + m * n) * 4 && (!use_bias || bias.size >= u64(n) * 4))
    assert(u32(batch) <= d.caps.max_workgroups, "the batch is over the dispatch limit")
    tiles_x, tiles_y := (n + MATMUL_TILE - 1) / MATMUL_TILE, (m + MATMUL_TILE - 1) / MATMUL_TILE
    assert(u32(tiles_x) <= d.caps.max_workgroups && u32(tiles_y) <= d.caps.max_workgroups, "the matrix is over the dispatch limit")
    mm^ = {}
    ok: bool
    mm.params, ok = BufferInit(d, 64)
    if !ok { return false }
    kchunk, split := kk, 1
    if opts.split_k > 1 {
        assert(!opts.skip_upper_c && !opts.lower_a, "a split k product cannot also skip tiles")
        kchunk = (kk + opts.split_k - 1) / opts.split_k
        kchunk = (kchunk + 15) / 16 * 16
        split = (kk + kchunk - 1) / kchunk
    }
    if split > 1 {
        assert(u32(batch * split) <= d.caps.max_workgroups, "the batch times the split is over the dispatch limit")
        mm.partial, ok = BufferInit(d, u64(batch * split * m * n) * 4)
        if !ok { MatmulFinit(mm); return false }
    }
    mm.split = split
    alpha := opts.alpha == 0 ? f32(1) : opts.alpha
    words := [16]u32{u32(m), u32(n), u32(kk), use_bias ? 1 : 0, u32(act), u32(batch), u32(sa), u32(sb), u32(sc),
        (opts.trans_a ? 1 : 0) | (opts.trans_b ? 2 : 0) | (opts.skip_upper_c ? 4 : 0) | (opts.lower_a ? 8 : 0), transmute(u32)alpha, u32(split > 1 ? split : 0), u32(kchunk), 0, 0, 0}
    BufferWriteSlice(d, mm.params, 0, words[:])
    if split > 1 {
        if !StepInit(d, &mm.step, k.kernel, {a, b, bias, mm.partial, mm.params}, u32(tiles_x), u32(tiles_y), u32(batch * split)) { MatmulFinit(mm); return false }
        if !StepInit(d, &mm.reduce, k.reduce, {mm.partial, bias, c, mm.params}, u32((batch * m * n + 255) / 256)) { MatmulFinit(mm); return false }
        return true
    }
    if !StepInit(d, &mm.step, k.kernel, {a, b, bias, c, mm.params}, u32(tiles_x), u32(tiles_y), u32(batch)) { MatmulFinit(mm); return false }
    return true
}

MatmulFinit :: proc(mm: ^Matmul) {
    StepFinit(&mm.step)
    StepFinit(&mm.reduce)
    BufferFinit(&mm.params)
    BufferFinit(&mm.partial)
    mm^ = {}
}

MatmulAdd :: proc(g: ^Graph, mm: Matmul) -> bool {
    return GraphAdd(g, mm.step) && (mm.split <= 1 || GraphAdd(g, mm.reduce))
}

// The reference: f64 accumulation.
MatmulCpu :: proc(a, b, bias: []f32, c: []f32, m, n, kk: int, use_bias: bool = false, act: Activation = .None, opts: MatmulOptions = {}) {
    batch := max(opts.batch, 1)
    sa, sb, sc := opts.stride_a > 0 ? opts.stride_a : m * kk, opts.stride_b > 0 ? opts.stride_b : kk * n, opts.stride_c > 0 ? opts.stride_c : m * n
    if opts.share_a { sa = 0 }
    if opts.share_b { sb = 0 }
    alpha := opts.alpha == 0 ? f64(1) : f64(opts.alpha)
    assert(len(a) >= (batch - 1) * sa + m * kk && len(b) >= (batch - 1) * sb + kk * n && len(c) >= (batch - 1) * sc + m * n)
    for z in 0 ..< batch {
    for i in 0 ..< m {
        for j in 0 ..< n {
            acc: f64
            for p in 0 ..< kk {
                av := opts.trans_a ? a[z * sa + p * m + i] : a[z * sa + i * kk + p]
                bv := opts.trans_b ? b[z * sb + j * kk + p] : b[z * sb + p * n + j]
                acc += f64(av) * f64(bv)
            }
            acc *= alpha
            if use_bias { acc += f64(bias[j]) }
            switch act {
            case .None:
            case .Relu: acc = max(acc, 0)
            case .Gelu:
                x := clamp(0.7978845608028654 * (acc + 0.044715 * acc * acc * acc), -10, 10)
                acc = 0.5 * acc * (1 + math.tanh(x))
            case .Tanh: acc = math.tanh(clamp(acc, -10, 10))
            }
            c[z * sc + i * n + j] = f32(acc)
        }
    }
    }
}

// The activation every fused kernel applies (matmul and gemv), one text.
@(private)
ACTIVATION_WGSL :: `
fn activate(x: f32, mode: u32) -> f32 {
    if (mode == 1u) { return max(x, 0.0); }
    if (mode == 2u) {
        let t = clamp(0.7978845608028654 * (x + 0.044715 * x * x * x), -10.0, 10.0);
        return 0.5 * x * (1.0 + tanh(t));
    }
    if (mode == 3u) { return tanh(clamp(x, -10.0, 10.0)); }
    return x;
}
`

@(private)
MATMUL_WGSL :: ACTIVATION_WGSL + `
struct Params { m: u32, n: u32, k: u32, use_bias: u32, act: u32, batch: u32, sa: u32, sb: u32, sc: u32, flags: u32, alpha: f32, split: u32, kchunk: u32 }
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read> bias: array<f32>;
@group(0) @binding(3) var<storage, read_write> c: array<f32>;
@group(0) @binding(4) var<storage, read> p: Params;
// a_tile[m][k] of the 64 x 16 tile of A, b_tile[k][n / 4] of the 16 x 64 tile of B as vec4 (a thread reads its four columns in one go).
var<workgroup> a_tile: array<f32, 1088>;
var<workgroup> b_tile: array<vec4<f32>, 272>;
fn store_row(row: u32, col: u32, v: vec4<f32>, oc: u32) {
    if (row >= p.m) { return; }
    for (var j = 0u; j < 4u; j++) {
        let gc = col + j;
        if (gc < p.n && p.split > 1u) { c[oc + row * p.n + gc] = v[j]; }
        else if (gc < p.n) {
            var x = v[j] * p.alpha;
            if (p.use_bias != 0u) { x += bias[gc]; }
            c[oc + row * p.n + gc] = activate(x, p.act);
        }
    }
}
@compute @workgroup_size(16, 16)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let tx = lid.x;
    let ty = lid.y;
    let t = ty * 16u + tx;
    let row0 = wid.y * 64u;
    let col0 = wid.x * 64u;
    let tb = (p.flags & 2u) != 0u;
    // With a split k the grid's z runs over batch * split: the entry and the piece of k come from it, and the piece is stored raw (no bias, no
    // activation, a dense m x n block per z) for the reduce step.
    let pieces = max(p.split, 1u);
    let zb = wid.z / pieces;
    let piece = wid.z % pieces;
    let oa = zb * p.sa;
    let ob = zb * p.sb;
    let oc = select(zb * p.sc, wid.z * p.m * p.n, p.split > 1u);
    let ta = (p.flags & 1u) != 0u;
    // A tile wholly above the diagonal of a causal score matrix is never read: its k loop does not run and it stores nothing (no early return:
    // the barriers must be reached by the whole workgroup).
    let masked = (p.flags & 4u) != 0u && col0 > row0 + 63u;
    var kbeg = 0u;
    var kend = p.k;
    if (p.split > 1u) { kbeg = piece * p.kchunk; kend = min(p.k, kbeg + p.kchunk); }
    if ((p.flags & 8u) != 0u) { kend = min(p.k, row0 + 64u); }
    if (masked) { kend = 0u; }
    // The thread owns rows ty * 4 .. + 3 and columns tx * 4 .. + 3: four vec4 accumulators.
    var c0 = vec4<f32>(0.0);
    var c1 = vec4<f32>(0.0);
    var c2 = vec4<f32>(0.0);
    var c3 = vec4<f32>(0.0);
    for (var k0 = kbeg; k0 < kend; k0 += 16u) {
        for (var r = 0u; r < 4u; r++) {
            let e = t + 256u * r;
            // The fast index of a load runs along the stored row, so neighbouring threads read neighbouring words whichever way the matrix is stored.
            let ar = select(e / 16u, e % 64u, ta);
            let ak = select(e % 16u, e / 64u, ta);
            let gr = row0 + ar;
            let gk = k0 + ak;
            let aidx = select(gr * p.k + gk, gk * p.m + gr, ta);
            a_tile[ar * 17u + ak] = select(0.0, a[oa + aidx], gr < p.m && gk < p.k);
            let bkk = select(e / 64u, e % 16u, tb);
            let bcc = select(e % 64u, e / 16u, tb);
            let bk = k0 + bkk;
            let gc = col0 + bcc;
            let bidx = select(bk * p.n + gc, gc * p.k + bk, tb);
            b_tile[bkk * 17u + bcc / 4u][bcc % 4u] = select(0.0, b[ob + bidx], bk < p.k && gc < p.n);
        }
        workgroupBarrier();
        for (var kk = 0u; kk < 16u; kk++) {
            let fb = b_tile[kk * 17u + tx];
            let base = ty * 68u + kk;
            c0 += a_tile[base] * fb;
            c1 += a_tile[base + 17u] * fb;
            c2 += a_tile[base + 34u] * fb;
            c3 += a_tile[base + 51u] * fb;
        }
        workgroupBarrier();
    }
    let gr = row0 + ty * 4u;
    let gc = col0 + tx * 4u;
    if (!masked) {
        store_row(gr, gc, c0, oc);
        store_row(gr + 1u, gc, c1, oc);
        store_row(gr + 2u, gc, c2, oc);
        store_row(gr + 3u, gc, c3, oc);
    }
}
`

@(private)
MATMUL_REDUCE_WGSL :: ACTIVATION_WGSL + `
struct Params { m: u32, n: u32, k: u32, use_bias: u32, act: u32, batch: u32, sa: u32, sb: u32, sc: u32, flags: u32, alpha: f32, split: u32, kchunk: u32 }
@group(0) @binding(0) var<storage, read> partial: array<f32>;
@group(0) @binding(1) var<storage, read> bias: array<f32>;
@group(0) @binding(2) var<storage, read_write> c: array<f32>;
@group(0) @binding(3) var<storage, read> p: Params;
@compute @workgroup_size(256)
fn reduce_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    let mn = p.m * p.n;
    if (i >= p.batch * mn) { return; }
    let zb = i / mn;
    let e = i % mn;
    var v = 0.0;
    for (var s = 0u; s < p.split; s++) { v += partial[(zb * p.split + s) * mn + e]; }
    v = v * p.alpha;
    if (p.use_bias != 0u) { v += bias[e % p.n]; }
    c[zb * p.sc + e] = activate(v, p.act);
}
`
