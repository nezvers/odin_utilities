package ntsc

// The picture after a lossy video codec: the compression half of the Digital video stage of NTSCRT, for what one frame can show (it comes after the camera and before the signal is made). There
// the stage is a small video codec run for real; here the block transform of the codec is run on the frame and its errors are drawn:
//   - the colour is kept at a lower resolution (4:2:2, 4:2:0, 4:1:1, as the codecs do) and decoded smooth or blocky
//   - every block of 4, 8 or 16 pixels goes through the DCT, its coefficients are rounded by the quantiser of JPEG (the tables of the standard, times the scale NTSCRT derives from the quality (`compTableScale`)),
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

CompCodec :: enum u8 { DCT, BLOCK_COLORS }

Compression :: struct {
    enabled: bool,
    codec: CompCodec,               // BLOCK_COLORS (Microsoft Video 1) codes 4 x 4 blocks as one, two or eight flat 15 bit colours; the settings then have block 4, full colour and no deblocking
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
    bitrate: f32,                   // the bitrate limit 0 .. 1 (0: none), see compBitsPerPixel
    strictness: f32,                // fixed bitrate 0 .. 1: busy frames get coarser steps
    buffer: f32,                    // seconds of bits that may be borrowed
    // set by the plug-in for the frame, not controls:
    coarseness: f32,                // what the steps of the quantiser are multiplied by (below 1 is 1): the quality the bitrate leaves
    buffer_frames: f32,             // the buffer in frames
    fill: f32,                      // bits the buffer is in debt (the frames before borrowed them), set by RateReplay
}

COMP_BLOCK_MAX :: 16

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

// The basis: t[u][x] the weight of sample x in coefficient u, and the same turned around (tt[x][u]) so that both products are read along the row
@(private="file")
DctTable :: struct {
    t, tt: [COMP_BLOCK_MAX][COMP_BLOCK_MAX]f32,
}

@(private="file")
dctTable :: proc(n: int) -> (table: DctTable) {
    for u in 0 ..< n {
        a: f32 = math.sqrt(f32(1) / f32(n)) if u == 0 else math.sqrt(f32(2) / f32(n))
        for x in 0 ..< n {
            table.t[u][x] = a * math.cos(f32(2 * x + 1) * f32(u) * math.PI / f32(2 * n))
            table.tt[x][u] = table.t[u][x]
        }
    }
    return
}

@(private="file")
Block :: [COMP_BLOCK_MAX][COMP_BLOCK_MAX]f32

// The two dimensional transform of an n x n block in place (forward, or inverse when `inverse`). The sums run along the output (u) in the inner loop, which the compiler runs on a vector; every output
// is still added up over its samples in order, from the first, so the numbers are the ones of the plain loops
@(private="file")
dctBlockOf :: proc(block: ^Block, table: ^DctTable, inverse: bool, $N: int) {
    tmp: Block
    first: ^[COMP_BLOCK_MAX][COMP_BLOCK_MAX]f32 = &table.t if inverse else &table.tt     // [x][u]: the weight of sample x in output u
    for y in 0 ..< N {
        for x in 0 ..< N {
            sample: f32 = block[y][x]
            for u in 0 ..< N { tmp[y][u] += sample * first[x][u] }
        }
    }
    for v in 0 ..< N {
        row: [COMP_BLOCK_MAX]f32
        for y in 0 ..< N {
            weight: f32 = table.t[y][v] if inverse else table.t[v][y]
            for u in 0 ..< N { row[u] += tmp[y][u] * weight }
        }
        for u in 0 ..< N { block[v][u] = row[u] }
    }
}

// The sizes the codecs use have loops of a size the compiler knows (it unrolls them and runs the sums on vectors); the same sums as the general one
@(private="file")
dctBlock :: proc(block: ^Block, n: int, table: ^DctTable, inverse: bool) {
    switch n {
    case 4: dctBlockOf(block, table, inverse, 4)
    case 8: dctBlockOf(block, table, inverse, 8)
    case 16: dctBlockOf(block, table, inverse, 16)
    case: dctBlockGeneral(block, n, table, inverse)
    }
}

@(private="file")
dctBlockGeneral :: proc(block: ^Block, n: int, table: ^DctTable, inverse: bool) {
    tmp: Block
    first: ^[COMP_BLOCK_MAX][COMP_BLOCK_MAX]f32 = &table.t if inverse else &table.tt     // [x][u]: the weight of sample x in output u
    for y in 0 ..< n {
        for x in 0 ..< n {
            sample: f32 = block[y][x]
            for u in 0 ..< n { tmp[y][u] += sample * first[x][u] }
        }
    }
    for v in 0 ..< n {
        row: [COMP_BLOCK_MAX]f32
        for y in 0 ..< n {
            weight: f32 = table.t[y][v] if inverse else table.t[v][y]
            for u in 0 ..< n { row[u] += tmp[y][u] * weight }
        }
        for u in 0 ..< n { block[v][u] = row[u] }
    }
}

// The multiple of the reference tables the Quality control asks for, as in NTSCRT (`DigitalCodec.table_scale`): 25 at 0 to 0.1 at 1. The square root of the scale runs linearly with the slider (5 to
// the square root of 0.1), so every step of the slider changes the damage by about the same amount.
compTableScale :: proc(quality: f32) -> f32 {
    root: f32 = 5 + (math.sqrt(f32(0.1)) - 5) * clamp(quality, 0, 1)
    return root * root
}

// The coarsest the bitrate limit may push the quantiser: a scale of 8 (Quality 46%), blocks flatten to their averages but keep their colours
COMP_COARSEST_SCALE :: 8

// The quantiser step of the coefficient (u, v) of an n x n block (`Steps.from_scale`): the JPEG table of the standard read at the same spatial frequency (between two entries for 16 x 16) times
// (n / 8) ^ 0.5, so that the damage at one quality is about the same for every block size, times the scale, rounded, at least 1. `coarseness` multiplies the scale before it is rounded.
@(private="file")
quantStep :: proc(table: ^[64]f32, quality: f32, u, v, n: int, coarseness: f32 = 1) -> f32 {
    scale: f32 = compTableScale(quality) * (coarseness if coarseness > 0 else 1)
    base: f32
    if n == 8 {
        base = table[v * 8 + u]
    } else {
        gain: f32 = math.sqrt(f32(n) / 8)
        fu, fv: f32 = f32(u) * 8 / f32(n), f32(v) * 8 / f32(n)
        u0, v0: int = min(7, int(fu)), min(7, int(fv))
        u1, v1: int = min(7, u0 + 1), min(7, v0 + 1)
        tu, tv: f32 = fu - f32(u0), fv - f32(v0)
        top: f32 = table[v0 * 8 + u0] + (table[v0 * 8 + u1] - table[v0 * 8 + u0]) * tu
        bottom: f32 = table[v1 * 8 + u0] + (table[v1 * 8 + u1] - table[v1 * 8 + u0]) * tu
        base = (top + (bottom - top) * tv) * gain
    }
    return max(1, math.round(base * scale))
}

// One plane through the block transform: the blocks of the grid that start at (ox, oy), `cw` x `ch` pixels to a sample, are averaged to samples, transformed, rounded, rebuilt and written back
// to every pixel of their sample. The rows of the band are [first, first + count) of the field, which the grid lines lie between.
@(private="file")
compPlane :: proc(data: []f32, rows: Rows, comp: Compression, luma: bool, pass: int, centre: f32 = 0, histogram: ^CompHistogram = nil) {
    width: int = rows.width
    n: int = comp.block
    cw, ch: int = 1, 1
    if !luma { cw, ch = compCell(comp.chroma) }
    ox, oy: int = compOffset(comp, pass)
    px, py: int = n * cw, n * ch
    table: DctTable = dctTable(n)
    quant: ^[64]f32 = &LUMA_TABLE if luma else &CHROMA_TABLE
    // the steps of the quantiser are the same for every block: made once (the plain and the coarsened ones)
    plain, coarse_steps: Block
    for v in 0 ..< n { for u in 0 ..< n {
        plain[v][u] = quantStep(quant, comp.quality, u, v, n)
        coarse_steps[v][u] = quantStep(quant, comp.quality, u, v, n, comp.coarseness)
    } }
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
            // one pixel a sample and the whole block in the picture (the most of them): read straight, the same numbers as the general way (a sum of one pixel over one)
            direct: bool = cw == 1 && ch == 1 && x1 - x0 == px && y1 - y0 == py
            if direct {
                for cv in 0 ..< n {
                    line: []f32 = data[(ty + cv - a) * width + tx:][:n]
                    for cu in 0 ..< n { block[cv][cu] = (line[cu] - centre) * 255 }
                }
            }
            for cv in 0 ..< n {
                if direct { break }
                for cu in 0 ..< n {
                    // the pixels of the sample that are in the picture (a sample outside of it takes the nearest line of pixels)
                    sx0: int = clamp(tx + cu * cw, x0, x1 - 1)
                    sx1: int = clamp(tx + (cu + 1) * cw, sx0 + 1, x1)
                    sy0: int = clamp(ty + cv * ch, y0, y1 - 1)
                    sy1: int = clamp(ty + (cv + 1) * ch, sy0 + 1, y1)
                    sum: f32
                    for yy in sy0 ..< sy1 { for xx in sx0 ..< sx1 { sum += data[(yy - a) * width + xx] } }
                    block[cv][cu] = (sum / f32((sx1 - sx0) * (sy1 - sy0)) - centre) * 255
                }
            }
            dctBlock(&block, n, &table, false)
            if histogram != nil {
                // only counting: how many coefficients there are of every size against their step
                for v in 0 ..< n { for u in 0 ..< n { compCount(histogram, abs(block[v][u]) / plain[v][u]) } }
                continue
            }
            for v in 0 ..< n {
                for u in 0 ..< n {
                    step: f32 = coarse_steps[v][u]
                    block[v][u] = math.round(block[v][u] / step) * step
                }
            }
            dctBlock(&block, n, &table, true)
            if direct {
                for cv in 0 ..< n {
                    line: []f32 = data[(ty + cv - a) * width + tx:][:n]
                    for cu in 0 ..< n { line[cu] = block[cv][cu] / 255 + centre }
                }
                continue
            }
            for yy in y0 ..< y1 {
                for xx in x0 ..< x1 { data[(yy - a) * width + xx] = block[(yy - ty) / ch][(xx - tx) / cw] / 255 + centre }
            }
        }
    }
}

// One coding of the band: the three planes through the block transform
passCompBlocks :: proc(rows: ^Rows, comp: Compression, pass: int) {
    compPlane(rows.y, rows^, comp, true, pass, 0.5)
    compPlane(rows.i, rows^, comp, false, pass)
    compPlane(rows.q, rows^, comp, false, pass)
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// The bitrate limit: how many bits a coding of the picture would take, and how coarse the steps have to be for it to fit. The count is the size of every quantised coefficient in a run length
// code (a few bits for where it is and its sign, two more every time it doubles; the estimate of NTSCRT); it is made from a histogram of the coefficients against their steps, so that trying a
// coarseness costs a pass over a few hundred bins and not over the picture.

COMP_BINS :: 224
COMP_BINS_PER_OCTAVE :: 16
COMP_BIN_LOWEST :: -3                       // the exponent of the smallest ratio counted (2^-3): smaller ones round to zero at any coarseness of 1 or more
COMP_RATE_PARTS :: 16                       // the histograms of the bands of an analysis

CompHistogram :: struct {
    bins: [COMP_BINS]u32,
}

// Counts a coefficient of `ratio` times its step: the bin is the exponent and the top 4 bits of the mantissa (16 bins an octave, linear within it)
@(private="file")
compCount :: proc(histogram: ^CompHistogram, ratio: f32) {
    if ratio < 0.125 { return }
    bits: u32 = transmute(u32)ratio
    bin: int = (int(bits >> 23) - 127 - COMP_BIN_LOWEST) * COMP_BINS_PER_OCTAVE + int((bits >> 19) & 15)
    histogram.bins[min(bin, COMP_BINS - 1)] += 1
}

// The ratio at the middle of a bin
@(private="file")
compBinRatio :: proc(bin: int) -> f32 {
    exponent: int = bin / COMP_BINS_PER_OCTAVE + COMP_BIN_LOWEST
    return math.pow(f32(2), f32(exponent)) * (1 + (f32(bin % COMP_BINS_PER_OCTAVE) + 0.5) / COMP_BINS_PER_OCTAVE)
}

// Bits one quantised value costs
compLevelBits :: proc(level: int) -> int {
    if level == 0 { return 0 }
    length: int
    for l := level; l > 0; l >>= 1 { length += 1 }
    return 2 + 2 * length
}

// The bits the coefficients of the histogram take with the steps multiplied by `coarseness`
compBits :: proc(histogram: ^CompHistogram, coarseness: f32) -> f64 {
    total: f64
    for bin in 0 ..< COMP_BINS {
        if histogram.bins[bin] == 0 { continue }
        total += f64(histogram.bins[bin]) * f64(compLevelBits(int(compBinRatio(bin) / coarseness + 0.5)))
    }
    return total
}

// The coarseness from `finest` up to `coarsest` that makes the picture fit `budget` bits, and what it takes. When even the coarsest does not fit that is what is returned (fits is false).
compFit :: proc(histogram: ^CompHistogram, finest, coarsest: f32, budget: f64) -> (coarseness: f32, bits: f64, fits: bool) {
    first: f64 = compBits(histogram, finest)
    if first <= budget { return finest, first, true }
    most: f64 = compBits(histogram, coarsest)
    if most > budget { return coarsest, most, false }
    lo, hi: f32 = math.ln(finest), math.ln(coarsest)
    best: f32 = coarsest
    best_bits: f64 = most
    for _ in 0 ..< 10 {
        mid: f32 = (lo + hi) * 0.5
        cost: f64 = compBits(histogram, math.exp(mid))
        if cost <= budget { hi, best, best_bits = mid, math.exp(mid), cost } else { lo = mid }
    }
    return best, best_bits, true
}

// The bits a pixel may take at the setting of the limit: about 2 at the top of the slider down to a hundredth at the bottom (0: no limit)
compBitsPerPixel :: proc(bitrate: f32) -> f64 {
    if bitrate <= 0 { return 0 }
    return 2 * math.pow(f64(0.005), f64(min(bitrate, 1)))
}

// How coarse the steps may get: the scale of the coarsest allowed (8), no finer than the quality asks for
compCoarsest :: proc(comp: Compression) -> f32 {
    return max(1, COMP_COARSEST_SCALE / compTableScale(comp.quality))
}

// How much a fixed bitrate coarsens the steps of a frame: in proportion to how much there is to code against a typical frame
compSqueeze :: proc(complexity, typical, strictness: f32) -> f32 {
    if strictness <= 0 { return 1 }
    return min(6, max(0.5, math.pow(max(0.05, complexity / typical), strictness)))
}

// The mean absolute gradient of the luma (in steps of 1/255): how much detail a picture holds
compDetail :: proc(luma: []f32, width, height: int) -> f32 {
    if width < 2 || height < 1 { return 0 }
    sum: f64
    for y in 0 ..< height {
        row: []f32 = luma[y * width:(y + 1) * width]
        below: []f32 = luma[min(y + 1, height - 1) * width:][:width]
        for x in 0 ..< width - 1 { sum += f64(abs(row[x + 1] - row[x]) + abs(below[x] - row[x])) }
    }
    return f32(sum / f64(width * height)) * 255
}

// The coefficients of a band of the picture counted into `histogram` (grid of the first coding). `intra`: the picture is coded itself (the luma is taken around the middle grey), else it is
// a difference
passCompAnalyse :: proc(rows: ^Rows, comp: Compression, histogram: ^CompHistogram, intra: bool) {
    compPlane(rows.y, rows^, comp, true, 0, 0.5 if intra else 0, histogram)
    compPlane(rows.i, rows^, comp, false, 0, 0, histogram)
    compPlane(rows.q, rows^, comp, false, 0, 0, histogram)
}

// The colour put back from its samples by interpolation (the decoder's "smooth"), into the scratch: the samples are read from the whole plane, which holds the value of the sample in all of its pixels
passCompUpsample :: proc(whole: Rows, rows: ^Rows, comp: Compression, plane: int) {
    cw, ch: int = compCell(comp.chroma)
    width, count: int = rows.width, whole.count
    data: []f32 = workPlane(whole, plane)
    // the columns do not depend on the row: for a tile of columns the two samples a pixel is taken from and the share of the second are made once, then every row of the band is a gather and a blend
    // (the same operations in the same order as one pixel at a time)
    TILE :: 256
    left, right: [TILE]int
    share: [TILE]f32
    for x0 := 0; x0 < width; x0 += TILE {
        n: int = min(TILE, width - x0)
        for i in 0 ..< n {
            fx: f32 = (f32(x0 + i) + 0.5) / f32(cw) - 0.5
            cx: int = int(math.floor(fx))
            share[i] = fx - f32(cx)
            left[i], right[i] = clamp(cx, 0, (width - 1) / cw) * cw, clamp(cx + 1, 0, (width - 1) / cw) * cw
        }
        for row in 0 ..< rows.count {
            fy: f32 = (f32(rows.first + row) + 0.5) / f32(ch) - 0.5
            cy: int = int(math.floor(fy))
            ay: f32 = fy - f32(cy)
            above: []f32 = data[clamp(cy, 0, (count - 1) / ch) * ch * width:][:width]
            below: []f32 = data[clamp(cy + 1, 0, (count - 1) / ch) * ch * width:][:width]
            out: []f32 = rows.scratch[row * width + x0:][:n]
            for i in 0 ..< n {
                ax: f32 = share[i]
                top: f32 = above[left[i]] * (1 - ax) + above[right[i]] * ax
                bottom: f32 = below[left[i]] * (1 - ax) + below[right[i]] * ax
                out[i] = top * (1 - ay) + bottom * ay
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// Deblocking

// NTSCRT's loop filter (`DigitalCodec.deblock`) across one block edge: p1 p0 | q0 q1. The step is smoothed only when it is quantisation, not picture: smaller than the threshold with both outer
// pixels within half of it of their neighbour. The two nearest pixels move 3/8 of the step times the strength towards each other, the outer ones 1/8.
@(private="file")
deblockEdge :: proc(p1, p0, q0, q1, threshold, strength: f32) -> (dp1, dp0, dq0, dq1: f32) {
    delta: f32 = q0 - p0
    if !(abs(delta) < threshold && abs(p1 - p0) < threshold / 2 && abs(q1 - q0) < threshold / 2) { return }
    return delta * 0.125 * strength, delta * 0.375 * strength, -delta * 0.375 * strength, -delta * 0.125 * strength
}

// The threshold of the filter (0 .. 1): the strength times 4 plus 0.9 of the flat step of the quantiser (the one of the differences, 16 times the scale), in code values
@(private="file")
deblockThreshold :: proc(comp: Compression) -> f32 {
    scale: f32 = compTableScale(comp.quality) * (comp.coarseness if comp.coarseness > 0 else 1)
    inter: f32 = max(1, 16 * scale * math.sqrt(f32(comp.block) / 8) if comp.block != 8 else 16 * scale)
    return comp.deblocking * (4 + 0.9 * inter) / 255
}

// Across the columns: the pixels at both sides of every block edge of a row move towards each other (not when the step is a real edge)
passCompDeblockColumns :: proc(rows: ^Rows, comp: Compression, pass: int) {
    if comp.deblocking <= 0 { return }
    width: int = rows.width
    cw, _ := compCell(comp.chroma)
    ox, _ := compOffset(comp, pass)
    threshold: f32 = deblockThreshold(comp)
    for plane in 0 ..< 3 {
        period: int = comp.block * (cw if plane > 0 else 1)
        data: []f32 = workPlane(rows^, plane)
        for row in 0 ..< rows.count {
            line: []f32 = data[row * width:(row + 1) * width]
            for edge := ox if ox > 0 else period; edge < width; edge += period {
                if edge < 2 || edge + 1 >= width { continue }
                d1, d0, e0, e1 := deblockEdge(line[edge - 2], line[edge - 1], line[edge], line[edge + 1], threshold, comp.deblocking)
                line[edge - 2] += d1
                line[edge - 1] += d0
                line[edge] += e0
                line[edge + 1] += e1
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
    threshold: f32 = deblockThreshold(comp)
    data: []f32 = workPlane(whole, plane)
    for row in 0 ..< rows.count {
        y: int = rows.first + row
        phase: int = ((y - oy) % period + period) % period
        for x in 0 ..< width {
            value: f32 = data[y * width + x]
            // the edge lies between the row before phase 0 and phase 0: phase 0 is q0, 1 is q1, the last is p0 and the one before p1
            edge: int = -1
            if phase == 0 { edge = y } else if phase == 1 { edge = y - 1 } else if phase == period - 1 { edge = y + 1 } else if phase == period - 2 { edge = y + 2 }
            if period >= 4 && edge >= 2 && edge + 1 < count {
                d1, d0, e0, e1 := deblockEdge(data[(edge - 2) * width + x], data[(edge - 1) * width + x], data[edge * width + x], data[(edge + 1) * width + x], threshold, comp.deblocking)
                if phase == 0 { value += e0 } else if phase == 1 { value += e1 } else if phase == period - 1 { value += d0 } else { value += d1 }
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
    testing.expect_value(t, quantStep(&LUMA_TABLE, 0, 0, 0, 8), f32(400))       // quality 0: 25 times the table (JPEG's 16)
    testing.expect_value(t, quantStep(&LUMA_TABLE, 1, 7, 7, 8), f32(10))        // quality 1: a tenth of the table (99), rounded
    testing.expect_value(t, quantStep(&LUMA_TABLE, 0, 0, 0, 4), f32(283))       // a block of 4: the step of the same frequency times (4 / 8) ^ 0.5
    testing.expect_value(t, quantStep(&LUMA_TABLE, 0, 1, 0, 16), f32(round_to(0.5 * (16 + 11) * 25 * 1.4142135)))   // a block of 16 reads between two entries of the table
    testing.expectf(t, abs(compTableScale(0.46) - COMP_COARSEST_SCALE) < 0.1, "quality 46%% is the coarsest scale: %v", compTableScale(0.46))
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

@(test)
testBitrateFit :: proc(t: ^testing.T) {
    h: CompHistogram
    for k in 0 ..< 1000 { compCount(&h, 0.2 + f32(k) * 0.05) }                 // ratios of 0.2 .. 50 against their steps
    finest: f64 = compBits(&h, 1)
    coarse: f64 = compBits(&h, 4)
    testing.expect(t, coarse < finest, "coarser steps take fewer bits")
    c, bits, fits := compFit(&h, 1, 8, finest * 0.8)
    testing.expect(t, fits && bits <= finest * 0.8 && c > 1, "a tighter budget gets a coarser quantiser that fits")
    c2, _, fits2 := compFit(&h, 1, 8, 1)
    testing.expect(t, !fits2 && c2 == 8, "a budget nothing fits in gets the coarsest")
    c3, _, _ := compFit(&h, 1, 8, finest * 2)
    testing.expect_value(t, c3, f32(1))
    testing.expect(t, compBitsPerPixel(0) == 0 && compBitsPerPixel(1) < compBitsPerPixel(0.5) && compBitsPerPixel(0.01) < 2, "the slider tightens")
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// Block colours (Microsoft Video 1, 1992): every 4 x 4 block of the picture becomes one, two or eight flat colours of 5 bits a channel, the cheapest way that stays within the error the quality allows.
// Each frame is coded alone here (the skipped blocks of the real codec need the frames before; the replay of keyframes does not carry them).

VIDEO1_QUALITY_WORST :: 50              // the roots of the largest squared error per pixel and channel (0 .. 255) a block may carry at quality 0 and 1; the damage changes evenly along the slider
VIDEO1_QUALITY_BEST :: 1
VIDEO1_BLOCKS_PER_LIMIT :: 48           // sixteen pixels of three channels

Video1Mode :: enum { FILL, TWO, EIGHT }

@(private="file")
video1Threshold :: proc(quality, squeeze: f32) -> f32 {
    root: f32 = VIDEO1_QUALITY_WORST + (VIDEO1_QUALITY_BEST - VIDEO1_QUALITY_WORST) * clamp(quality, 0, 1)
    return root * root * squeeze * squeeze
}

// 5 bits a channel
@(private="file")
video1Q555 :: proc(v: f32) -> f32 { return math.round(clamp(v, 0, 255) * 31 / 255) * 255 / 31 }

@(private="file")
Colour :: [3]f32

@(private="file")
video1Distance :: proc(a, b: Colour) -> f32 {
    d: Colour = a - b
    return d.x * d.x + d.y * d.y + d.z * d.z
}

@(private="file")
video1Q3 :: proc(c: Colour) -> Colour { return {video1Q555(c.x), video1Q555(c.y), video1Q555(c.z)} }

@(private="file")
video1Luma :: proc(c: Colour) -> f32 { return 0.299 * c.x + 0.587 * c.y + 0.114 * c.z }

// Two colours for the pixels `members` (indices of `pixels`): split at the mean brightness, then one pass of moving every pixel to the nearer colour. Writes the coded colours to `out`, returns the
// squared error.
@(private="file")
video1TwoColours :: proc(pixels: ^[16]Colour, members: []int, out: ^[16]Colour) -> f32 {
    mean: f32
    for i in members { mean += video1Luma(pixels[i]) }
    mean /= f32(len(members))
    high: [16]bool
    for i in members { high[i] = video1Luma(pixels[i]) > mean }
    centres :: proc(pixels: ^[16]Colour, members: []int, high: ^[16]bool) -> (a, b: Colour, ok: bool) {
        na, nb: f32
        for i in members {
            if high[i] { b += pixels[i]; nb += 1 } else { a += pixels[i]; na += 1 }
        }
        if na == 0 || nb == 0 { return {}, {}, false }
        return a / na, b / nb, true
    }
    a, b, ok := centres(pixels, members, &high)
    if !ok {
        // all one brightness: one colour, twice
        sum: Colour
        for i in members { sum += pixels[i] }
        c: Colour = video1Q3(sum / f32(len(members)))
        error: f32
        for i in members { out[i] = c; error += video1Distance(pixels[i], c) }
        return error
    }
    for i in members { high[i] = video1Distance(pixels[i], b) < video1Distance(pixels[i], a) }
    if na, nb, again := centres(pixels, members, &high); again { a, b = na, nb }
    qa, qb: Colour = video1Q3(a), video1Q3(b)
    error: f32
    for i in members {
        c: Colour = qb if video1Distance(pixels[i], qb) < video1Distance(pixels[i], qa) else qa
        out[i] = c
        error += video1Distance(pixels[i], c)
    }
    return error
}

VIDEO1_QUARTERS := [4][4]int{{0, 1, 4, 5}, {2, 3, 6, 7}, {8, 9, 12, 13}, {10, 11, 14, 15}}

// One block's 16 pixels coded the cheapest way that is within `limit` (squared error over the block), or no worse than the best any mode can do: on a flat block the 15 bit rounding alone can exceed a fine
// limit, and eight colours would buy nothing
@(private="file")
video1CodeBlock :: proc(source: ^[16]Colour, limit: f32) -> (mode: Video1Mode, coded: [16]Colour) {
    sum: Colour
    for p in source { sum += p }
    fill: Colour = video1Q3(sum / 16)
    fill_error: f32
    for p in source { fill_error += video1Distance(p, fill) }
    if fill_error <= limit { return .FILL, {0 ..< 16 = fill} }
    all: [16]int = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
    two: [16]Colour = source^
    two_error: f32 = video1TwoColours(source, all[:], &two)
    eight: [16]Colour = source^
    eight_error: f32
    for q in 0 ..< 4 { eight_error += video1TwoColours(source, VIDEO1_QUARTERS[q][:], &eight) }
    good: f32 = max(limit, eight_error * 1.05 + 1e-3)
    if fill_error <= good { return .FILL, {0 ..< 16 = fill} }
    if two_error <= good { return .TWO, two }
    return .EIGHT, eight
}

// One coding of the band with the blocks of the grid of the pass (blocks of the grid that stick out of the picture take the nearest pixels), `squeeze` coarsens the limit (fixed bitrate). In the first
// coding of a frame that has `rows.reference` (the encoder's picture at the frame before) a block that is within the limit of the reference is not sent: it keeps the reference, exactly.
passCompVideo1 :: proc(rows: ^Rows, comp: Compression, pass: int) {
    width: int = rows.width
    a, b: int = rows.first, rows.first + rows.count
    ox, oy: int = compOffset(comp, pass)
    squeeze: f32 = comp.coarseness if comp.coarseness > 0 else 1
    limit: f32 = video1Threshold(comp.quality, squeeze) * VIDEO1_BLOCKS_PER_LIMIT
    source: [16]Colour
    for my := floorDiv(a - oy, 4); ; my += 1 {
        ty: int = oy + my * 4
        if ty >= b { break }
        for mx := floorDiv(-ox, 4); ; mx += 1 {
            tx: int = ox + mx * 4
            if tx >= width { break }
            for k in 0 ..< 16 {
                x, y: int = clamp(tx + k % 4, 0, width - 1), clamp(ty + k / 4, a, b - 1)
                r, g, bl := YiqToRgb(rows.y[(y - a) * width + x], rows.i[(y - a) * width + x], rows.q[(y - a) * width + x])
                source[k] = {r * 255, g * 255, bl * 255}
            }
            if pass == 0 && rows.reference[0] != nil {
                error: f32
                for k in 0 ..< 16 {
                    x, y: int = clamp(tx + k % 4, 0, width - 1), clamp(ty + k / 4, a, b - 1)
                    at: int = (y - a) * width + x
                    r, g, bl := YiqToRgb(rows.reference[0][at], rows.reference[1][at], rows.reference[2][at])
                    error += video1Distance(source[k], {r * 255, g * 255, bl * 255})
                }
                if error <= limit {
                    for k in 0 ..< 16 {
                        x, y: int = tx + k % 4, ty + k / 4
                        if x < 0 || x >= width || y < a || y >= b { continue }
                        at: int = (y - a) * width + x
                        rows.y[at], rows.i[at], rows.q[at] = rows.reference[0][at], rows.reference[1][at], rows.reference[2][at]
                    }
                    continue
                }
            }
            _, coded := video1CodeBlock(&source, limit)
            for k in 0 ..< 16 {
                x, y: int = tx + k % 4, ty + k / 4
                if x < 0 || x >= width || y < a || y >= b { continue }
                luma, in_phase, quadrature := RgbToYiq(coded[k].x / 255, coded[k].y / 255, coded[k].z / 255)
                rows.y[(y - a) * width + x], rows.i[(y - a) * width + x], rows.q[(y - a) * width + x] = luma, in_phase, quadrature
            }
        }
    }
}

@(test)
testVideo1 :: proc(t: ^testing.T) {
    flat: [16]Colour
    for k in 0 ..< 16 { flat[k] = {100, 150, 200} }
    mode, coded := video1CodeBlock(&flat, 100)
    testing.expect(t, mode == .FILL && video1Distance(coded[0], flat[0]) < 40, "a flat block is one colour")
    edge: [16]Colour
    for k in 0 ..< 16 { edge[k] = {30, 30, 30} if k % 4 < 2 else {220, 220, 220} }
    mode, coded = video1CodeBlock(&edge, 100)
    testing.expect(t, mode == .TWO, "a two tone block is two colours")
    noisy: [16]Colour
    for k in 0 ..< 16 { noisy[k] = {f32(k * 15), f32((k * 37) % 255), f32((k * 91) % 255)} }
    mode, _ = video1CodeBlock(&noisy, 10)
    testing.expect(t, mode == .EIGHT, "a busy block needs eight colours")
    // 15 bit colour: 5 bits a channel
    testing.expect(t, video1Q555(0) == 0 && video1Q555(255) == 255 && video1Q555(128) != 128, "colours have 5 bits a channel")
    testing.expect(t, video1Threshold(1, 1) < video1Threshold(0, 1), "a higher quality allows less error")
}

// The mean absolute luma change of a picture against the one before (0 .. 255): how much there is to code, for the fixed bitrate
video1Change :: proc(now, before: []f32) -> f32 {
    if len(now) == 0 { return 0 }
    sum: f64
    for k in 0 ..< len(now) { sum += f64(abs(now[k] - before[k])) }
    return f32(sum / f64(len(now))) * 255
}

@(test)
testVideo1Skip :: proc(t: ^testing.T) {
    width, count :: 16, 16
    storage: [8 * width * count]f32
    plane :: width * count
    rows: Rows = {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
    rows.reference = {storage[4 * plane:5 * plane], storage[5 * plane:6 * plane], storage[6 * plane:7 * plane]}
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.codec, comp.quality, comp.block, comp.chroma = true, .BLOCK_COLORS, 0.5, 4, .FULL
    // the reference is a picture, the frame is nearly the same (a change smaller than the limit): every block is skipped and the reference is kept to the bit
    for k in 0 ..< plane {
        v: f32 = 0.2 + 0.6 * f32(k % width) / width
        rows.reference[0][k], rows.reference[1][k], rows.reference[2][k] = RgbToYiq(v, 0.3, 0.5)
        rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(v + 0.003, 0.3, 0.5)
    }
    passCompVideo1(&rows, comp, 0)
    same: bool = true
    for k in 0 ..< plane { same = same && rows.y[k] == rows.reference[0][k] && rows.i[k] == rows.reference[1][k] }
    testing.expect(t, same, "blocks that did not change keep the reference exactly")
    // a frame that changed a lot is coded: it is not the reference
    for k in 0 ..< plane { rows.y[k], rows.i[k], rows.q[k] = RgbToYiq(0.9, 0.1, 0.1) }
    passCompVideo1(&rows, comp, 0)
    testing.expect(t, abs(rows.i[5] - rows.reference[1][5]) > 0.05, "blocks that changed are coded")
}

@(private="file")
round_to :: proc(v: f32) -> f32 { return math.round(v) }
