#+build !js
package compute

// Scaled dot product attention over several heads, one graph of three steps: scores = Q K^T / sqrt(d) (a batched `Matmul`, K read transposed, the
// scale in `alpha`), a softmax over the rows of the scores (`Norm`), out = scores V (a batched `Matmul`). Q, K, V and the output are
// [heads][tokens][dim] f32, the heads one after the other. The scores take heads * tokens * tokens floats, twice (the softmax writes a buffer of its
// own), so tokens is bound by memory: 1,024 tokens and 16 heads are 128 MB. `causal`: token i sees the tokens 0 to i only (the softmax skips the rest).

import "core:math"

AttentionKernel :: struct {
    matmul: MatmulKernel,
    norm:   NormKernel,
}

AttentionKernelInit :: proc(d: ^Device, k: ^AttentionKernel) -> bool {
    if !MatmulKernelInit(d, &k.matmul) { return false }
    if !NormKernelInit(d, &k.norm) { MatmulKernelFinit(&k.matmul); return false }
    return true
}

AttentionKernelFinit :: proc(k: ^AttentionKernel) {
    MatmulKernelFinit(&k.matmul)
    NormKernelFinit(&k.norm)
}

Attention :: struct {
    scores: Buffer,
    probs:  Buffer,
    qk:     Matmul,
    soft:   Norm,
    pv:     Matmul,
}

ATTENTION_STEPS :: 3

AttentionInit :: proc(d: ^Device, at: ^Attention, k: AttentionKernel, q, kk, v, out: Buffer, heads, tokens, dim: int, causal: bool = false) -> bool {
    assert(heads > 0 && tokens > 0 && dim > 0)
    at^ = {}
    ok: bool
    bytes := u64(heads * tokens * tokens) * 4
    at.scores, ok = BufferInit(d, bytes)
    if !ok { return false }
    at.probs, ok = BufferInit(d, bytes)
    if !ok { AttentionFinit(at); return false }
    alpha := 1 / math.sqrt(f32(dim))
    if !MatmulInit(d, &at.qk, k.matmul, q, kk, q, at.scores, tokens, tokens, dim, false, .None, {batch = heads, trans_b = true, alpha = alpha, skip_upper_c = causal}) { AttentionFinit(at); return false }
    if !NormInit(d, &at.soft, k.norm, .Softmax, at.scores, at.scores, at.scores, at.probs, heads * tokens, tokens, false, 1e-5, 1, causal ? tokens : 0) { AttentionFinit(at); return false }
    if !MatmulInit(d, &at.pv, k.matmul, at.probs, v, at.probs, out, tokens, dim, tokens, false, .None, {batch = heads, lower_a = causal}) { AttentionFinit(at); return false }
    return true
}

AttentionFinit :: proc(at: ^Attention) {
    MatmulFinit(&at.qk)
    NormFinit(&at.soft)
    MatmulFinit(&at.pv)
    BufferFinit(&at.scores)
    BufferFinit(&at.probs)
    at^ = {}
}

AttentionAdd :: proc(g: ^Graph, at: Attention) -> bool {
    return MatmulAdd(g, at.qk) && NormAdd(g, at.soft) && MatmulAdd(g, at.pv)
}

// The reference, f64 arithmetic.
AttentionCpu :: proc(q, k, v, out: []f32, heads, tokens, dim: int, causal: bool = false) {
    scores := make([]f64, tokens, context.temp_allocator)
    scale := 1 / math.sqrt(f64(dim))
    for h in 0 ..< heads {
        base := h * tokens * dim
        for i in 0 ..< tokens {
            mx := f64(-1e300)
            seen := causal ? i + 1 : tokens
            for j in 0 ..< seen {
                acc: f64
                for e in 0 ..< dim { acc += f64(q[base + i * dim + e]) * f64(k[base + j * dim + e]) }
                scores[j] = acc * scale
                mx = max(mx, scores[j])
            }
            total: f64
            for j in 0 ..< seen { scores[j] = math.exp(scores[j] - mx); total += scores[j] }
            for e in 0 ..< dim {
                acc: f64
                for j in 0 ..< seen { acc += scores[j] * f64(v[base + j * dim + e]) }
                out[base + i * dim + e] = f32(acc / total)
            }
        }
    }
}
