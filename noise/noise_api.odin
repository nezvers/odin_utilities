package noise

import "core:math"
import "core:simd"

MinMax :: struct {
    min, max: f32,
}

@(private="file")
minMaxStart :: proc() -> MinMax {
    return {math.INF_F32, -math.INF_F32}
}

@(private="file")
store :: proc(out: []f32, at: int, value: F32v, valid: int, result: ^MinMax) {
    lanes: [LANES]f32 = simd.to_array(value)
    for l in 0 ..< valid {
        out[at + l] = lanes[l]
        result.min = min(result.min, lanes[l])
        result.max = max(result.max, lanes[l])
    }
}

// The positions of a uniform grid: x runs fastest, then y, z, w. The lanes of a block that lie past the end keep counting (their values are not stored).
@(private="file")
Counter :: struct {
    index:  [4]int,
    count:  [4]int,
    offset: [4]f32,
    step:   [4]f32,
}

@(private="file")
counterPositions :: proc(c: ^Counter, dims: int) -> Pos {
    axes: [4][LANES]f32
    for l in 0 ..< LANES {
        for a in 0 ..< dims { axes[a][l] = f32(c.index[a]) }
        // step to the next sample
        for a in 0 ..< dims {
            c.index[a] += 1
            if c.index[a] < c.count[a] || a == dims - 1 { break }
            c.index[a] = 0
        }
    }
    pos: Pos
    for a in 0 ..< dims { pos[a] = mad(simd.from_array(axes[a]), F32v(c.step[a]), F32v(c.offset[a])) }
    return pos
}

@(private="file")
gridGen :: proc(noise: ^Noise, root: i32, out: []f32, c: ^Counter, dims: int, seed: i32) -> MinMax {
    total: int = 1
    for a in 0 ..< dims { total *= c.count[a] }
    assert(len(out) >= total)
    result: MinMax = minMaxStart()
    for at := 0; at < total; at += LANES {
        pos: Pos = counterPositions(c, dims)
        store(out, at, gen(noise, root, I32v(seed), pos, dims), min(LANES, total - at), &result)
    }
    return result
}

// Fills `out` with the noise of the node `root` on a regular grid starting at the offsets with the steps between samples: `out[y * x_count + x]`, 3D and 4D the same with z, w after.
NoiseGrid2D :: proc(noise: ^Noise, root: i32, out: []f32, x_offset, y_offset: f32, x_count, y_count: int, x_step, y_step: f32, seed: i32) -> MinMax {
    c: Counter = {count = {x_count, y_count, 1, 1}, offset = {x_offset, y_offset, 0, 0}, step = {x_step, y_step, 0, 0}}
    return gridGen(noise, root, out, &c, 2, seed)
}

NoiseGrid3D :: proc(noise: ^Noise, root: i32, out: []f32, x_offset, y_offset, z_offset: f32, x_count, y_count, z_count: int, x_step, y_step, z_step: f32, seed: i32) -> MinMax {
    c: Counter = {count = {x_count, y_count, z_count, 1}, offset = {x_offset, y_offset, z_offset, 0}, step = {x_step, y_step, z_step, 0}}
    return gridGen(noise, root, out, &c, 3, seed)
}

NoiseGrid4D :: proc(noise: ^Noise, root: i32, out: []f32, x_offset, y_offset, z_offset, w_offset: f32, x_count, y_count, z_count, w_count: int, x_step, y_step, z_step, w_step: f32, seed: i32) -> MinMax {
    c: Counter = {count = {x_count, y_count, z_count, w_count}, offset = {x_offset, y_offset, z_offset, w_offset}, step = {x_step, y_step, z_step, w_step}}
    return gridGen(noise, root, out, &c, 4, seed)
}

@(private="file")
loadLanes :: proc(values: []f32, at: int, offset: f32) -> F32v {
    lanes: [LANES]f32
    for l in 0 ..< LANES { lanes[l] = values[min(at + l, len(values) - 1)] }
    return F32v(offset) + simd.from_array(lanes)
}

// The noise at the given positions (each array one axis), the offsets added to every one
NoisePositions2D :: proc(noise: ^Noise, root: i32, out: []f32, x_positions, y_positions: []f32, x_offset, y_offset: f32, seed: i32) -> MinMax {
    assert(len(x_positions) == len(out) && len(y_positions) == len(out))
    result: MinMax = minMaxStart()
    for at := 0; at < len(out); at += LANES {
        pos: Pos = {loadLanes(x_positions, at, x_offset), loadLanes(y_positions, at, y_offset), {}, {}}
        store(out, at, gen(noise, root, I32v(seed), pos, 2), min(LANES, len(out) - at), &result)
    }
    return result
}

NoisePositions3D :: proc(noise: ^Noise, root: i32, out: []f32, x_positions, y_positions, z_positions: []f32, x_offset, y_offset, z_offset: f32, seed: i32) -> MinMax {
    assert(len(x_positions) == len(out) && len(y_positions) == len(out) && len(z_positions) == len(out))
    result: MinMax = minMaxStart()
    for at := 0; at < len(out); at += LANES {
        pos: Pos = {loadLanes(x_positions, at, x_offset), loadLanes(y_positions, at, y_offset), loadLanes(z_positions, at, z_offset), {}}
        store(out, at, gen(noise, root, I32v(seed), pos, 3), min(LANES, len(out) - at), &result)
    }
    return result
}

NoisePositions4D :: proc(noise: ^Noise, root: i32, out: []f32, x_positions, y_positions, z_positions, w_positions: []f32, x_offset, y_offset, z_offset, w_offset: f32, seed: i32) -> MinMax {
    assert(len(x_positions) == len(out) && len(y_positions) == len(out) && len(z_positions) == len(out) && len(w_positions) == len(out))
    result: MinMax = minMaxStart()
    for at := 0; at < len(out); at += LANES {
        pos: Pos = {loadLanes(x_positions, at, x_offset), loadLanes(y_positions, at, y_offset), loadLanes(z_positions, at, z_offset), loadLanes(w_positions, at, w_offset)}
        store(out, at, gen(noise, root, I32v(seed), pos, 4), min(LANES, len(out) - at), &result)
    }
    return result
}

NoiseSingle2D :: proc(noise: ^Noise, root: i32, x, y: f32, seed: i32) -> f32 {
    return simd.extract(gen(noise, root, I32v(seed), {F32v(x), F32v(y), {}, {}}, 2), 0)
}

NoiseSingle3D :: proc(noise: ^Noise, root: i32, x, y, z: f32, seed: i32) -> f32 {
    return simd.extract(gen(noise, root, I32v(seed), {F32v(x), F32v(y), F32v(z), {}}, 3), 0)
}

NoiseSingle4D :: proc(noise: ^Noise, root: i32, x, y, z, w: f32, seed: i32) -> f32 {
    return simd.extract(gen(noise, root, I32v(seed), {F32v(x), F32v(y), F32v(z), F32v(w)}, 4), 0)
}

// A 2D image that repeats: the 4D noise on a torus, `x_size` by `y_size` samples (the steps are of the circle's circumference)
NoiseTileable2D :: proc(noise: ^Noise, root: i32, out: []f32, x_size, y_size: int, x_step, y_step: f32, seed: i32) -> MinMax {
    total: int = x_size * y_size
    assert(len(out) >= total)
    PI2_RECIP :: f32(0.15915493667)
    x_size_pi: f32 = f32(x_size) * PI2_RECIP
    y_size_pi: f32 = f32(y_size) * PI2_RECIP
    x_freq, y_freq: F32v = F32v(x_size_pi * x_step), F32v(y_size_pi * y_step)
    x_mul, y_mul: F32v = F32v(1 / x_size_pi), F32v(1 / y_size_pi)
    result: MinMax = minMaxStart()
    c: Counter = {count = {x_size, y_size, 1, 1}, step = {1, 1, 0, 0}}
    for at := 0; at < total; at += LANES {
        grid: Pos = counterPositions(&c, 2)
        x_angle: F32v = grid[0] * x_mul
        y_angle: F32v = grid[1] * y_mul
        pos: Pos = {cosv(x_angle) * x_freq, cosv(y_angle) * y_freq, sinv(x_angle) * x_freq, sinv(y_angle) * y_freq}
        store(out, at, gen(noise, root, I32v(seed), pos, 4), min(LANES, total - at), &result)
    }
    return result
}
