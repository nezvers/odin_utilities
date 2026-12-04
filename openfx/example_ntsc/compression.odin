package ntsc

// The picture after a lossy video codec: the compression half of the Digital video stage of NTSCRT, for what one frame can show (it comes after the camera and before the signal is made). There
// the stage is a small video codec run for real; here the block transform of the codec is run on the frame and its errors are drawn:
//   - the colour is kept at a lower resolution (4:2:2, 4:2:0, 4:1:1, as the codecs do) and decoded smooth or blocky
//   - every block of 4, 8 or 16 pixels goes through the DCT, its coefficients are rounded by the quantiser of JPEG (the tables of the standard, scaled by the quality exactly as libjpeg does),
//     and the block is rebuilt: the flat tiles, the ringing at edges and the loss of fine detail. The colour is coded in blocks of the same number of samples, so a block of it is as many pixels
//     as the subsampling makes it
//   - the decoder may smooth the block edges (deblocking), as H.264 does; edges that are really there (a large step) are left alone
//   - generations: the picture is coded again, the blocks of every generation a few pixels from where the last ones were, so block edges turn into ringing and ringing into mush
//   - data loss: blocks the decoder did not get, as runs of blocks (a stream losing packets), single blocks (a DV tape) or whole rows of blocks (a clogged head), shown as gray or as green (the
//     picture of all zeros) or with the row above pulled down. "Last picture" needs the picture before, which a frame does not have: nothing shows
//   - bit errors: a block turns into a striped pattern, or a brightness or colour error carries on along the rest of the row
// What needs the frames before (keyframes, datamosh, frame rate, the bitrate and its buffer), the Video 1 codec and the fields of the capture are not here.
//
// The transform of a block reads and writes only its block, the blocks are cut along lines that every band of rows starts at (`compBandRows`), so the result does not depend on the threads.

import "core:math"
import "core:testing"

ChromaSubsampling :: enum u8 {
    FULL,           // 4:4:4
    HALF,           // 4:2:2
    QUARTER,        // 4:2:0
    DV,             // 4:1:1
}

LossPattern :: enum u8 {
    PACKETS,
    DV_TAPE,
    CLOGGED_HEAD,
}

Concealment :: enum u8 {
    LAST_PICTURE,
    GRAY,
    GREEN,
    STRETCHED,
}

Compression :: struct {
    enabled: bool,
    block: int,                     // 4, 8 or 16
    chroma: ChromaSubsampling,
    smooth: bool,                   // the colour is interpolated back (else every sample is repeated)
    quality: f32,                   // 0 .. 1
    deblocking: f32,
    generations: int,               // codings after the first
    loss: f32,
    pattern: LossPattern,
    concealment: Concealment,
    bit_errors: f32,
    keyframes: f32,                 // seconds between keyframes (0: every frame is coded alone); acts through MoshReplay, which the plug-in runs
    datamosh: f32,                  // the chance that a keyframe is thrown away
    motion: MoshMotion,             // motion the decoder is told about that never happened
    motion_speed: f32,              // -1 .. 1
    reuse: bool,                    // a render of the next frame builds on the last one (see MoshCache)
}

COMP_BLOCK_MAX :: 16
COMP_DEBLOCK_LIMIT :: 0.12          // a step across a block edge larger than this is taken for a real edge

@(private="file")
LUMA_TABLE := [64]f32{
    16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
    18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99,
}
@(private="file")
CHROMA_TABLE := [64]f32{
    17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
}

// The size of one sample of the colour in pixels
compCell :: proc(chroma: ChromaSubsampling) -> (cw, ch: int) {
    switch chroma {
    case .FULL: return 1, 1
    case .HALF: return 2, 1
    case .QUARTER: return 2, 2
    case .DV: return 4, 1
    }
    return 1, 1
}

// Where the blocks of a coding start: every generation moves the grid by a few samples (the colour samples keep their places: the offset is a whole number of them)
compOffset :: proc(comp: Compression, pass: int) -> (ox, oy: int) {
    if pass == 0 { return 0, 0 }
    cw, ch: int = compCell(comp.chroma)
    return ((pass * 3) % comp.block) / cw * cw, ((pass * 5) % comp.block) / ch * ch
}

@(private="file")
floorDiv :: proc(a, b: int) -> int {
    q: int = a / b
    if a % b != 0 && (a < 0) != (b < 0) { q -= 1 }
    return q
}

// The rows of the picture of `count` a band starts and ends at: whole block rows of the colour (the larger of the two grids), the first one is the rows above the first line of the grid
compBandRows :: proc(comp: Compression, pass, count, part, parts: int) -> (from, to: int) {
    _, ch := compCell(comp.chroma)
    period: int = comp.block * ch
    _, oy := compOffset(comp, pass)
    start :: proc(k, oy, period: int) -> int { return k * period if oy == 0 else (0 if k == 0 else oy + (k - 1) * period) }
    blocks: int = (count + period - 1) / period if oy == 0 else 1 + max((count - oy + period - 1) / period, 0)
    return min(start(blocks * part / parts, oy, period), count), min(start(blocks * (part + 1) / parts, oy, period), count)
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// The transform

@(private="file")
DctTable :: [COMP_BLOCK_MAX][COMP_BLOCK_MAX]f32

@(private="file")
dctTable :: proc(n: int) -> (t: DctTable) {
    for u in 0 ..< n {
        a: f32 = math.sqrt(f32(1) / f32(n)) if u == 0 else math.sqrt(f32(2) / f32(n))
        for x in 0 ..< n { t[u][x] = a * math.cos(f32(2 * x + 1) * f32(u) * math.PI / f32(2 * n)) }
    }
    return
}

@(private="file")
Block :: [COMP_BLOCK_MAX][COMP_BLOCK_MAX]f32

// The two dimensional transform of an n x n block in place (forward, or inverse when `inverse`)
@(private="file")
dctBlock :: proc(block: ^Block, n: int, t: ^DctTable, inverse: bool) {
    tmp: Block
    for y in 0 ..< n {
        for u in 0 ..< n {
            sum: f32
            for x in 0 ..< n { sum += block[y][x] * (t[x][u] if inverse else t[u][x]) }
            tmp[y][u] = sum
        }
    }
    for u in 0 ..< n {
        for v in 0 ..< n {
            sum: f32
            for y in 0 ..< n { sum += tmp[y][u] * (t[y][v] if inverse else t[v][y]) }
            block[v][u] = sum
        }
    }
}

// The quantiser step of the coefficient (u, v) of an n x n block: the table of the standard (8 x 8) read at the same relative frequency, scaled by the quality as libjpeg does
@(private="file")
quantStep :: proc(table: ^[64]f32, quality: f32, u, v, n: int) -> f32 {
    q: f32 = clamp(math.round(quality * 100), 1, 100)
    scale: f32 = 5000 / q if q < 50 else 200 - 2 * q
    base: f32 = table[min(v * 8 / n, 7) * 8 + min(u * 8 / n, 7)]
    return clamp(math.floor((base * scale + 50) / 100), 1, 255)
}

// One plane through the block transform: the blocks of the grid that start at (ox, oy), `cw` x `ch` pixels to a sample, are averaged to samples, transformed, rounded, rebuilt and written back
// to every pixel of their sample. The rows of the band are [first, first + count) of the field, which the grid lines lie between.
@(private="file")
compPlane :: proc(data: []f32, rows: Rows, comp: Compression, luma: bool, pass: int) {
    width: int = rows.width
    n: int = comp.block
    cw, ch: int = 1, 1
    if !luma { cw, ch = compCell(comp.chroma) }
    ox, oy: int = compOffset(comp, pass)
    px, py: int = n * cw, n * ch
    table: DctTable = dctTable(n)
    quant: ^[64]f32 = &LUMA_TABLE if luma else &CHROMA_TABLE
    a, b: int = rows.first, rows.first + rows.count
    block: Block
    for my := floorDiv(a - oy, py); ; my += 1 {
        ty: int = oy + my * py
        if ty >= b { break }
        y0, y1 := max(ty, a), min(ty + py, b)
        if y1 <= y0 { continue }
        for mx := floorDiv(-ox, px); ; mx += 1 {
            tx: int = ox + mx * px
            if tx >= width { break }
            x0, x1 := max(tx, 0), min(tx + px, width)
            if x1 <= x0 { continue }
            for cv in 0 ..< n {
                for cu in 0 ..< n {
                    // the pixels of the sample that are in the picture (a sample outside of it takes the nearest line of pixels)
                    sx0: int = clamp(tx + cu * cw, x0, x1 - 1)
                    sx1: int = clamp(tx + (cu + 1) * cw, sx0 + 1, x1)
                    sy0: int = clamp(ty + cv * ch, y0, y1 - 1)
                    sy1: int = clamp(ty + (cv + 1) * ch, sy0 + 1, y1)
                    sum: f32
                    for yy in sy0 ..< sy1 { for xx in sx0 ..< sx1 { sum += data[(yy - a) * width + xx] } }
                    block[cv][cu] = (sum / f32((sx1 - sx0) * (sy1 - sy0)) - (0.5 if luma else 0)) * 255
                }
            }
            dctBlock(&block, n, &table, false)
            for v in 0 ..< n {
                for u in 0 ..< n {
                    step: f32 = quantStep(quant, comp.quality, u, v, n)
                    block[v][u] = math.round(block[v][u] / step) * step
                }
            }
            dctBlock(&block, n, &table, true)
            for yy in y0 ..< y1 {
                for xx in x0 ..< x1 { data[(yy - a) * width + xx] = block[(yy - ty) / ch][(xx - tx) / cw] / 255 + (0.5 if luma else 0) }
            }
        }
    }
}

// One coding of the band: the three planes through the block transform
passCompBlocks :: proc(rows: ^Rows, comp: Compression, pass: int) {
    compPlane(rows.y, rows^, comp, true, pass)
    compPlane(rows.i, rows^, comp, false, pass)
    compPlane(rows.q, rows^, comp, false, pass)
}

// The colour put back from its samples by interpolation (the decoder's "smooth"), into the scratch: the samples are read from the whole plane, which holds the value of the sample in all of its pixels
passCompUpsample :: proc(whole: Rows, rows: ^Rows, comp: Compression, plane: int) {
    cw, ch: int = compCell(comp.chroma)
    width, count: int = rows.width, whole.count
    data: []f32 = workPlane(whole, plane)
    at :: proc(data: []f32, width, count, cx, cy, cw, ch: int) -> f32 {
        return data[clamp(cy, 0, (count - 1) / ch) * ch * width + clamp(cx, 0, (width - 1) / cw) * cw]
    }
    for row in 0 ..< rows.count {
        fy: f32 = (f32(rows.first + row) + 0.5) / f32(ch) - 0.5
        cy: int = int(math.floor(fy))
        ay: f32 = fy - f32(cy)
        for x in 0 ..< width {
            fx: f32 = (f32(x) + 0.5) / f32(cw) - 0.5
            cx: int = int(math.floor(fx))
            ax: f32 = fx - f32(cx)
            top: f32 = at(data, width, count, cx, cy, cw, ch) * (1 - ax) + at(data, width, count, cx + 1, cy, cw, ch) * ax
            bottom: f32 = at(data, width, count, cx, cy + 1, cw, ch) * (1 - ax) + at(data, width, count, cx + 1, cy + 1, cw, ch) * ax
            rows.scratch[row * width + x] = top * (1 - ay) + bottom * ay
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// Deblocking

// Across the columns: the pixels at both sides of every block edge of a row move towards each other (not when the step is a real edge)
passCompDeblockColumns :: proc(rows: ^Rows, comp: Compression, pass: int) {
    if comp.deblocking <= 0 { return }
    width: int = rows.width
    cw, _ := compCell(comp.chroma)
    ox, _ := compOffset(comp, pass)
    for plane in 0 ..< 3 {
        period: int = comp.block * (cw if plane > 0 else 1)
        limit: f32 = COMP_DEBLOCK_LIMIT * (1 if plane == 0 else 0.7)
        data: []f32 = workPlane(rows^, plane)
        for row in 0 ..< rows.count {
            line: []f32 = data[row * width:(row + 1) * width]
            for edge := ox if ox > 0 else period; edge < width; edge += period {
                if edge < 2 || edge + 1 >= width { continue }
                d: f32 = line[edge] - line[edge - 1]
                if abs(d) > limit { continue }
                adjust: f32 = comp.deblocking * d * 0.25
                line[edge - 1] += adjust
                line[edge] -= adjust
                line[edge - 2] += adjust * 0.5
                line[edge + 1] -= adjust * 0.5
            }
        }
    }
}

// Across the rows of one plane into the scratch (the rows at the edges move towards each other, the others are copied); stored by `passResolutionStore`
passCompDeblockRows :: proc(whole: Rows, rows: ^Rows, comp: Compression, plane: int, pass: int) {
    width, count: int = rows.width, whole.count
    _, ch := compCell(comp.chroma)
    _, oy := compOffset(comp, pass)
    period: int = comp.block * (ch if plane > 0 else 1)
    limit: f32 = COMP_DEBLOCK_LIMIT * (1 if plane == 0 else 0.7)
    data: []f32 = workPlane(whole, plane)
    for row in 0 ..< rows.count {
        y: int = rows.first + row
        phase: int = ((y - oy) % period + period) % period
        for x in 0 ..< width {
            value: f32 = data[y * width + x]
            // the edge lies between the row before phase 0 and phase 0; rows at distance 1 and 2 of it move towards each other
            edge: int = -1
            sign, weight: f32
            if phase == 0 { edge, sign, weight = y, -1, 1 } else if phase == 1 { edge, sign, weight = y - 1, -1, 0.5 } else if phase == period - 1 { edge, sign, weight = y + 1, 1, 1 } else if phase == period - 2 { edge, sign, weight = y + 2, 1, 0.5 }
            if period >= 4 && edge >= 2 && edge + 1 < count {
                d: f32 = data[edge * width + x] - data[(edge - 1) * width + x]
                if abs(d) <= limit { value += sign * weight * comp.deblocking * d * 0.25 }
            }
            rows.scratch[row * width + x] = value
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// Errors

errorBlock :: proc(comp: Compression) -> int {
    return max(comp.block, 8)
}

// The blocks lost in the row of blocks `by` (as the pixel ranges of columns) and the chance of a single one: decided from the frame, the row and the column of the block, nothing else
compLost :: proc(ctx: ^Context, comp: Compression, bx, by, blocks_across: int) -> bool {
    if comp.loss <= 0 { return false }
    rng: Rng = RngMix(RngMix(RngForPass(ctx, .COMPRESSION), u64(by) + 1), 1)
    switch comp.pattern {
    case .PACKETS:
        // runs of blocks in reading order: a row may hold one that starts anywhere
        if RngFloat(&rng) >= comp.loss * 1.5 { return false }
        start: int = int(RngFloat(&rng) * f32(blocks_across))
        length: int = 1 + int(RngFloat(&rng) * comp.loss * f32(blocks_across) * 0.6)
        return bx >= start && bx < start + length
    case .DV_TAPE:
        block_rng: Rng = RngMix(RngMix(RngForPass(ctx, .COMPRESSION), u64(by) + 1), u64(bx) + 2)
        return RngFloat(&block_rng) < comp.loss * 0.08
    case .CLOGGED_HEAD:
        return RngFloat(&rng) < comp.loss * 0.3
    }
    return false
}

// The value of a lost block of a plane: gray, or the green of a picture of zeros
@(private="file")
concealed :: proc(comp: Compression, plane: int) -> f32 {
    y, i, q := RgbToYiq(0, 0.53, 0)
    switch comp.concealment {
    case .GRAY: return 0.5 if plane == 0 else 0
    case .GREEN: return y if plane == 0 else i if plane == 1 else q
    case .LAST_PICTURE, .STRETCHED:                // these two show picture, see passCompLoss
    }
    return 0
}

// The lost blocks of one plane into the scratch (the others copied); stored by `passResolutionStore`
passCompLoss :: proc(ctx: ^Context, whole: Rows, rows: ^Rows, comp: Compression, plane: int) {
    width: int = rows.width
    size: int = errorBlock(comp)
    across: int = (width + size - 1) / size
    data: []f32 = workPlane(whole, plane)
    previous: []f32 = whole.previous[plane]
    for row in 0 ..< rows.count {
        y: int = rows.first + row
        by: int = y / size
        for x in 0 ..< width {
            value: f32 = data[y * width + x]
            if compLost(ctx, comp, x / size, by, across) {
                switch comp.concealment {
                case .STRETCHED: value = data[max(by * size - 1, 0) * width + x]
                case .LAST_PICTURE: if previous != nil { value = previous[y * width + x] }          // the picture before, when the host gave one
                case .GRAY, .GREEN: value = concealed(comp, plane)
                }
            }
            rows.scratch[row * width + x] = value
        }
    }
}

// Bit errors: a block turns into stripes, or a level error is carried along the row to its end
passCompErrors :: proc(ctx: ^Context, rows: ^Rows, comp: Compression) {
    if comp.bit_errors <= 0 { return }
    width: int = rows.width
    size: int = errorBlock(comp)
    across: int = (width + size - 1) / size
    for row in 0 ..< rows.count {
        y: int = rows.first + row
        by: int = y / size
        for bx in 0 ..< across {
            rng: Rng = RngMix(RngMix(RngForPass(ctx, .COMPRESSION), u64(by) + 100), u64(bx) + 7)
            if RngFloat(&rng) >= comp.bit_errors * 0.03 { continue }
            kind: f32 = RngFloat(&rng)
            amount: f32 = (RngFloat(&rng) - 0.5) * 0.8
            x0: int = bx * size
            if kind < 0.5 {
                // detail that is decoded wrong: a bright striped or checkered pattern
                for x in x0 ..< min(x0 + size, width) {
                    rows.y[row * width + x] += 0.35 * (1 if ((x - x0) / 2 + (y % size) / 2) % 2 == 0 else -1) * (amount + 0.1 * math.sign(amount))
                }
            } else {
                // a level error that goes on along the row
                plane: []f32 = rows.y if kind < 0.75 else rows.i if kind < 0.9 else rows.q
                for x in x0 ..< width { plane[row * width + x] += amount * 0.5 }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
compRows :: proc(storage: []f32, width, count: int) -> Rows {
    plane: int = width * count
    return {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
}

@(private="file")
compDefault :: proc() -> Compression {
    return SettingsDefault().compression
}

@(test)
test_the_transform_rebuilds_a_block_and_a_low_quality_flattens_it :: proc(t: ^testing.T) {
    table: DctTable = dctTable(8)
    block: Block
    for y in 0 ..< 8 { for x in 0 ..< 8 { block[y][x] = f32((x * 7 + y * 3) % 11) } }
    original: Block = block
    dctBlock(&block, 8, &table, false)
    dctBlock(&block, 8, &table, true)
    for y in 0 ..< 8 { for x in 0 ..< 8 { testing.expectf(t, abs(block[y][x] - original[y][x]) < 1e-3, "the transform is exact: %v %v", block[y][x], original[y][x]) } }
    testing.expect_value(t, quantStep(&LUMA_TABLE, 0.5, 0, 0, 8), f32(16))     // quality 50 is the table itself
    testing.expect_value(t, quantStep(&LUMA_TABLE, 1, 7, 7, 8), f32(1))         // quality 100: steps of 1
    testing.expect(t, quantStep(&LUMA_TABLE, 0.1, 3, 3, 8) > quantStep(&LUMA_TABLE, 0.9, 3, 3, 8), "a lower quality has coarser steps")

    width, count :: 16, 16
    storage: [4 * width * count]f32
    rows: Rows = compRows(storage[:], width, count)
    for y in 0 ..< count { for x in 0 ..< width { rows.y[y * width + x] = 0.5 + 0.05 * math.sin(f32(x) * 1.3 + f32(y) * 0.7) } }
    sharp: [width * count]f32
    copy(sharp[:], rows.y)
    comp: Compression = compDefault()
    comp.enabled, comp.block, comp.chroma, comp.quality = true, 8, .FULL, 0.02
    passCompBlocks(&rows, comp, 0)
    flat: bool = true
    for y in 0 ..< 8 { for x in 1 ..< 8 { if abs(rows.y[y * width + x] - rows.y[y * width]) > 1e-3 { flat = false } } }
    testing.expect(t, flat, "a quality of 2% leaves a flat tile in a block")
}

@(test)
test_the_colour_is_kept_at_a_lower_resolution_and_decoded_smooth_or_blocky :: proc(t: ^testing.T) {
    width, count :: 16, 8
    storage: [4 * width * count]f32
    rows: Rows = compRows(storage[:], width, count)
    for y in 0 ..< count { for x in 0 ..< width { rows.i[y * width + x] = 0.3 if x % 2 == 0 else -0.3 } }
    comp: Compression = compDefault()
    comp.enabled, comp.block, comp.chroma, comp.quality = true, 8, .HALF, 1
    passCompBlocks(&rows, comp, 0)
    testing.expect(t, abs(rows.i[0]) < 0.02 && abs(rows.i[1]) < 0.02, "a colour alternating every pixel is averaged away by 4:2:2")
    testing.expect_value(t, rows.i[2], rows.i[3])                               // blocky: both pixels of a sample are the same
    for y in 0 ..< count { for x in 0 ..< width { rows.i[y * width + x] = f32(x / 2) * 0.1 } }
    whole: Rows = rows
    passCompUpsample(whole, &rows, comp, 1)
    testing.expect(t, rows.scratch[3] > rows.scratch[2] && rows.scratch[2] > rows.scratch[1], "smooth: the steps between samples are ramps")
}

@(test)
test_a_band_of_rows_gives_the_same_picture_as_the_whole_and_the_grid_moves_with_the_generation :: proc(t: ^testing.T) {
    width, count :: 24, 40
    whole_storage, part_storage: [4 * width * count]f32
    fill :: proc(rows: ^Rows) {
        for y in 0 ..< rows.count { for x in 0 ..< rows.width {
            k: int = y * rows.width + x
            rows.y[k] = 0.5 + 0.4 * math.sin(f32(x) * 0.9 + f32(y) * 0.45)
            rows.i[k] = 0.2 * math.cos(f32(x) * 0.5 - f32(y) * 0.3)
            rows.q[k] = 0.1 * math.sin(f32(y) * 0.6)
        } }
    }
    comp: Compression = compDefault()
    comp.enabled, comp.block, comp.chroma, comp.quality, comp.generations = true, 8, .QUARTER, 0.2, 2
    for pass in 0 ..< 3 {
        whole: Rows = compRows(whole_storage[:], width, count)
        if pass == 0 { fill(&whole) }
        passCompBlocks(&whole, comp, pass)
    }
    parts: Rows = compRows(part_storage[:], width, count)
    fill(&parts)
    plane: int = width * count
    for pass in 0 ..< 3 {
        for part in 0 ..< 3 {
            from, to := compBandRows(comp, pass, count, part, 3)
            if to <= from { continue }
            band: Rows = {width = width, count = to - from, first = from, y = parts.y[from * width:to * width], i = parts.i[from * width:to * width], q = parts.q[from * width:to * width], scratch = parts.scratch[from * width:to * width]}
            passCompBlocks(&band, comp, pass)
        }
    }
    same: bool = true
    for k in 0 ..< 3 * plane { if whole_storage[k] != part_storage[k] { same = false } }
    testing.expect(t, same, "three bands cut at block lines, three generations: the same picture as one run")
    ox0, oy0 := compOffset(comp, 0)
    ox1, oy1 := compOffset(comp, 1)
    testing.expect(t, ox0 == 0 && oy0 == 0 && (ox1 != 0 || oy1 != 0), "the grid of the next generation lies elsewhere")
    from, to := compBandRows(comp, 0, count, 0, 1)
    testing.expect_value(t, from, 0)
    testing.expect_value(t, to, count)
}

@(test)
test_data_loss_is_decided_by_the_block_and_the_frame_and_shows_gray_green_or_the_row_above :: proc(t: ^testing.T) {
    comp: Compression = compDefault()
    comp.enabled, comp.loss, comp.pattern, comp.concealment = true, 1, .DV_TAPE, .GRAY
    lost: int
    for frame in 0 ..< 20 {
        ctx: Context = {frame = frame}
        for by in 0 ..< 10 { for bx in 0 ..< 10 { if compLost(&ctx, comp, bx, by, 10) { lost += 1 } } }
    }
    testing.expect(t, lost > 50 && lost < 400, "single blocks are lost: about 8 in 100 at the top of the knob")
    ctx: Context = {frame = 1}
    a, b: bool = compLost(&ctx, comp, 3, 4, 10), compLost(&ctx, comp, 3, 4, 10)
    testing.expect_value(t, a, b)
    comp.loss = 0
    testing.expect(t, !compLost(&ctx, comp, 3, 4, 10), "nothing is lost with the knob down")

    width, count :: 16, 16
    storage: [4 * width * count]f32
    rows: Rows = compRows(storage[:], width, count)
    for k in 0 ..< width * count { rows.y[k] = 0.9 }
    comp.loss, comp.pattern = 1, .CLOGGED_HEAD
    comp.concealment = .GRAY
    whole: Rows = rows
    ctx = {frame = 0}
    for frame in 0 ..< 10 {
        ctx = {frame = frame}
        passCompLoss(&ctx, whole, &rows, comp, 0)
        for k in 0 ..< width * count { if rows.scratch[k] == 0.5 { return } }
    }
    testing.expect(t, false, "some frame of ten loses a row of blocks, shown as gray")
}

@(test)
test_a_lost_block_shows_the_picture_before_when_there_is_one :: proc(t: ^testing.T) {
    width, count :: 16, 16
    storage: [7 * width * count]f32
    plane: int = width * count
    rows: Rows = compRows(storage[:], width, count)
    rows.previous = {storage[4 * plane:5 * plane], storage[5 * plane:6 * plane], storage[6 * plane:7 * plane]}
    for k in 0 ..< plane { rows.y[k], rows.previous[0][k] = 0.9, 0.2 }
    comp: Compression = compDefault()
    comp.enabled, comp.loss, comp.pattern, comp.concealment = true, 1, .CLOGGED_HEAD, .LAST_PICTURE
    whole: Rows = rows
    for frame in 0 ..< 10 {
        ctx: Context = {frame = frame}
        passCompLoss(&ctx, whole, &rows, comp, 0)
        for k in 0 ..< plane { if rows.scratch[k] == 0.2 { return } }
    }
    testing.expect(t, false, "a block lost in some frame of ten shows the picture before")
}

@(test)
test_a_lost_block_stays_as_it_is_when_the_host_gave_no_picture_before :: proc(t: ^testing.T) {
    width, count :: 16, 16
    storage: [4 * width * count]f32
    rows: Rows = compRows(storage[:], width, count)
    for k in 0 ..< width * count { rows.y[k] = 0.9 }
    comp: Compression = compDefault()
    comp.enabled, comp.loss, comp.pattern, comp.concealment = true, 1, .CLOGGED_HEAD, .LAST_PICTURE
    whole: Rows = rows
    for frame in 0 ..< 10 {
        ctx: Context = {frame = frame}
        passCompLoss(&ctx, whole, &rows, comp, 0)
        for k in 0 ..< width * count { testing.expect_value(t, rows.scratch[k], f32(0.9)) }
    }
}

@(test)
test_deblocking_smooths_a_small_step_at_a_block_edge_and_keeps_a_real_edge :: proc(t: ^testing.T) {
    width, count :: 16, 8
    storage: [4 * width * count]f32
    rows: Rows = compRows(storage[:], width, count)
    comp: Compression = compDefault()
    comp.enabled, comp.block, comp.chroma, comp.deblocking = true, 8, .FULL, 1
    for y in 0 ..< count { for x in 0 ..< width { rows.y[y * width + x] = 0.4 if x < 8 else 0.5 } }
    passCompDeblockColumns(&rows, comp, 0)
    testing.expect(t, rows.y[7] > 0.4 && rows.y[8] < 0.5, "the small step is smoothed")
    for y in 0 ..< count { for x in 0 ..< width { rows.y[y * width + x] = 0.1 if x < 8 else 0.9 } }
    passCompDeblockColumns(&rows, comp, 0)
    testing.expect_value(t, rows.y[7], f32(0.1))
    testing.expect_value(t, rows.y[8], f32(0.9))
}
