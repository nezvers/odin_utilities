#+build !js
package compute

// One pre-norm transformer block for a single token with a key value cache (generating a sequence one token at a time), one graph of 12 steps:
//   h1 = LayerNorm(x); qkv = h1 W_qkv; the new k and v rows go into the cache at `pos`; a = DecodeAttention(q, cache) over the positions 0 to pos;
//   x1 = x + a W_o + b_o; h2 = LayerNorm(x1); y = x1 + gelu(h2 W_1 + b_1) W_2 + b_2.
// The same block as `Transformer` (the test compares with `TransformerCpu`, causal, row by row), but every product is a GEMV of one row, and the
// projections are one product: W_qkv is [d][3d], the columns q, k, v of all heads (`TokenPackWeights` makes it from the layout of `TransformerWeights`).
// `TokenSetPosition` before each run tells where the new token goes (and so how much of the cache is read); the graph is replayed as it is.
// A step costs about 2.6 microseconds whatever it does (the dependent dispatches), so the steps are fused where the data is at hand: the second step
// of a GEMV (sum of the partial sums) writes q, k and v to where they belong (q, and the cache rows), or adds the residual, and for the attention
// output also normalises the row for the MLP (one workgroup takes the whole row, d at most `TOKEN_MODEL_MAX`); the softmax is inside the attention.

TOKEN_STEPS :: 12
TOKEN_MODEL_MAX :: 2048

TokenKernel :: struct {
    gemv:         GemvKernel,
    decode:       DecodeAttentionKernel,
    norm:         NormKernel,
    reduce_qkv:   Kernel, // partial (read), q (read_write), k cache (read_write), v cache (read_write), gemv params (read), block params (read)
    reduce_res_ln: Kernel, // partial, bias, residual (read), gamma, beta (read), x1 (read_write), h2 (read_write), gemv params (read)
    reduce_res:   Kernel, // partial, bias, residual (read), y (read_write), gemv params (read)
}

TokenKernelInit :: proc(d: ^Device, k: ^TokenKernel) -> bool {
    assert(d.caps.max_workgroup_memory >= 16384, "the adapter is too small for the token block")
    k^ = {}
    if !GemvKernelInit(d, &k.gemv) { return false }
    if !DecodeAttentionKernelInit(d, &k.decode) { TokenKernelFinit(k); return false }
    if !NormKernelInit(d, &k.norm) { TokenKernelFinit(k); return false }
    if !KernelInit(d, &k.reduce_qkv, TOKEN_REDUCE_QKV_WGSL, "reduce_qkv_main", {.Read, .Read_Write, .Read_Write, .Read_Write, .Read, .Read}) { TokenKernelFinit(k); return false }
    if !KernelInit(d, &k.reduce_res_ln, TOKEN_REDUCE_LN_WGSL, "reduce_ln_main", {.Read, .Read, .Read, .Read, .Read, .Read_Write, .Read_Write, .Read}) { TokenKernelFinit(k); return false }
    if !KernelInit(d, &k.reduce_res, TOKEN_REDUCE_RES_WGSL, "reduce_res_main", {.Read, .Read, .Read, .Read_Write, .Read}) { TokenKernelFinit(k); return false }
    return true
}

TokenKernelFinit :: proc(k: ^TokenKernel) {
    GemvKernelFinit(&k.gemv)
    DecodeAttentionKernelFinit(&k.decode)
    NormKernelFinit(&k.norm)
    KernelFinit(&k.reduce_qkv)
    KernelFinit(&k.reduce_res_ln)
    KernelFinit(&k.reduce_res)
}

// f32 buffers: the norms and the output side as `TransformerWeights`; wqkv [d][3d] (input index first; columns q, then k, then v, each head after head).
TokenWeights :: struct {
    ln1_gamma, ln1_beta, wqkv, wo, bo, ln2_gamma, ln2_beta, w1, b1, w2, b2: Buffer,
    scale_qkv, scale_o, scale_1, scale_2: Buffer, // the scale of each column, only with `.Int8` (from `GemvPackInt8`)
}

// How the four big matrices (wqkv, wo, w1, w2) are stored: f32, halves (`GemvPackWeights`) or bytes with a scale for each column (`GemvPackInt8`).
TokenWeightKind :: enum { F32, Half, Int8 }

TokenBlock :: struct {
    params:                                                Buffer,
    h1, qkv, q, kcache, vcache, att, x1, h2, m1, m2:       Buffer,
    ln1:                                                   Norm,
    qkv_mv, om, mlp1, mlp2:                                Gemv,
    reduce_qkv, reduce_ln, reduce_out:                     Step,
    attention:                                             DecodeAttention,
    capacity:                                              int,
}

// `kind`: `.Half`: wqkv, wo, w1 and w2 are packed by `GemvPackWeights` (two halves a word, half the bytes); `.Int8`: by `GemvPackInt8`, with the scales in
// `scale_qkv`, `scale_o`, `scale_1`, `scale_2` (a quarter of the bytes); the reference must use the rounded weights.
// `x` and `y` are [d] (d = heads * dim); `y` is a buffer of its own. The cache holds `capacity` positions per head: [heads][capacity][dim].
TokenInit :: proc(d: ^Device, tb: ^TokenBlock, k: TokenKernel, w: TokenWeights, x, y: Buffer, heads, dim, ff, capacity: int, kind: TokenWeightKind = .F32) -> bool {
    assert(heads > 0 && dim > 0 && ff > 0 && capacity > 0 && dim % 4 == 0)
    path: GemvPath = kind == .Half ? .Half : kind == .Int8 ? .Int8 : .Auto
    model := heads * dim
    assert(model <= TOKEN_MODEL_MAX, "the width of the model is over what one workgroup normalises")
    assert(x.size >= u64(model) * 4 && y.size >= u64(model) * 4)
    tb^ = {}
    tb.capacity = capacity
    ok: bool
    bufs := [11]^Buffer{&tb.params, &tb.h1, &tb.qkv, &tb.q, &tb.kcache, &tb.vcache, &tb.att, &tb.x1, &tb.h2, &tb.m1, &tb.m2}
    sizes := [11]int{4, model, 3 * model, model, heads * capacity * dim, heads * capacity * dim, model, model, model, ff, model}
    for b, i in bufs {
        b^, ok = BufferInit(d, u64(sizes[i]) * 4)
        if !ok { TokenFinit(tb); return false }
    }
    words := [4]u32{u32(heads), u32(capacity), u32(dim), 0}
    BufferWriteSlice(d, tb.params, 0, words[:])
    // The products are made with their own second step first (it is replaced below): GemvInit owns the partial buffer and the params.
    ok = NormInit(d, &tb.ln1, k.norm, .Layer, x, w.ln1_gamma, w.ln1_beta, tb.h1, 1, model, true) &&
        GemvInit(d, &tb.qkv_mv, k.gemv, tb.h1, w.wqkv, tb.h1, tb.qkv, 1, 3 * model, model, false, .None, path, w.scale_qkv) &&
        DecodeAttentionInit(d, &tb.attention, k.decode, tb.q, tb.kcache, tb.vcache, tb.att, heads, capacity, dim) &&
        GemvInit(d, &tb.om, k.gemv, tb.att, w.wo, w.bo, tb.x1, 1, model, model, true, .None, path, w.scale_o) &&
        GemvInit(d, &tb.mlp1, k.gemv, tb.h2, w.w1, w.b1, tb.m1, 1, ff, model, true, .Gelu, path, w.scale_1) &&
        GemvInit(d, &tb.mlp2, k.gemv, tb.m1, w.w2, w.b2, tb.m2, 1, model, ff, true, .None, path, w.scale_2)
    if !ok { TokenFinit(tb); return false }
    // Fused second steps: the first step of each GEMV stays, its partial sums are read by the fused step.
    tb.reduce_qkv, ok = TokenStep(d, k.reduce_qkv, {tb.qkv_mv.partial, tb.q, tb.kcache, tb.vcache, tb.qkv_mv.params, tb.params}, u32((3 * model + 63) / 64))
    if !ok { TokenFinit(tb); return false }
    tb.reduce_ln, ok = TokenStep(d, k.reduce_res_ln, {tb.om.partial, w.bo, x, w.ln2_gamma, w.ln2_beta, tb.x1, tb.h2, tb.om.params}, 1)
    if !ok { TokenFinit(tb); return false }
    tb.reduce_out, ok = TokenStep(d, k.reduce_res, {tb.mlp2.partial, w.b2, tb.x1, y, tb.mlp2.params}, u32((model + 63) / 64))
    if !ok { TokenFinit(tb); return false }
    TokenSetPosition(d, tb^, 0)
    return true
}

@(private)
TokenStep :: proc(d: ^Device, k: Kernel, buffers: []Buffer, groups: u32) -> (s: Step, ok: bool) {
    ok = StepInit(d, &s, k, buffers, groups)
    return
}

TokenFinit :: proc(tb: ^TokenBlock) {
    NormFinit(&tb.ln1)
    GemvFinit(&tb.qkv_mv); GemvFinit(&tb.om); GemvFinit(&tb.mlp1); GemvFinit(&tb.mlp2)
    StepFinit(&tb.reduce_qkv); StepFinit(&tb.reduce_ln); StepFinit(&tb.reduce_out)
    DecodeAttentionFinit(&tb.attention)
    bufs := [11]^Buffer{&tb.params, &tb.h1, &tb.qkv, &tb.q, &tb.kcache, &tb.vcache, &tb.att, &tb.x1, &tb.h2, &tb.m1, &tb.m2}
    for b in bufs { BufferFinit(b) }
    tb^ = {}
}

// The next run puts the new token's k and v at `pos` (0 to capacity - 1) and attends to the positions 0 to pos. Position 0 starts a new sequence:
// older rows stay in the cache but are never read.
TokenSetPosition :: proc(d: ^Device, tb: TokenBlock, pos: int) {
    assert(pos >= 0 && pos < tb.capacity)
    word := [1]u32{u32(pos)}
    BufferWriteSlice(d, tb.params, 12, word[:])
    DecodeAttentionSetKeys(d, tb.attention, pos + 1)
}

TokenAdd :: proc(g: ^Graph, tb: TokenBlock) -> bool {
    return NormAdd(g, tb.ln1) && GraphAdd(g, tb.qkv_mv.steps[0]) && GraphAdd(g, tb.reduce_qkv) && DecodeAttentionAdd(g, tb.attention) &&
        GraphAdd(g, tb.om.steps[0]) && GraphAdd(g, tb.reduce_ln) && GemvAdd(g, tb.mlp1) && GraphAdd(g, tb.mlp2.steps[0]) && GraphAdd(g, tb.reduce_out)
}

// wqkv [d][3d] from the layout of `TransformerHost`: wq, wk, wv [heads][d][dim].
TokenPackWeights :: proc(wq, wk, wv: []f32, wqkv: []f32, heads, dim: int) {
    model := heads * dim
    assert(len(wqkv) >= model * 3 * model)
    for h in 0 ..< heads {
        for i in 0 ..< model {
            for e in 0 ..< dim {
                at := h * model * dim + i * dim + e
                col := h * dim + e
                wqkv[i * 3 * model + col] = wq[at]
                wqkv[i * 3 * model + model + col] = wk[at]
                wqkv[i * 3 * model + 2 * model + col] = wv[at]
            }
        }
    }
}

// Several blocks one after the other in one graph: the output of a block is the input of the next, every block has its own weights and cache.
// The caller gives the storage: `blocks` and `weights` of one entry per layer, `mids` of one less (the buffers between the layers, made here).
TokenStack :: struct {
    blocks: []TokenBlock,
    mids:   []Buffer,
}

TokenStackInit :: proc(d: ^Device, ts: ^TokenStack, k: TokenKernel, weights: []TokenWeights, blocks: []TokenBlock, mids: []Buffer, x, y: Buffer, heads, dim, ff, capacity: int, kind: TokenWeightKind = .F32) -> bool {
    layers := len(weights)
    assert(layers > 0 && len(blocks) == layers && len(mids) == layers - 1)
    ts^ = {blocks = blocks, mids = mids}
    for &b in blocks { b = {} }
    for &m in mids { m = {} }
    for i in 0 ..< layers - 1 {
        ok: bool
        mids[i], ok = BufferInit(d, u64(heads * dim) * 4)
        if !ok { TokenStackFinit(ts); return false }
    }
    for i in 0 ..< layers {
        input := i == 0 ? x : mids[i - 1]
        output := i == layers - 1 ? y : mids[i]
        if !TokenInit(d, &blocks[i], k, weights[i], input, output, heads, dim, ff, capacity, kind) { TokenStackFinit(ts); return false }
    }
    return true
}

TokenStackFinit :: proc(ts: ^TokenStack) {
    for &b in ts.blocks { TokenFinit(&b) }
    for &m in ts.mids { BufferFinit(&m) }
    ts^ = {}
}

TokenStackSetPosition :: proc(d: ^Device, ts: TokenStack, pos: int) {
    for b in ts.blocks { TokenSetPosition(d, b, pos) }
}

// A graph of a stack needs `len(blocks) * TOKEN_STEPS` steps.
TokenStackAdd :: proc(g: ^Graph, ts: TokenStack) -> bool {
    for b in ts.blocks { if !TokenAdd(g, b) { return false } }
    return true
}

// The gemv params as these kernels read them: m, n, k, use_bias, act, chunk, chunks, groups.
@(private)
TOKEN_GEMV_PARAMS :: `
struct Gp { m: u32, n: u32, k: u32, use_bias: u32, act: u32, chunk: u32, chunks: u32, groups: u32 }
`

// qkv: column i of the product is q[i], or a row of the k or v cache at the position.
@(private)
TOKEN_REDUCE_QKV_WGSL :: TOKEN_GEMV_PARAMS + `
struct Tp { heads: u32, cap: u32, dim: u32, pos: u32 }
@group(0) @binding(0) var<storage, read> part: array<f32>;
@group(0) @binding(1) var<storage, read_write> q: array<f32>;
@group(0) @binding(2) var<storage, read_write> kc: array<f32>;
@group(0) @binding(3) var<storage, read_write> vc: array<f32>;
@group(0) @binding(4) var<storage, read> g: Gp;
@group(0) @binding(5) var<storage, read> p: Tp;
@compute @workgroup_size(64)
fn reduce_qkv_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i >= g.n) { return; }
    var sum = 0.0;
    for (var ch = 0u; ch < g.chunks; ch++) { sum += part[ch * g.n + i]; }
    let model = p.heads * p.dim;
    if (i < model) { q[i] = sum; return; }
    let j = (i - model) % model;
    let at = ((j / p.dim) * p.cap + p.pos) * p.dim + j % p.dim;
    if (i < 2u * model) { kc[at] = sum; } else { vc[at] = sum; }
}
`

// x1 = residual + partial sums + bias, and h2 = LayerNorm(x1) with gamma and beta: one workgroup takes the row.
@(private)
TOKEN_REDUCE_LN_WGSL :: TOKEN_GEMV_PARAMS + `
@group(0) @binding(0) var<storage, read> part: array<f32>;
@group(0) @binding(1) var<storage, read> bias: array<f32>;
@group(0) @binding(2) var<storage, read> res: array<f32>;
@group(0) @binding(3) var<storage, read> gamma: array<f32>;
@group(0) @binding(4) var<storage, read> beta: array<f32>;
@group(0) @binding(5) var<storage, read_write> x1: array<f32>;
@group(0) @binding(6) var<storage, read_write> h2: array<f32>;
@group(0) @binding(7) var<storage, read> g: Gp;
var<workgroup> row: array<f32, 2048>;
var<workgroup> rf: array<f32, 256>;
fn bsum(x: f32, t: u32) -> f32 {
    rf[t] = x;
    workgroupBarrier();
    for (var s = 128u; s > 0u; s = s >> 1u) {
        if (t < s) { rf[t] = rf[t] + rf[t + s]; }
        workgroupBarrier();
    }
    let r = rf[0];
    workgroupBarrier();
    return r;
}
@compute @workgroup_size(256)
fn reduce_ln_main(@builtin(local_invocation_id) lid: vec3<u32>) {
    let t = lid.x;
    var s = 0.0;
    for (var i = t; i < g.n; i += 256u) {
        var v = res[i] + bias[i];
        for (var ch = 0u; ch < g.chunks; ch++) { v += part[ch * g.n + i]; }
        row[i] = v;
        x1[i] = v;
        s += v;
    }
    let nf = f32(g.n);
    let mean = bsum(s, t) / nf;
    var q = 0.0;
    for (var i = t; i < g.n; i += 256u) { let dv = row[i] - mean; q += dv * dv; }
    let inv = 1.0 / sqrt(bsum(q, t) / nf + 1e-5);
    for (var i = t; i < g.n; i += 256u) { h2[i] = (row[i] - mean) * inv * gamma[i] + beta[i]; }
}
`

@(private)
TOKEN_REDUCE_RES_WGSL :: TOKEN_GEMV_PARAMS + `
@group(0) @binding(0) var<storage, read> part: array<f32>;
@group(0) @binding(1) var<storage, read> bias: array<f32>;
@group(0) @binding(2) var<storage, read> res: array<f32>;
@group(0) @binding(3) var<storage, read_write> y: array<f32>;
@group(0) @binding(4) var<storage, read> g: Gp;
@compute @workgroup_size(64)
fn reduce_res_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i >= g.n) { return; }
    var v = res[i] + bias[i];
    for (var ch = 0u; ch < g.chunks; ch++) { v += part[ch * g.n + i]; }
    y[i] = v;
}
`
