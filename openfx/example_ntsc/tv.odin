package ntsc

// The television's sync circuits failing, as row warps of the finished picture: the vertical hold (the picture rolls, a black blanking bar crosses it), the horizontal hold (the picture
// slides sideways, and past the lock range tears into diagonal bands with wild colour), flagging (the top of the picture leans sideways, as the AFC chases the jump of a head switch), mains hum
// (bars of light and dark drift up the picture and bend it) and tearing (bands that jump sideways for a frame). The knobs are those of the Glitch stage of NTSCRT, a Mac and Windows app that
// simulates the circuits themselves (an oscillator pulled into lock by sync pulses, an AFC); here every warp is drawn directly as a shift of rows, so the shapes are ours and the numbers are
// choices, not measurements. They act on the planes after the whole chain, as a television would on what the signal made of the picture.
//
// The roll moves whole rows (it reads other rows: it runs on the calling thread); the sideways shifts depend on the row alone (they run in bands).

import "core:math"
import "core:testing"

Tv :: struct {
    enabled: bool,
    roll: f32,           // -1 .. 1: the vertical oscillator's speed; near 0 the sync pulses hold it, past TV_ROLL_LOCK the picture rolls (the sign is the direction)
    slide: f32,          // -1 .. 1: the horizontal oscillator's speed; slides the picture, past TV_SLIDE_LOCK the lock breaks and it tears into diagonal bands
    bend: f32,           // 0 .. 1: flagging, the top of the picture leans
    hum: f32,            // 0 .. 1: bars that drift up the picture
    tear: f32,           // 0 .. 1: how often a band of rows jumps sideways
}

TV_ROLL_LOCK :: 0.1
TV_ROLL_MOST :: 0.3             // the picture's heights a frame at the top of the knob
TV_BAR :: 0.07                  // the blanking bar, a share of the picture's height
TV_SLIDE_LOCK :: 0.6
TV_SLIDE_MOST :: 0.15           // the picture's widths the lock range slides it at its end
TV_BEND_MOST :: 0.12            // the picture's widths the top row leans at the top of the knob
TV_BEND_REACH :: 0.1            // the share of the picture's height the lean dies out over
TV_HUM_BARS :: 3                // bars on the picture
TV_HUM_DRIFT :: 0.04            // bars a frame (hum against the field rate is much slower in a real set; this is slow enough to read and fast enough to see)
TV_HUM_LEVEL :: 0.25            // the brightness swing at the top of the knob
TV_HUM_BEND :: 0.02             // the picture's widths the bars bend it by

// How far the picture has rolled (rows, 0 .. count) at this frame
tvRollOffset :: proc(ctx: ^Context, tv: Tv, count: int) -> int {
    speed: f32 = (abs(tv.roll) - TV_ROLL_LOCK) / (1 - TV_ROLL_LOCK)
    if speed <= 0 || count < 2 { return 0 }
    heights: f32 = math.sign(tv.roll) * speed * TV_ROLL_MOST * f32(ctx.frame)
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
    bar: int = max(int(TV_BAR * f32(count) + 0.5), 1)
    for k in 0 ..< bar {
        row: int = (offset + k - bar / 2 + count) % count
        for x in row * width ..< (row + 1) * width { rows.y[x], rows.i[x], rows.q[x] = 0, 0, 0 }
    }
}

// The sideways shift of the row `row` of `count` at this frame, in samples, and the strength of the hum there (-1 .. 1); `event` is the band that tears this frame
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

// One row's sideways shift and brightness swing
tvRowShift :: proc(ctx: ^Context, tv: Tv, row, count, width: int, event: TvEvent) -> (shift: f32, gain: f32, turns: f32) {
    gain = 1
    at: f32 = f32(row) / f32(count)
    shift = 0
    if tv.slide != 0 {
        magnitude: f32 = abs(tv.slide)
        if magnitude <= TV_SLIDE_LOCK {
            shift += tv.slide / TV_SLIDE_LOCK * TV_SLIDE_MOST * f32(width)
        } else {
            // the lock is broken: every row starts a little later than the one before, the bands slant, and the colour has lost its burst
            gone: f32 = (magnitude - TV_SLIDE_LOCK) / (1 - TV_SLIDE_LOCK)
            shift += math.sign(tv.slide) * (TV_SLIDE_MOST + gone * 0.8 * at) * f32(width)
            rng: Rng = RngMix(RngForPass(ctx, .TV_TEAR), u64(row) + 1000)
            turns = (RngFloat(&rng) - 0.5) * 2 * gone
        }
    }
    if tv.bend > 0 { shift += tv.bend * TV_BEND_MOST * f32(width) * math.exp(-at / TV_BEND_REACH) }
    if tv.hum > 0 {
        wave: f32 = math.sin(2 * math.PI * (TV_HUM_BARS * at + TV_HUM_DRIFT * f32(ctx.frame)))
        gain += TV_HUM_LEVEL * tv.hum * wave
        shift += TV_HUM_BEND * tv.hum * f32(width) * wave
    }
    if row >= event.first && row < event.last { shift += event.shift }
    return
}

// Rows shifted sideways (linear between samples, what comes in from the side is black), their brightness swung by the hum, their colour turned where the lock is broken. Every row alone.
passTvShift :: proc(ctx: ^Context, rows: ^Rows, tv: Tv, total: int) {
    width: int = rows.width
    if width == 0 { return }
    event: TvEvent = tvTearEvent(ctx, tv, total, width)
    for row in 0 ..< rows.count {
        shift, gain, turns := tvRowShift(ctx, tv, rows.first + row, total, width, event)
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
    rows: Rows = make_rows(storage[:])
    passTvRoll(&ctx, &rows, {enabled = true, roll = 0.05})                      // inside of the lock range
    testing.expect_value(t, rows.y[3 * width], f32(4))
    rows = make_rows(storage[:])
    tv: Tv = {enabled = true, roll = 1}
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
    passTvShift(&ctx, &rows, {enabled = true, slide = TV_SLIDE_LOCK}, height)      // the end of the lock range: a share of the width, to the right
    shift :: 2                                                   // whole part of 0.15 * 16
    testing.expect_value(t, rows.y[0], f32(0))                                  // black came in from the left
    testing.expect_value(t, rows.y[shift + 1], f32(0.5))
    for x in 0 ..< plane { rows.y[x] = 0.5 }
    passTvShift(&ctx, &rows, {enabled = true, hum = 1}, height)
    low, high: f32 = 1, 0
    for row in 0 ..< height { low = min(low, rows.y[row * width + 8]); high = max(high, rows.y[row * width + 8]) }
    testing.expect(t, high - low > 0.1, "the hum makes bars of light and dark")
}

@(test)
test_a_tear_is_a_band_that_jumps_for_some_frames_only :: proc(t: ^testing.T) {
    torn: int
    for frame in 0 ..< 200 {
        ctx: Context = {frame = frame}
        event: TvEvent = tvTearEvent(&ctx, {enabled = true, tear = 1}, 100, 64)
        if event.last > event.first {
            torn += 1
            testing.expect(t, event.last <= 100 && event.shift != 0, "a band of rows inside of the picture")
        }
    }
    testing.expect(t, torn > 60 && torn < 180, "about six frames in ten tear at the top of the knob")
    ctx: Context = {frame = 3}
    event: TvEvent = tvTearEvent(&ctx, {enabled = true, tear = 0}, 100, 64)
    testing.expect_value(t, event.last, 0)
}
