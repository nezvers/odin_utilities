#+build !js
package compute

// Scaled dot product attention over several heads, one graph of three steps: scores = Q K^T / sqrt(d) (a batched `Matmul`, K read transposed, the
// scale in `alpha`), a softmax over the rows of the scores (`Norm`), out = scores V (a batched `Matmul`). Q, K, V and the output are
// [heads][tokens][dim] f32, the heads one after the other (K and V are [heads][keys][dim]: `keys` differs from `tokens` for cross attention or a key value cache). The scores take heads * tokens * tokens floats, twice (the softmax writes a buffer of its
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

// `tokens` are the queries, `keys` the keys and values (0: as many as the queries). The scores are [heads][tokens][keys]. `causal` needs keys == tokens.
// A key value cache is a K and V buffer of `keys` capacity, filled by the caller, with `AttentionSetKeys` telling how many of them are valid (the
// rest must hold finite numbers, zeros from `BufferInit`: they are multiplied by a probability of 0).
AttentionInit :: proc(d: ^Device, at: ^Attention, k: AttentionKernel, q, kk, v, out: Buffer, heads, tokens, dim: int, causal: bool = false, keys: int = 0) -> bool {
    assert(heads > 0 && tokens > 0 && dim > 0)
    nk := keys > 0 ? keys : tokens
    assert(!causal || nk == tokens, "a causal attention has as many keys as queries")
    at^ = {}
    ok: bool
    bytes := u64(heads * tokens * nk) * 4
    at.scores, ok = BufferInit(d, bytes)
    if !ok { return false }
    at.probs, ok = BufferInit(d, bytes)
    if !ok { AttentionFinit(at); return false }
    alpha := 1 / math.sqrt(f32(dim))
    if !MatmulInit(d, &at.qk, k.matmul, q, kk, q, at.scores, tokens, nk, dim, false, .None, {batch = heads, trans_b = true, alpha = alpha, skip_upper_c = causal}) { AttentionFinit(at); return false }
    if !NormInit(d, &at.soft, k.norm, .Softmax, at.scores, at.scores, at.scores, at.probs, heads * tokens, nk, false, 1e-5, 1, causal ? tokens : 0) { AttentionFinit(at); return false }
    if !MatmulInit(d, &at.pv, k.matmul, at.probs, v, at.probs, out, tokens, dim, nk, false, .None, {batch = heads, lower_a = causal}) { AttentionFinit(at); return false }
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

// Only the first `count` keys are seen from the next run of the graph on (0: all of them).
AttentionSetKeys :: proc(d: ^Device, at: Attention, count: int) {
    NormSetLimit(d, at.soft, count)
}

AttentionAdd :: proc(g: ^Graph, at: Attention) -> bool {
    return MatmulAdd(g, at.qk) && NormAdd(g, at.soft) && MatmulAdd(g, at.pv)
}

// The reference, f64 arithmetic.
AttentionCpu :: proc(q, k, v, out: []f32, heads, tokens, dim: int, causal: bool = false, keys: int = 0, visible: int = 0) {
    nk := keys > 0 ? keys : tokens
    scores := make([]f64, nk, context.temp_allocator)
    scale := 1 / math.sqrt(f64(dim))
    for h in 0 ..< heads {
        base := h * tokens * dim
        kbase := h * nk * dim
        for i in 0 ..< tokens {
            mx := f64(-1e300)
            seen := causal ? i + 1 : (visible > 0 ? min(visible, nk) : nk)
            for j in 0 ..< seen {
                acc: f64
                for e in 0 ..< dim { acc += f64(q[base + i * dim + e]) * f64(k[kbase + j * dim + e]) }
                scores[j] = acc * scale
                mx = max(mx, scores[j])
            }
            total: f64
            for j in 0 ..< seen { scores[j] = math.exp(scores[j] - mx); total += scores[j] }
            for e in 0 ..< dim {
                acc: f64
                for j in 0 ..< seen { acc += scores[j] * f64(v[kbase + j * dim + e]) }
                out[base + i * dim + e] = f32(acc / total)
            }
        }
    }
}
