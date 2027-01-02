#+build !js
package compute

// Row wise softmax, layer norm and RMS norm over a [rows][n] f32 matrix: the pieces between the matrix multiplies of a network (and the whole of
// the attention step between two of them). One workgroup of 256 threads a row: the row is read in strides (coalesced), the reductions run through
// workgroup memory, a second and third pass over the row read it again from cache instead of keeping it in registers, so a row of any length
// works; a row of 128 or fewer shares the workgroup with others (`lanes` threads a row, 256 / lanes rows a workgroup) so a short row does not leave
// most of the threads idle. Layer norm takes the variance around the mean (two passes, no cancellation). `scale` multiplies the input of a softmax (the 1 / sqrt(d)
// of attention) so that step needs no pass of its own. Gamma and beta are read only with `affine`.

import "core:math"

NormMode :: enum u32 {
    Softmax,
    Layer,
    Rms,
}

NormKernel :: struct {
    kernel: Kernel, // x (read), gamma (read), beta (read), y (read_write), params (read)
}

NormKernelInit :: proc(d: ^Device, k: ^NormKernel) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= 1024, "the adapter is too small for the norm kernel")
    return KernelInit(d, &k.kernel, NORM_WGSL, "main", {.Read, .Read, .Read, .Read_Write, .Read})
}

NormKernelFinit :: proc(k: ^NormKernel) {
    KernelFinit(&k.kernel)
}

Norm :: struct {
    params: Buffer,
    step:   Step,
}

// `causal_period` (softmax only): row r sees only the first r % causal_period + 1 columns, the others come out 0 and are not computed (the rows are
// the tokens of sequences of that length, one after the other: attention's heads). `y` is a buffer of its own. Without `affine` gamma and beta are not read (pass `x`); a softmax never reads them.
NormInit :: proc(d: ^Device, nm: ^Norm, k: NormKernel, mode: NormMode, x, gamma, beta, y: Buffer, rows, n: int, affine: bool = false, eps: f32 = 1e-5, scale: f32 = 1, causal_period: int = 0) -> bool {
    assert(rows > 0 && n > 0)
    assert(causal_period == 0 || (mode == .Softmax && causal_period <= n), "a causal period is for a softmax whose rows are the tokens of a sequence")
    lanes := 256
    for lanes > 32 && lanes / 2 >= n { lanes /= 2 }
    groups := (rows + 256 / lanes - 1) / (256 / lanes)
    assert(u32(groups) <= d.caps.max_workgroups)
    assert(x.size >= u64(rows * n) * 4 && y.size >= u64(rows * n) * 4 && (!affine || mode == .Softmax || (gamma.size >= u64(n) * 4 && (mode == .Rms || beta.size >= u64(n) * 4))))
    nm^ = {}
    ok: bool
    nm.params, ok = BufferInit(d, 48)
    if !ok { return false }
    words := [9]u32{u32(n), u32(rows), u32(mode), affine ? 1 : 0, transmute(u32)eps, transmute(u32)scale, u32(lanes), u32(causal_period), 0}
    BufferWriteSlice(d, nm.params, 0, words[:])
    if !StepInit(d, &nm.step, k.kernel, {x, gamma, beta, y, nm.params}, u32(groups)) { NormFinit(nm); return false }
    return true
}

// A softmax reads only the first `limit` columns of every row (the rest come out 0); 0 is all of them. It is a value the host may change between
// two runs of a graph, so a key value cache of fixed size serves a sequence that grows by a token at a time.
NormSetLimit :: proc(d: ^Device, nm: Norm, limit: int) {
    word := [1]u32{u32(limit)}
    BufferWriteSlice(d, nm.params, 32, word[:])
}

NormFinit :: proc(nm: ^Norm) {
    StepFinit(&nm.step)
    BufferFinit(&nm.params)
    nm^ = {}
}

NormAdd :: proc(g: ^Graph, nm: Norm) -> bool {
    return GraphAdd(g, nm.step)
}

// The reference, f64 arithmetic.
NormCpu :: proc(x, gamma, beta: []f32, y: []f32, rows, n: int, mode: NormMode, affine: bool = false, eps: f32 = 1e-5, scale: f32 = 1, causal_period: int = 0) {
    for r in 0 ..< rows {
        row := x[r * n:(r + 1) * n]
        out := y[r * n:(r + 1) * n]
        switch mode {
        case .Softmax:
            seen := causal_period > 0 ? min(r % causal_period + 1, n) : n
            mx := f64(-3.4e38)
            for v in row[:seen] { mx = max(mx, f64(v) * f64(scale)) }
            total: f64
            for v in row[:seen] { total += math.exp(f64(v) * f64(scale) - mx) }
            for v, i in row { out[i] = i < seen ? f32(math.exp(f64(v) * f64(scale) - mx) / total) : 0 }
        case .Layer:
            mean: f64
            for v in row { mean += f64(v) }
            mean /= f64(n)
            variance: f64
            for v in row { variance += (f64(v) - mean) * (f64(v) - mean) }
            variance /= f64(n)
            inv := 1 / math.sqrt(variance + f64(eps))
            for v, i in row {
                o := (f64(v) - mean) * inv
                if affine { o = o * f64(gamma[i]) + f64(beta[i]) }
                out[i] = f32(o)
            }
        case .Rms:
            total: f64
            for v in row { total += f64(v) * f64(v) }
            inv := 1 / math.sqrt(total / f64(n) + f64(eps))
            for v, i in row {
                o := f64(v) * inv
                if affine { o *= f64(gamma[i]) }
                out[i] = f32(o)
            }
        }
    }
}

@(private)
NORM_WGSL :: `
struct Params { n: u32, rows: u32, mode: u32, affine: u32, eps: f32, scale: f32, lanes: u32, period: u32, limit: u32 }
@group(0) @binding(0) var<storage, read> x: array<f32>;
@group(0) @binding(1) var<storage, read> gamma: array<f32>;
@group(0) @binding(2) var<storage, read> beta: array<f32>;
@group(0) @binding(3) var<storage, read_write> y: array<f32>;
@group(0) @binding(4) var<storage, read> p: Params;
var<workgroup> sh: array<f32, 256>;
fn rsum(v: f32, i: u32) -> f32 {
    sh[i] = v;
    workgroupBarrier();
    let g = i / p.lanes * p.lanes;
    let l = i - g;
    for (var s = p.lanes / 2u; s > 0u; s = s >> 1u) {
        if (l < s) { sh[i] += sh[i + s]; }
        workgroupBarrier();
    }
    let r = sh[g];
    workgroupBarrier();
    return r;
}
fn rmax(v: f32, i: u32) -> f32 {
    sh[i] = v;
    workgroupBarrier();
    let g = i / p.lanes * p.lanes;
    let l = i - g;
    for (var s = p.lanes / 2u; s > 0u; s = s >> 1u) {
        if (l < s) { sh[i] = max(sh[i], sh[i + s]); }
        workgroupBarrier();
    }
    let r = sh[g];
    workgroupBarrier();
    return r;
}
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let i = lid.x;
    let lanes = p.lanes;
    let l = i % lanes;
    let row = wid.x * (256u / lanes) + i / lanes;
    // A thread of a row past the last one still takes part in the barriers: it works on an empty row.
    let n = select(0u, p.n, row < p.rows);
    let base = row * p.n;
    let nf = f32(p.n);
    if (p.mode == 0u) {
        // With a causal period only the first row % period + 1 columns are read; the rest are written as 0.
        var seen = select(n, min(n, row % max(p.period, 1u) + 1u), p.period != 0u);
        if (p.limit != 0u) { seen = min(seen, p.limit); }
        var m = -3.0e38;
        for (var j = l; j < seen; j += lanes) { m = max(m, x[base + j] * p.scale); }
        m = rmax(m, i);
        var s = 0.0;
        for (var j = l; j < seen; j += lanes) { s += exp(x[base + j] * p.scale - m); }
        let inv = 1.0 / rsum(s, i);
        for (var j = l; j < n; j += lanes) { y[base + j] = select(0.0, exp(x[base + j] * p.scale - m) * inv, j < seen); }
    } else if (p.mode == 1u) {
        var s = 0.0;
        for (var j = l; j < n; j += lanes) { s += x[base + j]; }
        let mean = rsum(s, i) / nf;
        var q = 0.0;
        for (var j = l; j < n; j += lanes) { let dv = x[base + j] - mean; q += dv * dv; }
        let inv = 1.0 / sqrt(rsum(q, i) / nf + p.eps);
        for (var j = l; j < n; j += lanes) {
            var o = (x[base + j] - mean) * inv;
            if (p.affine != 0u) { o = o * gamma[j] + beta[j]; }
            y[base + j] = o;
        }
    } else {
        var q = 0.0;
        for (var j = l; j < n; j += lanes) { q += x[base + j] * x[base + j]; }
        let inv = 1.0 / sqrt(rsum(q, i) / nf + p.eps);
        for (var j = l; j < n; j += lanes) {
            var o = x[base + j] * inv;
            if (p.affine != 0u) { o *= gamma[j]; }
            y[base + j] = o;
        }
    }
}
`
