#+build !js
package compute

// A GRU over a block of samples, many independent streams at once (voices, channels, a batch of effects): the recurrence h[t] = f(h[t - 1]) is
// sequential in t, so one workgroup runs one stream through the whole block, one thread a hidden unit, with h in workgroup memory and two barriers a
// step. The input side (W_x x[t] + b_ih for every t of the block, which needs no h) is not in this kernel: it is one `Matmul` over all the rows of
// the block, into `gx`, so the sequential part is only the H x 3H product with h. PyTorch's GRU: r, z = sigmoid(gx + W_h h + b_h),
// n = tanh(gx_n + r * (W_h,n h + b_h,n)), h' = (1 - z) n + z h, gate order r, z, n.

import "core:math"
import "core:strings"

GRU_HIDDEN_MAX :: 256

// How the recurrent weights are stored: F16 halves the bytes read a step (the weights are what the step time is made of from h 64 up) and is
// read with `unpack2x16float`, so it needs no shader feature; the arithmetic stays f32, only the weights are rounded to half precision.
GruWeights :: enum {
    F32,
    F16,
}

GruKernel :: struct {
    kernel:  Kernel, // gx (read), wh (read), bh (read), state (read_write), out (read_write), params (read)
    weights: GruWeights,
}

GruKernelInit :: proc(d: ^Device, k: ^GruKernel, weights: GruWeights = .F32) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= GRU_HIDDEN_MAX * 4, "the adapter is too small for the GRU")
    k.weights = weights
    source := strings.concatenate({GRU_WGSL_HEAD, weights == .F16 ? GRU_WGSL_LOAD_F16 : GRU_WGSL_LOAD_F32, GRU_WGSL_BODY}, context.temp_allocator)
    return KernelInit(d, &k.kernel, source, "main", {.Read, .Read, .Read, .Read_Write, .Read_Write, .Read})
}

GruKernelFinit :: proc(k: ^GruKernel) {
    KernelFinit(&k.kernel)
}

Gru :: struct {
    params: Buffer,
    step:   Step,
}

// Buffers (f32): `gx` [streams][t][3h] the input side for the block (gate order r, z, n, b_ih included), `wh` the recurrent weights packed by
// `GruPackWeights` (`GruWeightWords(h, weights)` words: four hidden units k of one weight in one vec4, so a thread reads 16 bytes and neighbouring threads
// neighbouring vec4s), `bh` [3h], `state` [streams][h] in and out (the h that continues into the next block), `out` [streams][t][h].
GruInit :: proc(d: ^Device, gru: ^Gru, k: GruKernel, gx, wh, bh, state, out: Buffer, h, t, streams: int) -> bool {
    assert(h >= 1 && h <= GRU_HIDDEN_MAX && t >= 1 && streams >= 1 && u32(streams) <= d.caps.max_workgroups)
    assert(gx.size >= u64(streams * t * 3 * h) * 4 && wh.size >= u64(GruWeightWords(h, k.weights)) * 4 && bh.size >= u64(3 * h) * 4)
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

GruWeightWords :: proc(h: int, weights: GruWeights = .F32) -> int {
    return GatesWeightWords(h, 3, weights)
}

// The same for a recurrent layer with `gates` gates (3 for the GRU, 4 for the LSTM).
GatesWeightWords :: proc(h, gates: int, weights: GruWeights) -> int {
    return gates * ((h + 3) / 4) * h * (weights == .F16 ? 2 : 4)
}

// `plain` is [3][h][h] with `plain[g][k][u]` the weight from hidden unit k to the gate g of unit u; `packed` (GruWeightWords(h) words) is
// [3][ceil(h / 4)][h] vec4s, component j of the vec4 (k4, u) the weight from unit 4 * k4 + j (zero past h).
// With `.F16` a vec4 is two words of two halves each (the lower k in the low half); `packed` is then the words, viewed as f32 bits.
GruPackWeights :: proc(plain: []f32, packed: []f32, h: int, weights: GruWeights = .F32) {
    GatesPackWeights(plain, packed, h, 3, weights)
}

GatesPackWeights :: proc(plain: []f32, packed: []f32, h, gates: int, weights: GruWeights) {
    hp := (h + 3) / 4
    assert(len(plain) >= gates * h * h && len(packed) >= GatesWeightWords(h, gates, weights))
    at :: proc(plain: []f32, h, g, k, u: int) -> f32 { return k < h ? plain[g * h * h + k * h + u] : 0 }
    for g in 0 ..< gates {
        for k4 in 0 ..< hp {
            for u in 0 ..< h {
                base := (g * hp + k4) * h + u
                if weights == .F16 {
                    for pair in 0 ..< 2 {
                        lo := transmute(u16)f16(at(plain, h, g, 4 * k4 + 2 * pair, u))
                        hi := transmute(u16)f16(at(plain, h, g, 4 * k4 + 2 * pair + 1, u))
                        packed[base * 2 + pair] = transmute(f32)(u32(lo) | u32(hi) << 16)
                    }
                } else {
                    for j in 0 ..< 4 { packed[base * 4 + j] = at(plain, h, g, 4 * k4 + j, u) }
                }
            }
        }
    }
}

// The weights as the f16 kernel sees them, for the CPU reference.
GruRoundWeights :: proc(plain: []f32) {
    for &v in plain { v = f32(f16(v)) }
}

// The reference, f64 arithmetic, plain weight layout.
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
GRU_WGSL_HEAD :: `
struct Params { h: u32, t: u32, streams: u32 }
@group(0) @binding(0) var<storage, read> gx: array<f32>;
@group(0) @binding(2) var<storage, read> bh: array<f32>;
@group(0) @binding(3) var<storage, read_write> state: array<f32>;
@group(0) @binding(4) var<storage, read_write> result: array<f32>;
@group(0) @binding(5) var<storage, read> p: Params;
`

@(private)
GRU_WGSL_LOAD_F32 :: `
@group(0) @binding(1) var<storage, read> wh: array<vec4<f32>>;
fn wload(i: u32) -> vec4<f32> { return wh[i]; }
`

@(private)
GRU_WGSL_LOAD_F16 :: `
@group(0) @binding(1) var<storage, read> wh: array<vec2<u32>>;
fn wload(i: u32) -> vec4<f32> { let w = wh[i]; return vec4<f32>(unpack2x16float(w.x), unpack2x16float(w.y)); }
`

@(private)
GRU_WGSL_BODY :: `
var<workgroup> hs: array<vec4<f32>, 64>;
fn sigmoid(x: f32) -> f32 { return 1.0 / (1.0 + exp(-clamp(x, -40.0, 40.0))); }
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let u = lid.x;
    let h = p.h;
    let b = wid.x;
    let live = u < h;
    let hp = (h + 3u) / 4u;
    let lane = u & 3u;
    let quad = u >> 2u;
    if (u < 64u) { hs[u] = vec4<f32>(0.0); }
    workgroupBarrier();
    if (live) { hs[quad][lane] = state[b * h + u]; }
    workgroupBarrier();
    let gstride = hp * h;
    for (var st = 0u; st < p.t; st++) {
        var hu = 0.0;
        if (live) {
            var ar = vec4<f32>(0.0);
            var az = vec4<f32>(0.0);
            var an = vec4<f32>(0.0);
            for (var k = 0u; k < hp; k++) {
                let hk = hs[k];
                let at = k * h + u;
                ar += wload(at) * hk;
                az += wload(gstride + at) * hk;
                an += wload(2u * gstride + at) * hk;
            }
            let sr = ar.x + ar.y + ar.z + ar.w;
            let sz = az.x + az.y + az.z + az.w;
            let sn = an.x + an.y + an.z + an.w;
            let base = (b * p.t + st) * 3u * h;
            let r = sigmoid(gx[base + u] + sr + bh[u]);
            let z = sigmoid(gx[base + h + u] + sz + bh[h + u]);
            let n = tanh(clamp(gx[base + 2u * h + u] + r * (sn + bh[2u * h + u]), -20.0, 20.0));
            hu = (1.0 - z) * n + z * hs[quad][lane];
        }
        // Everyone has read the old h before anyone writes the new one.
        workgroupBarrier();
        if (live) {
            hs[quad][lane] = hu;
            result[(b * p.t + st) * h + u] = hu;
        }
        workgroupBarrier();
    }
    if (live) { state[b * h + u] = hs[quad][lane]; }
}
`
