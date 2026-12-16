// What the VCR deck and tape do to every row of one frame, as plain numbers: for a renderer that draws the picture itself (a shader) and wants the damage on the same rows, moving the same way, as
// the CPU pass puts it. The arithmetic is that of `passVcrRows` (vcr.odin), without drawing anything: 480 rows of a damaged tape cost up to a millisecond or so on one thread.
package ntsc

import "core:math"
import "core:testing"

// Floats a row, three texels of four:
//   [0] shift to the right (share of the width)   [1] rippling grain of the whole row (standard deviation, 1 is white)   [2] luma gain      [3] colour gain
//   [4 .. 7] extra grain of the damage in each quarter of the row (standard deviation)
//   [8] share of the colour the damage leaves     [9] black and white dashes expected on this row               [10] grain of every pixel (standard deviation)   [11] strength of the broad blobs (a damaged stretch of a weak signal)
VCR_GPU_ROW_FLOATS :: 12

// The slow streaks of colour noise of the deck on a frame (standard deviation on I and on Q, 1 is white): about 2% of the width long, shared by half with the row above
VcrColorGrain :: proc(vcr: Vcr, frame: int) -> f32 {
    if !vcr.enabled { return 0 }
    _, signal_chroma, _ := vcrSignalLoss(vcr, frame)
    // a draw of u + u - 1 has 0.408, straight lines between the draws keep 0.816 of it
    return 0.408 * 0.816 * VCR_CHROMA_GRAIN * VCR_CHROMA_SPEED[int(vcr.speed)] * signal_chroma
}

// `out` holds `rows * stride` numbers, a row at every `stride`. With the deck switched off every row is left alone.
// A row does not depend on another: a `runner` shares them over threads, with the same table for any number of them.
VcrGpuRows :: proc(vcr: Vcr, frame, rows: int, out: []f32, runner: Runner = {}, stride: int = VCR_GPU_ROW_FLOATS) {
    assert(rows > 0 && stride >= VCR_GPU_ROW_FLOATS && len(out) >= rows * stride, "the table is too small for the rows")
    for row in 0 ..< rows {
        o: []f32 = out[row * stride:][:VCR_GPU_ROW_FLOATS]
        for &value in o { value = 0 }
        o[2], o[3], o[8] = 1, 1, 1
    }
    if !vcr.enabled { return }
    job: vcrGpuJob = {vcr = vcr, frame = frame, rows = rows, stride = stride, out = out}
    job.signal_std, _, job.base_db = vcrSignalLoss(vcr, frame)
    job.click_db = VcrClickBase(vcr, frame)
    job.track = VcrTrackFor(vcr, frame)
    if runner.run != nil && runner.parts > 1 {
        runner.run(runner.user, runner.parts, vcrGpuBand, &job)
    } else {
        vcrGpuBand(0, 1, &job)
    }
}

// What the rows of one frame share
@(private="file")
vcrGpuJob :: struct {
    vcr: Vcr,
    frame, rows, stride: int,
    out: []f32,
    signal_std, base_db, click_db: f32,
    track: VcrTrack,
}

@(private="file")
vcrGpuBand :: proc(part, parts: int, arg: rawptr) {
    job: ^vcrGpuJob = cast(^vcrGpuJob)arg
    vcr: Vcr = job.vcr
    frame, rows: int = job.frame, job.rows
    speed_loss: f32 = VCR_SPEED_LOSS[vcr.speed]
    base_noise: f32 = VCR_GENERATION_NOISE[clamp(vcr.generation, 0, 3)] + 0.036 * speed_loss
    color_killer: f32 = 1 - clamp((abs(vcr.tracking) * VCR_TRACKING_SPEED[int(vcr.speed)] - 0.8) * 5, 0, 1)
    already: f32 = vcrLossGrain(job.base_db)
    weak: f32 = clamp((job.base_db - 6) / 12, 0, 1)
    sticky: VcrSticky
    VcrStickyBegin(&sticky, vcr, frame, rows)
    for row in rows * part / parts ..< rows * (part + 1) / parts {
        o: []f32 = job.out[row * job.stride:][:VCR_GPU_ROW_FLOATS]
        effects: VcrRow = vcrRow(vcr, frame, row, rows)
        effects.shift += VcrFoldShift(&job.track, row, rows) + VcrStickyRow(&sticky, row)
        // the noise of `sigma * (r1 + r2 - 1)` has a standard deviation of 0.408 sigma
        flat: f32 = 0.408 * (base_noise + effects.noise)
        fine: f32 = 0.408 * 0.816 * VCR_LUMA_GRAIN
        o[0] = effects.shift
        o[1] = job.signal_std / 255
        o[10] = math.sqrt(flat * flat + fine * fine)
        o[2], o[3] = effects.luma_gain, effects.chroma_gain * color_killer
        row_db, worst_db: f32
        if VcrTrackDamaged(&job.track) {
            start: f64 = VcrAlong(row, rows)
            color: f32 = 1
            for k in 0 ..< 4 {
                db: f32 = VcrTrackLoss(&job.track, start + (f64(k) + 0.5) / 4 * VCR_LINE_LENGTH)
                row_db += min(db, 20) / 4
                worst_db = max(worst_db, db)
                if db < 1 { continue }
                full: f32 = vcrLossGrain(job.base_db + db) * (1 - clamp((db - 34) / 30, 0, 0.6))
                o[4 + k] = math.sqrt(max(full * full - already * already, 0)) / 255
                color -= clamp((db - 28) / 20, 0, 1) / 4
            }
            o[8] = color
        }
        o[9] = VcrClicks(job.click_db, row_db) / f32(rows)
        o[11] = 0.55 * weak * clamp((worst_db - 10) / 14, 0, 1)      // as `VcrDamageRow`
    }
}

// What the television does to every row of one frame (tv.odin), for a renderer that draws the picture itself. Four floats a row of the OUTPUT:
//   [0] shift to the right (share of the width)   [1] luma gain, below 0 on the blanking bar of a rolling picture   [2] turn of the colour (turns)
//   [3] how far the picture has rolled (share of the height): the row shows what is that much above it, wrapping
// The approximation shows black beside a shifted row, the simulation wraps it (`Tv.simulate`). `height` is the rows of the picture the shader draws.
TV_GPU_ROW_FLOATS :: 4

TvGpuRows :: proc(settings: ^Settings, frame, height, rows: int, out: []f32, stride: int = TV_GPU_ROW_FLOATS) {
    assert(rows > 0 && stride >= TV_GPU_ROW_FLOATS && len(out) >= (rows - 1) * stride + TV_GPU_ROW_FLOATS, "the table is too small for the rows")
    for row in 0 ..< rows {
        o: []f32 = out[row * stride:][:TV_GPU_ROW_FLOATS]
        o[0], o[1], o[2], o[3] = 0, 1, 0, 0
    }
    tv: Tv = settings.tv
    if !tv.enabled { return }
    // the shifts of tv.odin are in samples: a width to measure them in
    WIDTH :: 1024
    ctx: Context = ContextMake(settings, height, frame, {1, 1})
    event: TvEvent = tvTearEvent(&ctx, tv, rows, WIDTH)
    offset: int = tvRollOffset(&ctx, tv, rows)
    // the row of the picture before the roll that output row 0 shows: the loop of the simulation is run from the top of the picture, so the rows are written where the roll takes them
    sim: TvSim = tvSimParams(tv, rows)
    loop: TvLoop
    if tv.simulate { loop = tvSimStart(&ctx, tv, sim, 0, rows, WIDTH, event) }
    for row in 0 ..< rows {
        shift, gain, turns: f32
        if tv.simulate {
            shift, gain = loop.theta * WIDTH, 1
            if tv.hum > 0 { gain += tv.hum_level * tv.hum * tvHumWave(&ctx, tv, f32(row) / f32(rows)) }
            if loop.wild {
                rng: Rng = RngMix(RngForPass(&ctx, .TV_TEAR), u64(row) + 1000)
                turns = (RngFloat(&rng) - 0.5) * 2
            }
            tvSimStep(&ctx, tv, sim, &loop, row, rows, WIDTH, event)
        } else {
            shift, gain, turns = tvRowShift(&ctx, tv, row, rows, WIDTH, event)
        }
        o: []f32 = out[(row + offset) % rows * stride:][:TV_GPU_ROW_FLOATS]
        o[0], o[1], o[2], o[3] = shift / WIDTH, max(gain, 0), turns, f32(offset) / f32(rows)
    }
    if offset == 0 { return }
    bar: int = max(int(tv.bar * f32(rows) + 0.5), 1)
    for k in 0 ..< bar { out[(offset + k - bar / 2 + rows) % rows * stride + 1] = -1 }
}

// The block codec for a shader (compression.odin). A header of COMP_GPU_HEADER floats:
//   [0] codec (0 DCT, 1 block colours)   [1] block n   [2] [3] pixels to a colour sample, across and down   [4] codings (1 + generations)   [5] 1: the colour is interpolated back
//   [6] threshold and [7] strength of the deblocking   [8] concealment of lost blocks   [9] lost blocks across (0: nothing is lost)   [10] side of a lost block in pixels
//   [11] error limit of the block colours   [12 .. 14] the green of a lost block (YIQ)   [16 + 2k, 17 + 2k] where the grid of coding k starts (pixels)
//   [58] [59] width and height of the picture the data is for
//   [64] the frames between keyframes, when errors are carried from frame to frame (0: every frame is coded alone; negative while the decoder is held: every picture is a thrown away keyframe)   [65] the frames since the last keyframe the decoder received
//   [66] where the added motion starts (0: none): the vector of every block of 16 x 16, row by row
//   [67] the bits the buffer of the bitrate limit holds (0: every frame gets its share); with it [65] is set too, and `comp.buffer_frames` says how many frames it is worth
//   [60] strictness of the fixed bitrate (0 off)   [61] the bits a frame may take (0: no limit)   [62] the coarsest the limit may go   [63] the table scale of the quality
// With [60] or [61] set the renderer measures the picture, finds how much coarser (or finer) the steps get and rounds them itself: they are sent unrounded.
// then the basis of the transform (t[u][x] at u * n + x), the quantiser steps of the luma and of the colour (v * n + u), and one number for every block that can be lost, row by row:
// 0 it arrived, else 1 + the first row of the run of lost blocks above it (for the stretched concealment).
// The renderer keeps the decoder's error (mosh.odin) and the debt of the buffer (rate.odin) between frames: a step a frame instead of the walk from the keyframe.
COMP_GPU_HEADER :: 68
COMP_GPU_BACK :: 1024                   // how far [65] counts
COMP_GPU_PASSES :: 21

// Numbers of one change of a bit error: kind, first pixel (x, y), amount, plane, the wrong coefficient (u, v), shift. A coefficient's amount has the gain of its block size in it.
COMP_GPU_ERROR_FLOATS :: 8

// The numbers `CompGpuData` writes for a frame of this size
CompGpuFloats :: proc(comp: Compression, frame, width, height: int, interval: int = 0) -> int {
    cols, rows := compGpuLostSize(comp, width, height)
    total: int = COMP_GPU_HEADER + 3 * comp.block * comp.block + cols * rows + compGpuVectorFloats(comp, interval, width, height)
    if comp.bit_errors > 0 {
        count: CompGpuErrors = {comp = comp, height = height}
        compErrorsEach(comp, frame, width, height, &count, compGpuError)
        total += compGpuErrorRows(comp, height) + 1
        for n in count.used[:compGpuErrorRows(comp, height)] { total += n * COMP_GPU_ERROR_FLOATS }
    }
    return total
}

@(private="file")
compGpuVectorFloats :: proc(comp: Compression, interval, width, height: int) -> int {
    if !moshWanted(comp, interval) || comp.motion == .NONE || comp.motion_speed == 0 { return 0 }
    return 2 * ((width + MOSH_BLOCK - 1) / MOSH_BLOCK) * ((height + MOSH_BLOCK - 1) / MOSH_BLOCK)
}

@(private="file")
compGpuErrorRows :: proc(comp: Compression, height: int) -> int {
    size: int = errorBlock(comp)
    return min((height + size - 1) / size, COMP_MB_COLS_MAX)
}

@(private="file")
CompGpuErrors :: struct {
    comp: Compression,
    height: int,
    used: [COMP_MB_COLS_MAX]int,            // changes of every row of macroblocks
    at: [COMP_MB_COLS_MAX]int,              // where the next one of the row goes, when they are written
    out: []f32,
}

// One error into the lists of the rows of macroblocks it changes (only counted while there is nowhere to write)
@(private="file")
compGpuError :: proc(user: rawptr, error: CompError) {
    errors: ^CompGpuErrors = cast(^CompGpuErrors)user
    rows: int = compGpuErrorRows(errors.comp, errors.height)
    last: int = rows if error.kind == .LEVEL && error.to_end else min(error.my + 1, rows)
    for row in error.my ..< last {
        errors.used[row] += 1
        if errors.out == nil { continue }
        o: []f32 = errors.out[errors.at[row]:][:COMP_GPU_ERROR_FLOATS]
        errors.at[row] += COMP_GPU_ERROR_FLOATS
        gain: f32 = f32(errors.comp.block) / 8 if error.kind == .COEFFICIENT else 1
        o[0], o[1], o[2], o[3] = f32(int(error.kind)), f32(error.x if row == error.my || error.kind != .LEVEL else 0), f32(error.y), error.amount * gain
        o[4], o[5], o[6], o[7] = f32(error.plane), f32(error.u), f32(error.v), f32(error.shift)
    }
}

@(private="file")
compGpuLostSize :: proc(comp: Compression, width, height: int) -> (cols, rows: int) {
    size: int = errorBlock(comp)
    cols, rows = (width + size - 1) / size, (height + size - 1) / size
    if comp.loss <= 0 || cols > COMP_MB_COLS_MAX { return 0, 0 }
    return
}

CompGpuData :: proc(comp: Compression, frame, width, height: int, out: []f32, interval: int = 0) {
    assert(width > 0 && height > 0 && len(out) >= CompGpuFloats(comp, frame, width, height, interval), "the data does not fit")
    n: int = comp.block
    cw, ch: int = compCell(comp.chroma)
    for &v in out[:COMP_GPU_HEADER] { v = 0 }
    out[0] = 1 if comp.codec == .BLOCK_COLORS else 0
    out[1], out[2], out[3] = f32(n), f32(cw), f32(ch)
    passes: int = clamp(comp.generations + 1, 1, COMP_GPU_PASSES)
    out[4] = f32(passes)
    out[5] = 1 if comp.chroma != .FULL && comp.smooth else 0
    out[6], out[7] = compDeblockThreshold(comp), comp.deblocking
    out[8] = f32(int(comp.concealment))
    cols, rows := compGpuLostSize(comp, width, height)
    out[9], out[10] = f32(cols), f32(errorBlock(comp))
    out[11] = video1Limit(comp)
    out[12], out[13], out[14] = RgbToYiq(0, 0.53, 0)
    out[58], out[59] = f32(width), f32(height)
    // the block colours count no bits: only the fixed bitrate works on them
    out[60] = comp.strictness
    out[61] = f32(compBitsPerPixel(comp.bitrate) * f64(width * height)) if comp.codec != .BLOCK_COLORS else 0
    out[62] = compCoarsest(comp)
    out[63] = compTableScale(comp.quality)
    vector_floats: int = compGpuVectorFloats(comp, interval, width, height)
    if moshWanted(comp, interval) { out[64] = f32(interval if interval > 0 else COMP_GPU_BACK * 1024) }
    holding: bool = comp.hold && frame >= comp.hold_from && (comp.hold_until <= 0 || frame < comp.hold_until)
    if holding && out[64] != 0 { out[64] = -out[64] }                    // a hold: every picture is a thrown away keyframe
    if interval > 0 { out[67] = comp.buffer_frames * out[61] }
    if out[64] != 0 || out[67] > 0 {
        since: int = frame
        if interval > 0 {
            since = frame % interval
            for index := frame / interval; index > 0 && since < COMP_GPU_BACK && MoshDropsKey(index, comp.datamosh); index -= 1 { since += interval }
        }
        if holding { since = frame - comp.hold_from }
        else if comp.hold && comp.hold_until > 0 && frame >= comp.hold_until { since = min(since, frame - comp.hold_until) }
        out[65] = f32(min(since, COMP_GPU_BACK))
    }
    rate_controlled: bool = out[60] > 0 || out[61] > 0
    for pass in 0 ..< passes {
        ox, oy: int = compOffset(comp, pass)
        out[16 + 2 * pass], out[17 + 2 * pass] = f32(ox), f32(oy)
    }
    table: DctTable = dctTable(n)
    basis: []f32 = out[COMP_GPU_HEADER:][:n * n]
    luma: []f32 = out[COMP_GPU_HEADER + n * n:][:n * n]
    chroma: []f32 = out[COMP_GPU_HEADER + 2 * n * n:][:n * n]
    for v in 0 ..< n {
        for u in 0 ..< n {
            basis[v * n + u] = table.t[v][u]
            if rate_controlled { luma[v * n + u], chroma[v * n + u] = compRawSteps(comp, u, v) } else { luma[v * n + u], chroma[v * n + u] = compSteps(comp, u, v) }
        }
    }
    lost_map: []f32 = out[COMP_GPU_HEADER + 3 * n * n:][:cols * rows]
    if vector_floats > 0 {
        start: int = COMP_GPU_HEADER + 3 * n * n + cols * rows
        out[66] = f32(start)
        across: int = (width + MOSH_BLOCK - 1) / MOSH_BLOCK
        for &v, k in out[start:][:vector_floats / 2 * 2] {
            if k % 2 != 0 { continue }
            block: int = k / 2
            dx, dy: int = MoshAdded(comp.motion, comp.motion_speed, frame, block % across * MOSH_BLOCK, block / across * MOSH_BLOCK, width, height)
            v = f32(dx)
            out[start + k + 1] = f32(dy)
        }
    }
    // [15] where the bit errors start (0: none): for every row of macroblocks the number of the changes before it (one more number for the end), then the changes
    if comp.bit_errors > 0 {
        start: int = COMP_GPU_HEADER + 3 * n * n + cols * rows + vector_floats
        errors: CompGpuErrors = {comp = comp, height = height}
        compErrorsEach(comp, frame, width, height, &errors, compGpuError)
        count: int = compGpuErrorRows(comp, height)
        first: []f32 = out[start:][:count + 1]
        base: int = start + count + 1
        total: int
        for row in 0 ..< count {
            first[row] = f32(total)
            errors.at[row] = base + total * COMP_GPU_ERROR_FLOATS
            total += errors.used[row]
        }
        first[count] = f32(total)
        errors.out = out
        errors.used = {}
        compErrorsEach(comp, frame, width, height, &errors, compGpuError)
        out[15] = f32(start)
    }
    lost: [COMP_MB_COLS_MAX]bool
    top: [COMP_MB_COLS_MAX]i32
    for my in 0 ..< rows {
        line: []f32 = lost_map[my * cols:][:cols]
        for &v in line { v = 0 }
        if comp.key_frame || !compLostRow(comp, frame, cols, rows, my, lost[:]) { continue }
        if comp.concealment == .STRETCHED { stretchTops(comp, frame, cols, rows, my, lost[:], top[:]) }
        for &v, x in line {
            if lost[x] { v = 1 + (f32(top[x]) if comp.concealment == .STRETCHED else f32(my)) }
        }
    }
}

// The capture of a frame for a renderer that draws it itself: the small picture the camera and the codec work on (capture.odin) and the numbers of the camera (camera.odin). CAPTURE_GPU_FLOATS:
//   [0] [1] width and height of the small picture   [2] 1: the camera is on   [3] [4] aliasing: share and detail boost of the point samples   [5] one chip sensor   [6] one field only
//   [7] the source frame the camera holds (a camera slower than the source takes a new one less often)   [8] noise  [9] low light  [10] noise reduction  [11] smear  [12] CCD response
//   [13] white balance  [14] tint  [15] saturation  [16] sharpening  [17] width of its halo in pixels  [18] the frame (moves the grain)   [19] 1: the camera is slower than the source (the renderer keeps its picture while [7] stays)
//   [20] the sensor (0 three chips, 1 mosaic, 2 camcorder)   [21] the fields of an interlaced camera (CameraFields)
CAPTURE_GPU_FLOATS :: 24

// False when neither camera nor codec is on. `source_rate` is the frames a second of what is filmed.
CaptureGpuData :: proc(settings: ^Settings, width, height, frame: int, source_rate: f32, out: []f32) -> bool {
    assert(len(out) >= CAPTURE_GPU_FLOATS)
    camera: Camera = settings.camera
    if !(camera.enabled || settings.compression.enabled) { return false }
    spec: CaptureSpec = CaptureSpecMake(settings, width, height)
    for &v in out[:CAPTURE_GPU_FLOATS] { v = 0 }
    out[0], out[1] = f32(spec.width), f32(spec.height)
    out[2] = 1 if camera.enabled else 0
    if spec.wanted {
        if spec.aliasing > 0 { out[3], out[4] = aliasShare(spec.aliasing) }
        out[5] = 1 if spec.one_chip else 0
        out[6] = 1 if spec.one_field else 0
    }
    out[7] = f32(FrameHoldTime(f64(frame), f64(camera.frame_rate) if camera.enabled else 0, f64(source_rate)))
    if camera.enabled && camera.frame_rate > 0 && camera.frame_rate < source_rate { out[19] = 1 }
    ctx: Context = ContextMake(settings, height, frame, {1, 1})
    if spec.wanted { ctx.horizontal_scale = 1 }       // the widths of the camera are in pixels of the capture picture (EffectRunCaptured)
    out[8], out[9], out[10], out[11], out[12] = camera.noise, camera.low_light, camera.reduction, camera.smear, camera.response
    out[13], out[14], out[15], out[16] = camera.white_balance, camera.tint, camera.saturation, camera.sharpen
    out[17], out[18] = cameraHalo(&ctx, camera), f32(frame)
    if camera.enabled { out[20], out[21] = f32(camera.sensor), f32(camera.fields) }
    return true
}

@(test)
test_the_capture_data_has_the_small_picture_and_holds_the_frames_of_a_slow_camera :: proc(t: ^testing.T) {
    settings: Settings = SettingsDefault()
    data: [CAPTURE_GPU_FLOATS]f32
    testing.expect(t, !CaptureGpuData(&settings, 1920, 1080, 7, 30, data[:]), "neither camera nor codec")
    settings.camera.enabled, settings.camera.frame_rate = true, 10
    settings.resolution.enabled, settings.resolution.width, settings.resolution.aliasing = true, 320, 1
    testing.expect(t, CaptureGpuData(&settings, 1920, 1080, 7, 30, data[:]))
    testing.expect(t, data[0] == 320 && data[1] == 180 && data[2] == 1 && data[3] == 1 && data[4] == 1.5)
    testing.expect(t, data[7] == 6 && data[19] == 1)        // ten pictures a second of thirty: frame 7 shows the one taken at 6
}

@(test)
test_the_tv_table_moves_the_rows_the_way_the_tv_pass_does :: proc(t: ^testing.T) {
    width, rows :: 64, 96
    for simulate in ([2]bool{false, true}) {
        settings: Settings = SettingsDefault()
        settings.tv.enabled, settings.tv.simulate = true, simulate
        settings.tv.roll, settings.tv.slide, settings.tv.bend, settings.tv.hum = 0.8, 0.3, 0.5, 0.4
        frame :: 7
        storage: [4 * width * rows]f32
        picture: Rows = {width = width, count = rows, y = storage[0:width * rows], i = storage[width * rows:2 * width * rows], q = storage[2 * width * rows:3 * width * rows], scratch = storage[3 * width * rows:]}
        // a ramp down the picture: after the roll a row says where it came from
        for row in 0 ..< rows { for x in 0 ..< width { picture.y[row * width + x] = 0.2 + 0.6 * f32(row) / rows } }
        ctx: Context = ContextMake(&settings, rows, frame, {1, 1})
        passTvShift(&ctx, &picture, settings.tv, rows)
        passTvRoll(&ctx, &picture, settings.tv)
        table: [rows * TV_GPU_ROW_FLOATS]f32
        TvGpuRows(&settings, frame, rows, rows, table[:])
        testing.expect(t, table[3] > 0, "the picture rolls")
        bars: int
        for row in 0 ..< rows {
            o: []f32 = table[row * TV_GPU_ROW_FLOATS:][:TV_GPU_ROW_FLOATS]
            got: f32 = picture.y[row * width + width / 2]
            if o[1] < 0 {
                bars += 1
                testing.expect_value(t, got, f32(0))
                continue
            }
            from: int = (row + rows - int(o[3] * rows + 0.5)) % rows
            wanted: f32 = (0.2 + 0.6 * f32(from) / rows) * o[1]
            testing.expectf(t, abs(got - wanted) < 1e-4, "row %d (%v): %v, the table says %v", row, simulate, got, wanted)
        }
        testing.expectf(t, bars >= 5, "the blanking bar: %d rows", bars)
    }
}

@(test)
test_the_codec_data_marks_the_blocks_the_loss_pass_loses :: proc(t: ^testing.T) {
    width, height :: 160, 128
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.block, comp.chroma, comp.loss, comp.concealment = true, 8, .FULL, 0.6, .GRAY
    storage: []f32 = make([]f32, 4 * width * height, context.temp_allocator)
    picture: Rows = {width = width, count = height, y = storage[0:width * height], i = storage[width * height:2 * width * height], q = storage[2 * width * height:3 * width * height], scratch = storage[3 * width * height:]}
    data: [COMP_GPU_HEADER + 3 * 64 + 10 * 8]f32
    testing.expect_value(t, CompGpuFloats(comp, 3, width, height), len(data))
    ctx: Context = {frame = 3, capture = 3}
    for &v in picture.y { v = 0.9 }
    passCompLoss(&ctx, picture, &picture, comp, 0)
    CompGpuData(comp, 3, width, height, data[:])
    lost: int
    for my in 0 ..< 8 {
        for mx in 0 ..< 10 {
            marked: bool = data[COMP_GPU_HEADER + 3 * 64 + my * 10 + mx] > 0
            gray: bool = picture.scratch[my * 16 * width + mx * 16] != 0.9
            testing.expectf(t, marked == gray, "block %d %d", mx, my)
            if marked { lost += 1 }
        }
    }
    testing.expect(t, lost > 0)
    testing.expect_value(t, data[1], f32(8))
    testing.expect_value(t, data[COMP_GPU_HEADER + 64], max(1, math.round(16 * compTableScale(comp.quality))))
}

@(test)
test_the_codec_data_lists_the_bit_errors_of_every_row_of_macroblocks :: proc(t: ^testing.T) {
    width, height :: 160, 128
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.block, comp.chroma, comp.bit_errors = true, 8, .FULL, 1
    rows :: 8
    for frame in 0 ..< 200 {
        data: []f32 = make([]f32, CompGpuFloats(comp, frame, width, height), context.temp_allocator)
        CompGpuData(comp, frame, width, height, data)
        start: int = int(data[15])
        testing.expect_value(t, start, COMP_GPU_HEADER + 3 * 64)
        total: int = int(data[start + rows])
        testing.expect_value(t, len(data), start + rows + 1 + total * COMP_GPU_ERROR_FLOATS)
        for row in 0 ..< rows {
            for i in int(data[start + row]) ..< int(data[start + row + 1]) {
                o: []f32 = data[start + rows + 1 + i * COMP_GPU_ERROR_FLOATS:][:COMP_GPU_ERROR_FLOATS]
                kind: CompErrorKind = CompErrorKind(int(o[0]))
                testing.expect(t, kind >= .COEFFICIENT && kind <= .SHIFT && o[1] >= 0 && o[1] < width)
                // a wrong coefficient and a moved row stay in their row of macroblocks, a level error may come from above
                if kind != .LEVEL { testing.expectf(t, int(o[2]) / 16 == row, "%v at line %v in row %v", kind, o[2], row) }
                if kind == .LEVEL { testing.expect(t, int(o[2]) / 16 <= row && (o[1] == 0 || int(o[2]) / 16 == row)) }
            }
        }
    }
}

@(test)
test_the_codec_data_says_what_is_carried_between_keyframes :: proc(t: ^testing.T) {
    width, height :: 160, 128
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.block, comp.loss = true, 8, 0
    comp.datamosh, comp.motion, comp.motion_speed = 1, .ZOOM, 0.6
    data: []f32 = make([]f32, CompGpuFloats(comp, 95, width, height, 30), context.temp_allocator)
    CompGpuData(comp, 95, width, height, data, 30)
    testing.expect(t, data[64] == 30 && data[65] == 95, "every keyframe after the first is thrown away")
    start: int = int(data[66])
    testing.expect_value(t, len(data), start + 2 * 10 * 8)
    dx, dy: int = MoshAdded(comp.motion, comp.motion_speed, 95, 9 * MOSH_BLOCK, 7 * MOSH_BLOCK, width, height)
    testing.expect(t, data[len(data) - 2] == f32(dx) && data[len(data) - 1] == f32(dy), "the added vector of the last block")
    comp.datamosh, comp.motion = 0, .NONE
    comp.loss, comp.concealment = 0.5, .LAST_PICTURE
    still: []f32 = make([]f32, CompGpuFloats(comp, 95, width, height, 30), context.temp_allocator)
    CompGpuData(comp, 95, width, height, still, 30)
    testing.expect(t, still[64] == 30 && still[65] == 5 && still[66] == 0, "lost blocks are carried from the last keyframe")
    CompGpuData(comp, 95, width, height, still)
    testing.expect(t, still[64] == 0, "without keyframes every frame is coded alone")
    comp.loss, comp.bitrate, comp.buffer_frames = 0, 0.5, 15
    CompGpuData(comp, 95, width, height, still, 30)
    testing.expect(t, still[64] == 0 && still[65] == 5 && still[67] == 15 * still[61], "the buffer alone needs the keyframes too")
    comp.loss, comp.bitrate, comp.buffer_frames = 0, 0, 0
    comp.hold, comp.hold_from, comp.hold_until = true, 90, 0
    CompGpuData(comp, 95, width, height, still)
    testing.expect(t, still[64] < 0 && still[65] == 5, "a hold needs no keyframes: every frame since its first is thrown away")
    comp.hold_until = 97
    CompGpuData(comp, 99, width, height, still)
    testing.expect(t, still[64] > 0 && still[65] == 2, "a whole picture ended the hold")
    comp.loss, comp.bitrate, comp.key_frame = 0.5, 0, true
    CompGpuData(comp, 90, width, height, still, 30)
    for v in still[COMP_GPU_HEADER + 3 * 64:] { testing.expect_value(t, v, 0) }
}

@(test)
test_the_codec_data_says_what_the_rate_control_may_spend :: proc(t: ^testing.T) {
    width, height :: 160, 128
    comp: Compression = SettingsDefault().compression
    comp.enabled, comp.quality, comp.block, comp.loss = true, 0.5, 8, 0
    data: [COMP_GPU_HEADER + 3 * 64]f32
    CompGpuData(comp, 0, width, height, data[:])
    testing.expect(t, data[60] == 0 && data[61] == 0, "no rate control")
    rounded: f32 = data[COMP_GPU_HEADER + 64]
    comp.bitrate = 0.5
    CompGpuData(comp, 0, width, height, data[:])
    testing.expect_value(t, data[61], f32(compBitsPerPixel(0.5) * f64(width * height)))
    testing.expect_value(t, max(1, math.round(data[COMP_GPU_HEADER + 64])), rounded)
    testing.expect(t, data[COMP_GPU_HEADER + 64] != rounded, "unrounded")
    comp.codec, comp.strictness = .BLOCK_COLORS, 0.4
    CompGpuData(comp, 0, width, height, data[:])
    testing.expect(t, data[60] == 0.4 && data[61] == 0, "the block colours count no bits")
}

@(test)
test_the_row_table_leaves_a_deck_that_is_off_alone_and_marks_a_damaged_tape :: proc(t: ^testing.T) {
    rows :: 240
    table: [rows * VCR_GPU_ROW_FLOATS]f32
    VcrGpuRows({}, 3, rows, table[:])
    testing.expect(t, table[0] == 0 && table[1] == 0 && table[2] == 1 && table[3] == 1, "off")
    vcr: Vcr = {enabled = true, seed = 3, creases = 0.6, wear = 0.4, head_switch = 8}
    damaged, shifted: int
    for frame in 0 ..< 30 {
        VcrGpuRows(vcr, frame, rows, table[:])
        for row in 0 ..< rows {
            o: []f32 = table[row * VCR_GPU_ROW_FLOATS:][:VCR_GPU_ROW_FLOATS]
            testing.expect(t, o[1] > 0 && o[10] > 0, "a worn tape has grain on every row")
            if o[4] + o[5] + o[6] + o[7] > 0 { damaged += 1 }
            if abs(o[0]) > 0.01 { shifted += 1 }
        }
    }
    testing.expectf(t, damaged > 0 && damaged < 30 * rows / 2, "creases on some rows: %d", damaged)
    testing.expectf(t, shifted > 0, "the head switch moves the bottom: %d", shifted)
    // any number of threads, the same table
    pool: Pool
    PoolInit(&pool, 5)
    defer PoolDestroy(&pool)
    shared: [rows * VCR_GPU_ROW_FLOATS]f32
    vcr.sticky, vcr.mold = 0.8, 0.2
    for frame in 0 ..< 8 {
        VcrGpuRows(vcr, frame, rows, table[:])
        VcrGpuRows(vcr, frame, rows, shared[:], PoolRunner(&pool))
        testing.expectf(t, table == shared, "frame %d differs", frame)
    }
}
