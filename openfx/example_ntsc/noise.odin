// Randomness of the effect. Every row makes its own generator from (seed, pass, frame, row) and nothing else, so a row never depends on the rows before it: the result is the
// same whatever the order or the number of threads, and a change of the picture size does not shuffle the noise of the rows that stay.
package ntsc

import "core:math"
import "core:simd"
import "core:testing"

// What makes the noise of one pass differ from that of another (the numbers of ntsc-rs)
NoisePass :: enum u64 {
    COMPOSITE = 0,
    CHROMA_I = 1,
    HEAD_SWITCHING = 2,
    TRACKING = 3,
    CHROMA_PHASE = 4,
    EDGE_WAVE = 5,
    SNOW = 6,
    CHROMA_LOSS = 7,
    HEAD_SWITCHING_JITTER = 8,
    CHROMA_Q = 9,
    LUMA = 10,
    TV_TEAR = 11,
    CRT = 12,
    CAMERA = 13,
    COMPRESSION = 14,
    VCR = 15,
}

// SplitMix64: the state moves by a constant, a finalizer mixes it (cheap, and `RngMix` forks it)
Rng :: struct {
    state: u64,
}

@(private="file")
PHI :: 0x9e3779b97f4a7c15

RngNext :: proc(rng: ^Rng) -> u64 {
    rng.state += PHI
    z: u64 = rng.state
    z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
    z = (z ~ (z >> 27)) * 0x94d049bb133111eb
    return z ~ (z >> 31)
}

// 32 random bits: another finalizer than the 64 bit one (David Stafford's Mix4 variant of the MurmurHash3 finalizer), as in ntsc-rs
RngNext32 :: proc(rng: ^Rng) -> u32 {
    rng.state += PHI
    z: u64 = rng.state
    z = (z ~ (z >> 33)) * 0x62A9D9ED799705F5
    z = (z ~ (z >> 28)) * 0xCB24D0A5C88C35B3
    return u32(z >> 32)
}

// A seed for a noise (a signed integer from the 32 bit generator)
RngSeed :: proc(rng: ^Rng) -> i32 {
    return i32(RngNext32(rng))
}

// A float in [0, 1)
RngFloat :: proc(rng: ^Rng) -> f32 {
    return f32(RngNext32(rng) >> 8) * (1.0 / f32(1 << 24))
}

RngDouble :: proc(rng: ^Rng) -> f64 {
    return f64(RngNext(rng) >> 11) * (1.0 / f64(1 << 53))
}

RngRange :: proc(rng: ^Rng, low, high: f32) -> f32 {
    return low + RngFloat(rng) * (high - low)
}

// A new generator that has `input` mixed into the state of this one
RngMix :: proc(rng: Rng, input: u64) -> Rng {
    forked: Rng = {rng.state + input}
    return {RngNext(&forked)}
}

// The generator of a pass of a frame; mix the row into it
RngForPass :: proc(ctx: ^Context, pass: NoisePass) -> Rng {
    return RngMix(RngMix({ctx.seed}, u64(pass)), u64(ctx.frame))
}

// The number of events missed before the next one when each trial succeeds with chance p (from the logarithm of 1 - p)
rngGeometric :: proc(rng: ^Rng, lambda: f64) -> int {
    return int(math.ln(RngDouble(rng)) / lambda)
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// 1D simplex noise, gradient noise that has no grid look

// The ESGTSA hash of "Hash Functions for GPU Rendering" (what ntsc-rs uses for its 1D noise)
@(private="file")
hash1d :: proc(value: u32) -> u32 {
    v: u32 = (value ~ 2747636419) * 2654435769
    v = (v ~ (v >> 16)) * 2654435769
    v = (v ~ (v >> 16)) * 2654435769
    return v
}

// A nonzero whole gradient between -8 and 8
@(private="file")
gradient1d :: proc(seed: i32, cell: i32) -> f32 {
    h: u32 = hash1d(u32(cell ~ seed))
    magnitude: f32 = f32((h >> 28) & 7) + 1       // 1 .. 8
    return -magnitude if h & 0x80000000 != 0 else magnitude
}

// 1D simplex noise as in ntsc-rs: not normalised (the controls were tuned for that amplitude, a value reaches about +-2.5)
Simplex1d :: proc(x: f32, seed: i32) -> f32 {
    cell: f32 = math.floor(x)
    i0: i32 = i32(cell)
    x0: f32 = x - cell
    x1: f32 = x0 - 1
    t0: f32 = 1 - x0 * x0
    t1: f32 = 1 - x1 * x1
    t0 *= t0
    t1 *= t1
    n0: f32 = t0 * t0 * gradient1d(seed, i0) * x0
    n1: f32 = t1 * t1 * gradient1d(seed, i0 + 1) * x1
    return (n0 + n1)
}

// Fractal noise: octaves of simplex noise, each at twice the frequency (gain 1, as the effect uses it: the octaves are equally strong)
// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// 2D simplex noise (the edge wave: rows along one axis, the frame along the other)

// PCG3D of "Hash Functions for GPU Rendering", the first word of its result
@(private="file")
pcg3d :: proc(x, y, z: u32) -> u32 {
    vx, vy, vz: u32 = x * 1664525 + 1013904223, y * 1664525 + 1013904223, z * 1664525 + 1013904223
    vx += vy * vz
    vy += vz * vx
    vz += vx * vy
    vx ~= vx >> 16
    vy ~= vy >> 16
    vz ~= vz >> 16
    vx += vy * vz
    return vx
}

// One of eight gradients, (+-1, +-2) or (+-2, +-1)
@(private="file")
gradient2d :: proc(hash: u32) -> (gx, gy: f32) {
    h: u32 = hash & 7
    low: bool = h < 4
    x_magnitude: f32 = 1 if low else 2
    y_magnitude: f32 = 2 if low else 1
    x_plus: bool = (h & 1) == 0 if low else (h & 2) == 0
    y_plus: bool = (h & 2) == 0 if low else (h & 1) == 0
    return x_magnitude if x_plus else -x_magnitude, y_magnitude if y_plus else -y_magnitude
}

SKEW_2D :: 0.36602542       // (sqrt 3 - 1) / 2
UNSKEW_2D :: 0.21132487     // (3 - sqrt 3) / 6

// 2D simplex noise as in ntsc-rs (not normalised: about +-0.022 * 45)
Simplex2d :: proc(x, y: f32, seed: i32) -> f32 {
    skew: f32 = (x + y) * SKEW_2D
    ips: f32 = math.floor(x + skew)
    jps: f32 = math.floor(y + skew)
    i, j: i32 = i32(ips), i32(jps)
    unskew: f32 = f32(i + j) * UNSKEW_2D
    x0: f32 = x - (ips - unskew)
    y0: f32 = y - (jps - unskew)
    i1: i32 = 1 if x0 >= y0 else 0
    j1: i32 = 1 if y0 > x0 else 0
    x1: f32 = x0 - f32(i1) + UNSKEW_2D
    y1: f32 = y0 - f32(j1) + UNSKEW_2D
    x2: f32 = x0 - 1 + 2 * UNSKEW_2D
    y2: f32 = y0 - 1 + 2 * UNSKEW_2D
    corners: [3][2]i32 = {{i, j}, {i + i1, j + j1}, {i + 1, j + 1}}
    offsets: [3][2]f32 = {{x0, y0}, {x1, y1}, {x2, y2}}
    sum: f32
    for corner in 0 ..< 3 {
        px, py: f32 = offsets[corner][0], offsets[corner][1]
        t: f32 = max(0.5 - px * px - py * py, 0)
        t2: f32 = t * t
        gx, gy: f32 = gradient2d(pcg3d(u32(corners[corner][0]), u32(corners[corner][1]), u32(seed)))
        sum += t2 * t2 * (gx * px + gy * py)
    }
    return sum
}

// Fractal sum of 2D simplex noise: every octave doubles the point and weighs `gain` times the one before (the first has weight 1)
Fbm2d :: proc(x, y: f32, seed: i32, octaves: int, gain, frequency: f32) -> f32 {
    px, py: f32 = x * frequency, y * frequency
    sum: f32 = Simplex2d(px, py, seed)
    amplitude: f32 = gain
    for _ in 1 ..< octaves {
        px *= 2
        py *= 2
        sum += Simplex2d(px, py, seed) * amplitude
        amplitude *= gain
    }
    return sum
}

// The gradients of the cell a walk along a row is in (and the next one): a step to the next cell reuses the second gradient, so a hash is made once per cell
GradientCache :: struct {
    cell: i32,
    first, second: f32,
    valid: bool,
}

Lanes4 :: #simd[4]f32

// Four points of one octave: the same values as four calls of Simplex1dCached
simplex4 :: proc(x: Lanes4, seed: i32, cache: ^GradientCache) -> Lanes4 {
    x0, g0, g1: [4]f32
    for lane in 0 ..< 4 {
        point: f32 = simd.extract(x, lane)
        i0: i32 = i32(point)
        if f32(i0) > point { i0 -= 1 }
        switch {
        case cache.valid && cache.cell == i0:
        case cache.valid && cache.cell + 1 == i0:
            cache.first = cache.second
            cache.second = gradient1d(seed, i0 + 1)
        case:
            cache.first, cache.second = gradient1d(seed, i0), gradient1d(seed, i0 + 1)
        }
        cache.cell, cache.valid = i0, true
        x0[lane], g0[lane], g1[lane] = point - f32(i0), cache.first, cache.second
    }
    a: Lanes4 = simd.from_array(x0)
    b: Lanes4 = a - 1
    ta: Lanes4 = 1 - a * a
    tb: Lanes4 = 1 - b * b
    ta *= ta
    tb *= tb
    return (ta * ta * simd.from_array(g0) * a + tb * tb * simd.from_array(g1) * b)
}

// Simplex1d with the gradients kept between calls; the same values as Simplex1d
Simplex1dCached :: proc(x: f32, seed: i32, cache: ^GradientCache) -> f32 {
    i0: i32 = i32(x)                // floor without a call: the truncation is one too high below zero
    if f32(i0) > x { i0 -= 1 }
    cell: f32 = f32(i0)
    switch {
    case cache.valid && cache.cell == i0:
    case cache.valid && cache.cell + 1 == i0:
        cache.first = cache.second
        cache.second = gradient1d(seed, i0 + 1)
    case:
        cache.first, cache.second = gradient1d(seed, i0), gradient1d(seed, i0 + 1)
    }
    cache.cell, cache.valid = i0, true
    x0: f32 = x - cell
    x1: f32 = x0 - 1
    t0: f32 = 1 - x0 * x0
    t1: f32 = 1 - x1 * x1
    t0 *= t0
    t1 *= t1
    n0: f32 = t0 * t0 * cache.first * x0
    n1: f32 = t1 * t1 * cache.second * x1
    return n0 + n1
}

Fbm1d :: proc(x: f32, seed: i32, octaves: int, frequency: f32) -> f32 {
    point: f32 = x * frequency
    sum: f32 = Simplex1d(point, seed)
    for _ in 1 ..< octaves {
        point *= 2
        sum += Simplex1d(point, seed)
    }
    return sum
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// Passes

// Fractal noise added to one row of a plane
noiseRow :: proc(ctx: ^Context, row: []f32, rng: Rng, index: int, noise: FbmNoise) {
    if len(row) == 0 { return }
    line: Rng = RngMix(rng, u64(index))
    seed: i32 = RngSeed(&line)
    offset: f32 = RngFloat(&line) * f32(len(row))
    octaves: int = clamp(noise.detail, 1, 5)
    frequency: f32 = noise.frequency / ctx.horizontal_scale
    amount: f32 = noise.intensity * 0.25
    caches: [5]GradientCache
    // four samples at a time: the cells and gradients are looked up one lane after the other (the cache keeps the hash to once per cell), the polynomial is done in the vector
    x: int
    for ; x + 4 <= len(row); x += 4 {
        base: Lanes4 = {(f32(x) + offset) * frequency, (f32(x + 1) + offset) * frequency, (f32(x + 2) + offset) * frequency, (f32(x + 3) + offset) * frequency}
        sum: Lanes4 = simplex4(base, seed, &caches[0])
        point: Lanes4 = base
        for octave in 1 ..< octaves {
            point *= 2
            sum += simplex4(point, seed, &caches[octave])
        }
        row[x], row[x + 1], row[x + 2], row[x + 3] = row[x] + simd.extract(sum, 0) * amount, row[x + 1] + simd.extract(sum, 1) * amount, row[x + 2] + simd.extract(sum, 2) * amount, row[x + 3] + simd.extract(sum, 3) * amount
    }
    for ; x < len(row); x += 1 {
        sample: ^f32 = &row[x]

        point: f32 = (f32(x) + offset) * frequency
        sum: f32 = Simplex1dCached(point, seed, &caches[0])
        for octave in 1 ..< octaves {
            point *= 2
            sum += Simplex1dCached(point, seed, &caches[octave])
        }
        sample^ += sum * amount
    }
}

passCompositeNoise :: proc(ctx: ^Context, rows: ^Rows, noise: FbmNoise) {
    rng: Rng = RngForPass(ctx, .COMPOSITE)
    for row in 0 ..< rows.count {
        noiseRow(ctx, rows.y[row * rows.width:(row + 1) * rows.width], rng, rows.first + row, noise)
    }
}

// Noise on one plane: luma, or I and Q with their own passes
passPlaneNoise :: proc(ctx: ^Context, rows: ^Rows, plane: []f32, noise: FbmNoise, pass: NoisePass) {
    rng: Rng = RngForPass(ctx, pass)
    for row in 0 ..< rows.count {
        noiseRow(ctx, plane[row * rows.width:(row + 1) * rows.width], rng, rows.first + row, noise)
    }
}

// Speckles (transients: a short burst that fades) in one row. Anisotropy gathers them in some rows instead of spreading them over all.
rowSpeckles :: proc(ctx: ^Context, row: []f32, rng: ^Rng, intensity, anisotropy: f64) {
    LONGEST :: 64.0
    SHORTEST :: 8.0
    // from a flat chance (intensity) to a step (a row is full of snow or empty) with the anisotropy: an S curve between them
    factor: f64 = math.exp((RngDouble(rng) - intensity) / (intensity * (1 - intensity) * (1 - anisotropy)))
    line: f64 = anisotropy / (1 + factor) + intensity * (1 - anisotropy)
    line = clamp(line * 0.125, 0, 1)       // at 1 a row would be white; an eighth looks right
    if line <= 0 { return }
    lambda: f64 = math.ln(1 - line)
    // starting left of the row: a transient that began before it still reaches in
    index: int = -LONGEST
    for {
        index += rngGeometric(rng, lambda)
        if index >= len(row) { break }
        length: f32 = RngRange(rng, SHORTEST, LONGEST) * ctx.horizontal_scale
        frequency: f32 = RngRange(rng, length * 3, length * 5)
        end: int = index + int(math.ceil(length))
        // the samples of a transient have a generator of their own: its length does not move the random numbers of the next one
        inner: Rng = {RngNext(rng)}
        for i in clamp(index, 0, len(row)) ..< clamp(end, 0, len(row)) {
            x: f32 = f32(i - index)
            fade: f32 = 1 - x / length
            row[i] += math.cos(x * math.PI / frequency) * fade * fade * RngRange(&inner, -1, 2)
        }
        index += 1
    }
}

passSnow :: proc(ctx: ^Context, rows: ^Rows, intensity, anisotropy: f32) {
    if intensity <= 0 || ctx.horizontal_scale <= 0 { return }
    rng: Rng = RngForPass(ctx, .SNOW)
    for row in 0 ..< rows.count {
        line: Rng = RngMix(rng, u64(rows.first + row))
        rowSpeckles(ctx, rows.y[row * rows.width:(row + 1) * rows.width], &line, f64(intensity * 0.01), f64(anisotropy))
    }
}

// Rotates the color (I, Q) of one row by a fraction of a turn
rotateRow :: proc(i, q: []f32, turns: f32) {
    angle: f32 = turns * math.PI * 2
    s, c := math.sincos(angle)
    for x in 0 ..< len(i) {
        i[x], q[x] = i[x] * c - q[x] * s, i[x] * s + q[x] * c
    }
}

// A hue shift of the whole picture
passChromaPhaseError :: proc(rows: ^Rows, intensity: f32) {
    for row in 0 ..< rows.count {
        base: int = row * rows.width
        rotateRow(rows.i[base:base + rows.width], rows.q[base:base + rows.width], intensity)
    }
}

// A random hue shift for every row
passChromaPhaseNoise :: proc(ctx: ^Context, rows: ^Rows, intensity: f32) {
    rng: Rng = RngForPass(ctx, .CHROMA_PHASE)
    for row in 0 ..< rows.count {
        line: Rng = RngMix(rng, u64(rows.first + row))
        turns: f32 = (RngFloat(&line) - 0.5) * 2 * intensity
        base: int = row * rows.width
        rotateRow(rows.i[base:base + rows.width], rows.q[base:base + rows.width], turns)
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_same_pass_and_row_give_the_same_numbers_and_others_differ :: proc(t: ^testing.T) {
    ctx: Context = {seed = 7, frame = 3, horizontal_scale = 1, vertical_scale = 1}
    a: Rng = RngMix(RngForPass(&ctx, .SNOW), 5)
    b: Rng = RngMix(RngForPass(&ctx, .SNOW), 5)
    testing.expect_value(t, RngNext(&a), RngNext(&b))
    c: Rng = RngMix(RngForPass(&ctx, .SNOW), 6)
    d: Rng = RngMix(RngForPass(&ctx, .LUMA), 5)
    a = RngMix(RngForPass(&ctx, .SNOW), 5)
    first: u64 = RngNext(&a)
    testing.expect(t, RngNext(&c) != first && RngNext(&d) != first, "another row or pass has other numbers")
    ctx.frame = 4
    e: Rng = RngMix(RngForPass(&ctx, .SNOW), 5)
    testing.expect(t, RngNext(&e) != first, "another frame has other numbers")
    sum: f64
    rng: Rng = {1}
    for _ in 0 ..< 10000 { sum += f64(RngFloat(&rng)) }
    testing.expect(t, abs(sum / 10000 - 0.5) < 0.02, "uniform")
}

@(test)
test_simplex_noise_is_continuous_and_stays_in_range :: proc(t: ^testing.T) {
    peak: f32
    previous: f32 = Simplex1d(0, 3)
    for k in 1 ..< 4000 {
        x: f32 = f32(k) * 0.01
        v: f32 = Simplex1d(x, 3)
        peak = max(peak, abs(v))
        testing.expectf(t, abs(v - previous) < 0.5, "a step of 0.01 moved the noise from %v to %v", previous, v)
        previous = v
    }
    testing.expect(t, peak > 1.0 && peak <= 3, "the noise is not normalised: it reaches past 1")
}

@(test)
test_the_noise_passes_change_a_flat_picture_but_not_when_switched_off :: proc(t: ^testing.T) {
    width, height :: 64, 4
    storage: [4 * width * height]f32
    workspace: Workspace = WorkspaceMake(storage[:], width, height)
    rows: Rows = WorkspaceRows(&workspace, 0, height)
    ctx: Context = {seed = 1, frame = 0, horizontal_scale = 1, vertical_scale = 1}
    for &sample in rows.y { sample = 0.5 }
    passCompositeNoise(&ctx, &rows, {enabled = true, frequency = 0.5, intensity = 0.5, detail = 2})
    moved: bool
    for sample in rows.y { if abs(sample - 0.5) > 0.001 { moved = true } }
    testing.expect(t, moved, "composite noise changes the signal")
    // the same call again from a flat picture gives the same picture
    again: [width * height]f32
    copy(again[:], rows.y)
    for &sample in rows.y { sample = 0.5 }
    passCompositeNoise(&ctx, &rows, {enabled = true, frequency = 0.5, intensity = 0.5, detail = 2})
    for sample, k in rows.y { testing.expect(t, sample == again[k], "same seed, same noise") }
    for &sample in rows.y { sample = 0.5 }
    passSnow(&ctx, &rows, 0, 0.5)
    for sample in rows.y { testing.expect(t, sample == 0.5, "no snow with zero intensity") }
    passSnow(&ctx, &rows, 50, 0.5)
    snowed: bool
    for sample in rows.y { if abs(sample - 0.5) > 0.01 { snowed = true } }
    testing.expect(t, snowed, "snow changes the signal")
}

@(test)
test_a_phase_rotation_keeps_the_length_of_the_color :: proc(t: ^testing.T) {
    width :: 8
    storage: [4 * width * 2]f32
    workspace: Workspace = WorkspaceMake(storage[:], width, 2)
    rows: Rows = WorkspaceRows(&workspace, 0, 2)
    for k in 0 ..< len(rows.i) { rows.i[k], rows.q[k] = 0.3, 0.1 }
    ctx: Context = {seed = 2, horizontal_scale = 1, vertical_scale = 1}
    passChromaPhaseNoise(&ctx, &rows, 0.5)
    passChromaPhaseError(&rows, 0.25)
    for k in 0 ..< len(rows.i) {
        length: f32 = math.sqrt(rows.i[k] * rows.i[k] + rows.q[k] * rows.q[k])
        testing.expect(t, abs(length - math.sqrt(f32(0.1))) < 1e-4, "a rotation keeps the length")
    }
}

@(test)
test_noise_with_kept_gradients_equals_noise_that_hashes_every_sample :: proc(t: ^testing.T) {
    settings: Settings = SettingsDefault()
    ctx: Context = ContextMake(&settings, 480, 3, {1, 1})
    for noise in ([?]FbmNoise{{true, 0.5, 0.3, 1}, {true, 0.05, 0.3, 2}, {true, 0.9, 0.3, 5}, {true, 2.5, 0.3, 3}}) {
        got: [203]f32
        want: [203]f32
        rng: Rng = RngForPass(&ctx, .LUMA)
        noiseRow(&ctx, got[:], rng, 7, noise)
        line: Rng = RngMix(rng, 7)
        seed: i32 = RngSeed(&line)
        offset: f32 = RngFloat(&line) * f32(len(want))
        for &sample, x in want { sample += Fbm1d(f32(x) + offset, seed, clamp(noise.detail, 1, 5), noise.frequency) * noise.intensity * 0.25 }
        testing.expect(t, got == want, "same values as hashing every sample")
    }
}

@(test)
test_the_2d_noise_is_continuous_and_of_the_size_the_edge_wave_expects :: proc(t: ^testing.T) {
    peak: f32
    previous: f32 = Simplex2d(0.1, 0.2, 9)
    for k in 1 ..< 4000 {
        v: f32 = Simplex2d(f32(k) * 0.01 + 0.1, 0.2 + f32(k) * 0.003, 9)
        peak = max(peak, abs(v))
        testing.expectf(t, abs(v - previous) < 0.01, "a small step moved the noise from %v to %v", previous, v)
        previous = v
    }
    // the edge wave divides by 0.022, the largest values of this noise
    testing.expect(t, peak > 0.01 && peak < 0.03, "the 2D noise is about 0.02 at most")
    testing.expect_value(t, Simplex2d(3.3, 1.7, 4), Simplex2d(3.3, 1.7, 4))
}
