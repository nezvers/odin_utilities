package ntsc

// The television's sync circuits failing, as row warps of the finished picture: the vertical hold (the picture rolls, a black blanking bar crosses it), the horizontal hold (the picture
// slides sideways, and past the lock range tears into diagonal bands with wild colour), flagging (the top of the picture leans sideways, as the AFC chases the jump of a head switch), mains hum
// (bars of light and dark drift up the picture and bend it) and tearing (bands that jump sideways for a frame). The knobs are those of the Glitch stage of NTSCRT, a Mac and Windows app that
// simulates the circuits themselves. They act on the planes after the whole chain, as a television would on what the signal made of the picture.
//
// Two models draw the same knobs, chosen by `Tv.simulate` (the default is the approximation):
//   - the approximation draws every warp directly as a shift of rows: a constant shift, a lean that dies out with a set length, a sine of hum. Every number of it is a control (`approx` and the
//     shared constants), so a look can be tuned without the circuits behind it.
//   - the simulation runs the two circuits of a set. The vertical oscillator is pulled to the sync pulses with a lock range (Adler's beat: past the range it slips by sqrt(detune^2 - lock^2)
//     fields a field, so the roll speed follows from the knob and the lock range, and the picture holds inside of it). The horizontal oscillator is a line by line loop: a detector that sees the
//     difference of the sync edge and the oscillator, a proportional and an integral term (the AFC, whose speed is a control), a free running offset from the knob. Inside its lock range the
//     picture slides as far as the loop strains and no further; past it the loop slips cycles, the rows start later and later and the picture tears into slanted bands, and the colour has lost its
//     burst (that is what `wild` marks). A head switch jump at the end of the last field and the hum are disturbances of the detector, so flagging is the loop settling: a slow AFC leans further and
//     for longer, as on a real set. The state of a field is computed from its own start (a run of rows before the first is the warm up), so a field does not depend on the one before and every
//     frame renders alone, in bands, on any number of threads.
//
// The roll moves whole rows (it reads other rows: it runs on the calling thread); the sideways shifts depend on the row alone or on the loop run up to it (they run in bands).

import "core:math"
import "core:testing"

Tv :: struct {
    enabled: bool,
    simulate: bool,      // the circuits instead of the approximation
    roll: f32,           // -1 .. 1: the vertical oscillator's speed; near 0 the sync pulses hold it, past the lock range the picture rolls (the sign is the direction)
    slide: f32,          // -1 .. 1: the horizontal oscillator's speed; slides the picture, past the lock range it tears into diagonal bands
    bend: f32,           // 0 .. 1: flagging, the top of the picture leans
    hum: f32,            // 0 .. 1: bars that drift up the picture
    tear: f32,           // 0 .. 1: how often a band of rows jumps sideways
    afc: f32,            // 0 .. 1: how quickly the horizontal loop follows (simulation)

    // both models
    bar: f32,            // the blanking bar of a rolling picture, a share of the height
    hum_bars: int,       // bars on the picture
    hum_drift: f32,      // bars a frame
    hum_level: f32,      // the brightness swing at the top of the knob

    approx: struct {
        roll_lock: f32,      // the knob where the picture starts to roll
        roll_most: f32,      // the picture's heights a frame at the top of the knob
        slide_lock: f32,     // the knob where the lock breaks
        slide_most: f32,     // the picture's widths the lock range slides it at its end
        slide_slant: f32,    // the picture's widths the slant adds down the picture at the top of the knob
        bend_most: f32,      // the picture's widths the top row leans at the top of the knob
        bend_reach: f32,     // the share of the height the lean dies out over
        hum_bend: f32,       // the picture's widths the bars bend it by
    },
    sim: struct {
        v_lock: f32,         // the lock range of the vertical oscillator (fractions of a field)
        v_built_in: f32,     // how far a set with the knob in the middle runs off
        v_most: f32,         // the detune at the end of the knob
        h_knee: f32,         // the knob where the free running offset of the horizontal oscillator outgrows what the integral term can take away
        h_most: f32,         // the offset added from the knee to the end of the knob (widths a row)
        kp: f32,             // the proportional gain of the loop with the AFC at 0 (it is 10 times that at 1)
        ki_ratio: f32,       // proportional gain over the square root of the integral gain: a larger ratio settles slower
        h_hum: f32,          // the picture's widths the detector is pulled by the hum
        h_jump: f32,         // the picture's widths a head switch jumps the timing
        head_rows: int,      // rows at the end of a field the jump lasts
    },
}

TV_VERTICAL_CURVE :: 1.37       // how the vertical knob grows the detune (NTSCRT's)
TV_SIM_WARMUP :: 64             // rows run before the first one of the horizontal loop: it settles in a few times 1 / kp rows

// How far the picture has rolled (rows, 0 .. count) at this frame
tvRollOffset :: proc(ctx: ^Context, tv: Tv, count: int) -> int {
    if count < 2 { return 0 }
    heights: f32
    if tv.simulate {
        // the vertical oscillator against the sync pulses: locked while the detune is inside of the lock range, else it slips by the beat
        detune: f32 = tv.sim.v_built_in + math.sign(tv.roll) * tv.sim.v_most * math.pow(abs(tv.roll), TV_VERTICAL_CURVE)
        if abs(detune) <= tv.sim.v_lock { return 0 }
        heights = math.sign(detune) * math.sqrt(detune * detune - tv.sim.v_lock * tv.sim.v_lock) * f32(ctx.frame)
    } else {
        speed: f32 = (abs(tv.roll) - tv.approx.roll_lock) / (1 - tv.approx.roll_lock)
        if speed <= 0 { return 0 }
        heights = math.sign(tv.roll) * speed * tv.approx.roll_most * f32(ctx.frame)
    }
    wrapped: f32 = heights - math.floor(heights)
    return min(int(wrapped * f32(count)), count - 1)
}

// The picture rolled: rows move down by `offset` (wrapping), and a black bar covers the seam, where the blanking interval of the field passes
passTvRoll :: proc(ctx: ^Context, rows: ^Rows, tv: Tv) {
    count, width: int = rows.count, rows.width
    offset: int = tvRollOffset(ctx, tv, count)
    if offset == 0 { return }
    planes: [3][]f32 = {rows.y, rows.i, rows.q}
    for plane in planes {
        copy(rows.scratch, plane)
        for row in 0 ..< count {
            from: int = (row + count - offset) % count
            copy(plane[row * width:(row + 1) * width], rows.scratch[from * width:(from + 1) * width])
        }
    }
    bar: int = max(int(tv.bar * f32(count) + 0.5), 1)
    for k in 0 ..< bar {
        row: int = (offset + k - bar / 2 + count) % count
        for x in row * width ..< (row + 1) * width { rows.y[x], rows.i[x], rows.q[x] = 0, 0, 0 }
    }
}

// The band of rows that tears at this frame: it jumps sideways by `shift` samples
TvEvent :: struct {
    first, last: int,
    shift: f32,
}

tvTearEvent :: proc(ctx: ^Context, tv: Tv, count, width: int) -> (event: TvEvent) {
    if tv.tear <= 0 { return }
    rng: Rng = RngForPass(ctx, .TV_TEAR)
    chance, start, height, size: f32 = RngFloat(&rng), RngFloat(&rng), RngFloat(&rng), RngFloat(&rng)
    if chance >= tv.tear * 0.6 { return }                         // most frames are whole
    event.first = int(start * f32(count))
    event.last = min(event.first + max(int((0.02 + 0.1 * height) * f32(count)), 1), count)
    event.shift = (size - 0.5) * 2 * (0.03 + 0.3 * tv.tear) * f32(width)
    return
}

// The hum at a place of the picture (-1 .. 1): `at` is the row over the height, the bars drift with the frame
tvHumWave :: proc(ctx: ^Context, tv: Tv, at: f32) -> f32 {
    return math.sin(2 * math.PI * (f32(tv.hum_bars) * at + tv.hum_drift * f32(ctx.frame)))
}

// The approximation: one row's sideways shift (samples), brightness gain and colour turn
tvRowShift :: proc(ctx: ^Context, tv: Tv, row, count, width: int, event: TvEvent) -> (shift: f32, gain: f32, turns: f32) {
    gain = 1
    at: f32 = f32(row) / f32(count)
    if tv.slide != 0 {
        magnitude: f32 = abs(tv.slide)
        if magnitude <= tv.approx.slide_lock {
            shift += tv.slide / tv.approx.slide_lock * tv.approx.slide_most * f32(width)
        } else {
            // the lock is broken: every row starts a little later than the one before, the bands slant, and the colour has lost its burst
            gone: f32 = (magnitude - tv.approx.slide_lock) / (1 - tv.approx.slide_lock)
            shift += math.sign(tv.slide) * (tv.approx.slide_most + gone * tv.approx.slide_slant * at) * f32(width)
            rng: Rng = RngMix(RngForPass(ctx, .TV_TEAR), u64(row) + 1000)
            turns = (RngFloat(&rng) - 0.5) * 2 * gone
        }
    }
    if tv.bend > 0 { shift += tv.bend * tv.approx.bend_most * f32(width) * math.exp(-at / tv.approx.bend_reach) }
    if tv.hum > 0 {
        wave: f32 = tvHumWave(ctx, tv, at)
        gain += tv.hum_level * tv.hum * wave
        shift += tv.approx.hum_bend * tv.hum * f32(width) * wave
    }
    if row >= event.first && row < event.last { shift += event.shift }
    return
}

// The horizontal loop of the simulation: `theta` is how late the oscillator starts a row, in widths; `wild` when the detector lost the sync (the colour burst with it)
TvLoop :: struct {
    theta, integ: f32,
    wild: bool,
}

TvSim :: struct {
    drift: f32,         // the free running offset a row, in widths
    kp, ki, limit: f32,
}

tvSimParams :: proc(tv: Tv, total: int) -> (p: TvSim) {
    // the loop is tuned for a field of 240 rows: a picture with more rows has more steps for the same swing, so the gains a row are smaller
    scale: f32 = max(f32(total) / 240, 0.05)
    kp_n: f32 = tv.sim.kp * math.pow(f32(10), clamp(tv.afc, 0, 1))
    edge: f32 = tv.sim.kp * math.sqrt(f32(10)) / (2 * math.PI)               // the pull the loop has at an AFC of 0.5 (its lock range)
    knob: f32 = abs(tv.slide)
    free: f32
    if knob <= tv.sim.h_knee {
        free = edge * (knob / tv.sim.h_knee) * (knob / tv.sim.h_knee)
    } else {
        free = edge + tv.sim.h_most * (knob - tv.sim.h_knee) / (1 - tv.sim.h_knee)
    }
    p.drift = math.sign(tv.slide) * free / scale
    p.kp = min(kp_n / scale, 0.9)
    ratio: f32 = kp_n / tv.sim.ki_ratio
    p.ki = min(ratio * ratio / (scale * scale), 0.5)
    p.limit = edge / scale
    return
}

// What pulls the detector at a row (widths). Rows before 0 are the end of the field before: the head switch is there.
tvSimDisturbance :: proc(ctx: ^Context, tv: Tv, row, total, width: int, event: TvEvent) -> (dist: f32) {
    if row < 0 && row >= -tv.sim.head_rows { dist += tv.bend * tv.sim.h_jump }
    if tv.hum > 0 { dist += tv.hum * tv.sim.h_hum * tvHumWave(ctx, tv, f32(row) / f32(total)) }
    if row >= event.first && row < event.last && width > 0 { dist += event.shift / f32(width) }
    return
}

// One row of the loop: the oscillator starts the row `row` `theta` late, then the detector looks at the sync edge of it and the loop corrects for the next one
tvSimStep :: proc(ctx: ^Context, tv: Tv, p: TvSim, loop: ^TvLoop, row, total, width: int, event: TvEvent) {
    dist: f32 = tvSimDisturbance(ctx, tv, row, total, width, event)
    e: f32 = dist - loop.theta
    e -= math.round(e)
    d: f32 = math.sin(2 * math.PI * e) / (2 * math.PI)
    loop.wild = abs(e) > 0.25
    next: f32 = loop.theta + p.drift + loop.integ + p.kp * d
    if !loop.wild { loop.integ = clamp(loop.integ + p.ki * d, -p.limit, p.limit) }
    loop.theta = next - math.floor(next)                          // timing is a fraction of a row: whole rows are the same picture
    if loop.theta > 0.5 { loop.theta -= 1 }
}

// The loop run from the warm up to the row `first`: its `theta` is the shift of that row
tvSimStart :: proc(ctx: ^Context, tv: Tv, p: TvSim, first, total, width: int, event: TvEvent) -> (loop: TvLoop) {
    for row in -TV_SIM_WARMUP ..< first { tvSimStep(ctx, tv, p, &loop, row, total, width, event) }
    return
}

// Rows shifted sideways (linear between samples; the approximation brings black in from the side, the simulation wraps: the oscillator only starts the row elsewhere), their brightness
// swung by the hum, their colour turned where the lock is broken. The approximation looks at the row alone, the simulation at the loop run up to it.
passTvShift :: proc(ctx: ^Context, rows: ^Rows, tv: Tv, total: int) {
    width: int = rows.width
    if width == 0 { return }
    event: TvEvent = tvTearEvent(ctx, tv, total, width)
    sim: TvSim = tvSimParams(tv, total)
    loop: TvLoop
    if tv.simulate { loop = tvSimStart(ctx, tv, sim, rows.first, total, width, event) }
    for row in 0 ..< rows.count {
        shift, gain, turns: f32
        if tv.simulate {
            shift, gain = loop.theta * f32(width), 1
            if tv.hum > 0 { gain += tv.hum_level * tv.hum * tvHumWave(ctx, tv, f32(rows.first + row) / f32(total)) }
            if loop.wild {
                rng: Rng = RngMix(RngForPass(ctx, .TV_TEAR), u64(rows.first + row) + 1000)
                turns = (RngFloat(&rng) - 0.5) * 2
            }
            tvSimStep(ctx, tv, sim, &loop, rows.first + row, total, width, event)
        } else {
            shift, gain, turns = tvRowShift(ctx, tv, rows.first + row, total, width, event)
        }
        base: int = row * width
        planes: [3][]f32 = {rows.y[base:base + width], rows.i[base:base + width], rows.q[base:base + width]}
        if shift != 0 {
            whole: f32 = math.floor(shift)
            share: f32 = shift - whole
            step: int = int(whole)
            line: []f32 = rows.scratch[base:base + width]
            for plane in planes {
                copy(line, plane)
                for x in 0 ..< width {
                    // the sample at x - shift: the two around it
                    a, b: int = x - step, x - step - 1
                    if tv.simulate {
                        a, b = ((a % width) + width) % width, ((b % width) + width) % width
                        plane[x] = line[a] * (1 - share) + line[b] * share
                        continue
                    }
                    first: f32 = line[a] if a >= 0 && a < width else 0
                    second: f32 = line[b] if b >= 0 && b < width else 0
                    plane[x] = first * (1 - share) + second * share
                }
            }
        }
        if gain != 1 { for x in 0 ..< width { planes[0][x] *= gain } }
        if turns != 0 { rotateRow(planes[1], planes[2], turns) }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_a_rolled_picture_moves_its_rows_and_a_locked_one_stays :: proc(t: ^testing.T) {
    width, height :: 4, 20
    storage: [4 * width * height]f32
    ctx: Context = {frame = 5}
    make_rows :: proc(storage: []f32) -> Rows {
        plane: int = width * height
        rows: Rows = {width = width, count = height, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:]}
        for row in 0 ..< height { for x in 0 ..< width { rows.y[row * width + x] = f32(row + 1) } }
        return rows
    }
    tv: Tv = SettingsDefault().tv
    tv.enabled = true
    rows: Rows = make_rows(storage[:])
    tv.roll = 0.05
    passTvRoll(&ctx, &rows, tv)                                                 // inside of the lock range
    testing.expect_value(t, rows.y[3 * width], f32(4))
    rows = make_rows(storage[:])
    tv.roll = 1
    offset: int = tvRollOffset(&ctx, tv, height)
    testing.expect(t, offset > 0 && offset < height, "past the lock range the picture has rolled")
    passTvRoll(&ctx, &rows, tv)
    // a row far from the seam holds the row it came from, and the seam is a black bar
    row: int = (offset + height / 2) % height
    testing.expect_value(t, rows.y[row * width], f32((row + height - offset) % height + 1))
    testing.expect_value(t, rows.y[offset * width], f32(0))
}

@(test)
test_rows_shift_sideways_with_black_coming_in_and_the_hum_swings_the_brightness :: proc(t: ^testing.T) {
    width, height :: 16, 8
    storage: [4 * width * height]f32
    plane: int = width * height
    rows: Rows = {width = width, count = height, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:]}
    for x in 0 ..< plane { rows.y[x] = 0.5 }
    ctx: Context = {}
    tv: Tv = SettingsDefault().tv
    tv.enabled = true
    tv.slide = tv.approx.slide_lock                                             // the end of the lock range: a share of the width, to the right
    passTvShift(&ctx, &rows, tv, height)
    shift :: 2                                                                  // whole part of 0.15 * 16
    testing.expect_value(t, rows.y[0], f32(0))                                  // black came in from the left
    testing.expect_value(t, rows.y[shift + 1], f32(0.5))
    for x in 0 ..< plane { rows.y[x] = 0.5 }
    tv.slide, tv.hum = 0, 1
    passTvShift(&ctx, &rows, tv, height)
    low, high: f32 = 1, 0
    for row in 0 ..< height { low = min(low, rows.y[row * width + 8]); high = max(high, rows.y[row * width + 8]) }
    testing.expect(t, high - low > 0.1, "the hum makes bars of light and dark")
}

@(test)
test_a_tear_is_a_band_that_jumps_for_some_frames_only :: proc(t: ^testing.T) {
    torn: int
    tv: Tv = SettingsDefault().tv
    tv.tear = 1
    for frame in 0 ..< 200 {
        ctx: Context = {frame = frame}
        event: TvEvent = tvTearEvent(&ctx, tv, 100, 64)
        if event.last > event.first {
            torn += 1
            testing.expect(t, event.last <= 100 && event.shift != 0, "a band of rows inside of the picture")
        }
    }
    testing.expect(t, torn > 60 && torn < 180, "about six frames in ten tear at the top of the knob")
    ctx: Context = {frame = 3}
    tv.tear = 0
    event: TvEvent = tvTearEvent(&ctx, tv, 100, 64)
    testing.expect_value(t, event.last, 0)
}

// The shift of every row of a field of `total` rows from the loop of the simulation
@(private="file")
simThetas :: proc(ctx: ^Context, tv: Tv, total: int, out: []f32) {
    p: TvSim = tvSimParams(tv, total)
    loop: TvLoop = tvSimStart(ctx, tv, p, 0, total, 64, {})
    for row in 0 ..< total {
        out[row] = loop.theta
        tvSimStep(ctx, tv, p, &loop, row, total, 64, {})
    }
}

@(test)
test_the_simulated_horizontal_loop_holds_inside_its_range_slips_past_it_and_settles_after_a_jump :: proc(t: ^testing.T) {
    total :: 240
    thetas: [total]f32
    ctx: Context = {}
    tv: Tv = SettingsDefault().tv
    tv.enabled, tv.simulate = true, true
    // inside of the range the integral term takes the offset away: the picture ends up where it was
    tv.slide = 0.2
    simThetas(&ctx, tv, total, thetas[:])
    testing.expect(t, abs(thetas[total - 1]) < 0.01 && abs(thetas[total / 2]) < 0.01, "a loop in lock keeps the rows where they are")
    // past the range the rows start later and later: the shift moves a lot between the first and the last row
    tv.slide = 1
    simThetas(&ctx, tv, total, thetas[:])
    travelled: f32
    for row in 1 ..< total { step: f32 = thetas[row] - thetas[row - 1]; step -= math.round(step); travelled += abs(step) }
    testing.expect(t, travelled > 1, "past the lock range the loop slips cycles")
    // a head switch jump leans the top and the loop pulls it back; a faster AFC pulls it back sooner
    tv.slide, tv.bend = 0, 1
    tv.afc = 0.2
    simThetas(&ctx, tv, total, thetas[:])
    slow_top, slow_later: f32 = thetas[0], thetas[40]
    tv.afc = 0.9
    simThetas(&ctx, tv, total, thetas[:])
    testing.expect(t, slow_top > 0.01, "the top of the picture leans")
    testing.expect(t, abs(slow_later) < slow_top, "and settles down the picture")
    testing.expect(t, abs(thetas[40]) <= abs(slow_later) + 1e-4, "a faster AFC has settled at least as far")
}

@(test)
test_the_simulated_vertical_oscillator_locks_inside_its_range_and_rolls_by_the_beat :: proc(t: ^testing.T) {
    ctx: Context = {frame = 7}
    tv: Tv = SettingsDefault().tv
    tv.enabled, tv.simulate = true, true
    tv.roll = 0.1                                                               // detune 0.002 + 0.1 * 0.1^1.37 = 0.006: inside of the lock range of 0.015
    testing.expect_value(t, tvRollOffset(&ctx, tv, 240), 0)
    tv.roll = 1
    first: int = tvRollOffset(&ctx, tv, 240)
    ctx.frame = 8
    second: int = tvRollOffset(&ctx, tv, 240)
    testing.expect(t, first != second && first > 0, "past the range the picture rolls from frame to frame")
    tv.roll = -1
    ctx.frame = 7
    testing.expect(t, tvRollOffset(&ctx, tv, 240) != first, "the other way round it rolls the other way")
}

@(test)
test_a_simulated_picture_is_the_same_in_bands_as_in_one_run :: proc(t: ^testing.T) {
    width, height :: 16, 24
    ctx: Context = {frame = 2}
    tv: Tv = SettingsDefault().tv
    tv.enabled, tv.simulate, tv.slide, tv.bend, tv.hum = true, true, 0.8, 0.5, 0.5
    whole: [4 * width * height]f32
    parts: [4 * width * height]f32
    plane: int = width * height
    fill :: proc(storage: []f32) {
        for k in 0 ..< len(storage) / 4 { storage[k] = f32((k * 7) % 13) / 13 }
        for k in len(storage) / 4 ..< len(storage) { storage[k] = 0 }
    }
    fill(whole[:])
    fill(parts[:])
    a: Rows = {width = width, count = height, y = whole[0:plane], i = whole[plane:2 * plane], q = whole[2 * plane:3 * plane], scratch = whole[3 * plane:]}
    passTvShift(&ctx, &a, tv, height)
    for from in ([]int{0, 5, 17}) {
        to: int = 5 if from == 0 else 17 if from == 5 else height
        b: Rows = {width = width, count = to - from, first = from, y = parts[from * width:to * width], i = parts[plane + from * width:plane + to * width],
                   q = parts[2 * plane + from * width:2 * plane + to * width], scratch = parts[3 * plane + from * width:3 * plane + to * width]}
        passTvShift(&ctx, &b, tv, height)
    }
    same: bool = true
    for k in 0 ..< 3 * plane { if whole[k] != parts[k] { same = false } }
    testing.expect(t, same, "the loop run up to the first row of a band gives the rows of one run")
}
