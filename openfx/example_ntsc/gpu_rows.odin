// What the VCR deck and tape do to every row of one frame, as plain numbers: for a renderer that draws the picture itself (a shader) and wants the damage on the same rows, moving the same way, as
// the CPU pass puts it. The arithmetic is that of `passVcrRows` (vcr.odin), without drawing anything: 480 rows of a damaged tape cost up to a millisecond or so on one thread.
package ntsc

import "core:math"
import "core:testing"

// Floats a row, three texels of four:
//   [0] shift to the right (share of the width)   [1] grain of the whole row (standard deviation, 1 is white)   [2] luma gain      [3] colour gain
//   [4 .. 7] extra grain of the damage in each quarter of the row (standard deviation)
//   [8] share of the colour the damage leaves     [9] black and white dashes expected on this row               [10] 0                      [11] strength of the broad blobs (a damaged stretch of a weak signal)
VCR_GPU_ROW_FLOATS :: 12

// `out` holds `rows * VCR_GPU_ROW_FLOATS` numbers. With the deck switched off every row is left alone.
// A row does not depend on another: a `runner` shares them over threads, with the same table for any number of them.
VcrGpuRows :: proc(vcr: Vcr, frame, rows: int, out: []f32, runner: Runner = {}) {
    assert(rows > 0 && len(out) >= rows * VCR_GPU_ROW_FLOATS, "the table is too small for the rows")
    for row in 0 ..< rows {
        o: []f32 = out[row * VCR_GPU_ROW_FLOATS:][:VCR_GPU_ROW_FLOATS]
        for &value in o { value = 0 }
        o[2], o[3], o[8] = 1, 1, 1
    }
    if !vcr.enabled { return }
    job: vcrGpuJob = {vcr = vcr, frame = frame, rows = rows, out = out}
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
    frame, rows: int,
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
    for row in rows * part / parts ..< rows * (part + 1) / parts {
        o: []f32 = job.out[row * VCR_GPU_ROW_FLOATS:][:VCR_GPU_ROW_FLOATS]
        effects: VcrRow = vcrRow(vcr, frame, row, rows)
        effects.shift += VcrFoldShift(&job.track, row, rows) + VcrStickyShift(vcr, frame, row, rows)
        // the noise of `sigma * (r1 + r2 - 1)` has a standard deviation of 0.408 sigma
        flat: f32 = 0.408 * (base_noise + effects.noise)
        ripple: f32 = job.signal_std / 255
        o[0] = effects.shift
        o[1] = math.sqrt(flat * flat + ripple * ripple)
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
            testing.expect(t, o[1] > 0, "a worn tape has grain on every row")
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
