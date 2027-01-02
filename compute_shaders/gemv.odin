#+build !js
package compute

import "core:fmt"
import "core:math"
import "core:strings"

// y[m x n] = act(x[m x k] * W[k x n] + bias[n]) for a few rows (m of 1 to 32: one sample, or a small batch, through a layer). With so few rows
// every weight is read once and used m times, so the work is bandwidth bound, and the 64 x 64 tile kernel of `matmul.odin` (16 workgroups for a
// 1024 wide layer, 26 GB/s) leaves the memory system idle. Here a workgroup is 32 columns by 8 slices of k, so a row of the weights is read
// coalesced by 32 neighbours, k is also cut into chunks over the grid's second axis (enough workgroups to fill the GPU), and a second dispatch
// adds the chunks and applies the bias and the activation. The weights are the same row major k x n matrix `Matmul` takes as B.

GEMV_ROWS_MAX :: 32
GEMV_ROWS_GROUP :: 8 // rows a workgroup carries in registers; more rows are more workgroups over the same columns
GEMV_TARGET_WORKGROUPS :: 256

GemvPath :: enum {
    Auto,
    Scalar,
    Wide,
    Int4, // the weights are nibbles packed by `GemvPackInt4` (four columns of two rows to a word) with a scale for each column (n a multiple of 4, k even): an eighth of the bytes
    Int8, // the weights are bytes packed by `GemvPackInt8` (four columns of a row to a word) with a scale for each column (n a multiple of 4): a quarter of the bytes
    Half, // the weights are halves packed by `GemvPackWeights` (n a multiple of 4): half the bytes, read with `unpack2x16float`
}

GemvKernel :: struct {
    partial: Kernel, // x (read), w (read), partial (read_write), params (read)
    half:    Kernel, // the wide kernel over half precision weights
    wide:    Kernel, // the same bindings, a thread owns four neighbouring columns and reads the weights as vec4 (n a multiple of 4)
    reduce:  Kernel, // partial (read), bias (read), y (read_write), params (read)
    wide4:   Kernel, // `wide` and `half` for k a multiple of 4: x is read as vec4 (four k of a row in one load, a third of the load instructions)
    half4:   Kernel,
    int8:    Kernel, // the same with a fifth binding, the scale of each column; int8_4 for k a multiple of 4
    int8_4:  Kernel,
    int4:    Kernel, // as int8, the weights are nibbles
    int4_4:  Kernel,
    wide4_ln, half4_ln, int8_4_ln: Kernel, // the x4 kernels that layer normalise their input row first (`GemvNorm`)
    rows:    int,    // rows a workgroup of the vec4 and half kernels carries in registers (a multiple of 4)
}

// `rows`: rows of the vec4 and half kernels a workgroup carries (4, 8 or 12; more rows are more workgroups over the same columns).
GemvKernelInit :: proc(d: ^Device, k: ^GemvKernel, rows: int = GEMV_ROWS_GROUP) -> bool {
    assert(rows >= 4 && rows % 4 == 0 && rows <= 16)
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= 8192, "the adapter is too small for the GEMV")
    if !KernelInit(d, &k.partial, GEMV_WGSL, "partial_main", {.Read, .Read, .Read_Write, .Read}) { return false }
    if !KernelInit(d, &k.reduce, GEMV_WGSL, "reduce_main", {.Read, .Read, .Read_Write, .Read}) { GemvKernelFinit(k); return false }
    k.rows = rows
    if !KernelInit(d, &k.wide, gemvWideSource(rows, false, false), "partial_main", {.Read, .Read, .Read_Write, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.half, gemvWideSource(rows, true, false), "partial_main", {.Read, .Read, .Read_Write, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.wide4, gemvWideSource(rows, false, true), "partial_main", {.Read, .Read, .Read_Write, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.half4, gemvWideSource(rows, true, true), "partial_main", {.Read, .Read, .Read_Write, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.int8, gemvWideSource(rows, false, false, true), "partial_main", {.Read, .Read, .Read_Write, .Read, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.int8_4, gemvWideSource(rows, false, true, true), "partial_main", {.Read, .Read, .Read_Write, .Read, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.int4, gemvWideSource(rows, false, false, false, true), "partial_main", {.Read, .Read, .Read_Write, .Read, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.int4_4, gemvWideSource(rows, false, true, false, true), "partial_main", {.Read, .Read, .Read_Write, .Read, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.wide4_ln, gemvWideSource(rows, false, true, false, false, true), "partial_main", {.Read, .Read, .Read_Write, .Read, .Read, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.half4_ln, gemvWideSource(rows, true, true, false, false, true), "partial_main", {.Read, .Read, .Read_Write, .Read, .Read, .Read}) { GemvKernelFinit(k); return false }
    if !KernelInit(d, &k.int8_4_ln, gemvWideSource(rows, false, true, true, false, true), "partial_main", {.Read, .Read, .Read_Write, .Read, .Read, .Read, .Read}) { GemvKernelFinit(k); return false }
    return true
}

GemvKernelFinit :: proc(k: ^GemvKernel) {
    KernelFinit(&k.partial)
    KernelFinit(&k.wide)
    KernelFinit(&k.half)
    KernelFinit(&k.wide4)
    KernelFinit(&k.half4)
    KernelFinit(&k.int8)
    KernelFinit(&k.int8_4)
    KernelFinit(&k.int4)
    KernelFinit(&k.int4_4)
    KernelFinit(&k.wide4_ln)
    KernelFinit(&k.half4_ln)
    KernelFinit(&k.int8_4_ln)
    KernelFinit(&k.reduce)
}

// The input row is layer normalised inside the first step (every workgroup finds the mean and the variance of the whole row itself, as the softmax of
// `DecodeAttention` does), so the norm is no step of its own: one dependent step less, about 1.5 microseconds. m = 1, k a multiple of 4, the wide, half
// or int8 paths. `x` is the row before the norm.
GemvNorm :: struct {
    gamma, beta: Buffer, // [k]
    eps:         f32,
}

Gemv :: struct {
    params:  Buffer,
    partial: Buffer, // chunks * m * n floats
    steps:   [2]Step,
}

// The weights of an `.Int8` GEMV: `plain` is k x n f32 row major; each column gets the scale max |w| / 127 (`scales`, n floats), its weights are rounded
// to bytes in -127 to 127 and four columns of a row share a word (the lowest column in the lowest byte): `packed` takes k * n / 4 words. `rounded`
// (k * n, or nil) gets the weights as the kernel sees them (byte times scale), which a reference must use.
GemvPackInt8 :: proc(plain: []f32, packed: []f32, scales: []f32, rounded: []f32, n, kk: int) {
    assert(n % 4 == 0 && len(plain) >= n * kk && len(packed) >= n * kk / 4 && len(scales) >= n && (rounded == nil || len(rounded) >= n * kk))
    for c in 0 ..< n {
        biggest: f32
        for r in 0 ..< kk { biggest = max(biggest, abs(plain[r * n + c])) }
        scales[c] = biggest > 0 ? biggest / 127 : 1
    }
    for r in 0 ..< kk {
        for c4 in 0 ..< n / 4 {
            word: u32
            for j in 0 ..< 4 {
                c := c4 * 4 + j
                q := clamp(int(math.round(plain[r * n + c] / scales[c])), -127, 127)
                word |= u32(u8(i8(q))) << u32(8 * j)
                if rounded != nil { rounded[r * n + c] = f32(q) * scales[c] }
            }
            packed[r * (n / 4) + c4] = transmute(f32)word
        }
    }
}

// The weights of an `.Int4` GEMV: as `GemvPackInt8` with nibbles in -7 to 7 (scale max |w| / 7) and k even: a word holds four columns of the rows 2p and
// 2p + 1 (row 2p in the low 16 bits, the lowest column in the lowest nibble); `packed` takes k * n / 8 words. One scale a column over the whole of k is
// coarse (a group scale would follow a column's changes better): the error is up to 7 % of a column's largest weight.
GemvPackInt4 :: proc(plain: []f32, packed: []f32, scales: []f32, rounded: []f32, n, kk: int) {
    assert(n % 4 == 0 && kk % 2 == 0 && len(plain) >= n * kk && len(packed) >= n * kk / 8 && len(scales) >= n && (rounded == nil || len(rounded) >= n * kk))
    for c in 0 ..< n {
        biggest: f32
        for r in 0 ..< kk { biggest = max(biggest, abs(plain[r * n + c])) }
        scales[c] = biggest > 0 ? biggest / 7 : 1
    }
    for p in 0 ..< kk / 2 {
        for c4 in 0 ..< n / 4 {
            word: u32
            for h in 0 ..< 2 {
                r := 2 * p + h
                for j in 0 ..< 4 {
                    c := c4 * 4 + j
                    q := clamp(int(math.round(plain[r * n + c] / scales[c])), -7, 7)
                    word |= u32(q & 15) << u32(16 * h + 4 * j)
                    if rounded != nil { rounded[r * n + c] = f32(q) * scales[c] }
                }
            }
            packed[p * (n / 4) + c4] = transmute(f32)word
        }
    }
}

// The weights of a `.Half` GEMV: `plain` is k x n f32 row major, `packed` (k * n / 2 words) holds two halves a word, the lower column in the low half.
GemvPackWeights :: proc(plain: []f32, packed: []f32, n, kk: int) {
    assert(n % 4 == 0 && len(plain) >= n * kk && len(packed) >= n * kk / 2)
    for i in 0 ..< n * kk / 2 {
        lo := transmute(u16)f16(plain[2 * i])
        hi := transmute(u16)f16(plain[2 * i + 1])
        packed[i] = transmute(f32)(u32(lo) | u32(hi) << 16)
    }
}

// `bias` is read only with `use_bias` (pass `x` otherwise). `y` is a buffer of its own. `path` picks the kernel: `.Auto` takes the vec4 one when n is a multiple of 4 and the matrix has at least 2^19 weights (below that its slices of k are too few and it is 1 to 2 microseconds slower), `.Scalar` and `.Wide` force one.
GemvInit :: proc(d: ^Device, gv: ^Gemv, k: GemvKernel, x, w, bias, y: Buffer, m, n, kk: int, use_bias: bool = false, act: Activation = .None, path: GemvPath = .Auto, scales: Buffer = {}, chunks_max: int = 0, norm: GemvNorm = {}) -> bool {
    assert(m >= 1 && m <= GEMV_ROWS_MAX && n > 0 && kk > 0)
    assert(x.size >= u64(m * kk) * 4 && w.size >= (path == .Int4 ? u64(kk * n) / 2 : u64(kk * n) * (path == .Int8 ? 1 : path == .Half ? 2 : 4)) && y.size >= u64(m * n) * 4 && (!use_bias || bias.size >= u64(n) * 4))
    assert((path != .Half && path != .Int8 && path != .Int4) || n % 4 == 0, "half, byte and nibble weights need n to be a multiple of 4")
    assert((path != .Int8 && path != .Int4) || scales.size >= u64(n) * 4, "byte and nibble weights need a scale for each column")
    assert(path != .Int4 || kk % 2 == 0, "nibble weights need an even k")
    normed := norm.gamma.size > 0
    assert(!normed || (m == 1 && kk % 4 == 0 && norm.gamma.size >= u64(kk) * 4 && norm.beta.size >= u64(kk) * 4 && path != .Scalar && path != .Int4), "a normalised input needs one row, k a multiple of 4 and a vec4 path")
    vec4 := path == .Half || path == .Int8 || path == .Int4 || (n % 4 == 0 && (path == .Wide || (path == .Auto && n * kk >= 1 << 19)))
    rows := vec4 ? k.rows : GEMV_ROWS_GROUP
    groups := (m + rows - 1) / rows
    columns := (vec4 ? (n / 4 + 31) / 32 : (n + 31) / 32) * groups
    want := clamp((GEMV_TARGET_WORKGROUPS + columns - 1) / columns, 1, max((kk + 63) / 64, 1))
    if chunks_max > 0 { want = min(want, chunks_max) } // 1: the first step alone holds the whole sum
    chunk := ((kk + want - 1) / want + 15) / 16 * 16 // a multiple of 16: the vec4 kernels read four k at a time, four slices
    chunks := (kk + chunk - 1) / chunk
    assert(u32(columns) <= d.caps.max_workgroups && u32(chunks) <= d.caps.max_workgroups)
    gv^ = {}
    ok: bool
    gv.params, ok = BufferInit(d, 36)
    if !ok { return false }
    gv.partial, ok = BufferInit(d, u64(chunks * m * n) * 4)
    if !ok { GemvFinit(gv); return false }
    words := [9]u32{u32(m), u32(n), u32(kk), use_bias ? 1 : 0, u32(act), u32(chunk), u32(chunks), u32(groups), transmute(u32)norm.eps}
    BufferWriteSlice(d, gv.params, 0, words[:])
    first: Kernel
    buffers: [7]Buffer
    count := 4
    buffers[0], buffers[1], buffers[2], buffers[3] = x, w, gv.partial, gv.params
    if path == .Int8 || path == .Int4 { buffers[4] = scales; count = 5 }
    if normed {
        buffers[count], buffers[count + 1] = norm.gamma, norm.beta
        count += 2
        first = path == .Int8 ? k.int8_4_ln : path == .Half ? k.half4_ln : k.wide4_ln
    } else {
        first = path == .Int4 ? (kk % 4 == 0 ? k.int4_4 : k.int4) : path == .Int8 ? (kk % 4 == 0 ? k.int8_4 : k.int8) : path == .Half ? (kk % 4 == 0 ? k.half4 : k.half) : vec4 ? (kk % 4 == 0 ? k.wide4 : k.wide) : k.partial
    }
    if !StepInit(d, &gv.steps[0], first, buffers[:count], u32(columns), u32(chunks)) { GemvFinit(gv); return false }
    if !StepInit(d, &gv.steps[1], k.reduce, {gv.partial, bias, y, gv.params}, u32((m * n + 63) / 64)) { GemvFinit(gv); return false }
    return true
}

GemvFinit :: proc(gv: ^Gemv) {
    StepFinit(&gv.steps[0])
    StepFinit(&gv.steps[1])
    BufferFinit(&gv.params)
    BufferFinit(&gv.partial)
    gv^ = {}
}

GemvAdd :: proc(g: ^Graph, gv: Gemv) -> bool {
    return GraphAdd(g, gv.steps[0]) && GraphAdd(g, gv.steps[1])
}

@(private)
GEMV_WGSL :: ACTIVATION_WGSL + `
struct Params { m: u32, n: u32, k: u32, use_bias: u32, act: u32, chunk: u32, chunks: u32, groups: u32 }
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read_write> c: array<f32>;
@group(0) @binding(3) var<storage, read> p: Params;
// [half][slice][column]: the partial sums of rows 0 to 3 and 4 to 7.
var<workgroup> red: array<vec4<f32>, 512>;
fn xrow(r: u32, kk: u32) -> f32 { return a[min(r, p.m - 1u) * p.k + kk]; }
@compute @workgroup_size(32, 8)
fn partial_main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    // The row group is the fast part of the workgroup index: the groups that read the same weights run together and share them through the cache.
    let rb = (wid.x % p.groups) * 8u;
    let nr = min(8u, p.m - rb);
    let col = (wid.x / p.groups) * 32u + lid.x;
    let begin = wid.y * p.chunk;
    let end = min(begin + p.chunk, p.k);
    var a0 = vec4<f32>(0.0);
    var a1 = vec4<f32>(0.0);
    if (col < p.n) {
        for (var kk = begin + lid.y; kk < end; kk += 8u) {
            let wv = b[kk * p.n + col];
            a0 += vec4<f32>(xrow(rb, kk), xrow(rb + 1u, kk), xrow(rb + 2u, kk), xrow(rb + 3u, kk)) * wv;
            if (nr > 4u) { a1 += vec4<f32>(xrow(rb + 4u, kk), xrow(rb + 5u, kk), xrow(rb + 6u, kk), xrow(rb + 7u, kk)) * wv; }
        }
    }
    red[lid.y * 32u + lid.x] = a0;
    red[(8u + lid.y) * 32u + lid.x] = a1;
    workgroupBarrier();
    if (lid.y == 0u && col < p.n) {
        var s0 = vec4<f32>(0.0);
        var s1 = vec4<f32>(0.0);
        for (var t = 0u; t < 8u; t++) {
            s0 += red[t * 32u + lid.x];
            s1 += red[(8u + t) * 32u + lid.x];
        }
        for (var r = 0u; r < nr; r++) {
            c[(wid.y * p.m + rb + r) * p.n + col] = select(s0[r], s1[r - 4u], r >= 4u);
        }
    }
}
// Here a is the partial sums, b the bias, c the result.
@compute @workgroup_size(64)
fn reduce_main(@builtin(global_invocation_id) gid: vec3<u32>) {
    let i = gid.x;
    if (i >= p.m * p.n) { return; }
    let r = i / p.n;
    let col = i % p.n;
    var v = 0.0;
    for (var kc = 0u; kc < p.chunks; kc++) { v += a[(kc * p.m + r) * p.n + col]; }
    if (p.use_bias != 0u) { v += b[col]; }
    c[i] = activate(v, p.act);
}
`

// The same as `partial_main` above, a thread owns four neighbouring columns (a vec4 load of the weights: a quarter of the load instructions, 16 bytes
// a lane), 32 columns of vec4 by 4 slices of k, and the reduction goes four rows at a time to keep the workgroup memory at 8 KB.
@(private)
GEMV_WIDE_HEAD :: `
struct Params { m: u32, n: u32, k: u32, use_bias: u32, act: u32, chunk: u32, chunks: u32, groups: u32, eps: f32 }
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(2) var<storage, read_write> c: array<f32>;
@group(0) @binding(3) var<storage, read> p: Params;
`

@(private)
GEMV_LOAD_F32 :: `
@group(0) @binding(1) var<storage, read> b: array<vec4<f32>>;
fn wload(row: u32, c4: u32, n4: u32) -> vec4<f32> { return b[row * n4 + c4]; }
`

@(private)
GEMV_LOAD_INT8 :: `
@group(0) @binding(1) var<storage, read> b: array<u32>;
fn wload(row: u32, c4: u32, n4: u32) -> vec4<f32> {
    let w = b[row * n4 + c4];
    return vec4<f32>(f32(bitcast<i32>(w << 24u) >> 24u), f32(bitcast<i32>(w << 16u) >> 24u), f32(bitcast<i32>(w << 8u) >> 24u), f32(bitcast<i32>(w) >> 24u));
}
`

@(private)
GEMV_LOAD_INT4 :: `
@group(0) @binding(1) var<storage, read> b: array<u32>;
fn wload(row: u32, c4: u32, n4: u32) -> vec4<f32> {
    let w = b[(row >> 1u) * n4 + c4];
    let s = (row & 1u) * 16u;
    return vec4<f32>(f32(bitcast<i32>(w << (28u - s)) >> 28u), f32(bitcast<i32>(w << (24u - s)) >> 28u), f32(bitcast<i32>(w << (20u - s)) >> 28u), f32(bitcast<i32>(w << (16u - s)) >> 28u));
}
`

@(private)
GEMV_LOAD_F16 :: `
@group(0) @binding(1) var<storage, read> b: array<vec2<u32>>;
fn wload(row: u32, c4: u32, n4: u32) -> vec4<f32> { let w = b[row * n4 + c4]; return vec4<f32>(unpack2x16float(w.x), unpack2x16float(w.y)); }
`

// The vec4 kernel for `rows` rows a workgroup (a multiple of 4), written out: the accumulators are named variables (an array of them cost 10x).
// `half`: the weights are packed halves. The text is built by hand, not with a format string: WGSL has its own `%`.
@(private)
gemvWideSource :: proc(rows: int, half: bool, x4: bool, int8: bool = false, int4: bool = false, lnorm: bool = false) -> string {
    assert(!lnorm || x4)
    b: strings.Builder
    strings.builder_init(&b, context.temp_allocator)
    number :: proc(i: int) -> string { return fmt.tprintf("%d", i) }
    defer_scale := int8 || int4
    if x4 {
        vec_head, _ := strings.replace_all(GEMV_WIDE_HEAD, "var<storage, read> a: array<f32>;", "var<storage, read> a: array<vec4<f32>>;", context.temp_allocator)
        strings.write_string(&b, vec_head)
    } else {
        strings.write_string(&b, GEMV_WIDE_HEAD)
    }
    if defer_scale { strings.write_string(&b, "@group(0) @binding(4) var<storage, read> sc: array<vec4<f32>>;\n") }
    if lnorm {
        first := defer_scale ? 5 : 4
        strings.write_string(&b, strings.concatenate({"@group(0) @binding(", number(first), ") var<storage, read> lg: array<vec4<f32>>;\n@group(0) @binding(", number(first + 1), ") var<storage, read> lb: array<vec4<f32>>;\nvar<workgroup> lred: array<f32, 256>;\n"}, context.temp_allocator))
    }
    if int4 { strings.write_string(&b, GEMV_LOAD_INT4) } else if int8 { strings.write_string(&b, GEMV_LOAD_INT8) } else { strings.write_string(&b, half ? GEMV_LOAD_F16 : GEMV_LOAD_F32) }
    head, _ := strings.replace_all(`
var<workgroup> red: array<vec4<f32>, 512>;
XROW
@compute @workgroup_size(32, 4)
fn partial_main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let n4 = p.n / 4u;
    let rb = (wid.x % p.groups) * ROWSu;
    let nr = min(ROWSu, p.m - rb);
    let c4 = (wid.x / p.groups) * 32u + lid.x;
    let begin = wid.y * p.chunk;
    let end = min(begin + p.chunk, p.k);
SCALE
LNORM`, "ROWS", number(rows), context.temp_allocator)
    head, _ = strings.replace_all(head, "SCALE", int8 || int4 ? "    let scv = select(vec4<f32>(0.0), sc[c4], c4 < n4);\n" : "", context.temp_allocator)
    head, _ = strings.replace_all(head, "LNORM", lnorm ? GEMV_NORM_PROLOGUE : "", context.temp_allocator)
    head, _ = strings.replace_all(head, "XROW", x4 ? "" : "fn xrow(r: u32, kk: u32) -> f32 { return a[r * p.k + kk]; }", context.temp_allocator)
    strings.write_string(&b, head)
    for r in 0 ..< rows {
        strings.write_string(&b, "    var r")
        strings.write_string(&b, number(r))
        strings.write_string(&b, " = vec4<f32>(0.0);\n")
    }
    if x4 {
        // Every thread takes four neighbouring k of each group of 16 (its slice of four), the x of a row as one vec4: chunk and k are multiples of 4.
        strings.write_string(&b, `    if (c4 < n4) {
        let k4 = p.k / 4u;
        for (var kk = begin + 4u * lid.y; kk < end; kk += 16u) {
            let w0 = wload(kk, c4, n4);
            let w1 = wload(kk + 1u, c4, n4);
            let w2 = wload(kk + 2u, c4, n4);
            let w3 = wload(kk + 3u, c4, n4);
            let g = kk / 4u;
            let x0 = a[rb * k4 + g];
            r0 += x0.x * w0 + x0.y * w1 + x0.z * w2 + x0.w * w3;
`)
        for r in 1 ..< rows {
            n := number(r)
            strings.write_string(&b, strings.concatenate({"            if (nr > ", n, "u) { let xv = a[(rb + ", n, "u) * k4 + g]; r", n, " += xv.x * w0 + xv.y * w1 + xv.z * w2 + xv.w * w3; }\n"}, context.temp_allocator))
        }
    } else {
        strings.write_string(&b, `    if (c4 < n4) {
        for (var kk = begin + lid.y; kk < end; kk += 4u) {
            let wv = wload(kk, c4, n4);
            r0 += xrow(rb, kk) * wv;
`)
        for r in 1 ..< rows {
            n := number(r)
            strings.write_string(&b, strings.concatenate({"            if (nr > ", n, "u) { r", n, " += xrow(rb + ", n, "u, kk) * wv; }\n"}, context.temp_allocator))
        }
    }
    strings.write_string(&b, strings.concatenate({`        }
    }
    for (var half = 0u; half < `, number(rows / 4), `u; half++) {
        // nr is the same for the whole workgroup, so leaving here is uniform control flow.
        if (half * 4u >= nr) { break; }
        {
            let at = (lid.y * 32u + lid.x) * 4u;
`}, context.temp_allocator))
    for h in 0 ..< rows / 4 {
        mul := int8 || int4 ? " * scv" : ""
        strings.write_string(&b, strings.concatenate({"            ", h == 0 ? "" : "else ", "if (half == ", number(h), "u) { red[at] = r", number(4 * h), mul, "; red[at + 1u] = r", number(4 * h + 1), mul, "; red[at + 2u] = r", number(4 * h + 2), mul, "; red[at + 3u] = r", number(4 * h + 3), mul, "; }\n"}, context.temp_allocator))
    }
    strings.write_string(&b, `        }
        workgroupBarrier();
        if (half * 4u < nr && lid.y == 0u && c4 < n4) {
            for (var j = 0u; j < 4u; j++) {
                let row = half * 4u + j;
                if (row < nr) {
                    var sum = vec4<f32>(0.0);
                    for (var t = 0u; t < 4u; t++) { sum += red[(t * 32u + lid.x) * 4u + j]; }
                    let o = (wid.y * p.m + rb + row) * p.n + c4 * 4u;
                    c[o] = sum.x;
                    c[o + 1u] = sum.y;
                    c[o + 2u] = sum.z;
                    c[o + 3u] = sum.w;
                }
            }
        }
        workgroupBarrier();
    }
}
`)
    source := strings.to_string(b)
    if lnorm { source, _ = strings.replace_all(source, "let x0 = a[rb * k4 + g];", "let x0 = (a[g] - vec4<f32>(mean)) * inv * lg[g] + lb[g];", context.temp_allocator) }
    return source
}

// The layer norm of the input row, inside the first step: every workgroup finds the mean and the variance (around the mean, as `Norm`) of the whole row.
@(private)
GEMV_NORM_PROLOGUE :: `
    let k4n = p.k / 4u;
    let tid = lid.y * 32u + lid.x;
    // One pass over the row: sums of (x - x0) and (x - x0)^2 with x0 the first value, so the variance does not lose its digits to a large mean.
    let shift = vec4<f32>(a[0].x);
    var part = vec2<f32>(0.0);
    for (var i = tid; i < k4n; i += 128u) { let v = a[i] - shift; part += vec2<f32>(v.x + v.y + v.z + v.w, dot(v, v)); }
    lred[tid] = part.x;
    lred[128u + tid] = part.y;
    workgroupBarrier();
    for (var s = 64u; s > 0u; s = s >> 1u) {
        if (tid < s) { lred[tid] += lred[tid + s]; lred[128u + tid] += lred[128u + tid + s]; }
        workgroupBarrier();
    }
    let dmean = lred[0] / f32(p.k);
    let mean = dmean + shift.x;
    let inv = 1.0 / sqrt(max(lred[128] / f32(p.k) - dmean * dmean, 0.0) + p.eps);
`

