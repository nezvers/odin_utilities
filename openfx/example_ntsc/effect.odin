// The passes of the effect, in the order ntsc-rs applies them to a field (see README.md): every pass works on a `Rows` (a field of the planes) in place and keeps nothing between
// frames. A pass that has a switch or an amount of zero does nothing.
package ntsc

import "core:math"
import "core:testing"

// What every pass needs to know
Context :: struct {
    seed: u64,
    phase_set: bool,            // phase_shift and phase_offset are given (a Context made by hand has the 180 degrees of newer ntsc-rs)
    phase_shift: PhaseShift,    // the turn of the carrier from row to row and the offset (see PhaseShift)
    phase_offset: int,
    frame: int,             // the frame number: the phase of the color carrier and the noise follow it (the field number when the fields are interleaved)
    sensed: bool,           // the sensor of the camera has run already (on each frame before its fields were woven)
    phase: Phase,           // which half of a captured run this is (see capture.odin), ALL for a run in one workspace
    capture: int,           // the number of the picture the codec lost and damaged things in: both fields of an interleaved frame share it
    horizontal_scale: f32,  // the "bandwidth scale" of the filters
    vertical_scale: f32,
}

ContextMake :: proc(settings: ^Settings, height, frame: int, scale_factor: [2]f32) -> Context {
    size_scale: f32 = 1
    if settings.scale.enabled && settings.scale.with_video_size { size_scale = f32(height) / 480 }
    horizontal, vertical: f32 = 1, 1
    if settings.scale.enabled { horizontal, vertical = settings.scale.horizontal, settings.scale.vertical }
    return {
        seed = u64(u32(settings.random_seed)),
        frame = frame,
        phase_set = true,
        phase_shift = settings.phase_shift,
        phase_offset = settings.phase_offset,
        capture = frame,
        horizontal_scale = scale_factor[0] * size_scale * horizontal,
        vertical_scale = scale_factor[1] * size_scale * vertical,
    }
}

// What the first sample of a row is taken to be before it: nothing (0), a constant, or the first sample itself
InitialCondition :: enum {
    ZERO,
    FIRST_SAMPLE,
}

filterPlane :: proc(plane: []f32, width: int, filter: Filter, initial: InitialCondition, delay: int) {
    start: int
    // groups of four rows go through the vector filter
    for ; width > 0 && start + 4 * width <= len(plane); start += 4 * width {
        rows: [4][]f32
        first: [4]f32
        for lane in 0 ..< 4 {
            rows[lane] = plane[start + lane * width:start + (lane + 1) * width]
            if initial == .FIRST_SAMPLE { first[lane] = rows[lane][0] }
        }
        FilterRows4(filter, rows, first, delay)
    }
    for ; start + width <= len(plane); start += width {
        row: []f32 = plane[start:start + width]
        FilterRow(filter, row, row[0] if initial == .FIRST_SAMPLE else 0, delay)
    }
}

// The level black has in the signal (16 of 255): the part of a box filter that lies left of the row
BLACK_LEVEL :: 16.0 / 255.0

// Filter the luminance before it is modulated: fewer rainbows
passLumaFilter :: proc(rows: ^Rows, mode: LumaLowpass) {
    switch mode {
    case .NONE:
    case .BOX:
        width: int = rows.width
        if width < 2 { return }
        for start := 0; start + width <= len(rows.y); start += width {
            y: []f32 = rows.y[start:start + width]
            window: [4]f32 = {BLACK_LEVEL, BLACK_LEVEL, y[0], y[1]}
            slot: int
            sum: f32 = window[0] + window[1] + window[2] + window[3]
            for index in 0 ..< width {
                c: f32 = y[min(index + 2, width - 1)]
                sum -= window[slot]
                window[slot] = c
                slot = (slot + 1) % 4
                sum += c
                y[index] = sum * 0.25
            }
        }
    case .NOTCH:
        filterPlane(rows.y, rows.width, FilterNotch(0.5, 2), .FIRST_SAMPLE, 0)
    }
}

// The bandwidth NTSC gives the color: I 1.3 MHz and Q 0.6 MHz (delays of 2 and 4 samples), or one gentler filter for both
passChromaLowpass :: proc(ctx: ^Context, rows: ^Rows, mode: ChromaLowpass, type: FilterType) {
    rate: f32 = NTSC_RATE * ctx.horizontal_scale
    switch mode {
    case .NONE:
    case .FULL:
        filterPlane(rows.i, rows.width, FilterLowpassFor(1300000, rate, type), .ZERO, 2)
        filterPlane(rows.q, rows.width, FilterLowpassFor(600000, rate, type), .ZERO, 4)
    case .LIGHT:
        light: Filter = FilterLowpassFor(2600000, rate, type)
        filterPlane(rows.i, rows.width, light, .ZERO, 1)
        filterPlane(rows.q, rows.width, light, .ZERO, 1)
    }
}

// The phase of the color carrier of a row (`chroma_phase_shift` of ntsc-rs 0.9.4): at 180 degrees it moves two samples a row and with the frame, plus the offset
@(private="file")
carrierPhase :: proc(ctx: ^Context, row: int) -> int {
    line: int = row << 1
    if !ctx.phase_set { return (ctx.frame + line) & 2 }
    switch ctx.phase_shift {
    case .DEGREES_90, .DEGREES_270: return (ctx.frame + ctx.phase_offset + (line >> 1)) & 3
    case .DEGREES_180: return (((ctx.frame + line) & 2) + ctx.phase_offset) & 3
    case .DEGREES_0: return 0
    }
    return 0
}

// The color is added to the luma plane: a carrier of four samples a cycle, I on the cosine and Q on the sine
passModulate :: proc(ctx: ^Context, rows: ^Rows) {
    I_MULT :: [4]f32{1, 0, -1, 0}
    Q_MULT :: [4]f32{0, 1, 0, -1}
    i_mult, q_mult: [4]f32 = I_MULT, Q_MULT
    width: int = rows.width
    for row in 0 ..< rows.count {
        phase: int = carrierPhase(ctx, rows.first + row)
        base: int = row * width
        for x in 0 ..< width {
            p: int = (x + phase) & 3
            rows.y[base + x] += rows.i[base + x] * i_mult[p] + rows.q[base + x] * q_mult[p]
        }
    }
}

// Boost the high frequencies of the signal (a low-pass taken away with a negative scale)
passCompositeSharpening :: proc(ctx: ^Context, rows: ^Rows, amount: f32) {
    if amount == 0 { return }
    filter: Filter = FilterScale(FilterLowpass(315000000.0 / 88.0 / 2.0 * ctx.horizontal_scale, NTSC_RATE * ctx.horizontal_scale), -amount)
    filterPlane(rows.y, rows.width, filter, .ZERO, 0)
}

// Takes the color out of the signal that is in `rows.scratch` (a copy of the modulated signal) by what the luma estimate in `rows.y` leaves of it, and demodulates the line
// `row` into I and Q: the difference is the carrier, multiplied with the phase of the carrier and spread to the neighbors in the row
@(private="file")
demodulateRow :: proc(ctx: ^Context, rows: ^Rows, row: int) {
    I_MULT_INV :: [4]f32{-1, 0, 1, 0}
    Q_MULT_INV :: [4]f32{0, -1, 0, 1}
    i_inv, q_inv: [4]f32 = I_MULT_INV, Q_MULT_INV
    width: int = rows.width
    base: int = row * width
    phase: int = carrierPhase(ctx, rows.first + row)
    chroma :: proc(rows: ^Rows, at: int) -> f32 { return rows.y[at] - rows.scratch[at] }
    for x in 0 ..< width {
        c: f32 = chroma(rows, base + x)
        p: int = (x + phase) & 3
        i_value: f32 = c * i_inv[p]
        q_value: f32 = c * q_inv[p]
        if x < width - 1 {
            right: f32 = chroma(rows, base + x + 1)
            pr: int = (x + 1 + phase) & 3
            i_value += right * i_inv[pr] * 0.5
            q_value += right * q_inv[pr] * 0.5
        }
        if x > 0 {
            left: f32 = chroma(rows, base + x - 1)
            pl: int = (x - 1 + phase) & 3
            i_value += left * i_inv[pl] * 0.5
            q_value += left * q_inv[pl] * 0.5
        }
        rows.i[base + x] = i_value
        rows.q[base + x] = q_value
    }
}

// The filter that is really used: the comb filters need a second row, the 2D filters a second row and three columns (decided for the whole field, not for a band)
DemodulationResolve :: proc(rows, width: int, mode: ChromaDemodulation) -> ChromaDemodulation {
    if rows == 1 && mode != .BOX && mode != .NOTCH { return .NOTCH }
    if width < 3 && (mode == .TWO_D || mode == .TWO_D_ADAPTIVE) { return .NOTCH }
    return mode
}

// The color out of the signal again. The luma is what the filter leaves of the signal, the rest is the carrier: what it fails to separate is dot crawl and rainbows.
// `rows` is the band of rows to do, `whole` the whole field: the comb and 2D filters read the modulated signal of the rows around (`whole.scratch`, a copy of the signal made before
// by `passModulatedCopy` for every row, so no band writes what another reads).
passDemodulate :: proc(ctx: ^Context, rows: ^Rows, mode: ChromaDemodulation, whole: ^Rows) {
    width: int = rows.width
    switch mode {
    case .BOX:
        for row in 0 ..< rows.count {
            line: []f32 = rows.scratch[row * width:(row + 1) * width]
            out: []f32 = rows.y[row * width:(row + 1) * width]
            for x in 0 ..< width {
                before: f32 = line[x - 1] if x > 0 else BLACK_LEVEL
                out[x] = (before + line[x] + line[min(x + 1, width - 1)] + line[min(x + 2, width - 1)]) * 0.25
            }
            demodulateRow(ctx, rows, row)
        }
    case .NOTCH:
        filterPlane(rows.y, width, FilterNotch(0.5, 2), .ZERO, 0)
        for row in 0 ..< rows.count { demodulateRow(ctx, rows, row) }
    case .ONE_LINE_COMB:
        for row in 0 ..< rows.count {
            // the first row is paired with the second: the carrier has to alternate from line to line
            at: int = rows.first + row
            top: int = 1 if at == 0 else at - 1
            for x in 0 ..< width {
                rows.y[row * width + x] = (whole.scratch[top * width + x] + whole.scratch[at * width + x]) * 0.5
            }
            demodulateRow(ctx, rows, row)
        }
    case .TWO_LINE_COMB:
        for row in 0 ..< rows.count {
            at: int = rows.first + row
            previous: int = 1 if at == 0 else at - 1
            next: int = whole.count - 2 if at == whole.count - 1 else at + 1
            for x in 0 ..< width {
                rows.y[row * width + x] = whole.scratch[at * width + x] * 0.5 + whole.scratch[previous * width + x] * 0.25 + whole.scratch[next * width + x] * 0.25
            }
            demodulateRow(ctx, rows, row)
        }
    case .TWO_D, .TWO_D_ADAPTIVE:
        for row in 0 ..< rows.count {
            at: int = rows.first + row
            previous: int = 1 if at == 0 else at - 1
            next: int = whole.count - 2 if at == whole.count - 1 else at + 1
            separate2d(whole.scratch[previous * width:(previous + 1) * width], whole.scratch[at * width:(at + 1) * width], whole.scratch[next * width:(next + 1) * width],
                rows.y[row * width:(row + 1) * width], mode == .TWO_D_ADAPTIVE)
            demodulateRow(ctx, rows, row)
        }
    }
}

// The modulated signal, kept for the demodulation (a band copies its own rows)
passModulatedCopy :: proc(rows: ^Rows) {
    copy(rows.scratch, rows.y)
}

// The luma of a row from the nine samples around each one (two columns to each side: the carrier repeats every four samples, so the neighbors two away are in opposite phase).
// The fixed filter has a weight for the diagonals; the adaptive one weighs by the gradients around the sample so an edge is not smeared across.
@(private="file")
separate2d :: proc(top, line, bottom, out: []f32, adaptive: bool) {
    WEIGHT_DIAGONAL :: 0.0625       // useful range 0.0625 .. 0.125
    THRESHOLD :: 1e-3
    DIAGONAL_LIMIT :: 2.0           // keeps sharp corners from getting huge weights
    width: int = len(line)
    for x in 0 ..< width {
        left: int = x + 2 if x < 2 else x - 2
        right: int = x - 2 if x > width - 3 else x + 2
        tl, t, tr := top[left], top[x], top[right]
        l, c, r := line[left], line[x], line[right]
        bl, b, br := bottom[left], bottom[x], bottom[right]
        if !adaptive {
            center: f32 = 0.5 + 2 * (WEIGHT_DIAGONAL * 2)
            out[x] = c * center + ((l + r) + (t + b)) * 0.125 - ((tl + tr) + (bl + br)) * WEIGHT_DIAGONAL
            continue
        }
        gx: f32 = (tr - tl) + (r - l) + (br - bl)
        gy: f32 = (bl - tl) + (b - t) + (br - tr)
        gx_t, gy_t: f32 = gx * (1 / THRESHOLD), gy * (1 / THRESHOLD)
        gd1_t: f32 = (gx + gy) * (1 / (THRESHOLD * math.SQRT_TWO))
        gd2_t: f32 = (gx - gy) * (1 / (THRESHOLD * math.SQRT_TWO))
        a_x: f32 = 1 / (1 + gx_t * gx_t)
        a_y: f32 = 1 / (1 + gy_t * gy_t)
        norm: f32 = 0.25 / (a_x + a_y)
        wx, wy: f32 = a_x * norm, a_y * norm
        wd1: f32 = norm / max(1 + gd1_t * gd1_t, DIAGONAL_LIMIT / (THRESHOLD * THRESHOLD))
        wd2: f32 = norm / max(1 + gd2_t * gd2_t, DIAGONAL_LIMIT / (THRESHOLD * THRESHOLD))
        center: f32 = 0.5 + 2 * (wd1 + wd2)
        out[x] = c * center + ((l + r) * wx + (t + b) * wy) - ((tl + br) * wd1 + (tr + bl) * wd2)
    }
}

// Blur the luma (more with the amount)
passLumaSmear :: proc(ctx: ^Context, rows: ^Rows, amount: f32) {
    if amount <= 0 { return }
    filterPlane(rows.y, rows.width, FilterLowpass(math.pow(f32(2), -4 * amount) * 0.25, ctx.horizontal_scale), .ZERO, 0)
}

// A notch at frequency 0 has a double pole on the unit circle and fills the picture with infinities (ntsc-rs does the same): the lowest frequency a control can ask for is held a little above it
RINGING_FREQUENCY_FLOOR :: 0.001

// A notch filter on the luma rings at its edges
passRinging :: proc(ctx: ^Context, rows: ^Rows, frequency, power, intensity: f32) {
    notch: Filter = FilterScale(FilterNotch(clamp(frequency / ctx.horizontal_scale, RINGING_FREQUENCY_FLOOR, 1), power), intensity)
    filterPlane(rows.y, rows.width, notch, .FIRST_SAMPLE, 1)
}

// Every row of the color is the average of itself and the row before it (the row before the first is 0, as in the original). In two steps for bands of rows, like the chroma
// delay: the blended rows of the band go to its scratch rows, then they are stored.
passChromaVertBlendCompute :: proc(whole: ^Rows, rows: ^Rows, plane: int) {
    width: int = rows.width
    source: []f32 = planeOf(whole, plane)
    for row in 0 ..< rows.count {
        at: int = rows.first + row
        for x in 0 ..< width {
            before: f32 = source[(at - 1) * width + x] if at > 0 else 0
            rows.scratch[row * width + x] = (before + source[at * width + x]) * 0.5
        }
    }
}

// The whole field at once (what the tests use)
passChromaVertBlend :: proc(rows: ^Rows) {
    if rows.count < 2 { return }
    for plane in 0 ..< 2 {
        passChromaVertBlendCompute(rows, rows, plane)
        passScratchStore(rows, plane)
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// One field through the chain

// How the work is shared: `run` calls `body(part, parts, arg)` for every part of `parts` at the same time and returns when all are done (the plug-in hands it to the threads of the host).
// Without one every pass runs on the calling thread. A part is a band of rows, the result does not depend on the number of parts.
Runner :: struct {
    user: rawptr,
    parts: int,
    run: proc(user: rawptr, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr),
    mark: proc(user: rawptr, stage: string),      // optional: called when a stage of a field begins and once when the field is done ("end"), for timing
}

@(private="file")
mark :: proc(runner: Runner, stage: string) {
    if runner.mark != nil { runner.mark(runner.user, stage) }
}

@(private="file")
BandStage :: enum { CRT_MASK, INPUT, MODULATE, COMPOSITE, SNOW, RF_SIGNAL, COPY, DEMOD, MIDDLE, NOISE, PHASE, DELAY, BLEND, STORE, WAVE, TAPE, SHARPEN, OUTPUT, RF_DECODE, TV_SHIFT, RES_COLUMNS, RES_ROWS, RES_STORE, ALIAS_SAVE, ALIAS_BLEND, CRT_LINEAR, CRT_SOURCE_COLUMNS, CRT_GLOW_COLUMNS, CRT_GLOW_ROWS, CRT_SCAN, CRT_SCAN_LINES, CRT_WARP, CRT_FINISH, CAM_PIXELS, CAM_SIGMA, CAM_NR_ROWS, CAM_NR_COLUMNS, CAM_SHARP_ROWS, CAM_SHARP_COLUMNS, CAM_LEVELS, COMP_BLOCKS, COMP_DEBLOCK_COLUMNS, COMP_DEBLOCK_ROWS, COMP_UPSAMPLE, COMP_ERRORS, COMP_LOSS, VCR_ROWS, VCR_DROPOUTS, MOSH_ADD, COMP_ANALYSE }

@(private="file")
Band :: struct {
    ctx: ^Context,
    settings: ^Settings,
    rows: ^Rows,
    stage: BandStage,
    demodulation: ChromaDemodulation,
    meter: CameraMeter,                     // what the camera made of the whole picture
    plane: int,                             // the colour plane of the delay, blend and store stages
    pass: int,                              // the coding of the compression
    hists: ^[COMP_RATE_PARTS]CompHistogram, // the coefficients counted by the bands of the analysis
}

// The passes that write only their own row, in the order of the chain; the stages between them (head switching, tracking noise, chroma delay, edge wave, chroma loss, vertical blend)
// look at other rows or at the whole field and run on the calling thread. The demodulation reads the copy of the signal of the rows around but writes its own row.
@(private="file")
bandBody :: proc(part, parts: int, arg: rawptr) {
    band: ^Band = cast(^Band)arg
    count: int = band.rows.count
    from, to: int = count * part / parts, count * (part + 1) / parts
    if band.stage == .COMP_BLOCKS || band.stage == .COMP_ANALYSE { from, to = compBandRows(band.settings.compression, band.pass, count, part, parts) }    // whole block rows
    if to <= from { return }
    rows: Rows = RowsBand(band.rows^, from, to - from)
    ctx: ^Context = band.ctx
    settings: ^Settings = band.settings
    switch band.stage {
    case .INPUT:
        passLumaFilter(&rows, settings.input_luma_filter)
        passChromaLowpass(ctx, &rows, settings.chroma_lowpass_in, settings.filter_type)
    case .MODULATE:
        passModulate(ctx, &rows)
        passCompositeSharpening(ctx, &rows, settings.composite_sharpening)
    case .COMPOSITE:
        if settings.composite_noise.enabled { passCompositeNoise(ctx, &rows, settings.composite_noise) }
    case .SNOW:
        passSnow(ctx, &rows, settings.snow_intensity, settings.snow_anisotropy)
    case .RES_COLUMNS: passResolutionColumns(&rows, settings.resolution)
    case .RES_ROWS: passResolutionRowsCompute(band.rows^, &rows, settings.resolution, band.plane)
    case .RES_STORE: passResolutionStore(&rows, band.plane)
    case .ALIAS_SAVE: passAliasSave(&rows)
    case .ALIAS_BLEND: passAliasBlend(band.rows^, &rows, settings.resolution, settings.camera.enabled && settings.camera.sensor != .THREE_CHIPS)
    case .CRT_LINEAR: passCrtLinear(&rows, settings.crt)
    case .CRT_SOURCE_COLUMNS: passCrtColumns(&rows, settings.crt, crtColumns(settings.crt, settings.resolution, rows.width, count))
    case .CRT_GLOW_COLUMNS: passCrtGlowColumns(&rows, settings.crt, band.plane)
    case .CRT_GLOW_ROWS: passCrtGlowRows(band.rows^, &rows, settings.crt, band.plane)
    case .CRT_SCAN: passCrtScanlines(&rows, settings.crt, crtLines(settings.crt, settings.resolution, rows.width, count, settings.camera.enabled && settings.camera.fields == .ONE_FIELD), band.rows.first + count)
    case .CRT_SCAN_LINES: passCrtScanlinesTwoLines(band.rows^, &rows, settings.crt, crtLines(settings.crt, settings.resolution, rows.width, band.rows.count, settings.camera.enabled && settings.camera.fields == .ONE_FIELD), band.plane)
    case .CRT_WARP: passCrtWarpCompute(band.rows^, &rows, settings.crt, band.plane, band.rows.count)
    case .CRT_MASK: passCrtMask(&rows, settings.crt, band.rows.count)
    case .CRT_FINISH: passCrtFinish(ctx, &rows, settings.crt, band.rows.count)
    case .CAM_PIXELS: passCameraPixels(ctx, &rows, settings.camera, band.meter, band.rows.scratch[:rows.width], band.rows.count)
    case .CAM_SIGMA: passCameraSigma(band.rows^, &rows, settings.camera)
    case .CAM_NR_ROWS: passCameraBlurRows(&rows, band.plane, 2)
    case .CAM_NR_COLUMNS: passCameraBlurColumns(band.rows^, &rows, band.plane, 2, min(1, settings.camera.reduction), 0)
    case .CAM_SHARP_ROWS: passCameraBlurRows(&rows, 0, cameraHalo(ctx, settings.camera))
    case .CAM_SHARP_COLUMNS: passCameraBlurColumns(band.rows^, &rows, 0, cameraHalo(ctx, settings.camera), 0, 2.2 * settings.camera.sharpen)
    case .CAM_LEVELS: passCameraLevels(&rows, settings.camera)
    case .COMP_BLOCKS:
        if settings.compression.codec == .BLOCK_COLORS { passCompVideo1(&rows, settings.compression, band.pass) } else { passCompBlocks(&rows, settings.compression, band.pass) }
    case .COMP_DEBLOCK_COLUMNS: passCompDeblockColumns(&rows, settings.compression, band.pass)
    case .COMP_DEBLOCK_ROWS: passCompDeblockRows(band.rows^, &rows, settings.compression, band.plane, band.pass)
    case .COMP_UPSAMPLE: passCompUpsample(band.rows^, &rows, settings.compression, band.plane)
    case .COMP_ERRORS: passCompErrors(ctx, band.rows^, &rows, settings.compression)
    case .COMP_LOSS: passCompLoss(ctx, band.rows^, &rows, settings.compression, band.plane)
    case .VCR_ROWS: passVcrRows(ctx, &rows, settings.vcr, band.rows.count)
    case .VCR_DROPOUTS: passVcrDropouts(ctx, band.rows^, &rows, settings.vcr, band.plane)
    case .MOSH_ADD: moshAdd(&rows, settings.compression.chroma)
    case .COMP_ANALYSE: passCompAnalyse(&rows, settings.compression, &band.hists[part], true)
    case .TV_SHIFT: passTvShift(ctx, &rows, settings.tv, band.rows.first + count)
    case .RF_SIGNAL: passRfSignal(ctx, &rows, settings.rf)
    case .RF_DECODE: passRfDecode(ctx, &rows, settings.rf)
    case .COPY: passModulatedCopy(&rows)
    case .DEMOD: passDemodulate(ctx, &rows, band.demodulation, band.rows)
    case .MIDDLE:
        passLumaSmear(ctx, &rows, settings.luma_smear)
        if settings.ringing.enabled { passRinging(ctx, &rows, settings.ringing.frequency, settings.ringing.power, settings.ringing.intensity) }
    case .NOISE:
        if settings.luma_noise.enabled { passPlaneNoise(ctx, &rows, rows.y, settings.luma_noise, .LUMA) }
        if settings.chroma_noise.enabled {
            passPlaneNoise(ctx, &rows, rows.i, settings.chroma_noise, .CHROMA_I)
            passPlaneNoise(ctx, &rows, rows.q, settings.chroma_noise, .CHROMA_Q)
        }
    case .PHASE:
        if settings.chroma_phase_error > 0 { passChromaPhaseError(&rows, settings.chroma_phase_error) }
        if settings.chroma_phase_noise > 0 { passChromaPhaseNoise(ctx, &rows, settings.chroma_phase_noise) }
    case .DELAY: passChromaDelayCompute(ctx, band.rows, &rows, band.plane, settings.chroma_delay_horizontal, settings.chroma_delay_vertical)
    case .BLEND: passChromaVertBlendCompute(band.rows, &rows, band.plane)
    case .STORE: passScratchStore(&rows, band.plane)
    case .WAVE: passVhsEdgeWave(ctx, &rows, settings, band.rows.count)
    case .TAPE: passTapeSpeed(ctx, &rows, settings.vhs.tape_speed, settings.filter_type)
    case .SHARPEN: passVhsSharpen(ctx, &rows, settings)
    case .OUTPUT: passChromaLowpass(ctx, &rows, settings.chroma_lowpass_out, settings.filter_type)
    }
}

@(private="file")
runBand :: proc(runner: Runner, band: ^Band, stage: BandStage) {
    band.stage = stage
    if runner.mark != nil {
        names: [BandStage]string = {.INPUT = "input filters", .MODULATE = "modulation, sharpening", .COMPOSITE = "composite noise", .SNOW = "snow", .RF_SIGNAL = "rf signal", .RF_DECODE = "rf decode", .COPY = "copy of the signal", .DEMOD = "demodulation", .MIDDLE = "smear, ringing", .NOISE = "luma and chroma noise", .PHASE = "chroma phase", .DELAY = "chroma delay", .BLEND = "vertical blend", .STORE = "store of the planes", .WAVE = "edge wave", .TAPE = "tape speed", .SHARPEN = "vhs sharpen", .OUTPUT = "output low-pass", .TV_SHIFT = "tv shift", .RES_COLUMNS = "resolution columns", .RES_ROWS = "resolution rows", .RES_STORE = "resolution store", .ALIAS_SAVE = "aliasing save", .ALIAS_BLEND = "aliasing blend", .CRT_LINEAR = "crt linear light", .CRT_SOURCE_COLUMNS = "crt source columns", .CRT_GLOW_COLUMNS = "crt glow columns", .CRT_GLOW_ROWS = "crt glow rows", .CRT_SCAN = "crt scanlines", .CRT_SCAN_LINES = "crt scanlines (two lines)", .CRT_WARP = "crt curvature", .CRT_FINISH = "crt mask and gamma", .CRT_MASK = "crt mask (late glow)", .CAM_PIXELS = "camera pixels", .CAM_SIGMA = "camera noise reduction (brightness)", .CAM_NR_ROWS = "camera noise reduction rows", .CAM_NR_COLUMNS = "camera noise reduction columns", .CAM_SHARP_ROWS = "camera sharpening rows", .CAM_SHARP_COLUMNS = "camera sharpening columns", .CAM_LEVELS = "camera levels", .COMP_BLOCKS = "compression blocks", .COMP_DEBLOCK_COLUMNS = "deblocking columns", .COMP_DEBLOCK_ROWS = "deblocking rows", .COMP_UPSAMPLE = "colour decode", .COMP_ERRORS = "bit errors", .COMP_LOSS = "data loss", .VCR_ROWS = "vcr tape and heads", .VCR_DROPOUTS = "vcr dropouts", .MOSH_ADD = "decoder error", .COMP_ANALYSE = "bitrate analysis"}
        mark(runner, names[stage])
    }
    parts: int = min(runner.parts, band.rows.count)
    if stage == .COMP_ANALYSE { parts = min(parts, COMP_RATE_PARTS) }
    if stage == .CAM_PIXELS && band.settings.camera.sensor != .THREE_CHIPS { parts = max(1, min(parts, band.rows.count / grainMinRows(band.rows.width))) }
    if runner.run == nil || parts <= 1 {
        bandBody(0, 1, band)
        return
    }
    runner.run(runner.user, parts, bandBody, band)
}

// The codings of the compression and the errors of its decoder
@(private="file")
compressField :: proc(runner: Runner, band: ^Band, comp: Compression) {
    comp: Compression = comp
    settings: ^Settings = band.settings
    original: Compression = settings.compression
    defer settings.compression = original                    // the coarseness found for this field is not the next one's
    if comp.codec == .BLOCK_COLORS {
        // no transform to count bits of: the fixed bitrate coarsens the error limit, as it coarsens the quantiser
        if comp.strictness > 0 {
            rows: ^Rows = band.rows
            squeeze: f32 = compSqueeze(compDetail(rows.y, rows.width, rows.count), 14, comp.strictness)
            if rows.reference[0] != nil { squeeze = compSqueeze(video1Change(rows.y, rows.reference[0]), 3, comp.strictness) }
            comp.coarseness, settings.compression.coarseness = squeeze, squeeze
        }
    } else if comp.bitrate > 0 || comp.strictness > 0 {
        // a frame coded on its own gets its share of the bits (a keyframe may borrow from the buffer)
        rows: ^Rows = band.rows
        finest: f32 = 1
        if comp.strictness > 0 { finest = compSqueeze(compDetail(rows.y, rows.width, rows.count), 14, comp.strictness) }
        coarseness: f32 = finest
        if comp.bitrate > 0 {
            hists: [COMP_RATE_PARTS]CompHistogram
            band.hists, band.pass = &hists, 0
            runBand(runner, band, .COMP_ANALYSE)
            total: CompHistogram
            for part in hists { for bin in 0 ..< COMP_BINS { total.bins[bin] += part.bins[bin] } }
            share: f64 = compBitsPerPixel(comp.bitrate) * f64(rows.width * rows.count)
            budget: f64 = share + max(0, f64(comp.buffer_frames) * share - f64(comp.fill))
            coarseness, _, _ = compFit(&total, finest, max(compCoarsest(comp), finest), budget)
        }
        comp.coarseness, settings.compression.coarseness = coarseness, coarseness
    }
    for pass in 0 ..= comp.generations {
        band.pass = pass
        runBand(runner, band, .COMP_BLOCKS)
        if pass == 0 && band.rows.error[0] != nil { runBand(runner, band, .MOSH_ADD) }          // what the decoder carries from the frames before is in the decoded blocks
        if pass == 0 {
            // what goes wrong happens to the decoded blocks, before the decoder's display filters (as in NTSCRT)
            if comp.bit_errors > 0 { runBand(runner, band, .COMP_ERRORS) }
            if comp.loss > 0 && !comp.key_frame {
                for plane in 0 ..< 3 {
                    band.plane = plane
                    runBand(runner, band, .COMP_LOSS)
                    runBand(runner, band, .RES_STORE)
                }
            }
        }
        if comp.chroma != .FULL && comp.smooth {
            for plane in 1 ..< 3 {
                band.plane = plane
                runBand(runner, band, .COMP_UPSAMPLE)
                runBand(runner, band, .RES_STORE)
            }
        }
        if comp.deblocking > 0 {
            runBand(runner, band, .COMP_DEBLOCK_COLUMNS)
            for plane in 0 ..< 3 {
                band.plane = plane
                runBand(runner, band, .COMP_DEBLOCK_ROWS)
                runBand(runner, band, .RES_STORE)
            }
        }
    }
}

// The NTSC chain: input filters, the composite signal with its noise and the RF input, demodulation, VHS, the output low-pass
@(private="file")
signalField :: proc(runner: Runner, band: ^Band, settings: ^Settings, ctx: ^Context, rows: ^Rows) {
    runBand(runner, band, .INPUT)
    runBand(runner, band, .MODULATE)
    runBand(runner, band, .COMPOSITE)
    runBand(runner, band, .SNOW)
    if settings.head_switching.enabled { mark(runner, "head switching"); passHeadSwitching(ctx, rows, settings) }
    if settings.tracking_noise.enabled { mark(runner, "tracking noise"); passTrackingNoise(ctx, rows, settings) }
    if settings.rf.enabled { runBand(runner, band, .RF_SIGNAL) }
    runBand(runner, band, .COPY)           // every row is copied before any band demodulates: the filters read the rows around
    runBand(runner, band, .DEMOD)
    runBand(runner, band, .MIDDLE)
    runBand(runner, band, .NOISE)
    runBand(runner, band, .PHASE)
    if settings.rf.enabled { runBand(runner, band, .RF_DECODE) }
    if settings.chroma_delay_horizontal != 0 || settings.chroma_delay_vertical != 0 {
        for plane in 0 ..< 2 {
            band.plane = plane
            runBand(runner, band, .DELAY)
            runBand(runner, band, .STORE)
        }
    }
    if settings.vhs.enabled {
        if settings.vhs.edge_wave && settings.vhs.edge_wave_intensity > 0 { runBand(runner, band, .WAVE) }
        if settings.vhs.tape_speed != .NONE { runBand(runner, band, .TAPE) }
        mark(runner, "chroma loss")
        passChromaLoss(ctx, rows, settings.vhs.chroma_loss)
        if settings.vhs.sharpen { runBand(runner, band, .SHARPEN) }
    }
    if settings.chroma_vert_blend && rows.count >= 2 {
        for plane in 0 ..< 2 {
            band.plane = plane
            runBand(runner, band, .BLEND)
            runBand(runner, band, .STORE)
        }
    }
    runBand(runner, band, .OUTPUT)
}

// The CRT stages on the rows of `band`
@(private="file")
crtField :: proc(runner: Runner, band: ^Band, settings: ^Settings) {
        runBand(runner, band, .CRT_LINEAR)
        if crtColumns(settings.crt, settings.resolution, band.rows.width, band.rows.count) < band.rows.width { runBand(runner, band, .CRT_SOURCE_COLUMNS) }
        if settings.crt.glow > 0 && settings.crt.glow_radius > 0 && !settings.crt.glow_late {
            for plane in 0 ..< 3 {
                band.plane = plane
                runBand(runner, band, .CRT_GLOW_COLUMNS)
                runBand(runner, band, .CRT_GLOW_ROWS)
            }
        }
        if settings.crt.beam == .TWO_LINES {
            for plane in 0 ..< 3 {
                band.plane = plane
                runBand(runner, band, .CRT_SCAN_LINES)
                runBand(runner, band, .RES_STORE)
            }
        } else {
            runBand(runner, band, .CRT_SCAN)
        }
        if settings.crt.curvature {
            for plane in 0 ..< 3 {
                band.plane = plane
                runBand(runner, band, .CRT_WARP)
                runBand(runner, band, .RES_STORE)
            }
        }
        if settings.crt.glow_late && settings.crt.glow > 0 && settings.crt.glow_radius > 0 {
            runBand(runner, band, .CRT_MASK)
            for plane in 0 ..< 3 {
                band.plane = plane
                runBand(runner, band, .CRT_GLOW_COLUMNS)
                runBand(runner, band, .CRT_GLOW_ROWS)
            }
        }
        runBand(runner, band, .CRT_FINISH)
}

// The stages after the signal that look at the picture as a whole frame (NTSCRT weaves the fields first): the resolution (its texels are rows of the frame, not of a field), the tape and the TV.
// With interleaved fields they run once on the woven frame (Phase POST), otherwise right after the signal.
@(private="file")
wholeFrameField :: proc(runner: Runner, band: ^Band, settings: ^Settings, ctx: ^Context) {
    rows: ^Rows = band.rows
    if settings.resolution.enabled {
        aliasing: bool = AliasWanted(settings.resolution) && band.rows.alias[0] != nil
        if aliasing { runBand(runner, band, .ALIAS_SAVE) }
        runBand(runner, band, .RES_COLUMNS)
        for plane in 0 ..< 3 {
            band.plane = plane
            runBand(runner, band, .RES_ROWS)
            runBand(runner, band, .RES_STORE)
        }
        if aliasing { runBand(runner, band, .ALIAS_BLEND) }
    }
    if settings.vcr.enabled {
        runBand(runner, band, .VCR_ROWS)
        if settings.vcr.flaws > 0 || settings.vcr.wear > 0 {         // a worn tape flakes too
            for plane in 0 ..< 3 {
                band.plane = plane
                runBand(runner, band, .VCR_DROPOUTS)
                runBand(runner, band, .RES_STORE)
            }
        }
    }
    if settings.tv.enabled {
        runBand(runner, band, .TV_SHIFT)
        mark(runner, "tv roll")
        passTvRoll(ctx, rows, settings.tv)
    }
}

EffectField :: proc(ctx: ^Context, settings: ^Settings, rows: ^Rows, runner: Runner = {}) {
    mode: ChromaDemodulation = DemodulationResolve(rows.count, rows.width, settings.chroma_demodulation)
    band: Band = {ctx = ctx, settings = settings, rows = rows, demodulation = mode}
    if ctx.phase == .POST {
        wholeFrameField(runner, &band, settings, ctx)
        mark(runner, "end")
        return
    }
    if ctx.phase == .CRT {
        if settings.crt.enabled { crtField(runner, &band, settings) }
        mark(runner, "end")
        return
    }
    if settings.camera.enabled && ctx.phase != .ANALOG {
        // the sensor reads the picture first and the camera's electronics work on what it read, its grain included
        if settings.camera.sensor != .THREE_CHIPS && !ctx.sensed { mark(runner, "camera sensor"); passCameraSensor(rows, settings.camera.sensor, runner) }
        mark(runner, "camera smear")
        band.meter = passCameraMeter(rows, settings.camera)
        runBand(runner, &band, .CAM_PIXELS)
        if settings.camera.reduction > 0 {
            band.plane = 0
            runBand(runner, &band, .CAM_SIGMA)
            runBand(runner, &band, .RES_STORE)
            for plane in 1 ..< 3 {
                band.plane = plane
                runBand(runner, &band, .CAM_NR_ROWS)
                runBand(runner, &band, .CAM_NR_COLUMNS)
            }
        }
        if settings.camera.sharpen > 0 {
            runBand(runner, &band, .CAM_SHARP_ROWS)
            runBand(runner, &band, .CAM_SHARP_COLUMNS)
        }
        runBand(runner, &band, .CAM_LEVELS)
    }
    if settings.compression.enabled && ctx.phase != .ANALOG { compressField(runner, &band, settings.compression) }
    if ctx.phase == .CAPTURE {
        mark(runner, "end")
        return
    }
    if settings.signal { signalField(runner, &band, settings, ctx, rows) }
    if ctx.phase != .FIELD { wholeFrameField(runner, &band, settings, ctx) }
    if settings.crt.enabled && ctx.phase != .FIELD { crtField(runner, &band, settings) }
    mark(runner, "end")
}

// The effect on a loaded workspace (`FieldLoadRow` for every row of the picture): the field or both fields of an interleaved picture, then the planes put in the order of the picture
// (`FieldExpand`), ready for `FieldStoreRow`.
EffectRun :: proc(workspace: ^Workspace, settings: ^Settings, field: Field, frame: int, scale_factor: [2]f32, runner: Runner = {}) {
    height: int = workspace.height
    switch field {
    case .UPPER, .LOWER, .BOTH:
        ctx: Context = ContextMake(settings, height, frame, scale_factor)
        ctx.sensed = workspace.sensed
        rows: Rows = WorkspaceRows(workspace, 0, FieldRows(field, height))
        EffectField(&ctx, settings, &rows, runner)
    case .INTERLEAVED_UPPER, .INTERLEAVED_LOWER:
        // the first field is one frame number, the second the next one
        first_count: int = FieldRows(.UPPER, height) if field == .INTERLEAVED_UPPER else height / 2
        first_frame, second_frame: int = frame * 2, frame * 2 + 1
        first: Rows = WorkspaceRows(workspace, 0, first_count)
        second: Rows = WorkspaceRows(workspace, first_count, height - first_count)
        if first.count > 0 {
            ctx: Context = ContextMake(settings, height, first_frame, scale_factor)
            ctx.capture = frame
            ctx.phase = .FIELD
            EffectField(&ctx, settings, &first, runner)
        }
        if second.count > 0 {
            ctx: Context = ContextMake(settings, height, second_frame, scale_factor)
            ctx.capture = frame
            ctx.phase = .FIELD
            EffectField(&ctx, settings, &second, runner)
        }
    }
    FieldExpand(workspace, field)
    if field == .INTERLEAVED_UPPER || field == .INTERLEAVED_LOWER {
        // the stages that see the whole frame, both fields at once: the resolution, the tape and the TV, then a CRT whose scanlines are those of the whole picture
        rows: Rows = WorkspaceRows(workspace, 0, height)
        if settings.resolution.enabled || settings.vcr.enabled || settings.tv.enabled {
            ctx: Context = ContextMake(settings, height, frame, scale_factor)
            ctx.phase = .POST
            EffectField(&ctx, settings, &rows, runner)
        }
        if settings.crt.enabled {
            ctx: Context = ContextMake(settings, height, frame, scale_factor)
            ctx.phase = .CRT
            EffectField(&ctx, settings, &rows, runner)
        }
    }
}

// The effect in two phases (capture.odin): the camera and the compression on `small` (the capture picture, loaded by `CaptureFromYiq`, with the planes of the frame before and of the replay of
// keyframes at its size when it was made with room for them), then its planes drawn into `full` with hard pixels (the rows of `field`) and everything else on that.
// The picture has to be loaded whole (every row) and scaled to `small` before; the interleaved fields are not supported (use `EffectRun`).
EffectRunCaptured :: proc(full, small: ^Workspace, settings: ^Settings, field: Field, frame: int, scale_factor: [2]f32, runner: Runner = {}) {
    assert(field == .BOTH || field == .UPPER || field == .LOWER)
    ctx: Context = ContextMake(settings, full.height, frame, scale_factor)
    ctx.phase = .CAPTURE
    ctx.horizontal_scale, ctx.vertical_scale = 1, 1        // the halo and the other widths of the camera are in pixels of the capture picture
    rows: Rows = WorkspaceRows(small, 0, small.height)
    EffectField(&ctx, settings, &rows, runner)
    CaptureExpand({small.y, small.i, small.q}, small.width, small.height, {full.y, full.i, full.q}, full.width, full.height, field, runner)
    later: Settings = settings^
    later.resolution.aliasing = 0                // done by the capture scaling
    ctx = ContextMake(&later, full.height, frame, scale_factor)
    ctx.phase = .ANALOG
    ctx.sensed = true
    rows = WorkspaceRows(full, 0, FieldRows(field, full.height))
    EffectField(&ctx, &later, &rows, runner)
    FieldExpand(full, field)
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
near :: proc(a, b: f32, tolerance: f32 = 1e-4) -> bool {
    return abs(a - b) <= tolerance
}

// A picture of one color run through the effect with everything that adds randomness off; returns the middle pixel
@(private="file")
runFlat :: proc(settings: ^Settings, color: [3]f32, field: Field = .BOTH) -> (result: [3]f32) {
    width, height :: 64, 8
    storage: [4 * width * height]f32
    workspace: Workspace = WorkspaceMake(storage[:], width, height)
    row: [width * 4]f32
    for x in 0 ..< width { row[4 * x], row[4 * x + 1], row[4 * x + 2], row[4 * x + 3] = color[0], color[1], color[2], 1 }
    for y in 0 ..< height { FieldLoadRow(&workspace, field, y, row[:]) }
    EffectRun(&workspace, settings, field, 0, {1, 1})
    FieldStoreRow(&workspace, height / 2, row[:])
    return {row[4 * (width / 2)], row[4 * (width / 2) + 1], row[4 * (width / 2) + 2]}
}

@(private="file")
plainSettings :: proc() -> Settings {
    settings: Settings = SettingsDefault()
    settings.composite_noise.enabled, settings.luma_noise.enabled, settings.chroma_noise.enabled = false, false, false
    settings.head_switching.enabled, settings.tracking_noise.enabled, settings.vhs.enabled = false, false, false
    settings.snow_intensity, settings.chroma_phase_noise = 0, 0
    settings.composite_sharpening = 0
    settings.ringing.enabled = false
    settings.luma_smear = 0
    return settings
}

@(test)
test_a_flat_grey_stays_grey_through_every_demodulation_filter :: proc(t: ^testing.T) {
    for mode in ChromaDemodulation {
        settings: Settings = plainSettings()
        settings.chroma_demodulation = mode
        grey: [3]f32 = runFlat(&settings, {0.5, 0.5, 0.5})
        for channel in grey { testing.expectf(t, near(channel, 0.5, 0.01), "%v: grey is %v", mode, grey) }
    }
}

@(test)
test_without_the_ntsc_signal_a_stage_runs_alone :: proc(t: ^testing.T) {
    // the signal chain keeps a colour approximately; off, the picture reaches the stage after it as it is, and a stage after it still acts
    settings: Settings = SettingsDefault()
    settings.signal = false
    wanted: [3]f32 = {0.8, 0.3, 0.2}
    color: [3]f32 = runFlat(&settings, wanted)
    for channel, c in color { testing.expectf(t, near(channel, wanted[c], 0.003), "the picture is as it was: %v", color) }
    settings.camera = {enabled = true, saturation = 0, halo = 1}
    grey: [3]f32 = runFlat(&settings, wanted)
    testing.expectf(t, near(grey[0], grey[1], 0.01) && near(grey[1], grey[2], 0.01), "the camera alone took the colour out: %v", grey)
}

@(test)
test_a_flat_color_comes_back_with_the_2d_filters_and_a_dot_crawl_is_less_with_them :: proc(t: ^testing.T) {
    for mode in ([?]ChromaDemodulation{.TWO_D, .TWO_D_ADAPTIVE}) {
        settings: Settings = plainSettings()
        settings.chroma_demodulation = mode
        settings.chroma_lowpass_in, settings.chroma_lowpass_out = .NONE, .NONE
        settings.input_luma_filter = .NONE
        wanted: [3]f32 = {0.8, 0.3, 0.2}
        color: [3]f32 = runFlat(&settings, wanted)
        for channel, c in color { testing.expectf(t, near(channel, wanted[c], 0.06), "%v: the color is %v", mode, color) }
    }
}

@(test)
test_a_flat_color_comes_back_with_the_comb_filters :: proc(t: ^testing.T) {
    // a flat color is the case a comb filter separates well: the carrier cancels from line to line
    for mode in ([?]ChromaDemodulation{.ONE_LINE_COMB, .TWO_LINE_COMB}) {
        settings: Settings = plainSettings()
        settings.chroma_demodulation = mode
        settings.chroma_lowpass_in, settings.chroma_lowpass_out = .NONE, .NONE
        settings.input_luma_filter = .NONE
        wanted: [3]f32 = {0.8, 0.3, 0.2}
        color: [3]f32 = runFlat(&settings, wanted)
        for channel, c in color { testing.expectf(t, near(channel, wanted[c], 0.05), "%v: the color is %v", mode, color) }
    }
}

@(test)
test_the_effect_is_the_same_every_time_and_the_frame_number_moves_the_carrier :: proc(t: ^testing.T) {
    settings: Settings = plainSettings()
    settings.chroma_demodulation = .BOX
    a: [3]f32 = runFlat(&settings, {0.9, 0.2, 0.1})
    b: [3]f32 = runFlat(&settings, {0.9, 0.2, 0.1})
    testing.expect_value(t, a, b)
    // sharpening a flat picture changes nothing in the middle of it, a step is boosted past its levels
    step: Settings = plainSettings()
    step.composite_sharpening = 1
    step.chroma_lowpass_in, step.chroma_lowpass_out, step.input_luma_filter = .NONE, .NONE, .NONE
    grey: [3]f32 = runFlat(&step, {0.5, 0.5, 0.5})
    for channel in grey { testing.expect(t, near(channel, 0.5, 0.02), "a flat grey is sharpened to nothing") }
}

@(test)
test_the_vertical_blend_averages_a_row_with_the_one_before :: proc(t: ^testing.T) {
    width :: 2
    storage: [4 * width * 3]f32
    workspace: Workspace = WorkspaceMake(storage[:], width, 3)
    rows: Rows = WorkspaceRows(&workspace, 0, 3)
    for row in 0 ..< 3 { for x in 0 ..< width { rows.i[row * width + x] = f32(row + 1) * 2 } }       // 2, 4, 6
    passChromaVertBlend(&rows)
    testing.expect_value(t, rows.i[0], f32(1))          // (0 + 2) / 2
    testing.expect_value(t, rows.i[width], f32(3))
    testing.expect_value(t, rows.i[2 * width], f32(5))
}

@(test)
test_the_default_settings_give_the_same_noisy_picture_every_time_and_a_seed_changes_it :: proc(t: ^testing.T) {
    settings: Settings = SettingsDefault()
    settings.vhs.enabled, settings.head_switching.enabled, settings.tracking_noise.enabled = false, false, false
    a: [3]f32 = runFlat(&settings, {0.6, 0.4, 0.3})
    b: [3]f32 = runFlat(&settings, {0.6, 0.4, 0.3})
    testing.expect_value(t, a, b)
    settings.random_seed += 1
    c: [3]f32 = runFlat(&settings, {0.6, 0.4, 0.3})
    testing.expect(t, a != c, "another seed gives another picture")
    for channel in a { testing.expect(t, channel > 0 && channel < 1.2, "a sane picture") }
}

@(test)
test_every_pass_on_at_once_gives_finite_numbers_in_every_field :: proc(t: ^testing.T) {
    for use in UseField {
        settings: Settings = SettingsDefault()
        settings.use_field = use
        settings.vhs.enabled, settings.vhs.edge_wave, settings.vhs.sharpen = true, true, true
        settings.chroma_vert_blend = true
        settings.chroma_delay_horizontal, settings.chroma_delay_vertical = 3.5, 1
        width, height :: 48, 12
        storage: [4 * width * height]f32
        workspace: Workspace = WorkspaceMake(storage[:], width, height)
        field: Field = FieldOf(use, 1)
        row: [width * 4]f32
        for x in 0 ..< width { row[4 * x], row[4 * x + 1], row[4 * x + 2], row[4 * x + 3] = f32(x) / width, 0.5, 1 - f32(x) / width, 1 }
        for y in 0 ..< height { FieldLoadRow(&workspace, field, y, row[:]) }
        EffectRun(&workspace, &settings, field, 1, {1, 1})
        for y in 0 ..< height {
            FieldStoreRow(&workspace, y, row[:])
            for value in row { testing.expectf(t, value == value && abs(value) < 100, "%v: row %d has %v", use, y, value) }
        }
    }
}

// A runner that works the parts one after the other, the last first: parts that depend on the order would show
@(private="file")
reverseRun :: proc(user: rawptr, parts: int, body: proc(part, parts: int, arg: rawptr), arg: rawptr) {
    for part := parts - 1; part >= 0; part -= 1 { body(part, parts, arg) }
}

@(test)
test_bands_of_rows_give_the_picture_of_one_thread_for_every_filter_and_number_of_parts :: proc(t: ^testing.T) {
    width, height :: 40, 19
    for use in ([?]UseField{.UPPER, .BOTH, .INTERLEAVED_LOWER}) {
        for mode in ChromaDemodulation {
            settings: Settings = SettingsDefault()
            settings.use_field = use
            settings.chroma_demodulation = mode
            settings.vhs.enabled, settings.vhs.edge_wave, settings.vhs.sharpen = true, true, true
            settings.chroma_vert_blend = true
            settings.chroma_delay_horizontal, settings.chroma_delay_vertical = 2.5, 1
            field: Field = FieldOf(use, 1)
            render :: proc(settings: ^Settings, field: Field, runner: Runner) -> (result: [width * height]f32) {
                storage: [4 * width * height]f32
                workspace: Workspace = WorkspaceMake(storage[:], width, height)
                row: [width * 4]f32
                for y in 0 ..< height {
                    for x in 0 ..< width { row[4 * x], row[4 * x + 1], row[4 * x + 2], row[4 * x + 3] = f32(x) / width, f32(y) / height, f32((x * y) % 7) / 7, 1 }
                    FieldLoadRow(&workspace, field, y, row[:])
                }
                EffectRun(&workspace, settings, field, 3, {1, 1}, runner)
                for y in 0 ..< height {
                    FieldStoreRow(&workspace, y, row[:])
                    for x in 0 ..< width { result[y * width + x] = row[4 * x] + 2 * row[4 * x + 1] + 3 * row[4 * x + 2] }
                }
                return
            }
            expected: [width * height]f32 = render(&settings, field, {})
            for parts in ([?]int{2, 3, 7, 64}) {
                got: [width * height]f32 = render(&settings, field, {run = reverseRun, parts = parts})
                testing.expectf(t, got == expected, "%v %v with %d parts differs from one", use, mode, parts)
            }
        }
    }
}

@(test)
test_the_resolution_of_interleaved_fields_works_on_the_woven_frame :: proc(t: ^testing.T) {
    width, height :: 32, 32
    settings: Settings = SettingsDefault()
    settings.signal = false
    settings.use_field = .INTERLEAVED_UPPER
    settings.resolution = {enabled = true, width = 8, method = .NEAREST}        // blocks of 4 x 4 pixels
    storage: [4 * width * height]f32
    workspace: Workspace = WorkspaceMake(storage[:], width, height)
    row: [width * 4]f32
    for y in 0 ..< height {
        for x in 0 ..< width { row[4 * x], row[4 * x + 1], row[4 * x + 2], row[4 * x + 3] = f32(y) / height, 0.5, 0.5, 1 }
        FieldLoadRow(&workspace, .INTERLEAVED_UPPER, y, row[:])
    }
    EffectRun(&workspace, &settings, .INTERLEAVED_UPPER, 0, {1, 1})
    first, second: [width * 4]f32
    // the four rows of a block of the frame are the same row of the picture: with fields done one at a time two rows of a block came from one field and two from the other
    for block in 0 ..< height / 4 {
        FieldStoreRow(&workspace, block * 4, first[:])
        for k in 1 ..< 4 {
            FieldStoreRow(&workspace, block * 4 + k, second[:])
            testing.expectf(t, abs(first[0] - second[0]) < 1e-4, "row %d of block %d is not the row of the block", k, block)
        }
    }
}

@(test)
test_filtering_four_rows_at_once_equals_filtering_them_one_by_one :: proc(t: ^testing.T) {
    width, count :: 37, 11
    for filter in ([?]Filter{FilterLowpass(1000000, NTSC_RATE), FilterNotch(0.5, 2), FilterScale(FilterLowpass(2000000, NTSC_RATE), -1.6), FilterLowpassFor(600000, NTSC_RATE, .BUTTERWORTH)}) {
        for initial in ([?]InitialCondition{.ZERO, .FIRST_SAMPLE}) {
            for delay in ([?]int{0, 1, 4}) {
                a, b: [width * count]f32
                for k in 0 ..< len(a) { a[k] = f32((k * 7919) % 101) / 101 - 0.3 }
                b = a
                filterPlane(a[:], width, filter, initial, delay)
                for row in 0 ..< count {
                    line: []f32 = b[row * width:(row + 1) * width]
                    FilterRow(filter, line, line[0] if initial == .FIRST_SAMPLE else 0, delay)
                }
                testing.expect(t, a == b, "the vector filter gives the same samples")
            }
        }
    }
}
