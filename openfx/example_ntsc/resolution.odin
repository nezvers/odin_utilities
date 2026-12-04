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
    aliasing: f32,                  // 0 .. 1: the sensor samples points instead of blocks, the colours a third of a texel apart, above one half the detail boosted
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

// The texel `pos` of `n_dst` for a run of columns at once: a row of `n_src` rows of `width` samples, the columns x0 .. x0 + n of it into `out`. The taps and their weights do not depend on the column, so each
// one is one multiply and add along the run (vectorised); every output is added up over the taps in the same order as `resampleAt` does, so the numbers are the same bit for bit
RESAMPLE_TILE :: 256

resampleTile :: proc(src: []f32, x0, n, width, n_src, pos, n_dst: int, method: ResolutionMethod, out: []f32) {
    ratio: f32 = f32(n_src) / f32(n_dst)
    last: int = n_src - 1
    acc: [RESAMPLE_TILE]f32
    tap :: proc(src: []f32, acc: ^[RESAMPLE_TILE]f32, i, last, x0, n, width: int, w: f32) {
        row: []f32 = src[clamp(i, 0, last) * width + x0:][:n]
        for k in 0 ..< n { acc[k] += row[k] * w }
    }
    switch method {
    case .NEAREST:
        texel: int = clamp(int(math.floor((f32(pos) + 0.5) * ratio)), 0, last)
        copy(out[:n], src[texel * width + x0:][:n])
        return
    case .AREA:
        from, to: f32 = f32(pos) * ratio, f32(pos + 1) * ratio
        weights: f32
        for i in int(math.floor(from)) ..< int(math.ceil(to)) {
            share: f32 = clamp(min(f32(i + 1), to) - max(f32(i), from), 0, 1)
            tap(src, &acc, i, last, x0, n, width, share)
            weights += share
        }
        divisor: f32 = max(weights, 1e-6)
        for k in 0 ..< n { out[k] = acc[k] / divisor }
    case .NEAREST_AA, .BILINEAR, .BICUBIC, .LANCZOS:
        scale: f32 = max(1, ratio)
        center: f32 = (f32(pos) + 0.5) * ratio - 0.5
        radius: f32 = 2 if method == .BICUBIC else 3 if method == .LANCZOS else 1
        support: f32 = radius * scale
        weights: f32
        for i in int(math.ceil(center - support)) ..= int(math.floor(center + support)) {
            w: f32 = resampleWeight(method, (f32(i) - center) / scale)
            tap(src, &acc, i, last, x0, n, width, w)
            weights += w
        }
        divisor: f32 = max(weights, 1e-6)
        for k in 0 ..< n { out[k] = acc[k] / divisor }
    }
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
    if res.aliasing > 0 { passResolutionColumnsAliased(rows, res, dw); return }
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

// The sensor of NTSCRT samples the picture at the capture pitch: area resampling blended towards point samples as Aliasing rises to 50%, red, green and blue read a third of a texel apart (a fine
// stripe pattern turns into a moire whose hue turns around), and above 50% the finest detail (the pixel against the mean of its three neighbours) is boosted at each point. The columns do it on
// the row as red, green and blue; the rows (below) take the point sample and the boost along the rows.
aliasShare :: proc(aliasing: f32) -> (mix, boost: f32) { return min(1, aliasing * 2), max(0, aliasing * 2 - 1) * 1.5 }

@(private="file")
aliasColumn :: proc(src: []f32, texel, texels: int, offset, mix, boost: f32) -> f32 {
    n: int = len(src)
    ratio: f32 = f32(n) / f32(texels)
    pos: f32 = f32(texel) + offset
    from, to: f32 = pos * ratio, (pos + 1) * ratio
    sum, weights: f32
    for i in int(math.floor(from)) ..< int(math.ceil(to)) {
        share: f32 = clamp(min(f32(i + 1), to) - max(f32(i), from), 0, 1)
        sum += src[clamp(i, 0, n - 1)] * share
        weights += share
    }
    area: f32 = sum / max(weights, 1e-6)
    centre: int = clamp(int(math.floor((pos + 0.5) * ratio)), 0, n - 1)
    point: f32 = src[centre]
    value: f32 = area * (1 - mix) + point * mix
    if boost > 0 { value += boost * (point - (src[max(centre - 1, 0)] + point + src[min(centre + 1, n - 1)]) / 3) }
    return value
}

@(private="file")
passResolutionColumnsAliased :: proc(rows: ^Rows, res: Resolution, dw: int) {
    width: int = rows.width
    mix, boost: f32 = aliasShare(res.aliasing)
    for row in 0 ..< rows.count {
        for x in 0 ..< width {
            k: int = row * width + x
            rows.y[k], rows.i[k], rows.q[k] = YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
        }
        for plane in 0 ..< 3 {
            line: []f32 = workPlane(rows^, plane)[row * width:(row + 1) * width]
            copy_of: []f32 = rows.scratch[row * width:(row + 1) * width]
            copy(copy_of, line)
            offset: f32 = f32(plane - 1) / 3                    // red a third of a texel before, blue after
            last: int = -1
            value: f32
            for x in 0 ..< width {
                texel: int = min(int((f32(x) + 0.5) * f32(dw) / f32(width)), dw - 1)
                if texel != last { value = aliasColumn(copy_of, texel, dw, offset, mix, boost); last = texel }
                line[x] = value
            }
        }
        for x in 0 ..< width {
            k: int = row * width + x
            rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(rows.y[k], rows.i[k], rows.q[k])
        }
    }
}

// The rows of one plane into the scratch of the band: the texel of a row is taken from the whole plane (`whole`), the result is stored by `passResolutionStore`
passResolutionRowsCompute :: proc(whole: Rows, rows: ^Rows, res: Resolution, plane: int) {
    width, count: int = rows.width, whole.count
    _, dh := resolutionSize(res, width, count)
    source: []f32 = workPlane(whole, plane)
    last_texel: int = -1
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        texel: int = min(int((f32(at) + 0.5) * f32(dh) / f32(count)), dh - 1)
        out: []f32 = rows.scratch[row * width:(row + 1) * width]
        if dh >= count {
            copy(out, source[at * width:(at + 1) * width])
        } else if texel == last_texel {
            copy(out, rows.scratch[(row - 1) * width:row * width])          // the rows of one texel are the same
        } else {
            for x0 := 0; x0 < width; x0 += RESAMPLE_TILE {
                n: int = min(RESAMPLE_TILE, width - x0)
                resampleTile(source, x0, n, width, count, texel, dh, res.method, out[x0:x0 + n])
            }
        }
        if res.aliasing > 0 && dh < count && texel != last_texel {
            mix, boost: f32 = aliasShare(res.aliasing)
            centre: int = clamp(int((f32(texel) + 0.5) * f32(count) / f32(dh)), 0, count - 1)
            above, middle, below: []f32 = source[max(centre - 1, 0) * width:][:width], source[centre * width:][:width], source[min(centre + 1, count - 1) * width:][:width]
            for x in 0 ..< width {
                out[x] = out[x] * (1 - mix) + middle[x] * mix + boost * (middle[x] - (above[x] + middle[x] + below[x]) / 3)
            }
        }
        last_texel = texel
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

@(test)
test_the_tiled_resampling_is_the_resampling_of_every_column :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count, target :: 300, 40, 7
    plane: []f32 = make([]f32, width * count)
    state: u32 = 9
    for k in 0 ..< width * count {
        state = state * 1664525 + 1013904223
        plane[k] = f32(state >> 8) / f32(1 << 24)
    }
    out: []f32 = make([]f32, width)
    for method in ResolutionMethod {
        for pos in 0 ..< target {
            for x0 := 0; x0 < width; x0 += RESAMPLE_TILE {
                n: int = min(RESAMPLE_TILE, width - x0)
                resampleTile(plane, x0, n, width, count, pos, target, method, out[x0:x0 + n])
            }
            same: bool = true
            for x in 0 ..< width { same = same && out[x] == resampleAt(plane, x, width, count, pos, target, method) }
            testing.expectf(t, same, "%v texel %d: the same numbers as the column at a time", method, pos)
        }
    }
}

@(test)
test_aliasing_samples_points_and_pulls_the_colours_apart :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    width, count :: 64, 16
    result: [2][]f32
    for variant in 0 ..< 2 {
        storage: []f32 = make([]f32, 4 * width * count)
        plane: int = width * count
        rows: Rows = {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:]}
        for r in 0 ..< count { for x in 0 ..< width { rows.y[r * width + x] = 0.5 + 0.4 * f32(x % 2) - 0.2 } }       // stripes one pixel wide, grey
        res: Resolution = {enabled = true, width = 16, method = .AREA, aliasing = 0.8 if variant == 1 else 0}
        passResolutionColumns(&rows, res)
        result[variant] = make([]f32, 2 * plane)
        copy(result[variant], rows.i)
        copy(result[variant][plane:], rows.q)
    }
    flat, moire: f32
    for k in 0 ..< 2 * width * count { flat = max(flat, abs(result[0][k])); moire = max(moire, abs(result[1][k])) }
    testing.expectf(t, flat < 1e-5, "area sampling of grey stripes stays grey: %v", flat)
    testing.expectf(t, moire > 0.01, "aliased sampling reads the colours apart and leaves false colour: %v", moire)
}
