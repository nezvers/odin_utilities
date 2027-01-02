#+build !js
package compute

// One pre-norm transformer block as a single graph of 14 to 20 steps, built from the kernels of this package:
//   h1 = LayerNorm(x); q, k, v = h1 W_q, h1 W_k, h1 W_v per head; a = Attention(q, k, v) (optionally causal); x1 = x + merge(a) W_o + b_o;
//   h2 = LayerNorm(x1); y = x1 + gelu(h2 W_1 + b_1) W_2 + b_2.
// Sizes: `heads` heads of `dim` each, d = heads * dim the model width, `ff` the hidden width of the MLP, `tokens` the sequence length. The caller
// gives the input, the output and all weights as buffers (`TransformerWeights`); the block owns what lies between its steps. The Q, K and V
// projections are one batched matmul each with a shared input (`share_a`) and a weight matrix per head, so their output is already
// [heads][tokens][dim], the layout attention reads; no transpose pass.

import "core:math"

// 14 steps, 6 more when the matrices are too small to fill the GPU and the products are split along k (`MatmulSplitFor`): the capacity a graph needs.
TRANSFORMER_STEPS :: 20

TransformerKernel :: struct {
    attention:   AttentionKernel,
    elementwise: ElementwiseKernel,
}

TransformerKernelInit :: proc(d: ^Device, k: ^TransformerKernel) -> bool {
    if !AttentionKernelInit(d, &k.attention) { return false }
    if !ElementwiseKernelInit(d, &k.elementwise) { AttentionKernelFinit(&k.attention); return false }
    return true
}

TransformerKernelFinit :: proc(k: ^TransformerKernel) {
    AttentionKernelFinit(&k.attention)
    ElementwiseKernelFinit(&k.elementwise)
}

// f32 buffers: ln1_gamma, ln1_beta, ln2_gamma, ln2_beta [d]; wq, wk, wv [heads][d][dim] (`wq[h][i][e]` the weight from input i to output e of head h);
// wo [d][d], bo [d]; w1 [d][ff], b1 [ff]; w2 [ff][d], b2 [d]. Matrices row major, input index first, as `Matmul`'s B.
TransformerWeights :: struct {
    ln1_gamma, ln1_beta, wq, wk, wv, wo, bo, ln2_gamma, ln2_beta, w1, b1, w2, b2: Buffer,
}

Transformer :: struct {
    h1, q, k, v, att, merged, proj, x1, h2, m1, m2: Buffer,
    ln1, ln2:                                       Norm,
    qm, km, vm, om, mlp1, mlp2:                     Matmul,
    attention:                                      Attention,
    merge, add1, add2:                              Elementwise,
}

// `x` and `y` are [tokens][d]; `y` is a buffer of its own.
TransformerInit :: proc(d: ^Device, tf: ^Transformer, k: TransformerKernel, w: TransformerWeights, x, y: Buffer, heads, dim, ff, tokens: int, causal: bool = false, split_k: bool = true) -> bool {
    assert(heads > 0 && dim > 0 && ff > 0 && tokens > 0)
    model := heads * dim
    assert(x.size >= u64(tokens * model) * 4 && y.size >= u64(tokens * model) * 4)
    tf^ = {}
    ok: bool
    bufs := [11]^Buffer{&tf.h1, &tf.q, &tf.k, &tf.v, &tf.att, &tf.merged, &tf.proj, &tf.x1, &tf.h2, &tf.m1, &tf.m2}
    sizes := [11]int{tokens * model, heads * tokens * dim, heads * tokens * dim, heads * tokens * dim, heads * tokens * dim, tokens * model, tokens * model, tokens * model, tokens * model, tokens * ff, tokens * model}
    for b, i in bufs {
        b^, ok = BufferInit(d, u64(sizes[i]) * 4)
        if !ok { TransformerFinit(tf); return false }
    }
    mk := k.attention.matmul
    per_head := MatmulOptions{batch = heads, share_a = true, split_k = split_k ? MatmulSplitFor(tokens, dim, model, heads) : 0}
    split := MatmulOptions{split_k = split_k ? MatmulSplitFor(tokens, model, model) : 0}
    split_ff := MatmulOptions{split_k = split_k ? MatmulSplitFor(tokens, ff, model) : 0}
    split_down := MatmulOptions{split_k = split_k ? MatmulSplitFor(tokens, model, ff) : 0}
    ok = NormInit(d, &tf.ln1, k.attention.norm, .Layer, x, w.ln1_gamma, w.ln1_beta, tf.h1, tokens, model, true) &&
        MatmulInit(d, &tf.qm, mk, tf.h1, w.wq, tf.h1, tf.q, tokens, dim, model, false, .None, per_head) &&
        MatmulInit(d, &tf.km, mk, tf.h1, w.wk, tf.h1, tf.k, tokens, dim, model, false, .None, per_head) &&
        MatmulInit(d, &tf.vm, mk, tf.h1, w.wv, tf.h1, tf.v, tokens, dim, model, false, .None, per_head) &&
        AttentionInit(d, &tf.attention, k.attention, tf.q, tf.k, tf.v, tf.att, heads, tokens, dim, causal) &&
        MergeHeadsInit(d, &tf.merge, k.elementwise, tf.att, tf.merged, heads, tokens, dim) &&
        MatmulInit(d, &tf.om, mk, tf.merged, w.wo, w.bo, tf.proj, tokens, model, model, true, .None, split) &&
        AddInit(d, &tf.add1, k.elementwise, x, tf.proj, tf.x1, tokens * model) &&
        NormInit(d, &tf.ln2, k.attention.norm, .Layer, tf.x1, w.ln2_gamma, w.ln2_beta, tf.h2, tokens, model, true) &&
        MatmulInit(d, &tf.mlp1, mk, tf.h2, w.w1, w.b1, tf.m1, tokens, ff, model, true, .Gelu, split_ff) &&
        MatmulInit(d, &tf.mlp2, mk, tf.m1, w.w2, w.b2, tf.m2, tokens, model, ff, true, .None, split_down) &&
        AddInit(d, &tf.add2, k.elementwise, tf.x1, tf.m2, y, tokens * model)
    if !ok { TransformerFinit(tf); return false }
    return true
}

TransformerFinit :: proc(tf: ^Transformer) {
    NormFinit(&tf.ln1); NormFinit(&tf.ln2)
    MatmulFinit(&tf.qm); MatmulFinit(&tf.km); MatmulFinit(&tf.vm); MatmulFinit(&tf.om); MatmulFinit(&tf.mlp1); MatmulFinit(&tf.mlp2)
    AttentionFinit(&tf.attention)
    ElementwiseFinit(&tf.merge); ElementwiseFinit(&tf.add1); ElementwiseFinit(&tf.add2)
    bufs := [11]^Buffer{&tf.h1, &tf.q, &tf.k, &tf.v, &tf.att, &tf.merged, &tf.proj, &tf.x1, &tf.h2, &tf.m1, &tf.m2}
    for b in bufs { BufferFinit(b) }
    tf^ = {}
}

TransformerAdd :: proc(g: ^Graph, tf: Transformer) -> bool {
    return NormAdd(g, tf.ln1) && MatmulAdd(g, tf.qm) && MatmulAdd(g, tf.km) && MatmulAdd(g, tf.vm) && AttentionAdd(g, tf.attention) &&
        ElementwiseAdd(g, tf.merge) && MatmulAdd(g, tf.om) && ElementwiseAdd(g, tf.add1) && NormAdd(g, tf.ln2) &&
        MatmulAdd(g, tf.mlp1) && MatmulAdd(g, tf.mlp2) && ElementwiseAdd(g, tf.add2)
}

// The same weights on the host, layouts as `TransformerWeights`.
TransformerHost :: struct {
    ln1_gamma, ln1_beta, wq, wk, wv, wo, bo, ln2_gamma, ln2_beta, w1, b1, w2, b2: []f32,
}

// The reference, f64 arithmetic.
TransformerCpu :: proc(w: TransformerHost, x, y: []f32, heads, dim, ff, tokens: int, causal: bool = false) {
    model := heads * dim
    layer := proc(x: []f64, gamma, beta: []f32, tokens, model: int) -> []f64 {
        out := make([]f64, tokens * model, context.temp_allocator)
        for t in 0 ..< tokens {
            row := x[t * model:(t + 1) * model]
            mean: f64
            for v in row { mean += v }
            mean /= f64(model)
            variance: f64
            for v in row { variance += (v - mean) * (v - mean) }
            variance /= f64(model)
            inv := 1 / math.sqrt(variance + 1e-5)
            for v, i in row { out[t * model + i] = (v - mean) * inv * f64(gamma[i]) + f64(beta[i]) }
        }
        return out
    }
    xs := make([]f64, tokens * model, context.temp_allocator)
    for v, i in x[:tokens * model] { xs[i] = f64(v) }
    h1 := layer(xs, w.ln1_gamma, w.ln1_beta, tokens, model)
    att := make([]f64, tokens * model, context.temp_allocator)
    scores := make([]f64, tokens, context.temp_allocator)
    q, k, v := make([]f64, tokens * dim, context.temp_allocator), make([]f64, tokens * dim, context.temp_allocator), make([]f64, tokens * dim, context.temp_allocator)
    for h in 0 ..< heads {
        for t in 0 ..< tokens {
            for e in 0 ..< dim {
                aq, ak, av: f64
                for i in 0 ..< model {
                    at := h * model * dim + i * dim + e
                    aq += h1[t * model + i] * f64(w.wq[at])
                    ak += h1[t * model + i] * f64(w.wk[at])
                    av += h1[t * model + i] * f64(w.wv[at])
                }
                q[t * dim + e], k[t * dim + e], v[t * dim + e] = aq, ak, av
            }
        }
        for i in 0 ..< tokens {
            seen := causal ? i + 1 : tokens
            mx := f64(-1e300)
            for j in 0 ..< seen {
                acc: f64
                for e in 0 ..< dim { acc += q[i * dim + e] * k[j * dim + e] }
                scores[j] = acc / math.sqrt(f64(dim))
                mx = max(mx, scores[j])
            }
            total: f64
            for j in 0 ..< seen { scores[j] = math.exp(scores[j] - mx); total += scores[j] }
            for e in 0 ..< dim {
                acc: f64
                for j in 0 ..< seen { acc += scores[j] * v[j * dim + e] }
                att[i * model + h * dim + e] = acc / total
            }
        }
    }
    x1 := make([]f64, tokens * model, context.temp_allocator)
    for t in 0 ..< tokens {
        for c in 0 ..< model {
            acc := f64(w.bo[c])
            for i in 0 ..< model { acc += att[t * model + i] * f64(w.wo[i * model + c]) }
            x1[t * model + c] = xs[t * model + c] + acc
        }
    }
    h2 := layer(x1, w.ln2_gamma, w.ln2_beta, tokens, model)
    m1 := make([]f64, ff, context.temp_allocator)
    for t in 0 ..< tokens {
        for j in 0 ..< ff {
            acc := f64(w.b1[j])
            for i in 0 ..< model { acc += h2[t * model + i] * f64(w.w1[i * ff + j]) }
            g := clamp(0.7978845608028654 * (acc + 0.044715 * acc * acc * acc), -10, 10)
            m1[j] = 0.5 * acc * (1 + math.tanh(g))
        }
        for c in 0 ..< model {
            acc := f64(w.b2[c])
            for j in 0 ..< ff { acc += m1[j] * f64(w.w2[j * model + c]) }
            y[t * model + c] = f32(x1[t * model + c] + acc)
        }
    }
}
