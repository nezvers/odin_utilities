// The tape and the machine: head switching, tracking noise, chroma delay, edge wave, the tape speed filters, chroma loss and sharpening. Every pass works on a `Rows` in place
// and uses the scratch plane of the same row as its only extra memory.
package ntsc

import "core:math"
import "core:testing"

Boundary :: enum {
    EXTEND,         // the edge sample goes on
    ZERO,
}

// `dst` is `src` moved `shift` samples to the right (a fraction is interpolated)
shiftRowTo :: proc(src, dst: []f32, shift: f32, boundary: Boundary) {
    width: int = len(src)
    if width == 0 { return }
    whole: int = int(math.floor(shift))
    fraction: f32 = shift - f32(whole)
    // a shift to the right opens the left side, to the left the right side: that edge is what an extended boundary holds
    edge: f32 = 0
    if boundary == .EXTEND { edge = src[0] if whole >= 0 else src[width - 1] }
    for i in 0 ..< width {
        left, right: int = i - whole - 1, i - whole
        a: f32 = src[left] if left >= 0 && left < width else edge
        b: f32 = src[right] if right >= 0 && right < width else edge
        dst[i] = a * fraction + b * (1 - fraction)
    }
}

// The row moved in place, `temp` is a row of the same length
shiftRow :: proc(row, temp: []f32, shift: f32, boundary: Boundary) {
    if shift == 0 { return }
    copy(temp, row)
    shiftRowTo(temp, row, shift, boundary)
}

@(private="file")
rowOf :: proc(plane: []f32, width, row: int) -> []f32 {
    return plane[row * width:(row + 1) * width]
}

// The bottom rows of the field shift sideways (the more the higher up the artifact), and the line where it begins can start in the middle with a burst of static
passHeadSwitching :: proc(ctx: ^Context, rows: ^Rows, settings: ^Settings) {
    s := &settings.head_switching
    total: int = int(math.round(f32(s.height) * ctx.vertical_scale))
    offset: int = int(math.round(f32(s.offset) * ctx.vertical_scale))
    if total == 0 || offset > total { return }
    affected: int = total - offset
    width, count: int = rows.width, rows.count
    start: int = max(count, affected) - affected
    cut_off: int = max(affected - count, 0)
    rng: Rng = RngForPass(ctx, .HEAD_SWITCHING)
    for row in start ..< count {
        index: int = affected - ((row - start) + cut_off)
        line: []f32 = rowOf(rows.y, width, row)
        temp: []f32 = rowOf(rows.scratch, width, row)
        line_rng: Rng = RngMix(rng, u64(index))
        row_shift: f32 = s.horizontal_shift * math.pow(f32(index + offset) / f32(total), 1.5)
        noisy: f32 = (row_shift + (RngFloat(&line_rng) - 0.5)) * ctx.horizontal_scale
        if !(index == affected && s.mid_line) {
            shiftRow(line, temp, noisy, .ZERO)
            continue
        }
        // the whole row is shifted but only the part right of the start is taken
        shiftRowTo(line, temp, noisy, .ZERO)
        jitter_rng: Rng = RngMix(RngForPass(ctx, .HEAD_SWITCHING_JITTER), 0)
        spread: f32 = (RngFloat(&jitter_rng) + RngFloat(&jitter_rng)) * 0.5       // two numbers averaged: the start stays near the middle of its range
        jitter: f32 = (spread - 0.5) * s.mid_line_jitter
        from: int = int(f32(width) * (s.mid_line_position + jitter))
        if from > width { continue }
        if from < 0 { from = 0 }
        copy(line[from:], temp[from:])
        // a transient where the head switch starts
        strength: f32 = (RngFloat(&jitter_rng) + 0.5) * 0.5
        length: f32 = 16 * ctx.horizontal_scale
        for i in from ..< min(from + int(math.ceil(length)), width) {
            fade: f32 = 1 - f32(i - from) / length
            line[i] += fade * fade * fade * strength
        }
    }
}

// The last rows: waves, snow and noise growing toward the bottom
passTrackingNoise :: proc(ctx: ^Context, rows: ^Rows, settings: ^Settings) {
    s := &settings.tracking_noise
    total: int = int(math.round(f32(s.height) * ctx.vertical_scale))
    width, count: int = rows.width, rows.count
    if total == 0 { return }
    rng: Rng = RngForPass(ctx, .TRACKING)
    seed_rng: Rng = rng
    noise_seed: i32 = i32(u32(RngNext(&seed_rng) >> 32))
    offset: f32 = RngFloat(&seed_rng) * f32(count)
    start: int = max(count, total) - total
    cut_off: int = max(total - count, 0)
    for row in start ..< count {
        index: int = (row - start) + cut_off
        scale: f32 = f32(index) / f32(total)        // from the top down: stronger toward the bottom
        line: []f32 = rowOf(rows.y, width, row)
        temp: []f32 = rowOf(rows.scratch, width, row)
        wave: f32 = Simplex1d((f32(index - cut_off) + offset) * 0.5, noise_seed)
        shiftRow(line, temp, wave * scale * s.wave_intensity * 0.25 * ctx.horizontal_scale, .ZERO)
        noiseRow(ctx, line, rng, index, {enabled = true, frequency = 0.25, intensity = scale * scale * s.noise_intensity * 4, detail = 1})
        // the frequency is already divided by the scale in noiseRow: 0.25 is the base frequency of ntsc-rs
        speckle_rng: Rng = RngMix(rng, u64(index))
        rowSpeckles(ctx, line, &speckle_rng, f64(s.snow_intensity * scale * scale), f64(s.snow_anisotropy))
    }
}

// The chroma plane `plane` (0 I, 1 Q) of a run of rows
planeOf :: proc(rows: ^Rows, plane: int) -> []f32 {
    return rows.i if plane == 0 else rows.q
}

// The colour planes moved sideways (a fraction of a sample is fine) and down or up whole rows. It is done in two steps so that bands of rows can work at the same time: the
// moved rows of the band are written to the scratch rows of the band (reading any row of the whole field), then every band stores its scratch rows into the plane.
passChromaDelayCompute :: proc(ctx: ^Context, whole: ^Rows, rows: ^Rows, plane: int, horizontal: f32, vertical: int) {
    shift: f32 = horizontal * ctx.horizontal_scale
    down: int = int(math.round(f32(vertical) * ctx.vertical_scale))
    width: int = rows.width
    source: []f32 = planeOf(whole, plane)
    for row in 0 ..< rows.count {
        from: int = rows.first + row - down
        dst: []f32 = rowOf(rows.scratch, width, row)
        switch {
        case from < 0 || from >= whole.count: for &sample in dst { sample = 0 }
        case shift == 0: copy(dst, rowOf(source, width, from))
        case: shiftRowTo(rowOf(source, width, from), dst, shift, .ZERO)
        }
    }
}

// The rows kept in the scratch plane go back into a colour plane
passScratchStore :: proc(rows: ^Rows, plane: int) {
    copy(planeOf(rows, plane), rows.scratch)
}

// The whole field at once (what the tests use)
passChromaDelay :: proc(ctx: ^Context, rows: ^Rows, horizontal: f32, vertical: int) {
    for plane in 0 ..< 2 {
        passChromaDelayCompute(ctx, rows, rows, plane, horizontal, vertical)
        passScratchStore(rows, plane)
    }
}

// Rows wave sideways with a noise that follows the frame (the 2D noise of ntsc-rs is one simplex noise per whole frame step, blended from one frame to the next)
// `total` is the number of rows of the whole field (the start of the noise depends on it), `rows` may be a band: a row only reads and writes itself
passVhsEdgeWave :: proc(ctx: ^Context, rows: ^Rows, settings: ^Settings, total: int) {
    s := &settings.vhs
    width, count: int = rows.width, rows.count
    rng: Rng = RngMix({ctx.seed}, u64(NoisePass.EDGE_WAVE))
    seed: i32 = i32(u32(RngNext(&rng) >> 32))
    offset: f32 = RngFloat(&rng) * f32(total)
    time: f32 = f32(ctx.frame) * s.edge_wave_speed
    step: f32 = math.floor(time)
    blend: f32 = time - step
    blend = blend * blend * (3 - 2 * blend)
    frequency: f32 = s.edge_wave_frequency / ctx.vertical_scale
    octaves: int = clamp(s.edge_wave_detail, 1, 5)
    for row in 0 ..< count {
        x: f32 = f32(rows.first + row) + offset
        a: f32
        b: f32
        amplitude: f32 = 1
        point: f32 = x * frequency
        for _ in 0 ..< octaves {
            a += Simplex1d(point, seed + i32(step)) * amplitude
            b += Simplex1d(point, seed + i32(step) + 1) * amplitude
            amplitude *= math.SQRT_TWO * 0.5          // the gain of ntsc-rs, 1 / sqrt 2
            point *= 2
        }
        shift: f32 = (a * (1 - blend) + b * blend) / 0.022 * s.edge_wave_intensity * 0.5 * ctx.horizontal_scale
        for plane in ([3][]f32{rows.y, rows.i, rows.q}) {
            shiftRow(rowOf(plane, width, row), rowOf(rows.scratch, width, row), shift, .EXTEND)
        }
    }
}

// What a tape speed does to the signal: the cutoffs of the luma and of the chroma and how far the chroma is late
TapeParams :: struct {
    luma_cut, chroma_cut: f32,
    chroma_delay: int,
}

TapeParamsOf :: proc(speed: TapeSpeed) -> (params: TapeParams, ok: bool) {
    switch speed {
    case .NONE: return {}, false
    case .SP: return {2400000, 320000, 4}, true
    case .LP: return {1900000, 300000, 5}, true
    case .EP: return {1400000, 280000, 6}, true
    }
    return {}, false
}

// The low-pass of the tape on luma and chroma, the luma filtered once more with a negative scale (it gives back some of the edge the tape took)
passTapeSpeed :: proc(ctx: ^Context, rows: ^Rows, speed: TapeSpeed, type: FilterType) {
    params, ok := TapeParamsOf(speed)
    if !ok { return }
    rate: f32 = NTSC_RATE * ctx.horizontal_scale
    delay: int = int(math.round(f32(params.chroma_delay) * ctx.horizontal_scale))
    filterPlane(rows.y, rows.width, FilterLowpassFor(params.luma_cut, rate, type), .ZERO, 0)
    chroma: Filter = FilterLowpassFor(params.chroma_cut, rate, type)
    filterPlane(rows.i, rows.width, chroma, .ZERO, delay)
    filterPlane(rows.q, rows.width, chroma, .ZERO, delay)
    filterPlane(rows.y, rows.width, FilterScale(FilterLowpass(params.luma_cut, rate), -1.6), .ZERO, 0)
}

// Rows lose their color, each with the chance `intensity` (the next lost row is found with a geometric distribution)
passChromaLoss :: proc(ctx: ^Context, rows: ^Rows, intensity: f32) {
    if intensity <= 0 { return }
    width, count: int = rows.width, rows.count
    rng: Rng = RngForPass(ctx, .CHROMA_LOSS)
    row: int
    if intensity >= 1 {
        for &sample in rows.i { sample = 0 }
        for &sample in rows.q { sample = 0 }
        return
    }
    lambda: f64 = math.ln(1 - f64(intensity))
    for {
        row += rngGeometric(&rng, lambda)
        if row >= count { break }
        for x in 0 ..< width { rows.i[row * width + x], rows.q[row * width + x] = 0, 0 }
        row += 1
    }
}

// Sharpening of the luma by a negative scaled low-pass
passVhsSharpen :: proc(ctx: ^Context, rows: ^Rows, settings: ^Settings) {
    s := &settings.vhs
    params, ok := TapeParamsOf(s.tape_speed)
    if !ok { return }
    extra: f32 = 4 if settings.filter_type == .CONSTANT_K else 1
    filter: Filter = FilterScale(
        FilterLowpassFor(params.luma_cut * extra * s.sharpen_frequency, NTSC_RATE * ctx.horizontal_scale, settings.filter_type),
        -s.sharpen_intensity * 2 * s.sharpen_frequency,
    )
    filterPlane(rows.y, rows.width, filter, .ZERO, 0)
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
near :: proc(a, b: f32, tolerance: f32 = 1e-4) -> bool {
    return abs(a - b) <= tolerance
}

@(test)
test_a_shift_moves_the_row_and_holds_or_clears_the_edge :: proc(t: ^testing.T) {
    src: [5]f32 = {1, 2, 3, 4, 5}
    dst: [5]f32
    shiftRowTo(src[:], dst[:], 2, .ZERO)
    testing.expect_value(t, dst, [5]f32{0, 0, 1, 2, 3})
    shiftRowTo(src[:], dst[:], 2, .EXTEND)
    testing.expect_value(t, dst, [5]f32{1, 1, 1, 2, 3})
    shiftRowTo(src[:], dst[:], -1, .EXTEND)
    testing.expect_value(t, dst, [5]f32{2, 3, 4, 5, 5})
    shiftRowTo(src[:], dst[:], 0.5, .ZERO)
    testing.expect(t, near(dst[2], 2.5) && near(dst[0], 0.5), "half a sample is interpolated")
}

@(private="file")
smallRows :: proc(storage: []f32, width, height: int) -> (Workspace, Rows) {
    workspace: Workspace = WorkspaceMake(storage, width, height)
    return workspace, WorkspaceRows(&workspace, 0, height)
}

@(test)
test_chroma_delay_moves_the_color_down_and_leaves_the_luma :: proc(t: ^testing.T) {
    width, height :: 4, 4
    storage: [4 * width * height]f32
    _, rows := smallRows(storage[:], width, height)
    for row in 0 ..< height { for x in 0 ..< width { rows.i[row * width + x] = f32(row + 1); rows.y[row * width + x] = 0.5 } }
    ctx: Context = {horizontal_scale = 1, vertical_scale = 1}
    passChromaDelay(&ctx, &rows, 0, 1)
    testing.expect_value(t, rows.i[0], f32(0))
    testing.expect_value(t, rows.i[width], f32(1))
    testing.expect_value(t, rows.i[3 * width], f32(3))
    testing.expect_value(t, rows.y[0], f32(0.5))
    passChromaDelay(&ctx, &rows, 0, -1)
    testing.expect_value(t, rows.i[0], f32(1))
    testing.expect_value(t, rows.i[3 * width], f32(0))
}

@(test)
test_chroma_loss_blanks_whole_rows_and_all_of_them_at_one :: proc(t: ^testing.T) {
    width, height :: 4, 200
    storage: [4 * width * height]f32
    _, rows := smallRows(storage[:], width, height)
    for k in 0 ..< len(rows.i) { rows.i[k], rows.q[k] = 1, 1 }
    ctx: Context = {seed = 3, horizontal_scale = 1, vertical_scale = 1}
    passChromaLoss(&ctx, &rows, 0.2)
    blank: int
    for row in 0 ..< height {
        first: f32 = rows.i[row * width]
        for x in 0 ..< width { testing.expect(t, rows.i[row * width + x] == first && rows.q[row * width + x] == first, "a row is lost whole") }
        if first == 0 { blank += 1 }
    }
    testing.expect(t, blank > 15 && blank < 70, "about a fifth of the rows")
    passChromaLoss(&ctx, &rows, 1)
    for sample in rows.i { testing.expect(t, sample == 0) }
}

@(test)
test_head_switching_shifts_only_the_bottom_rows :: proc(t: ^testing.T) {
    width, height :: 32, 16
    storage: [4 * width * height]f32
    _, rows := smallRows(storage[:], width, height)
    for row in 0 ..< height { for x in 0 ..< width { rows.y[row * width + x] = f32(x) / f32(width) } }
    settings: Settings = SettingsDefault()
    settings.head_switching.mid_line = false
    ctx: Context = {seed = 1, horizontal_scale = 1, vertical_scale = 1}
    passHeadSwitching(&ctx, &rows, &settings)
    for x in 0 ..< width { testing.expect(t, rows.y[x] == f32(x) / f32(width), "the top is untouched") }
    moved: bool
    for x in 0 ..< width { if abs(rows.y[(height - 3) * width + x] - f32(x) / f32(width)) > 0.01 { moved = true } }
    testing.expect(t, moved, "the rows near the bottom are shifted")
}

@(test)
test_the_tape_filters_smear_a_step_and_the_wave_keeps_the_picture_size :: proc(t: ^testing.T) {
    width, height :: 64, 4
    storage: [4 * width * height]f32
    _, rows := smallRows(storage[:], width, height)
    for row in 0 ..< height { for x in 32 ..< width { rows.y[row * width + x] = 1 } }
    ctx: Context = {seed = 1, horizontal_scale = 1, vertical_scale = 1}
    passTapeSpeed(&ctx, &rows, .LP, .CONSTANT_K)
    testing.expect(t, rows.y[10] < 0.2 && rows.y[10] > -0.4, "the luma before the step stays near zero")
    settings: Settings = SettingsDefault()
    settings.vhs.edge_wave_intensity = 1
    for k in 0 ..< len(rows.y) { rows.y[k], rows.i[k], rows.q[k] = 0.5, 0.1, 0.1 }
    passVhsEdgeWave(&ctx, &rows, &settings, rows.count)
    for sample in rows.y { testing.expect(t, near(sample, 0.5, 1e-3), "a flat picture stays flat when its rows move") }
}
