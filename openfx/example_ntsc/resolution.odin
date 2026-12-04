package ntsc

// The picture at a lower resolution: it is resampled down to `width` columns (and as many rows as keep its shape) and drawn back at its size with big square pixels. This is the Downscale
// stage of NTSCRT (its pipeline puts it after the NTSC stage and before the tape and the television); there the picture gets smaller, here the plug-in keeps the size of its output and the
// texels are drawn at full size, so what is left is the look of a low resolution source. The six methods are the ones of NTSCRT: Nearest ("chunky": one source pixel a block), Nearest+ (a
// narrow Gaussian that keeps a moving edge steady), Bilinear, Bicubic (Mitchell-Netravali), Lanczos-3 and Area (the average of the whole block).
//
// The columns are resampled in place a row at a time (bands), the rows from a copy of the plane (a stage for each plane, then a store).

import "core:math"
import "core:testing"

ResolutionMethod :: enum u8 {
    NEAREST,
    NEAREST_AA,
    BILINEAR,
    BICUBIC,
    LANCZOS,
    AREA,
}

Resolution :: struct {
    enabled: bool,
    width: int,
    method: ResolutionMethod,
}

// The texel `pos` of `n_dst` taken from `n_src` samples of `src` (the first at `offset`, `stride` apart)
resampleAt :: proc(src: []f32, offset, stride, n_src, pos, n_dst: int, method: ResolutionMethod) -> f32 {
    ratio: f32 = f32(n_src) / f32(n_dst)
    last: int = n_src - 1
    switch method {
    case .NEAREST:
        texel: int = clamp(int(math.floor((f32(pos) + 0.5) * ratio)), 0, last)
        return src[offset + texel * stride]
    case .AREA:
        from, to: f32 = f32(pos) * ratio, f32(pos + 1) * ratio
        sum, weights: f32
        for i in int(math.floor(from)) ..< int(math.ceil(to)) {
            share: f32 = clamp(min(f32(i + 1), to) - max(f32(i), from), 0, 1)
            sum += src[offset + clamp(i, 0, last) * stride] * share
            weights += share
        }
        return sum / max(weights, 1e-6)
    case .NEAREST_AA, .BILINEAR, .BICUBIC, .LANCZOS:
        scale: f32 = max(1, ratio)
        center: f32 = (f32(pos) + 0.5) * ratio - 0.5
        radius: f32 = 2 if method == .BICUBIC else 3 if method == .LANCZOS else 1
        support: f32 = radius * scale
        sum, weights: f32
        for i in int(math.ceil(center - support)) ..= int(math.floor(center + support)) {
            w: f32 = resampleWeight(method, (f32(i) - center) / scale)
            sum += src[offset + clamp(i, 0, last) * stride] * w
            weights += w
        }
        return sum / max(weights, 1e-6)
    }
    return 0
}

@(private="file")
resampleWeight :: proc(method: ResolutionMethod, t: f32) -> f32 {
    x: f32 = abs(t)
    #partial switch method {
    case .NEAREST_AA: return math.exp(t * t * -4.0816)
    case .BILINEAR: return max(0, 1 - x)
    case .BICUBIC:
        // Mitchell-Netravali with B = C = 1/3
        B, C :: 1.0 / 3.0, 1.0 / 3.0
        if x < 1 { return ((12 - 9 * B - 6 * C) * x * x * x + (-18 + 12 * B + 6 * C) * x * x + (6 - 2 * B)) / 6 }
        if x < 2 { return ((-B - 6 * C) * x * x * x + (6 * B + 30 * C) * x * x + (-12 * B - 48 * C) * x + (8 * B + 24 * C)) / 6 }
        return 0
    case .LANCZOS:
        if x >= 3 { return 0 }
        return sinc(x) * sinc(x / 3)
    }
    return 0
}

@(private="file")
sinc :: proc(x: f32) -> f32 {
    if abs(x) < 1e-6 { return 1 }
    p: f32 = x * math.PI
    return math.sin(p) / p
}

// The target size for a picture of `width` x `count` rows: the width asked for (never more than the picture has), the rows in the same shape (at least 2)
resolutionSize :: proc(res: Resolution, width, count: int) -> (dw, dh: int) {
    dw = clamp(res.width, 2, max(width, 2))
    dh = clamp(int(math.round(f32(count) * f32(dw) / f32(max(width, 1)))), 2, max(count, 2))
    return
}

// The plane of the workspace by number: Y, I, Q (or R, G, B while the CRT runs)
workPlane :: proc(rows: Rows, plane: int) -> []f32 {
    switch plane {
    case 0: return rows.y
    case 1: return rows.i
    }
    return rows.q
}

// The columns: every row of the three planes taken down to `dw` texels and drawn back as blocks of the picture's width
passResolutionColumns :: proc(rows: ^Rows, res: Resolution) {
    width: int = rows.width
    dw, _ := resolutionSize(res, width, rows.count)
    if dw >= width { return }
    for plane in 0 ..< 3 {
        data: []f32 = workPlane(rows^, plane)
        for row in 0 ..< rows.count {
            line: []f32 = data[row * width:(row + 1) * width]
            copy_of: []f32 = rows.scratch[row * width:(row + 1) * width]
            copy(copy_of, line)
            last: int = -1
            value: f32
            for x in 0 ..< width {
                texel: int = min(int((f32(x) + 0.5) * f32(dw) / f32(width)), dw - 1)
                if texel != last { value = resampleAt(copy_of, 0, 1, width, texel, dw, res.method); last = texel }
                line[x] = value
            }
        }
    }
}

// The rows of one plane into the scratch of the band: the texel of a row is taken from the whole plane (`whole`), the result is stored by `passResolutionStore`
passResolutionRowsCompute :: proc(whole: Rows, rows: ^Rows, res: Resolution, plane: int) {
    width, count: int = rows.width, whole.count
    _, dh := resolutionSize(res, width, count)
    source: []f32 = workPlane(whole, plane)
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        texel: int = min(int((f32(at) + 0.5) * f32(dh) / f32(count)), dh - 1)
        for x in 0 ..< width {
            rows.scratch[row * width + x] = resampleAt(source, x, width, count, texel, dh, res.method) if dh < count else source[at * width + x]
        }
    }
}

passResolutionStore :: proc(rows: ^Rows, plane: int) {
    data: []f32 = workPlane(rows^, plane)
    copy(data, rows.scratch[:len(data)])
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_the_resampling_methods_keep_a_flat_picture_and_average_a_block_for_area :: proc(t: ^testing.T) {
    ramp: [4]f32 = {0, 1, 2, 3}
    testing.expect_value(t, resampleAt(ramp[:], 0, 1, 4, 0, 2, .AREA), 0.5)
    testing.expect_value(t, resampleAt(ramp[:], 0, 1, 4, 1, 2, .AREA), 2.5)
    testing.expect_value(t, resampleAt(ramp[:], 0, 1, 4, 1, 2, .NEAREST), 3)    // the texel at the centre of the block: the sample 2 + 1 = 3 holds (0.75 * 4 = 3)
    flat: [8]f32 = {0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25, 0.25}
    for method in ResolutionMethod {
        v: f32 = resampleAt(flat[:], 0, 1, 8, 1, 3, method)
        testing.expectf(t, abs(v - 0.25) < 1e-5, "%v keeps a flat picture flat: %v", method, v)
    }
    strided: [8]f32 = {0, 9, 1, 9, 2, 9, 3, 9}                                   // every second sample: the same ramp
    testing.expect_value(t, resampleAt(strided[:], 0, 2, 4, 0, 2, .AREA), 0.5)
}

@(test)
test_a_low_resolution_picture_is_made_of_blocks_in_both_directions :: proc(t: ^testing.T) {
    width, count :: 8, 8
    storage: [4 * width * count]f32
    plane: int = width * count
    rows: Rows = {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:]}
    for r in 0 ..< count { for x in 0 ..< width { rows.y[r * width + x] = f32(x + 10 * r) } }
    res: Resolution = {enabled = true, width = 2, method = .AREA}                // 2 x 2 texels: blocks of 4 x 4
    passResolutionColumns(&rows, res)
    testing.expect_value(t, rows.y[0], f32(1.5))
    testing.expect_value(t, rows.y[3], f32(1.5))
    testing.expect_value(t, rows.y[4], f32(5.5))
    whole: Rows = rows
    for p in 0 ..< 3 {
        passResolutionRowsCompute(whole, &rows, res, p)
        passResolutionStore(&rows, p)
    }
    // the texel of the first block: the average of rows 0..3 of the columns' block (1.5 + 11.5 ... ) = 1.5 + 15
    testing.expect_value(t, rows.y[0], f32(16.5))
    testing.expect_value(t, rows.y[3 * width + 3], f32(16.5))
    testing.expect_value(t, rows.y[4 * width], f32(56.5))
    // a width at the picture's own: nothing changes
    for r in 0 ..< count { for x in 0 ..< width { rows.y[r * width + x] = f32(x + 10 * r) } }
    passResolutionColumns(&rows, {enabled = true, width = 8, method = .AREA})
    testing.expect_value(t, rows.y[5], f32(5))
}
