#+build !js
package compute

// A GRU over a block of samples, many independent streams at once (voices, channels, a batch of effects): the recurrence h[t] = f(h[t - 1]) is
// sequential in t, so one workgroup runs one stream through the whole block, one thread a hidden unit, with h in workgroup memory and two barriers a
// step. The input side (W_x x[t] + b_ih for every t of the block, which needs no h) is not in this kernel: it is one `Matmul` over all the rows of
// the block, into `gx`, so the sequential part is only the H x 3H product with h. PyTorch's GRU: r, z = sigmoid(gx + W_h h + b_h),
// n = tanh(gx_n + r * (W_h,n h + b_h,n)), h' = (1 - z) n + z h, gate order r, z, n.

import "core:math"

GRU_HIDDEN_MAX :: 256

GruKernel :: struct {
    kernel: Kernel, // gx (read), wh (read), bh (read), state (read_write), out (read_write), params (read)
}

GruKernelInit :: proc(d: ^Device, k: ^GruKernel) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= GRU_HIDDEN_MAX * 4, "the adapter is too small for the GRU")
    return KernelInit(d, &k.kernel, GRU_WGSL, "main", {.Read, .Read, .Read, .Read_Write, .Read_Write, .Read})
}

GruKernelFinit :: proc(k: ^GruKernel) {
    KernelFinit(&k.kernel)
}

Gru :: struct {
    params: Buffer,
    step:   Step,
}

// Buffers (f32): `gx` [streams][t][3h] the input side for the block (gate order r, z, n, b_ih included), `wh` [3][h][h] with `wh[g][k][u]` the weight
// from hidden unit k to the gate g of unit u (k major, so neighbouring threads read neighbouring words), `bh` [3h], `state` [streams][h] in and
// out (the h that continues into the next block), `out` [streams][t][h].
GruInit :: proc(d: ^Device, gru: ^Gru, k: GruKernel, gx, wh, bh, state, out: Buffer, h, t, streams: int) -> bool {
    assert(h >= 1 && h <= GRU_HIDDEN_MAX && t >= 1 && streams >= 1 && u32(streams) <= d.caps.max_workgroups)
    assert(gx.size >= u64(streams * t * 3 * h) * 4 && wh.size >= u64(3 * h * h) * 4 && bh.size >= u64(3 * h) * 4)
    assert(state.size >= u64(streams * h) * 4 && out.size >= u64(streams * t * h) * 4)
    gru^ = {}
    ok: bool
    gru.params, ok = BufferInit(d, 16)
    if !ok { return false }
    words := [4]u32{u32(h), u32(t), u32(streams), 0}
    BufferWriteSlice(d, gru.params, 0, words[:])
    if !StepInit(d, &gru.step, k.kernel, {gx, wh, bh, state, out, gru.params}, u32(streams)) { GruFinit(gru); return false }
    return true
}

GruFinit :: proc(gru: ^Gru) {
    StepFinit(&gru.step)
    BufferFinit(&gru.params)
    gru^ = {}
}

GruAdd :: proc(g: ^Graph, gru: Gru) -> bool {
    return GraphAdd(g, gru.step)
}

// The reference, f64 arithmetic, same layouts.
GruCpu :: proc(gx, wh, bh: []f32, state, out: []f32, h, t, streams: int) {
    hs := make([]f64, h, context.temp_allocator)
    sig :: proc(x: f64) -> f64 { return 1 / (1 + math.exp(-clamp(x, -40, 40))) }
    for b in 0 ..< streams {
        for u in 0 ..< h { hs[u] = f64(state[b * h + u]) }
        for step in 0 ..< t {
            base := (b * t + step) * 3 * h
            next := make([]f64, h, context.temp_allocator)
            for u in 0 ..< h {
                ar, az, an: f64
                for k in 0 ..< h {
                    ar += f64(wh[k * h + u]) * hs[k]
                    az += f64(wh[h * h + k * h + u]) * hs[k]
                    an += f64(wh[2 * h * h + k * h + u]) * hs[k]
                }
                r := sig(f64(gx[base + u]) + ar + f64(bh[u]))
                z := sig(f64(gx[base + h + u]) + az + f64(bh[h + u]))
                n := math.tanh(clamp(f64(gx[base + 2 * h + u]) + r * (an + f64(bh[2 * h + u])), -20, 20))
                next[u] = (1 - z) * n + z * hs[u]
            }
            for u in 0 ..< h { hs[u] = next[u]; out[(b * t + step) * h + u] = f32(next[u]) }
        }
        for u in 0 ..< h { state[b * h + u] = f32(hs[u]) }
    }
}

@(private)
GRU_WGSL :: `
struct Params { h: u32, t: u32, streams: u32 }
@group(0) @binding(0) var<storage, read> gx: array<f32>;
@group(0) @binding(1) var<storage, read> wh: array<f32>;
@group(0) @binding(2) var<storage, read> bh: array<f32>;
@group(0) @binding(3) var<storage, read_write> state: array<f32>;
@group(0) @binding(4) var<storage, read_write> result: array<f32>;
@group(0) @binding(5) var<storage, read> p: Params;
var<workgroup> hs: array<f32, 256>;
fn sigmoid(x: f32) -> f32 { return 1.0 / (1.0 + exp(-clamp(x, -40.0, 40.0))); }
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let u = lid.x;
    let h = p.h;
    let b = wid.x;
    let live = u < h;
    if (live) { hs[u] = state[b * h + u]; }
    workgroupBarrier();
    let hh = h * h;
    for (var st = 0u; st < p.t; st++) {
        var hu = 0.0;
        if (live) {
            var ar = 0.0;
            var az = 0.0;
            var an = 0.0;
            for (var k = 0u; k < h; k++) {
                let hk = hs[k];
                ar += wh[k * h + u] * hk;
                az += wh[hh + k * h + u] * hk;
                an += wh[2u * hh + k * h + u] * hk;
            }
            let base = (b * p.t + st) * 3u * h;
            let r = sigmoid(gx[base + u] + ar + bh[u]);
            let z = sigmoid(gx[base + h + u] + az + bh[h + u]);
            let n = tanh(clamp(gx[base + 2u * h + u] + r * (an + bh[2u * h + u]), -20.0, 20.0));
            hu = (1.0 - z) * n + z * hs[u];
        }
        // Everyone has read the old h before anyone writes the new one.
        workgroupBarrier();
        if (live) {
            hs[u] = hu;
            result[(b * p.t + st) * h + u] = hu;
        }
        workgroupBarrier();
    }
    if (live) { state[b * h + u] = hs[u]; }
}
`
