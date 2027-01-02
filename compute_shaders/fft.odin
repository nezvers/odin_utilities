#+build !js
package compute

// Complex FFT of power of two sizes, a batch of them at once: every transform is one workgroup that holds it in workgroup memory
// (`FFT_MAX` points of 8 bytes must fit in the adapter's workgroup memory: 2 048 points in the 16 KB every adapter has). In place,
// natural order, interleaved complex f32 (`[2]f32`), the conventions of FFTW and the audio DSP library: forward is exp(-2 pi i n k / N),
// neither direction scales. The twiddles come from a table made on the CPU in f64, so they are exact to f32 (the shader's `sin` and
// `cos` are not). Two stages run as one radix 4 pass (four values in registers, one barrier), plus a radix 2 pass when log2 n is odd; the bit reversal is done into shared memory while loading.

import "core:math"
import "core:strings"

FFT_MAX :: 2048
FFT_THREADS :: 256

FftKernel :: struct {
    kernel: Kernel, // in place: data (read_write), twiddles (read), params (read)
    apart:  Kernel, // out of place: source (read), destination (read_write), twiddles (read), params (read)
}

FftKernelInit :: proc(d: ^Device, k: ^FftKernel) -> bool {
    assert(d.caps.max_invocations >= FFT_THREADS && d.caps.max_workgroup_memory >= FFT_MAX * 8, "the adapter is too small for the FFT")
    // One body for both: in place the source is the destination array, so `SRC` becomes `dst`.
    body_in_place, _ := strings.replace_all(FFT_BODY, "SRC[", "dst[", context.temp_allocator)
    body_apart, _ := strings.replace_all(FFT_BODY, "SRC[", "src[", context.temp_allocator)
    in_place := strings.concatenate({FFT_HEAD_IN_PLACE, body_in_place}, context.temp_allocator)
    apart := strings.concatenate({FFT_HEAD_APART, body_apart}, context.temp_allocator)
    if !KernelInit(d, &k.kernel, in_place, "main", {.Read_Write, .Read, .Read}) { return false }
    if !KernelInit(d, &k.apart, apart, "main", {.Read, .Read_Write, .Read, .Read}) { KernelFinit(&k.kernel); return false }
    return true
}

FftKernelFinit :: proc(k: ^FftKernel) {
    KernelFinit(&k.kernel)
    KernelFinit(&k.apart)
}

Fft :: struct {
    twiddles: Buffer,
    params:   Buffer,
    step:     Step,
}

// `data` holds `batch` transforms of `n` complex values one after the other. `inverse` flips the sign of the exponent (no scaling).
FftInit :: proc(d: ^Device, f: ^Fft, k: FftKernel, data: Buffer, n: int, batch: int, inverse: bool = false) -> bool {
    return FftInitViews(d, f, k, View(data), {}, n, batch, n, n, inverse)
}

// The general form. Transform b reads `pitch_src` complex values apart from transform b - 1 in `src` and writes `pitch_dst` apart in `dst`
// (a pitch is in complex values and at least `n`: with a larger one the transforms are the rows of a padded matrix or the blocks of a
// signal that overlap or skip, and the values between them stay as they were). `dst` with no buffer means in place on `src`; else it is
// another buffer (wgpu's usage rule: a step cannot read and write the same buffer), and the source stays unchanged.
FftInitViews :: proc(d: ^Device, f: ^Fft, k: FftKernel, src: BufferView, dst: BufferView, n: int, batch: int, pitch_src: int, pitch_dst: int, inverse: bool = false) -> bool {
    assert(n >= 2 && n <= FFT_MAX && n & (n - 1) == 0, "n is a power of two, at most FFT_MAX")
    assert(batch > 0 && u32(batch) <= d.caps.max_workgroups)
    assert(pitch_src >= n && pitch_dst >= n, "a pitch is at least n")
    apart := dst.buffer.handle != nil
    assert(!apart || dst.buffer.handle != src.buffer.handle, "out of place needs a buffer of its own for the result")
    assert(u64((batch - 1) * pitch_src + n) * 8 <= src.size, "the source holds every transform")
    assert(apart ? u64((batch - 1) * pitch_dst + n) * 8 <= dst.size : pitch_src == pitch_dst, "the destination holds every transform; in place the pitches are equal")
    f^ = {}
    ok: bool
    f.twiddles, ok = BufferInit(d, u64(max(n / 2, 2)) * 8)
    if !ok { return false }
    table := make([][2]f32, max(n / 2, 2), context.temp_allocator)
    for i in 0 ..< n / 2 {
        angle := -2 * math.PI * f64(i) / f64(n)
        table[i] = {f32(math.cos(angle)), f32(math.sin(angle))}
    }
    BufferWriteSlice(d, f.twiddles, 0, table)
    f.params, ok = BufferInit(d, 32)
    if !ok { FftFinit(f); return false }
    words := [8]u32{u32(n), u32(math.log2(f64(n)) + 0.5), inverse ? 1 : 0, u32(pitch_src), u32(pitch_dst), 0, 0, 0}
    BufferWriteSlice(d, f.params, 0, words[:])
    tw := View(f.twiddles)
    pr := View(f.params)
    good: bool
    if apart {
        good = StepInitViews(d, &f.step, k.apart, {src, dst, tw, pr}, u32(batch))
    } else {
        good = StepInitViews(d, &f.step, k.kernel, {src, tw, pr}, u32(batch))
    }
    if !good { FftFinit(f); return false }
    return true
}

FftFinit :: proc(f: ^Fft) {
    StepFinit(&f.step)
    BufferFinit(&f.twiddles)
    BufferFinit(&f.params)
    f^ = {}
}

FftAdd :: proc(g: ^Graph, f: Fft) -> bool {
    return GraphAdd(g, f.step)
}

// The same transform on the CPU, computed in f64 and rounded once: the reference the GPU result is judged by (the audio DSP library's
// SIMD transform is the fast CPU implementation to time against, and is not needed for correctness).
FftCpu :: proc(data: [][2]f32, inverse: bool = false) {
    n := len(data)
    assert(n >= 1 && n & (n - 1) == 0)
    work := make([][2]f64, n, context.temp_allocator)
    bits := int(math.log2(f64(n)) + 0.5)
    for i in 0 ..< n {
        r := 0
        for b in 0 ..< bits { if i & (1 << uint(b)) != 0 { r |= 1 << uint(bits - 1 - b) } }
        work[r] = {f64(data[i][0]), f64(data[i][1])}
    }
    sign: f64 = inverse ? 1 : -1
    for half := 1; half < n; half *= 2 {
        for start := 0; start < n; start += 2 * half {
            for j in 0 ..< half {
                angle := sign * math.PI * f64(j) / f64(half)
                wr, wi := math.cos(angle), math.sin(angle)
                a, b := work[start + j], work[start + j + half]
                t := [2]f64{b[0] * wr - b[1] * wi, b[0] * wi + b[1] * wr}
                work[start + j] = {a[0] + t[0], a[1] + t[1]}
                work[start + j + half] = {a[0] - t[0], a[1] - t[1]}
            }
        }
    }
    for i in 0 ..< n { data[i] = {f32(work[i][0]), f32(work[i][1])} }
}

@(private)
FFT_HEAD_IN_PLACE :: `
struct Params { n: u32, log2n: u32, inverse: u32, src_pitch: u32, dst_pitch: u32, pad0: u32, pad1: u32, pad2: u32 }
@group(0) @binding(0) var<storage, read_write> dst: array<vec2<f32>>;
@group(0) @binding(1) var<storage, read> tw: array<vec2<f32>>;
@group(0) @binding(2) var<storage, read> p: Params;
`

@(private)
FFT_HEAD_APART :: `
struct Params { n: u32, log2n: u32, inverse: u32, src_pitch: u32, dst_pitch: u32, pad0: u32, pad1: u32, pad2: u32 }
@group(0) @binding(0) var<storage, read> src: array<vec2<f32>>;
@group(0) @binding(1) var<storage, read_write> dst: array<vec2<f32>>;
@group(0) @binding(2) var<storage, read> tw: array<vec2<f32>>;
@group(0) @binding(3) var<storage, read> p: Params;
`

@(private)
FFT_BODY :: `
var<workgroup> buf: array<vec2<f32>, 2048>;
fn cmul(a: vec2<f32>, w: vec2<f32>) -> vec2<f32> { return vec2<f32>(a.x * w.x - a.y * w.y, a.x * w.y + a.y * w.x); }
@compute @workgroup_size(256)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let t = lid.x;
    let n = p.n;
    let src_base = wid.x * p.src_pitch;
    let dst_base = wid.x * p.dst_pitch;
    let sign = select(1.0, -1.0, p.inverse != 0u);
    for (var i = t; i < n; i += 256u) {
        buf[reverseBits(i) >> (32u - p.log2n)] = SRC[src_base + i];
    }
    workgroupBarrier();
    // Two stages a pass: a group of four values j, j + m, j + 2m, j + 3m meets in both stages, so it is read once, both stages run in
    // registers and it is written once, with one barrier instead of two.
    var s = 0u;
    for (; s + 1u < p.log2n; s += 2u) {
        let m = 1u << s;
        for (var g = t; g < n / 4u; g += 256u) {
            let j = g & (m - 1u);
            let i0 = ((g >> s) << (s + 2u)) + j;
            let i1 = i0 + m;
            let i2 = i1 + m;
            let i3 = i2 + m;
            // One table read a group: w = W(4m)^j, the twiddle of the second stage for the first pair; W(2m)^j is its square and
            // W(4m)^(j + m) is w times -i (W(4m)^m = exp(-i pi / 2)).
            let w0 = tw[j * (n >> (s + 2u))];
            let wc = vec2<f32>(w0.x, w0.y * sign);
            let wa = cmul(wc, wc);
            let wd = vec2<f32>(wc.y * sign, -wc.x * sign);
            let x0 = buf[i0];
            let x1 = cmul(buf[i1], wa);
            let x2 = buf[i2];
            let x3 = cmul(buf[i3], wa);
            let y0 = x0 + x1;
            let y1 = x0 - x1;
            let y2 = cmul(x2 + x3, wc);
            let y3 = cmul(x2 - x3, wd);
            buf[i0] = y0 + y2;
            buf[i2] = y0 - y2;
            buf[i1] = y1 + y3;
            buf[i3] = y1 - y3;
        }
        workgroupBarrier();
    }
    if (s < p.log2n) {
        // An odd number of stages leaves one of radix 2.
        let m = 1u << s;
        for (var k = t; k < n / 2u; k += 256u) {
            let j = k & (m - 1u);
            let i0 = ((k >> s) << (s + 1u)) + j;
            let i1 = i0 + m;
            let w0 = tw[j * (n >> (s + 1u))];
            let w = vec2<f32>(w0.x, w0.y * sign);
            let a = buf[i0];
            let c = cmul(buf[i1], w);
            buf[i0] = a + c;
            buf[i1] = a - c;
        }
        workgroupBarrier();
    }
    for (var i = t; i < n; i += 256u) { dst[dst_base + i] = buf[i]; }
}
`
