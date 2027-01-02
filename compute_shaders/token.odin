#+build !js
package compute

// One pre-norm transformer block for a single token with a key value cache (generating a sequence one token at a time), one graph of 17 steps:
//   h1 = LayerNorm(x); qkv = h1 W_qkv; the new k and v rows go into the cache at `pos`; a = DecodeAttention(q, cache) over the positions 0 to pos;
//   x1 = x + a W_o + b_o; h2 = LayerNorm(x1); y = x1 + gelu(h2 W_1 + b_1) W_2 + b_2.
// The same block as `Transformer` (the test compares with `TransformerCpu`, causal, row by row), but every product is a GEMV of one row, and the
// projections are one product: W_qkv is [d][3d], the columns q, k, v of all heads (`TokenPackWeights` makes it from the layout of `TransformerWeights`).
// `TokenSetPosition` before each run tells where the new token goes (and so how much of the cache is read); the graph is replayed as it is.

TOKEN_STEPS :: 17

TokenKernel :: struct {
    gemv:      GemvKernel,
    decode:    DecodeAttentionKernel,
    add:       ElementwiseKernel,
    cache_put: Kernel, // qkv (read), q (read_write), k cache (read_write), v cache (read_write), params (read)
}

TokenKernelInit :: proc(d: ^Device, k: ^TokenKernel) -> bool {
    k^ = {}
    if !GemvKernelInit(d, &k.gemv) { return false }
    if !DecodeAttentionKernelInit(d, &k.decode) { TokenKernelFinit(k); return false }
    if !ElementwiseKernelInit(d, &k.add) { TokenKernelFinit(k); return false }
    if !KernelInit(d, &k.cache_put, TOKEN_PUT_WGSL, "put_main", {.Read, .Read_Write, .Read_Write, .Read_Write, .Read}) { TokenKernelFinit(k); return false }
    return true
}

TokenKernelFinit :: proc(k: ^TokenKernel) {
    GemvKernelFinit(&k.gemv)
    DecodeAttentionKernelFinit(&k.decode)
    ElementwiseKernelFinit(&k.add)
    KernelFinit(&k.cache_put)
}

// f32 buffers: the norms and the output side as `TransformerWeights`; wqkv [d][3d] (input index first; columns q, then k, then v, each head after head).
TokenWeights :: struct {
    ln1_gamma, ln1_beta, wqkv, wo, bo, ln2_gamma, ln2_beta, w1, b1, w2, b2: Buffer,
}

TokenBlock :: struct {
    params:                                   Buffer,
    h1, qkv, q, kcache, vcache, att, proj, x1, h2, m1, m2: Buffer,
    ln1, ln2:                                 Norm,
    qkv_mv, om, mlp1, mlp2:                   Gemv,
    put:                                      Step,
    attention:                                DecodeAttention,
    add1, add2:                               Elementwise,
    capacity:                                 int,
}

// `half`: wqkv, wo, w1 and w2 are packed by `GemvPackWeights` (two halves a word, half the bytes; the reference must use the rounded weights).
// `x` and `y` are [d] (d = heads * dim); `y` is a buffer of its own. The cache holds `capacity` positions per head: [heads][capacity][dim].
TokenInit :: proc(d: ^Device, tb: ^TokenBlock, k: TokenKernel, w: TokenWeights, x, y: Buffer, heads, dim, ff, capacity: int, half: bool = false) -> bool {
    assert(heads > 0 && dim > 0 && ff > 0 && capacity > 0 && dim % 4 == 0)
    path: GemvPath = half ? .Half : .Auto
    model := heads * dim
    assert(x.size >= u64(model) * 4 && y.size >= u64(model) * 4)
    tb^ = {}
    tb.capacity = capacity
    ok: bool
    bufs := [12]^Buffer{&tb.params, &tb.h1, &tb.qkv, &tb.q, &tb.kcache, &tb.vcache, &tb.att, &tb.proj, &tb.x1, &tb.h2, &tb.m1, &tb.m2}
    sizes := [12]int{4, model, 3 * model, model, heads * capacity * dim, heads * capacity * dim, model, model, model, model, ff, model}
    for b, i in bufs {
        b^, ok = BufferInit(d, u64(sizes[i]) * 4)
        if !ok { TokenFinit(tb); return false }
    }
    words := [4]u32{u32(heads), u32(capacity), u32(dim), 0}
    BufferWriteSlice(d, tb.params, 0, words[:])
    ok = NormInit(d, &tb.ln1, k.decode.norm, .Layer, x, w.ln1_gamma, w.ln1_beta, tb.h1, 1, model, true) &&
        GemvInit(d, &tb.qkv_mv, k.gemv, tb.h1, w.wqkv, tb.h1, tb.qkv, 1, 3 * model, model, false, .None, path) &&
        StepInit(d, &tb.put, k.cache_put, {tb.qkv, tb.q, tb.kcache, tb.vcache, tb.params}, u32((model + 63) / 64)) &&
        DecodeAttentionInit(d, &tb.attention, k.decode, tb.q, tb.kcache, tb.vcache, tb.att, heads, capacity, dim) &&
        GemvInit(d, &tb.om, k.gemv, tb.att, w.wo, w.bo, tb.proj, 1, model, model, true, .None, path) &&
        AddInit(d, &tb.add1, k.add, x, tb.proj, tb.x1, model) &&
        NormInit(d, &tb.ln2, k.decode.norm, .Layer, tb.x1, w.ln2_gamma, w.ln2_beta, tb.h2, 1, model, true) &&
        GemvInit(d, &tb.mlp1, k.gemv, tb.h2, w.w1, w.b1, tb.m1, 1, ff, model, true, .Gelu, path) &&
        GemvInit(d, &tb.mlp2, k.gemv, tb.m1, w.w2, w.b2, tb.m2, 1, model, ff, true, .None, path) &&
        AddInit(d, &tb.add2, k.add, tb.x1, tb.m2, y, model)
    if !ok { TokenFinit(tb); return false }
    TokenSetPosition(d, tb^, 0)
    return true
}

TokenFinit :: proc(tb: ^TokenBlock) {
    NormFinit(&tb.ln1); NormFinit(&tb.ln2)
    GemvFinit(&tb.qkv_mv); GemvFinit(&tb.om); GemvFinit(&tb.mlp1); GemvFinit(&tb.mlp2)
    StepFinit(&tb.put)
    DecodeAttentionFinit(&tb.attention)
    ElementwiseFinit(&tb.add1); ElementwiseFinit(&tb.add2)
    bufs := [12]^Buffer{&tb.params, &tb.h1, &tb.qkv, &tb.q, &tb.kcache, &tb.vcache, &tb.att, &tb.proj, &tb.x1, &tb.h2, &tb.m1, &tb.m2}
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
    return NormAdd(g, tb.ln1) && GemvAdd(g, tb.qkv_mv) && GraphAdd(g, tb.put) && DecodeAttentionAdd(g, tb.attention) && GemvAdd(g, tb.om) &&
        ElementwiseAdd(g, tb.add1) && NormAdd(g, tb.ln2) && GemvAdd(g, tb.mlp1) && GemvAdd(g, tb.mlp2) && ElementwiseAdd(g, tb.add2)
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

TokenStackInit :: proc(d: ^Device, ts: ^TokenStack, k: TokenKernel, weights: []TokenWeights, blocks: []TokenBlock, mids: []Buffer, x, y: Buffer, heads, dim, ff, capacity: int, half: bool = false) -> bool {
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
        if !TokenInit(d, &blocks[i], k, weights[i], input, output, heads, dim, ff, capacity, half) { TokenStackFinit(ts); return false }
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

@(private)
TOKEN_PUT_WGSL :: `
struct Params { heads: u32, cap: u32, dim: u32, pos: u32 }
@group(0) @binding(0) var<storage, read> qkv: array<f32>;
@group(0) @binding(1) var<storage, read_write> q: array<f32>;
@group(0) @binding(2) var<storage, read_write> kc: array<f32>;
@group(0) @binding(3) var<storage, read_write> vc: array<f32>;
@group(0) @binding(4) var<storage, read> p: Params;
@compute @workgroup_size(64)
fn put_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    let model = p.heads * p.dim;
    if (i >= model) { return; }
    let h = i / p.dim;
    let e = i % p.dim;
    let at = (h * p.cap + p.pos) * p.dim + e;
    q[i] = qkv[i];
    kc[at] = qkv[model + i];
    vc[at] = qkv[2u * model + i];
}
`
