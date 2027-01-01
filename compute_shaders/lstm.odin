#+build !js
package compute

// An LSTM over a block of samples, many independent streams at once, built like the GRU (`recurrent.odin`): one workgroup a stream, one thread a
// hidden unit, h in workgroup memory, the cell state c in a register of the thread that owns the unit, two barriers a step, the input side
// (W_x x[t] + b_ih) one `Matmul` over the block into `gx`, the recurrent weights packed four hidden units to a vec4 (f32 or f16). PyTorch's LSTM:
// i, f, o = sigmoid(...), g = tanh(...), c' = f c + i g, h' = o tanh(c'), gate order i, f, g, o.

import "core:math"
import "core:strings"

LSTM_HIDDEN_MAX :: 256

LstmKernel :: struct {
    kernel:  Kernel, // gx (read), wh (read), bh (read), state (read_write), out (read_write), params (read)
    weights: GruWeights,
}

LstmKernelInit :: proc(d: ^Device, k: ^LstmKernel, weights: GruWeights = .F32) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= LSTM_HIDDEN_MAX * 4, "the adapter is too small for the LSTM")
    k.weights = weights
    source := strings.concatenate({GRU_WGSL_HEAD, weights == .F16 ? GRU_WGSL_LOAD_F16 : GRU_WGSL_LOAD_F32, LSTM_WGSL_BODY}, context.temp_allocator)
    return KernelInit(d, &k.kernel, source, "main", {.Read, .Read, .Read, .Read_Write, .Read_Write, .Read})
}

LstmKernelFinit :: proc(k: ^LstmKernel) {
    KernelFinit(&k.kernel)
}

Lstm :: struct {
    params: Buffer,
    step:   Step,
}

LstmWeightWords :: proc(h: int, weights: GruWeights = .F32) -> int {
    return GatesWeightWords(h, 4, weights)
}

// `plain` is [4][h][h], `plain[g][k][u]` the weight from hidden unit k to the gate g of unit u.
LstmPackWeights :: proc(plain: []f32, packed: []f32, h: int, weights: GruWeights = .F32) {
    GatesPackWeights(plain, packed, h, 4, weights)
}

// Buffers (f32): `gx` [streams][t][4h] the input side for the block (gate order i, f, g, o, b_ih included), `wh` packed by `LstmPackWeights`,
// `bh` [4h], `state` [streams][2h] in and out (h, then c: what continues into the next block), `out` [streams][t][h].
LstmInit :: proc(d: ^Device, lstm: ^Lstm, k: LstmKernel, gx, wh, bh, state, out: Buffer, h, t, streams: int) -> bool {
    assert(h >= 1 && h <= LSTM_HIDDEN_MAX && t >= 1 && streams >= 1 && u32(streams) <= d.caps.max_workgroups)
    assert(gx.size >= u64(streams * t * 4 * h) * 4 && wh.size >= u64(LstmWeightWords(h, k.weights)) * 4 && bh.size >= u64(4 * h) * 4)
    assert(state.size >= u64(streams * 2 * h) * 4 && out.size >= u64(streams * t * h) * 4)
    lstm^ = {}
    ok: bool
    lstm.params, ok = BufferInit(d, 16)
    if !ok { return false }
    words := [4]u32{u32(h), u32(t), u32(streams), 0}
    BufferWriteSlice(d, lstm.params, 0, words[:])
    if !StepInit(d, &lstm.step, k.kernel, {gx, wh, bh, state, out, lstm.params}, u32(streams)) { LstmFinit(lstm); return false }
    return true
}

LstmFinit :: proc(lstm: ^Lstm) {
    StepFinit(&lstm.step)
    BufferFinit(&lstm.params)
    lstm^ = {}
}

LstmAdd :: proc(g: ^Graph, lstm: Lstm) -> bool {
    return GraphAdd(g, lstm.step)
}

// The reference, f64 arithmetic, plain weight layout.
LstmCpu :: proc(gx, wh, bh: []f32, state, out: []f32, h, t, streams: int) {
    hs, cs, next := make([]f64, h, context.temp_allocator), make([]f64, h, context.temp_allocator), make([]f64, h, context.temp_allocator)
    sig :: proc(x: f64) -> f64 { return 1 / (1 + math.exp(-clamp(x, -40, 40))) }
    for b in 0 ..< streams {
        for u in 0 ..< h { hs[u] = f64(state[b * 2 * h + u]); cs[u] = f64(state[b * 2 * h + h + u]) }
        for step in 0 ..< t {
            base := (b * t + step) * 4 * h
            for u in 0 ..< h {
                a: [4]f64
                for g in 0 ..< 4 {
                    acc: f64
                    for k in 0 ..< h { acc += f64(wh[g * h * h + k * h + u]) * hs[k] }
                    a[g] = acc + f64(gx[base + g * h + u]) + f64(bh[g * h + u])
                }
                ig, fg, gg, og := sig(a[0]), sig(a[1]), math.tanh(clamp(a[2], -20, 20)), sig(a[3])
                cs[u] = fg * cs[u] + ig * gg
                next[u] = og * math.tanh(clamp(cs[u], -20, 20))
            }
            for u in 0 ..< h { hs[u] = next[u]; out[(b * t + step) * h + u] = f32(next[u]) }
        }
        for u in 0 ..< h { state[b * 2 * h + u] = f32(hs[u]); state[b * 2 * h + h + u] = f32(cs[u]) }
    }
}

@(private)
LSTM_WGSL_BODY :: `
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
    var c = 0.0;
    if (u < 64u) { hs[u] = vec4<f32>(0.0); }
    workgroupBarrier();
    if (live) {
        hs[quad][lane] = state[b * 2u * h + u];
        c = state[b * 2u * h + h + u];
    }
    workgroupBarrier();
    let gstride = hp * h;
    for (var st = 0u; st < p.t; st++) {
        var hu = 0.0;
        if (live) {
            var ai = vec4<f32>(0.0);
            var af = vec4<f32>(0.0);
            var ag = vec4<f32>(0.0);
            var ao = vec4<f32>(0.0);
            for (var k = 0u; k < hp; k++) {
                let hk = hs[k];
                let at = k * h + u;
                ai += wload(at) * hk;
                af += wload(gstride + at) * hk;
                ag += wload(2u * gstride + at) * hk;
                ao += wload(3u * gstride + at) * hk;
            }
            let base = (b * p.t + st) * 4u * h;
            let si = ai.x + ai.y + ai.z + ai.w;
            let sf = af.x + af.y + af.z + af.w;
            let sg = ag.x + ag.y + ag.z + ag.w;
            let so = ao.x + ao.y + ao.z + ao.w;
            let ig = sigmoid(gx[base + u] + si + bh[u]);
            let fg = sigmoid(gx[base + h + u] + sf + bh[h + u]);
            let gg = tanh(clamp(gx[base + 2u * h + u] + sg + bh[2u * h + u], -20.0, 20.0));
            let og = sigmoid(gx[base + 3u * h + u] + so + bh[3u * h + u]);
            c = fg * c + ig * gg;
            hu = og * tanh(clamp(c, -20.0, 20.0));
        }
        // Everyone has read the old h before anyone writes the new one.
        workgroupBarrier();
        if (live) {
            hs[quad][lane] = hu;
            result[(b * p.t + st) * h + u] = hu;
        }
        workgroupBarrier();
    }
    if (live) {
        state[b * 2u * h + u] = hs[quad][lane];
        state[b * 2u * h + h + u] = c;
    }
}
`
