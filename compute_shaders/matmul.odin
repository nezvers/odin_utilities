#+build !js
package compute

// Matrix multiply, the workhorse of neural networks: C[m x n] = act(A[m x k] * B[k x n] + bias[n]), row major f32, one dispatch. Tiles of 64 x 64
// outputs per workgroup of 256 threads, each thread holds a 4 x 4 block of them in registers and walks k in steps of 16 through workgroup memory,
// so every value read from global memory is used 64 times. The bias and the activation are fused into the store (one less pass over C, which
// is what a layer does next anyway). Any m, n, k: the edges of the tiles read zeros and are not stored.

import "core:math"

MATMUL_TILE :: 64

Activation :: enum u32 {
    None,
    Relu,
    Gelu, // the tanh form
    Tanh,
}

MatmulKernel :: struct {
    kernel: Kernel, // a (read), b (read), bias (read), c (read_write), params (read)
}

MatmulKernelInit :: proc(d: ^Device, k: ^MatmulKernel) -> bool {
    assert(d.caps.max_invocations >= 256 && d.caps.max_workgroup_memory >= 8192, "the adapter is too small for the matrix multiply")
    return KernelInit(d, &k.kernel, MATMUL_WGSL, "main", {.Read, .Read, .Read, .Read_Write, .Read})
}

MatmulKernelFinit :: proc(k: ^MatmulKernel) {
    KernelFinit(&k.kernel)
}

Matmul :: struct {
    params: Buffer,
    step:   Step,
}

// `bias` holds n floats; without `use_bias` it is not read and any buffer of the kernel's read kind will do (pass `a`). `c` must be a buffer of
// its own: a dispatch never reads and writes one buffer.
MatmulInit :: proc(d: ^Device, mm: ^Matmul, k: MatmulKernel, a, b, bias, c: Buffer, m, n, kk: int, use_bias: bool = false, act: Activation = .None) -> bool {
    assert(m > 0 && n > 0 && kk > 0)
    assert(a.size >= u64(m * kk) * 4 && b.size >= u64(kk * n) * 4 && c.size >= u64(m * n) * 4 && (!use_bias || bias.size >= u64(n) * 4))
    tiles_x, tiles_y := (n + MATMUL_TILE - 1) / MATMUL_TILE, (m + MATMUL_TILE - 1) / MATMUL_TILE
    assert(u32(tiles_x) <= d.caps.max_workgroups && u32(tiles_y) <= d.caps.max_workgroups, "the matrix is over the dispatch limit")
    mm^ = {}
    ok: bool
    mm.params, ok = BufferInit(d, 32)
    if !ok { return false }
    words := [8]u32{u32(m), u32(n), u32(kk), use_bias ? 1 : 0, u32(act), 0, 0, 0}
    BufferWriteSlice(d, mm.params, 0, words[:])
    if !StepInit(d, &mm.step, k.kernel, {a, b, bias, c, mm.params}, u32(tiles_x), u32(tiles_y)) { MatmulFinit(mm); return false }
    return true
}

MatmulFinit :: proc(mm: ^Matmul) {
    StepFinit(&mm.step)
    BufferFinit(&mm.params)
    mm^ = {}
}

MatmulAdd :: proc(g: ^Graph, mm: Matmul) -> bool {
    return GraphAdd(g, mm.step)
}

// The reference: f64 accumulation.
MatmulCpu :: proc(a, b, bias: []f32, c: []f32, m, n, kk: int, use_bias: bool = false, act: Activation = .None) {
    assert(len(a) >= m * kk && len(b) >= kk * n && len(c) >= m * n)
    for i in 0 ..< m {
        for j in 0 ..< n {
            acc: f64
            for p in 0 ..< kk { acc += f64(a[i * kk + p]) * f64(b[p * n + j]) }
            if use_bias { acc += f64(bias[j]) }
            switch act {
            case .None:
            case .Relu: acc = max(acc, 0)
            case .Gelu:
                x := clamp(0.7978845608028654 * (acc + 0.044715 * acc * acc * acc), -10, 10)
                acc = 0.5 * acc * (1 + math.tanh(x))
            case .Tanh: acc = math.tanh(clamp(acc, -10, 10))
            }
            c[i * n + j] = f32(acc)
        }
    }
}

// The activation every fused kernel applies (matmul and gemv), one text.
@(private)
ACTIVATION_WGSL :: `
fn activate(x: f32, mode: u32) -> f32 {
    if (mode == 1u) { return max(x, 0.0); }
    if (mode == 2u) {
        let t = clamp(0.7978845608028654 * (x + 0.044715 * x * x * x), -10.0, 10.0);
        return 0.5 * x * (1.0 + tanh(t));
    }
    if (mode == 3u) { return tanh(clamp(x, -10.0, 10.0)); }
    return x;
}
`

@(private)
MATMUL_WGSL :: ACTIVATION_WGSL + `
struct Params { m: u32, n: u32, k: u32, use_bias: u32, act: u32 }
@group(0) @binding(0) var<storage, read> a: array<f32>;
@group(0) @binding(1) var<storage, read> b: array<f32>;
@group(0) @binding(2) var<storage, read> bias: array<f32>;
@group(0) @binding(3) var<storage, read_write> c: array<f32>;
@group(0) @binding(4) var<storage, read> p: Params;
// a_tile[m][k] of the 64 x 16 tile of A, b_tile[k][n / 4] of the 16 x 64 tile of B as vec4 (a thread reads its four columns in one go).
var<workgroup> a_tile: array<f32, 1024>;
var<workgroup> b_tile: array<vec4<f32>, 256>;
fn store_row(row: u32, col: u32, v: vec4<f32>) {
    if (row >= p.m) { return; }
    for (var j = 0u; j < 4u; j++) {
        let gc = col + j;
        if (gc < p.n) {
            var x = v[j];
            if (p.use_bias != 0u) { x += bias[gc]; }
            c[row * p.n + gc] = activate(x, p.act);
        }
    }
}
@compute @workgroup_size(16, 16)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let tx = lid.x;
    let ty = lid.y;
    let t = ty * 16u + tx;
    let row0 = wid.y * 64u;
    let col0 = wid.x * 64u;
    // The thread owns rows ty * 4 .. + 3 and columns tx * 4 .. + 3: four vec4 accumulators.
    var c0 = vec4<f32>(0.0);
    var c1 = vec4<f32>(0.0);
    var c2 = vec4<f32>(0.0);
    var c3 = vec4<f32>(0.0);
    for (var k0 = 0u; k0 < p.k; k0 += 16u) {
        for (var r = 0u; r < 4u; r++) {
            let e = t + 256u * r;
            let gr = row0 + e / 16u;
            let gk = k0 + e % 16u;
            a_tile[e] = select(0.0, a[gr * p.k + gk], gr < p.m && gk < p.k);
            let bk = k0 + e / 64u;
            let gc = col0 + e % 64u;
            b_tile[e / 4u][e % 4u] = select(0.0, b[bk * p.n + gc], bk < p.k && gc < p.n);
        }
        workgroupBarrier();
        for (var kk = 0u; kk < 16u; kk++) {
            let fb = b_tile[kk * 16u + tx];
            let base = ty * 64u + kk;
            c0 += a_tile[base] * fb;
            c1 += a_tile[base + 16u] * fb;
            c2 += a_tile[base + 32u] * fb;
            c3 += a_tile[base + 48u] * fb;
        }
        workgroupBarrier();
    }
    let gr = row0 + ty * 4u;
    let gc = col0 + tx * 4u;
    store_row(gr, gc, c0);
    store_row(gr + 1u, gc, c1);
    store_row(gr + 2u, gc, c2);
    store_row(gr + 3u, gc, c3);
}
`
