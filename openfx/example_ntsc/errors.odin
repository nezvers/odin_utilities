package ntsc

// What goes wrong between the codec and the screen, as NTSCRT does it (`DigitalCodec.lost_blocks`, `bit_errors`, `damage`, `conceal` in references/NTSCRT/port/codec/src/codec.rs).
//   - data loss: macroblocks (twice the block size on a side) are lost as runs in reading order (packets), as stretches of the tracks of a DV tape with its scratches, or as the odd bands of a
//     clogged head; the decoder shows what it had (the picture before), gray, green or the row above stretched down
//   - bit errors: wrong coefficients in a few tiles, a level error that carries along a row of macroblocks, a block row that arrives displaced
// The generators draw from the same random sequence as NTSCRT (SplitMix64 with its seeds) so a frame loses the same blocks. They are replayed from the first block for every row of macroblocks, nothing is
// stored: the cost is one pass over the macroblocks of the picture for each row of them.

import "core:math"
import "core:testing"

COMP_MB_COLS_MAX :: 1024        // macroblocks across the picture that the loss can handle; wider pictures lose nothing
COMP_TAPE_REFRESH :: 24         // every this many frames the tape reads clean, so a picture never depends on more than that much before it
DV_ROWS :: 10                   // SMPTE 314M, 525/60: 50 superblocks, 5 across and 10 down, a frame is 10 tracks
DV_COLUMNS :: 5

// (row offset, column) of the five superblocks of a track
DV_TRACK_ORDER := [5][2]int{{2, 2}, {6, 1}, {8, 3}, {0, 0}, {4, 4}}

SplitMix :: struct { state: u64 }

splitNext :: proc(s: ^SplitMix) -> u64 {
    s.state += 0x9E3779B97F4A7C15
    z: u64 = s.state
    z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * 0x94D049BB133111EB
    return z ~ (z >> 31)
}

// Uniform in [0, 1)
splitUnit :: proc(s: ^SplitMix) -> f64 {
    return f64(splitNext(s) >> 11) / f64(u64(1) << 53)
}

// The side of a macroblock in pixels
errorBlock :: proc(comp: Compression) -> int {
    return comp.block * 2
}

// The macroblocks of a row of macroblocks that the frame loses, `lost[0 ..< cols]`; false when none (or when the row is wider than the buffer)
compLostRow :: proc(comp: Compression, frame, cols, rows, my: int, lost: []bool) -> bool {
    if comp.loss <= 0 || cols > len(lost) || cols <= 0 || rows <= 0 { return false }
    for x in 0 ..< cols { lost[x] = false }
    amount: f64 = f64(comp.loss)
    switch comp.pattern {
    case .PACKETS: return lostPackets(amount, frame, cols, rows, my, lost)
    case .DV_TAPE: return lostDvTape(amount, frame, cols, rows, my, lost)
    case .CLOGGED_HEAD: return lostCloggedHead(amount, frame, cols, rows, my, lost)
    }
    return false
}

// Runs of blocks in reading order (a lost packet, a damaged stretch of tape): mostly short, sometimes a row or more
@(private="file")
lostPackets :: proc(amount: f64, frame, cols, rows, my: int, lost: []bool) -> bool {
    count: int = cols * rows
    rng: SplitMix = {(u64(frame) * 0x9E3779B9) ~ 0x10C5}
    mean_run: f64 = 1 + f64(cols) * 2 / 3
    start: f64 = min(1, amount * 0.3 / mean_run)
    row_start, row_end: int = my * cols, (my + 1) * cols
    any: bool
    for i := 0; i < count && i < row_end; {
        if splitUnit(&rng) < start {
            u: f64 = splitUnit(&rng)
            run: int = 1 + int(u * u * f64(2 * cols))
            for j in max(i, row_start) ..< min(min(count, i + run), row_end) { lost[j - row_start] = true; any = true }
            i += run
        } else {
            i += 1
        }
    }
    return any
}

// The superblock (row, column) of the DV layout as the range of macroblocks it covers
@(private="file")
dvSuperblock :: proc(row, column, cols, rows: int) -> (x0, x1, y0, y1: int, ok: bool) {
    row_count, column_count: int = min(DV_ROWS, rows), min(DV_COLUMNS, cols)
    if !(row < row_count && column < column_count) { return }
    return column * cols / column_count, (column + 1) * cols / column_count, row * rows / row_count, (row + 1) * rows / row_count, true
}

// A stretch [from, to) (fractions of a track) of a track, as the same stretch of its five superblocks spread over the picture. DV writes a superblock down its first column of macroblocks, up the next,
// and so on. Only the macroblocks of the row `my` are marked.
@(private="file")
dvStretch :: proc(track: int, from, to: f64, cols, rows, my: int, lost: []bool) -> bool {
    row_count: int = min(DV_ROWS, rows)
    any: bool
    for entry in DV_TRACK_ORDER {
        offset, column: int = entry[0], entry[1]
        x0, x1, y0, y1, ok := dvSuperblock((track + offset * row_count / DV_ROWS) % row_count, column, cols, rows)
        if !ok || my < y0 || my >= y1 { continue }
        height: int = y1 - y0
        count: int = height * (x1 - x0)
        if count == 0 { continue }
        a: int = int(math.floor(from * f64(count)))
        b: int = max(a + 1, int(math.ceil(to * f64(count))))
        for x in x0 ..< x1 {
            xi: int = x - x0
            index: int = xi * height + (my - y0 if xi % 2 == 0 else y1 - 1 - my)
            if index >= a && index < min(count, b) { lost[x] = true; any = true }
        }
    }
    return any
}

// DV tape dropouts: short stretches of single tracks, now and then a whole track, and scratches along the tape that cross every track at the same place and stay for a while
@(private="file")
lostDvTape :: proc(amount: f64, frame, cols, rows, my: int, lost: []bool) -> bool {
    if frame % COMP_TAPE_REFRESH == 0 { return false }
    any: bool
    rng: SplitMix = {(u64(frame) * 0x9E3779B9) ~ 0xD7A9E}
    for track in 0 ..< DV_ROWS {
        if !(splitUnit(&rng) < amount * 0.6) { continue }
        u: f64 = splitUnit(&rng)
        if u > 1 - 0.25 * amount {
            if dvStretch(track, 0, 1, cols, rows, my, lost) { any = true }
        } else {
            start: f64 = splitUnit(&rng)
            v: f64 = splitUnit(&rng)
            if dvStretch(track, start, min(1, start + 0.04 + 0.5 * v * v * amount), cols, rows, my, lost) { any = true }
        }
    }
    slow: SplitMix = {(u64(frame / 14) * 0xC2B2AE3D) ~ 0x5C4A7C}
    if splitUnit(&slow) < amount * 0.7 {
        start: f64 = splitUnit(&slow) * 0.94
        width: f64 = 0.04 + 0.1 * splitUnit(&slow) * amount
        for track in 0 ..< DV_ROWS {
            if dvStretch(track, start, start + width, cols, rows, my, lost) { any = true }
        }
    }
    return any
}

// A clogged head: the odd tracks read badly, more or less so as the dirt shifts. Their bands lose runs of blocks; badly clogged, all.
@(private="file")
lostCloggedHead :: proc(amount: f64, frame, cols, rows, my: int, lost: []bool) -> bool {
    if frame % COMP_TAPE_REFRESH == 0 { return false }
    level :: proc(step: int) -> f64 {
        rng: SplitMix = {(u64(step) * 0xA24BAED4) ~ 0xC106}
        return splitUnit(&rng)
    }
    t: f64 = f64(frame) / 24
    i0: int = int(math.floor(t))
    f: f64 = t - f64(i0)
    drift: f64 = level(i0) + (level(i0 + 1) - level(i0)) * f * f * (3 - 2 * f)
    clog: f64 = min(1, amount * (0.7 + 0.6 * drift))
    chance: f64 = min(1, clog * clog * 1.6)
    rng: SplitMix = {(u64(frame) * 0x9E3779B9) ~ 0xC1066ED}
    row_count, column_count: int = min(DV_ROWS, rows), min(DV_COLUMNS, cols)
    // the superblock row of the macroblock row; the odd ones are the bad bands
    mine: int = -1
    for row in 0 ..< row_count { if my >= row * rows / row_count && my < (row + 1) * rows / row_count { mine = row } }
    if mine < 0 || mine % 2 == 0 { return false }
    any: bool
    for row := 1; row <= mine; row += 2 {
        for column in 0 ..< column_count {
            x0, x1, y0, y1, ok := dvSuperblock(row, column, cols, rows)
            if !ok { continue }
            height: int = y1 - y0
            count: int = height * (x1 - x0)
            for k := 0; k < count; {
                run: int = 1 + int(splitUnit(&rng) * 6)
                if splitUnit(&rng) < chance && row == mine {
                    for j in k ..< min(count, k + run) {
                        xi, r: int = j / height, j % height
                        if y0 + (r if xi % 2 == 0 else height - 1 - r) == my { lost[x0 + xi] = true; any = true }
                    }
                }
                k += run
            }
        }
    }
    return any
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

// For the stretched concealment: the top of the run of lost blocks that reaches down to each lost block of the row `my` (a block whose block above is lost carries on the stretch from the run's top)
stretchTops :: proc(comp: Compression, frame, cols, rows, my: int, lost: []bool, top: []i32) {
    alive, scan: [COMP_MB_COLS_MAX]bool
    for x in 0 ..< cols { top[x], alive[x] = i32(my), lost[x] }
    for r := my - 1; r >= 0; r -= 1 {
        compLostRow(comp, frame, cols, rows, r, scan[:])
        any: bool
        for x in 0 ..< cols {
            if !alive[x] { continue }
            if scan[x] { top[x], any = i32(r), true } else { alive[x] = false }
        }
        if !any { break }
    }
}

// The lost blocks of one plane into the scratch (the others copied); stored by `passResolutionStore`. The lost block starts as the picture before (what the decoder still holds); gray and green
// replace it, a stretch carries the row above the run of lost blocks down over it (at the top edge the picture before stays).
passCompLoss :: proc(ctx: ^Context, whole: Rows, rows: ^Rows, comp: Compression, plane: int) {
    width: int = rows.width
    size: int = errorBlock(comp)
    across: int = (width + size - 1) / size
    down: int = (whole.count + size - 1) / size
    data: []f32 = workPlane(whole, plane)
    previous: []f32 = whole.previous[plane]
    lost: [COMP_MB_COLS_MAX]bool
    top: [COMP_MB_COLS_MAX]i32
    cached: int = -1
    any: bool
    for row in 0 ..< rows.count {
        y: int = rows.first + row
        my: int = y / size
        if my != cached {
            cached = my
            any = compLostRow(comp, ctx.capture, across, down, my, lost[:])
            if any && comp.concealment == .STRETCHED { stretchTops(comp, ctx.capture, across, down, my, lost[:], top[:]) }
        }
        for x in 0 ..< width {
            value: f32 = data[y * width + x]
            if any && lost[x / size] {
                if previous != nil { value = previous[y * width + x] }
                switch comp.concealment {
                case .LAST_PICTURE:
                case .GRAY, .GREEN: value = concealed(comp, plane)
                case .STRETCHED:
                    first: int = int(top[x / size])
                    if first > 0 {
                        value = data[(first * size - 1) * width + x]
                    } else if my > 0 {
                        value = previous[(size - 1) * width + x] if previous != nil else data[(size - 1) * width + x]
                    }
                }
            }
            rows.scratch[row * width + x] = value
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// Bit errors

// A change of `d` code values (0 .. 255) in a plane of the codec (Y, Cb, Cr) added to the pixel `k` of the band: the colour planes of the codec are not ours, a change of Cb or Cr is the same change of
// the colour in YIQ
@(private="file")
damageAdd :: proc(rows: ^Rows, plane, k: int, d: f32) {
    if plane == 0 {
        rows.y[k] = clamp(rows.y[k] + d / 255, 0, 1)
        return
    }
    dr, db: f32
    if plane == 1 { db = 1.772 * d / 255 } else { dr = 1.402 * d / 255 }
    dg: f32 = -(0.299 * dr + 0.114 * db) / 0.587
    _, di, dq := RgbToYiq(dr, dg, db)
    rows.i[k] += di
    rows.q[k] += dq
}

// A wrong coefficient (u, v) of a tile: the tile of the plane of the codec, which covers `cw` x `ch` pixels to a sample
@(private="file")
damageCoefficient :: proc(rows: ^Rows, table: ^DctTable, comp: Compression, plane, left, top, u, v: int, amount: f32) {
    n: int = comp.block
    cw, ch: int = 1, 1
    if plane > 0 { cw, ch = compCell(comp.chroma) }
    width: int = rows.width
    gain: f32 = f32(n) / 8                                     // a wrong coefficient is as visible whatever the block: a bigger transform spreads it over more pixels
    for y in 0 ..< n {
        cv: f32 = table.t[v][y] * amount * gain
        for py in top + y * ch ..< top + (y + 1) * ch {
            if py < rows.first || py >= rows.first + rows.count { continue }
            for x in 0 ..< n {
                delta: f32 = cv * table.t[u][x]
                for px in left + x * cw ..< left + (x + 1) * cw {
                    if px < width { damageAdd(rows, plane, (py - rows.first) * width + px, delta) }
                }
            }
        }
    }
}

// One thing a bit error does to the decoded picture
CompErrorKind :: enum { COEFFICIENT, LEVEL, SHIFT }

CompError :: struct {
    kind: CompErrorKind,
    plane: int,                     // Y, Cb or Cr (not of a SHIFT)
    u, v: int,                      // COEFFICIENT: which one of the tile is wrong
    x, y: int,                      // the pixel it starts at: the tile's corner, the first macroblock of a level error, the first column that shows the row moved
    shift: int,                     // SHIFT: by how many pixels to the right
    amount: f32,                    // code values (0 .. 255)
    my: int,                        // the row of macroblocks of the error
    to_end: bool,                   // LEVEL: every row of macroblocks below too, from their first column
}

// Bit errors of the frame, macroblock by macroblock as NTSCRT draws them, each given to `visit` in that order: the picture changes as if they were applied one after another
compErrorsEach :: proc(comp: Compression, frame, width, height: int, user: rawptr, visit: proc(user: rawptr, error: CompError)) {
    if comp.bit_errors <= 0 { return }
    n: int = comp.block
    size: int = errorBlock(comp)
    across: int = (width + size - 1) / size
    down: int = (height + size - 1) / size
    rng: SplitMix = {(u64(frame) * 0x8CB92BA7) ~ 0xB17E44}
    chance: f64 = 0.035 * math.pow(min(1, f64(comp.bit_errors)), 1.3)
    padded_w, padded_h: int = across * size, down * size
    for my in 0 ..< down {
        for mx in 0 ..< across {
            if !(splitUnit(&rng) < chance) { continue }
            kind: f64 = splitUnit(&rng)
            if kind < 0.45 {
                // a short burst of wrong coefficients, mostly in the luma
                planes: [8]int = {0, 0, 0, 0, 0, 0, 1, 2}
                plane: int = planes[int(splitUnit(&rng) * 8)]
                cw, ch: int = 1, 1
                if plane > 0 { cw, ch = compCell(comp.chroma) }
                tile_x: int = mx * size / cw / n
                tile_y: int = my * size / ch / n
                if plane == 0 { tile_y += int(splitUnit(&rng) * 2) }
                first, second: f64 = splitUnit(&rng), splitUnit(&rng)
                count: int = 1 + int(first * second * 5)
                for k in 0 ..< count {
                    a, b: f64 = splitUnit(&rng), splitUnit(&rng)
                    u, v: int = int(a * a * f64(n)), int(b * b * f64(n))
                    magnitude: f32 = f32(300 + 700 * splitUnit(&rng))
                    amount: f32 = magnitude * (-1 if splitUnit(&rng) < 0.5 else 1)
                    if u == 0 && v == 0 { v = 1 }
                    tx: int = tile_x + k
                    if tx * n + n <= (padded_w / cw + n - 1) / n * n && tile_y * n + n <= (padded_h / ch + n - 1) / n * n {
                        visit(user, {kind = .COEFFICIENT, plane = plane, u = u, v = v, x = tx * n * cw, y = tile_y * n * ch, amount = amount, my = my})
                    }
                }
            } else if kind < 0.8 {
                // a level error that carries on along the row of macroblocks (now and then to the end of the picture)
                planes: [4]int = {0, 0, 1, 2}
                plane: int = planes[int(splitUnit(&rng) * 4)]
                magnitude: f32 = f32(15 + 75 * splitUnit(&rng))
                amount: f32 = magnitude * (-1 if splitUnit(&rng) < 0.5 else 1)
                to_end: bool = splitUnit(&rng) < 0.05
                visit(user, {kind = .LEVEL, plane = plane, x = mx * size, y = my * size, amount = amount, my = my, to_end = to_end})
            } else {
                // a block row that arrives displaced to the right by a few macroblocks
                by: int = 1 + int(splitUnit(&rng) * 3)
                from, shift: int = mx * size, by * size
                if from + shift >= width { continue }
                visit(user, {kind = .SHIFT, x = from + shift, y = my * size, shift = shift, my = my})
            }
        }
    }
}

@(private="file")
ErrorBand :: struct {
    rows: ^Rows,
    whole_count: int,
    comp: Compression,
    table: DctTable,
}

@(private="file")
errorApply :: proc(user: rawptr, error: CompError) {
    band: ^ErrorBand = cast(^ErrorBand)user
    rows: ^Rows = band.rows
    width: int = rows.width
    size: int = errorBlock(band.comp)
    switch error.kind {
    case .COEFFICIENT:
        damageCoefficient(rows, &band.table, band.comp, error.plane, error.x, error.y, error.u, error.v, error.amount)
    case .LEVEL:
        down: int = (band.whole_count + size - 1) / size
        for r in error.my ..< (down if error.to_end else error.my + 1) {
            x0: int = error.x if r == error.my else 0
            for y in max(r * size, rows.first) ..< min(min((r + 1) * size, band.whole_count), rows.first + rows.count) {
                for x in x0 ..< width { damageAdd(rows, error.plane, (y - rows.first) * width + x, error.amount) }
            }
        }
    case .SHIFT:
        for y in max(error.y, rows.first) ..< min(min(error.y + size, band.whole_count), rows.first + rows.count) {
            at: int = (y - rows.first) * width
            for x := width - 1; x >= error.x; x -= 1 {
                rows.y[at + x] = rows.y[at + x - error.shift]
                rows.i[at + x] = rows.i[at + x - error.shift]
                rows.q[at + x] = rows.q[at + x - error.shift]
            }
        }
    }
}

// The errors of the frame applied to the rows of the band the moment each is drawn, so nothing is stored
passCompErrors :: proc(ctx: ^Context, whole: Rows, rows: ^Rows, comp: Compression) {
    if comp.bit_errors <= 0 { return }
    band: ErrorBand = {rows = rows, whole_count = whole.count, comp = comp, table = dctTable(comp.block)}
    compErrorsEach(comp, ctx.capture, rows.width, whole.count, &band, errorApply)
}

@(private="file")
errorsRows :: proc(storage: []f32, width, count: int) -> Rows {
    plane: int = width * count
    return {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
}

@(test)
test_the_random_sequence_is_splitmix64 :: proc(t: ^testing.T) {
    rng: SplitMix = {0}
    testing.expect_value(t, splitNext(&rng), u64(0xE220A8397B1DCDAF))          // the first outputs of SplitMix64 seeded with 0
    testing.expect_value(t, splitNext(&rng), u64(0x6E789E6AA1B965F4))
    rng = {12345}
    for _ in 0 ..< 100 { u: f64 = splitUnit(&rng); testing.expect(t, u >= 0 && u < 1, "unit is in [0, 1)") }
}

@(test)
test_the_loss_patterns_lose_blocks_by_their_layout :: proc(t: ^testing.T) {
    cols, rows :: 40, 30
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.block, comp.loss = true, 8, 1
    lost: [COMP_MB_COLS_MAX]bool
    count :: proc(comp: Compression, frame: int, lost: []bool) -> int {
        total: int
        for my in 0 ..< rows { if compLostRow(comp, frame, cols, rows, my, lost) { for x in 0 ..< cols { if lost[x] { total += 1 } } } }
        return total
    }
    comp.pattern = .PACKETS
    packets: int
    for frame in 1 ..< 9 { packets += count(comp, frame, lost[:]) }
    testing.expect(t, packets > 0 && packets < 8 * cols * rows, "packets lose some of the blocks")
    testing.expect_value(t, count(comp, 3, lost[:]), count(comp, 3, lost[:]))            // the same frame loses the same blocks
    comp.pattern = .DV_TAPE
    testing.expect_value(t, count(comp, COMP_TAPE_REFRESH, lost[:]), 0)                  // the tape reads clean now and then
    tape: int
    for frame in 1 ..< 9 { tape += count(comp, frame, lost[:]) }
    testing.expect(t, tape > 0, "a tape loses stretches of its tracks")
    comp.pattern = .CLOGGED_HEAD
    clogged: int
    bands_ok: bool = true
    for frame in 1 ..< 9 {
        for my in 0 ..< rows {
            if compLostRow(comp, frame, cols, rows, my, lost[:]) {
                clogged += 1
                band: int = my * DV_ROWS / rows                                              // the superblock rows 0 .. 9, as the rows are cut
                for row in 0 ..< DV_ROWS { if my >= row * rows / DV_ROWS && my < (row + 1) * rows / DV_ROWS { band = row } }
                if band % 2 == 0 { bands_ok = false }
            }
        }
    }
    testing.expect(t, clogged > 0, "a clogged head loses blocks")
    testing.expect(t, bands_ok, "only the odd bands are lost")
    comp.loss = 0
    testing.expect(t, !compLostRow(comp, 1, cols, rows, 3, lost[:]), "nothing is lost with the knob down")
}

@(test)
test_a_lost_block_shows_the_picture_before_gray_green_or_the_stretched_row_above :: proc(t: ^testing.T) {
    width, count :: 64, 64
    storage: [7 * width * count]f32
    plane: int = width * count
    rows: Rows = errorsRows(storage[:], width, count)
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.block, comp.loss, comp.pattern = true, 4, 1, .PACKETS
    size: int = errorBlock(comp)
    // a frame that loses something
    frame: int = 1
    lost: [COMP_MB_COLS_MAX]bool
    my: int = -1
    for ; frame < 200 && my < 0; frame += 1 {
        for row in 1 ..< count / size { if compLostRow(comp, frame, width / size, count / size, row, lost[:]) { my = row; break } }
    }
    frame -= 1
    testing.expect(t, my > 0, "a frame loses a block below the first row")
    if my <= 0 { return }
    mx: int = 0
    for x in 0 ..< width / size { if lost[x] { mx = x; break } }
    for y in 0 ..< count { for x in 0 ..< width { rows.y[y * width + x] = f32(y) / 100 } }
    whole: Rows = rows
    ctx: Context = {frame = frame, capture = frame}
    comp.concealment = .GRAY
    passCompLoss(&ctx, whole, &rows, comp, 0)
    testing.expect_value(t, rows.scratch[(my * size) * width + mx * size], f32(0.5))
    comp.concealment = .STRETCHED
    passCompLoss(&ctx, whole, &rows, comp, 0)
    testing.expect_value(t, rows.scratch[(my * size + 3) * width + mx * size], whole.y[(my * size - 1) * width + mx * size])
    whole.previous = {storage[4 * plane:5 * plane], storage[5 * plane:6 * plane], storage[6 * plane:7 * plane]}
    for k in 0 ..< plane { whole.previous[0][k] = 0.9 }
    comp.concealment = .LAST_PICTURE
    passCompLoss(&ctx, whole, &rows, comp, 0)
    testing.expect_value(t, rows.scratch[(my * size) * width + mx * size], f32(0.9))
}

@(test)
test_bit_errors_change_the_picture_and_a_band_gives_the_picture_of_the_whole :: proc(t: ^testing.T) {
    width, count :: 96, 96
    whole_storage, band_storage: [4 * width * count]f32
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.block, comp.chroma, comp.bit_errors = true, 8, .HALF, 1
    for k in 0 ..< width * count { whole_storage[k] = 0.5; band_storage[k] = 0.5 }
    rows: Rows = errorsRows(whole_storage[:], width, count)
    ctx: Context = {frame = 5, capture = 5}
    changed: bool
    for frame in 0 ..< 40 {
        ctx = {frame = frame, capture = frame}
        whole: Rows = rows
        passCompErrors(&ctx, whole, &rows, comp)
    }
    for k in 0 ..< width * count { if whole_storage[k] != 0.5 { changed = true } }
    testing.expect(t, changed, "bit errors change the picture")
    // the same frames in two bands
    band_rows: Rows = errorsRows(band_storage[:], width, count)
    for frame in 0 ..< 40 {
        ctx = {frame = frame, capture = frame}
        whole: Rows = band_rows
        for part in 0 ..< 2 {
            from, to: int = count * part / 2, count * (part + 1) / 2
            band: Rows = {width = width, count = to - from, first = from, y = band_rows.y[from * width:to * width], i = band_rows.i[from * width:to * width], q = band_rows.q[from * width:to * width]}
            passCompErrors(&ctx, whole, &band, comp)
        }
    }
    same: bool = true
    for k in 0 ..< 3 * width * count { if whole_storage[k] != band_storage[k] { same = false } }
    testing.expect(t, same, "two bands give the picture of one")
}
