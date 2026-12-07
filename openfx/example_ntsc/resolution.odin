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

// The target size for a picture of `width` x `count` rows: the width asked for (never more than the picture has), the rows in the same shape, an even number of them as NTSCRT takes (an odd one
// would draw one scanline more than it does, and the two patterns drift apart down the picture)
resolutionSize :: proc(res: Resolution, width, count: int) -> (dw, dh: int) {
    dw = clamp(res.width, 2, max(width, 2))
    dh = clamp(2 * int(math.round(f32(count) * f32(dw) / f32(max(width, 1)) / 2)), 2, max(count, 2))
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

// The texels a pixel covers when `n_dst` texels are drawn over `n_out` pixels: the engine scales the small picture to the output by the area each output pixel takes from it (a whole texel when
// the ratio is a whole number, so blocks stay crisp, otherwise the two texels it overlaps by their shares: no uneven 1 and 2 pixel blocks). Returns the first texel and the second one (equal when
// only one) with the weight of the second.
texelSpan :: proc(pos, n_dst, n_out: int) -> (first, second: int, weight: f32) {
    from, to: f32 = f32(pos) * f32(n_dst) / f32(n_out), f32(pos + 1) * f32(n_dst) / f32(n_out)
    first = clamp(int(math.floor(from + 1e-4)), 0, n_dst - 1)
    second = clamp(int(math.ceil(to - 1e-4)) - 1, first, n_dst - 1)
    if second == first { return first, first, 0 }
    return first, second, clamp((to - f32(second)) / (to - from), 0, 1)
}

// The columns: every row of the three planes taken down to `dw` texels and drawn back over the picture's width
passResolutionColumns :: proc(rows: ^Rows, res: Resolution) {
    width: int = rows.width
    dw, _ := resolutionSize(res, width, rows.count)
    if dw >= width { return }
    // the texels a pixel covers depend on the column only: made once for all rows and planes of the band
    RESOLUTION_SPAN_MAX :: 8192
    first, second: [RESOLUTION_SPAN_MAX]i32
    weight: [RESOLUTION_SPAN_MAX]f32
    tabled: bool = width <= RESOLUTION_SPAN_MAX
    if tabled {
        for x in 0 ..< width {
            f, s, w := texelSpan(x, dw, width)
            first[x], second[x], weight[x] = i32(f), i32(s), w
        }
    }
    for plane in 0 ..< 3 {
        data: []f32 = workPlane(rows^, plane)
        for row in 0 ..< rows.count {
            line: []f32 = data[row * width:(row + 1) * width]
            copy_of: []f32 = rows.scratch[row * width:(row + 1) * width]
            copy(copy_of, line)
            for t in 0 ..< dw { line[t] = resampleAt(copy_of, 0, 1, width, t, dw, res.method) }          // the texels in the first dw places
            // from the last pixel down: a pixel only reads texels at or before its own place (dw < width), which are not overwritten yet
            for x := width - 1; x >= 0; x -= 1 {
                f, s: int
                w: f32
                if tabled { f, s, w = int(first[x]), int(second[x]), weight[x] } else { f, s, w = texelSpan(x, dw, width) }
                line[x] = line[f] if s == f else line[f] * (1 - w) + line[s] * w
            }
        }
    }
}

// Aliasing, as in the sensor of NTSCRT (`DigitalVideoRenderer.sense`): the picture scaled down by the Method is blended towards the picture's own pixels at the middle of each texel, `mix` of the way
// (all of it at 50%), and above 50% those pixels are boosted by `boost` times their difference from the mean of the 3 x 3 pixels around them. Red and blue are read a third of a texel (of a capture
// pixel: `kx` source pixels) left and right of green, so a stripe pattern the texels cannot resolve beats as a rainbow; a one chip sensor (the webcam or camcorder of the camera) reads the three at
// one place. The blend is in red, green and blue: the planes are kept in R, G, B in `alias` before the stage (`passAliasSave`) and the result of the Method is blended with them after it.
aliasShare :: proc(aliasing: f32) -> (mix, boost: f32) { return min(1, aliasing * 2), max(0, aliasing * 2 - 1) * 1.5 }

// Whether the stage has anything to do for Aliasing (it needs the room in the workspace)
AliasWanted :: proc(res: Resolution) -> bool { return res.enabled && res.aliasing > 0 }

passAliasSave :: proc(rows: ^Rows) {
    if rows.alias[0] == nil { return }
    for k in 0 ..< rows.count * rows.width {
        base: int = rows.first * rows.width + k
        rows.alias[0][base], rows.alias[1][base], rows.alias[2][base] = YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
    }
}

// The point sample of texel (tx, ty) for channel `c` at the source pixel `sx` of the row `sy`, its detail boosted
@(private="file")
aliasRead :: proc(plane: []f32, width, count, sx, sy: int, boost: f32) -> f32 {
    v: f32 = plane[sy * width + sx]
    if !(boost > 0) { return v }
    sum: f32
    for dy in -1 ..= 1 {
        line: []f32 = plane[clamp(sy + dy, 0, count - 1) * width:][:width]
        for dx in -1 ..= 1 { sum += line[clamp(sx + dx, 0, width - 1)] }
    }
    return clamp(v + boost * (v - sum / 9), 0, 1)
}

passAliasBlend :: proc(whole: Rows, rows: ^Rows, res: Resolution, one_chip: bool) {
    if rows.alias[0] == nil || res.aliasing <= 0 { return }
    width, count: int = rows.width, whole.count
    dw, dh := resolutionSize(res, width, count)
    if dw >= width && dh >= count { return }
    mix, boost: f32 = aliasShare(res.aliasing)
    kx, ky: f32 = f32(width) / f32(dw), f32(count) / f32(dh)
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        ty: int = min(int((f32(at) + 0.5) * f32(dh) / f32(count)), dh - 1)
        sy: int = min(count - 1, int((f32(ty) + 0.5) * ky))
        last: int = -1
        point: [3]f32
        for x in 0 ..< width {
            tx: int = min(int((f32(x) + 0.5) * f32(dw) / f32(width)), dw - 1)
            if tx != last {
                centre: f32 = (f32(tx) + 0.5) * kx
                xg: int = min(width - 1, int(centre))
                xr, xb: int = xg, xg
                if !one_chip { xr, xb = clamp(int(centre - kx / 3), 0, width - 1), min(width - 1, int(centre + kx / 3)) }
                point = {aliasRead(rows.alias[0], width, count, xr, sy, boost), aliasRead(rows.alias[1], width, count, xg, sy, boost), aliasRead(rows.alias[2], width, count, xb, sy, boost)}
                last = tx
            }
            k: int = row * width + x
            r, g, b := YiqToRgb(rows.y[k], rows.i[k], rows.q[k])
            r, g, b = r + (point[0] - r) * mix, g + (point[1] - g) * mix, b + (point[2] - b) * mix
            rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(r, g, b)
        }
    }
}

// The rows of one plane into the scratch of the band: the texel rows a row covers are taken from the whole plane (`whole`), the result is stored by `passResolutionStore`
passResolutionRowsCompute :: proc(whole: Rows, rows: ^Rows, res: Resolution, plane: int) {
    width, count: int = rows.width, whole.count
    _, dh := resolutionSize(res, width, count)
    source: []f32 = workPlane(whole, plane)
    last_texel: int = -1                    // the texel of the row before when that row was exactly one texel
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        out: []f32 = rows.scratch[row * width:(row + 1) * width]
        if dh >= count {
            copy(out, source[at * width:(at + 1) * width])
            continue
        }
        first, second, weight := texelSpan(at, dh, count)
        if second == first && first == last_texel {
            copy(out, rows.scratch[(row - 1) * width:row * width])          // the rows of one texel are the same
            continue
        }
        for x0 := 0; x0 < width; x0 += RESAMPLE_TILE {
            n: int = min(RESAMPLE_TILE, width - x0)
            resampleTile(source, x0, n, width, count, first, dh, res.method, out[x0:x0 + n])
            if second != first {
                other: [RESAMPLE_TILE]f32
                resampleTile(source, x0, n, width, count, second, dh, res.method, other[:n])
                for i in 0 ..< n { out[x0 + i] = out[x0 + i] * (1 - weight) + other[i] * weight }
            }
        }
        last_texel = first if second == first else -1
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
    result: [3][]f32
    for variant in 0 ..< 3 {                                          // no aliasing, aliasing with three chips, aliasing with one chip
        storage: []f32 = make([]f32, 7 * width * count)
        workspace: Workspace = WorkspaceMake(storage, width, count, true)
        rows: Rows = WorkspaceRows(&workspace, 0, count)
        plane: int = width * count
        for r in 0 ..< count { for x in 0 ..< width { rows.y[r * width + x] = 0.5 + 0.4 * f32(x % 2) - 0.2 } }       // stripes one pixel wide, grey
        res: Resolution = {enabled = true, width = 16, method = .AREA, aliasing = 0.8 if variant > 0 else 0}
        passAliasSave(&rows)
        passResolutionColumns(&rows, res)
        for p in 0 ..< 3 {
            passResolutionRowsCompute(rows, &rows, res, p)
            passResolutionStore(&rows, p)
        }
        passAliasBlend(rows, &rows, res, variant == 2)
        result[variant] = make([]f32, 2 * plane)
        copy(result[variant], rows.i)
        copy(result[variant][plane:], rows.q)
    }
    flat, moire, one: f32
    for k in 0 ..< 2 * width * count { flat = max(flat, abs(result[0][k])); moire = max(moire, abs(result[1][k])); one = max(one, abs(result[2][k])) }
    testing.expectf(t, flat < 1e-5, "area sampling of grey stripes stays grey: %v", flat)
    testing.expectf(t, moire > 0.01, "points read a third of a texel apart leave false colour: %v", moire)
    testing.expectf(t, one < 1e-5, "a one chip sensor reads the three at one place: %v", one)
}

@(test)
test_the_texels_are_drawn_by_the_area_they_cover :: proc(t: ^testing.T) {
    for pos in 0 ..< 8 {                                                         // a whole ratio: one texel a pixel, blocks stay crisp
        first, second, _ := texelSpan(pos, 2, 8)
        testing.expect_value(t, first, pos / 4)
        testing.expect_value(t, second, first)
    }
    first, second, weight := texelSpan(2, 4, 5)                                  // 4 texels over 5 pixels: pixel 2 covers 1.6 .. 2.4
    testing.expect_value(t, first, 1)
    testing.expect_value(t, second, 2)
    testing.expect(t, abs(weight - 0.5) < 1e-5, "half of the pixel lies in each texel")
    width :: 10
    storage: [4 * width]f32
    rows: Rows = {width = width, count = 1, y = storage[0:width], i = storage[width:2 * width], q = storage[2 * width:3 * width], scratch = storage[3 * width:4 * width]}
    for x in 0 ..< width { rows.y[x] = f32(x % 2) }                              // 1 0 1 0 ...
    passResolutionColumns(&rows, Resolution{enabled = true, width = 5, method = .AREA})
    for x in 0 ..< width { testing.expectf(t, abs(rows.y[x] - 0.5) < 1e-5, "x %d: %v", x, rows.y[x]) }       // five texels of 0.5, each drawn over two pixels
}

@(test)
test_the_low_resolution_picture_has_an_even_number_of_rows :: proc(t: ^testing.T) {
    res: Resolution = {width = 256}
    for size in ([3][2]int{{640, 426}, {1280, 852}, {1920, 1280}}) {
        dw, dh := resolutionSize(res, size.x, size.y)
        testing.expect_value(t, dw, 256)
        testing.expect_value(t, dh, 170)
    }
}

