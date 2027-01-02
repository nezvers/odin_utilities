#+build !js
package compute

// Attention for one query per head over a key value cache (one token generated at a time), three steps of one graph: the scores q . k_j (a workgroup
// takes 64 keys, four lanes a key), the softmax and the weighted sum of the values in pieces of the cache (a workgroup takes one piece of keys, the
// lanes of a vec4 column each; it finds the maximum and the sum of the valid scores itself, 16 KB of scores read again by every workgroup costs less
// than a step), and the sum of the pieces. `Attention` with one token does the same through
// the tile matmul, which at one row reads the cache at a small part of the memory's rate. q and the output are [heads][dim], K and V [heads][keys][dim]
// (the layout `Attention` uses, so the caches are shared), dim a multiple of 4 and at most 1024. Only the first `visible` keys are read.

import "core:math"

DECODE_ATTENTION_STEPS :: 3
DECODE_ATTENTION_TARGET_WORKGROUPS :: 256

DecodeAttentionKernel :: struct {
    scores: Kernel, // q (read), k (read), scores (read_write), params (read)
    pv:     Kernel, // scores (read), v (read), partial (read_write), params (read)
    reduce: Kernel, // partial (read), out (read_write), params (read)
}

DecodeAttentionKernelInit :: proc(d: ^Device, k: ^DecodeAttentionKernel) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= 4096, "the adapter is too small for the decode attention")
    k^ = {}
    if !KernelInit(d, &k.scores, DECODE_SCORES_WGSL, "scores_main", {.Read, .Read, .Read_Write, .Read}) { DecodeAttentionKernelFinit(k); return false }
    if !KernelInit(d, &k.pv, DECODE_PV_WGSL, "pv_main", {.Read, .Read, .Read_Write, .Read}) { DecodeAttentionKernelFinit(k); return false }
    if !KernelInit(d, &k.reduce, DECODE_REDUCE_WGSL, "reduce_main", {.Read, .Read_Write, .Read}) { DecodeAttentionKernelFinit(k); return false }
    return true
}

DecodeAttentionKernelFinit :: proc(k: ^DecodeAttentionKernel) {
    KernelFinit(&k.scores)
    KernelFinit(&k.pv)
    KernelFinit(&k.reduce)
}

DecodeAttention :: struct {
    params:  Buffer,
    scores:  Buffer,
    partial: Buffer, // chunks * heads * dim floats
    steps:   [3]Step, // scores, pv (with the softmax), reduce
    keys:    int,
}

// `keys` is the capacity of the cache; the valid count comes from `DecodeAttentionSetKeys` (all of them until then).
DecodeAttentionInit :: proc(d: ^Device, da: ^DecodeAttention, k: DecodeAttentionKernel, q, kk, v, out: Buffer, heads, keys, dim: int) -> bool {
    assert(heads > 0 && keys > 0 && dim > 0 && dim % 4 == 0 && dim <= 1024)
    assert(q.size >= u64(heads * dim) * 4 && out.size >= u64(heads * dim) * 4 && kk.size >= u64(heads * keys * dim) * 4 && v.size >= u64(heads * keys * dim) * 4)
    d4 := dim / 4
    want := clamp((DECODE_ATTENTION_TARGET_WORKGROUPS + heads - 1) / heads, 1, max((keys + 31) / 32, 1))
    chunk := (keys + want - 1) / want
    chunks := (keys + chunk - 1) / chunk
    assert(u32(chunks) <= d.caps.max_workgroups && u32(heads) <= d.caps.max_workgroups && u32((keys + 63) / 64) <= d.caps.max_workgroups)
    da^ = {}
    da.keys = keys
    ok: bool
    da.params, ok = BufferInit(d, 32)
    if !ok { return false }
    da.scores, ok = BufferInit(d, u64(heads * keys) * 4)
    if !ok { DecodeAttentionFinit(da); return false }
    da.partial, ok = BufferInit(d, u64(chunks * heads * dim) * 4)
    if !ok { DecodeAttentionFinit(da); return false }
    words := [8]u32{u32(heads), u32(keys), u32(d4), u32(keys), u32(chunk), u32(chunks), transmute(u32)(1 / math.sqrt(f32(dim))), 0}
    BufferWriteSlice(d, da.params, 0, words[:])
    if !StepInit(d, &da.steps[0], k.scores, {q, kk, da.scores, da.params}, u32((keys + 63) / 64), u32(heads)) { DecodeAttentionFinit(da); return false }
    if !StepInit(d, &da.steps[1], k.pv, {da.scores, v, da.partial, da.params}, u32(chunks), u32(heads)) { DecodeAttentionFinit(da); return false }
    if !StepInit(d, &da.steps[2], k.reduce, {da.partial, out, da.params}, u32((heads * d4 + 63) / 64)) { DecodeAttentionFinit(da); return false }
    return true
}

DecodeAttentionFinit :: proc(da: ^DecodeAttention) {
    for &s in da.steps { StepFinit(&s) }
    BufferFinit(&da.params)
    BufferFinit(&da.scores)
    BufferFinit(&da.partial)
    da^ = {}
}

// The first `count` keys are valid from the next run of the graph on (1 to the capacity; 0 is all of them).
DecodeAttentionSetKeys :: proc(d: ^Device, da: DecodeAttention, count: int) {
    assert(count >= 0 && count <= da.keys)
    visible: [1]u32 = {u32(count == 0 ? da.keys : count)}
    BufferWriteSlice(d, da.params, 12, visible[:])
}

DecodeAttentionAdd :: proc(g: ^Graph, da: DecodeAttention) -> bool {
    return GraphAdd(g, da.steps[0]) && GraphAdd(g, da.steps[1]) && GraphAdd(g, da.steps[2])
}

@(private)
DECODE_HEAD :: `
struct Params { heads: u32, keys: u32, d4: u32, visible: u32, chunk: u32, chunks: u32, scale: f32, pad: u32 }
`

// Four lanes to a key, 64 keys to a workgroup: lane l takes the vec4 columns l, l + 4, ... of the key's row and the four partial sums meet in
// workgroup memory. A key past the valid ones adds nothing and writes nothing (every thread still reaches the barrier).
@(private)
DECODE_SCORES_WGSL :: DECODE_HEAD + `
@group(0) @binding(0) var<storage, read> q: array<vec4<f32>>;
@group(0) @binding(1) var<storage, read> kk: array<vec4<f32>>;
@group(0) @binding(2) var<storage, read_write> s: array<f32>;
@group(0) @binding(3) var<storage, read> p: Params;
var<workgroup> red: array<f32, 256>;
@compute @workgroup_size(256)
fn scores_main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let t = lid.x;
    let l = t % 4u;
    let key = wid.x * 64u + t / 4u;
    let h = wid.y;
    var acc = 0.0;
    let live = key < p.visible;
    if (live) {
        let kb = (h * p.keys + key) * p.d4;
        let qb = h * p.d4;
        for (var i = l; i < p.d4; i += 4u) { acc += dot(q[qb + i], kk[kb + i]); }
    }
    red[t] = acc;
    workgroupBarrier();
    if (live && l == 0u) { s[h * p.keys + key] = (red[t] + red[t + 1u] + red[t + 2u] + red[t + 3u]) * p.scale; }
}
`

// A workgroup takes one piece of the keys of one head: first the maximum and the sum of exp over all valid scores of the head (every workgroup of
// the head does it, so no step lies between), then the thread owns one vec4 column and every (256 / d4) th key, the slices meet in workgroup memory.
@(private)
DECODE_PV_WGSL :: DECODE_HEAD + `
@group(0) @binding(0) var<storage, read> sc: array<f32>;
@group(0) @binding(1) var<storage, read> v: array<vec4<f32>>;
@group(0) @binding(2) var<storage, read_write> part: array<vec4<f32>>;
@group(0) @binding(3) var<storage, read> p: Params;
var<workgroup> red: array<vec4<f32>, 256>;
var<workgroup> rf: array<f32, 256>;
fn bmax(x: f32, t: u32) -> f32 {
    rf[t] = x;
    workgroupBarrier();
    for (var s = 128u; s > 0u; s = s >> 1u) {
        if (t < s) { rf[t] = max(rf[t], rf[t + s]); }
        workgroupBarrier();
    }
    let r = rf[0];
    workgroupBarrier();
    return r;
}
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
fn pv_main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let t = lid.x;
    let h = wid.y;
    let sb = h * p.keys;
    var mx = -3.0e38;
    for (var key = t; key < p.visible; key += 256u) { mx = max(mx, sc[sb + key]); }
    mx = bmax(mx, t);
    var total = 0.0;
    for (var key = t; key < p.visible; key += 256u) { total += exp(sc[sb + key] - mx); }
    let inv = 1.0 / bsum(total, t);
    let c = t % p.d4;
    let sl = t / p.d4;
    let slices = 256u / p.d4;
    let kbeg = wid.x * p.chunk;
    let kend = min(min(kbeg + p.chunk, p.keys), p.visible);
    var acc = vec4<f32>(0.0);
    if (sl < slices) {
        for (var key = kbeg + sl; key < kend; key += slices) { acc += exp(sc[sb + key] - mx) * inv * v[(sb + key) * p.d4 + c]; }
    }
    red[t] = acc;
    workgroupBarrier();
    if (t < p.d4) {
        var sum = vec4<f32>(0.0);
        for (var j = 0u; j < slices; j++) { sum += red[j * p.d4 + t]; }
        part[(wid.x * p.heads + h) * p.d4 + t] = sum;
    }
}
`

@(private)
DECODE_REDUCE_WGSL :: DECODE_HEAD + `
@group(0) @binding(0) var<storage, read> part: array<vec4<f32>>;
@group(0) @binding(1) var<storage, read_write> o: array<vec4<f32>>;
@group(0) @binding(2) var<storage, read> p: Params;
@compute @workgroup_size(64)
fn reduce_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i >= p.heads * p.d4) { return; }
    var sum = vec4<f32>(0.0);
    for (var ch = 0u; ch < p.chunks; ch++) { sum += part[ch * p.heads * p.d4 + i]; }
    o[i] = sum;
}
`
