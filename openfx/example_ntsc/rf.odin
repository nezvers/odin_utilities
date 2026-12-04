package ntsc

// The picture reaching the television through its antenna socket (RF): as a composite signal through a tuner, as a game console or a VCR sent it. The idea and the knobs are those of the
// RF input of NTSCRT (a Mac and Windows app that wraps ntsc-rs with a VCR, a TV and a CRT; its receiver is a separate stage at six samples a carrier cycle). Here the knobs act on the signal this effect
// already has, the modulated one of four samples a cycle, so there is no second resolution and the numbers are our own choices, not NTSCRT's.
//
// Two passes, both write only their own row (they run in bands):
//   - the signal, before the set decodes it (the copy that the demodulation reads is taken after): a ghost, a reflection of the signal that arrives later, and edge crawl, which emphasizes the signal
//     against itself half a carrier cycle away on both sides. On a pure carrier that gain is 1 + 4 e (the colour gets bolder), on a brightness edge it is an outline; the carrier's phase steps from
//     line to line and field to field, so what the set takes for colour at an edge differs from row to row and moves: the colour fringes crawl.
//   - the decode, after the set has pulled colour and brightness apart: softness (the brightness bandwidth), tuner smear (colour that arrives late and is drawn out to the right), the colour knob
//     and the tuner offset (the set tuned off the channel: the colour weakens, wanders in hue and in strength down the picture).

import "core:math"
import "core:testing"

Rf :: struct {
    enabled: bool,
    ghost: f32,                 // 0 .. 1, the strength of the reflection
    ghost_delay: int,           // samples after the signal (a ghost lands wherever the carrier's phase is: the colour of the ghost is its own)
    crawl: f32,                 // 0 .. 1
    color: f32,                 // 0 (grey) .. RF_COLOR_MOST, 1 as sent
    smear: f32,                 // 0 .. 1
    soft: f32,                  // 0 .. 1
    offset: f32,                // 0 .. 1
}

RF_COLOR_MOST :: 4
RF_CRAWL_EMPHASIS :: 0.2        // the emphasis at the top of the knob: the carrier is boosted 1.8 times, a brightness edge gets an outline
RF_SMEAR_MOST :: 0.85           // the weight of the colour of the sample before, at the top of the knob (a few carrier cycles of drawn out colour)
RF_SOFT_CUTOFF_HZ :: 2.5e6      // the brightness cutoff of a set with the knob at 0, and at 1 it is a fifth of that
RF_OFFSET_FADE :: 0.7           // how much of the colour a mistuned set loses at the top of the knob, at the worst row
RF_OFFSET_HUE :: 0.08           // the hue wander, in turns

// The signal as the antenna brings it
passRfSignal :: proc(ctx: ^Context, rows: ^Rows, rf: Rf) {
    width: int = rows.width
    if width == 0 { return }
    delay: int = max(int(f32(rf.ghost_delay) / ctx.horizontal_scale + 0.5), 1)
    emphasis: f32 = RF_CRAWL_EMPHASIS * rf.crawl
    for row in 0 ..< rows.count {
        line: []f32 = rows.y[row * width:(row + 1) * width]
        copy_of: []f32 = rows.scratch[row * width:(row + 1) * width]
        if rf.ghost > 0 {
            copy(copy_of, line)
            for x in 0 ..< width {
                behind: f32 = copy_of[x - delay] if x >= delay else BLACK_LEVEL
                line[x] = copy_of[x] + rf.ghost * behind
            }
            // the reflection adds to the level of the picture: the signal is brought back to the level it had
            for x in 0 ..< width { line[x] /= 1 + rf.ghost }
        }
        if emphasis > 0 {
            copy(copy_of, line)
            for x in 0 ..< width {
                left: f32 = copy_of[x - 2] if x >= 2 else copy_of[0]
                right: f32 = copy_of[x + 2] if x + 2 < width else copy_of[width - 1]
                line[x] = copy_of[x] + emphasis * (2 * copy_of[x] - left - right)
            }
        }
    }
}

// The picture as the set draws it
passRfDecode :: proc(ctx: ^Context, rows: ^Rows, rf: Rf) {
    width: int = rows.width
    if width == 0 { return }
    if rf.soft > 0 {
        cutoff: f32 = RF_SOFT_CUTOFF_HZ * (1 - 0.8 * rf.soft)
        filterPlane(rows.y, width, FilterLowpass(cutoff, NTSC_RATE * ctx.horizontal_scale), .FIRST_SAMPLE, 0)
    }
    smear: f32 = RF_SMEAR_MOST * math.sqrt(rf.smear)
    for row in 0 ..< rows.count {
        i: []f32 = rows.i[row * width:(row + 1) * width]
        q: []f32 = rows.q[row * width:(row + 1) * width]
        if smear > 0 {
            // causal: every sample takes a share of the one before, so the colour trails to the right of what it colours
            for x in 1 ..< width {
                i[x] += smear * (i[x - 1] - i[x])
                q[x] += smear * (q[x - 1] - q[x])
            }
        }
        gain: f32 = rf.color
        turns: f32
        if rf.offset > 0 {
            // a slow wander down the picture that moves with the field: the set's colour circuits lose and find the burst
            at: f32 = f32(rows.first + row) * 0.07 + f32(ctx.frame) * 0.31
            wander: f32 = clamp(0.5 + 0.2 * Simplex1d(at, i32(ctx.seed & 0x7fffffff)), 0, 1)
            gain *= 1 - RF_OFFSET_FADE * rf.offset * wander
            turns = RF_OFFSET_HUE * rf.offset * Simplex1d(at + 100, i32(ctx.seed & 0x7fffffff))
        }
        if gain != 1 { for x in 0 ..< width { i[x] *= gain; q[x] *= gain } }
        if turns != 0 { rotateRow(i, q, turns) }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_a_ghost_adds_a_delayed_copy_and_edge_crawl_boosts_a_carrier :: proc(t: ^testing.T) {
    width :: 32
    ctx: Context = {horizontal_scale = 1}
    storage: [3 * width]f32
    scratch: [width]f32
    make_rows :: proc(storage: []f32, scratch: []f32) -> Rows {
        return {width = width, count = 1, y = storage[0:width], i = storage[width:2 * width], q = storage[2 * width:3 * width], scratch = scratch}
    }
    // a single bright sample: the ghost shows it again `delay` samples later, at its share
    rows: Rows = make_rows(storage[:], scratch[:])
    for x in 0 ..< width { rows.y[x] = BLACK_LEVEL }
    rows.y[8] = 1
    passRfSignal(&ctx, &rows, {enabled = true, ghost = 0.5, ghost_delay = 5})
    testing.expect_value(t, rows.y[8] > rows.y[13], true)
    testing.expect(t, rows.y[13] > rows.y[12] + 0.1 && rows.y[13] > rows.y[14] + 0.1, "the reflection is a second peak 5 samples later")
    // a pure carrier of four samples a cycle: the emphasis half a cycle away either side boosts it by 1 + 4e
    for x in 0 ..< width { rows.y[x] = (0.2 if x & 3 == 1 else -0.2 if x & 3 == 3 else 0) }
    passRfSignal(&ctx, &rows, {enabled = true, crawl = 1})
    testing.expect(t, abs(rows.y[9] - 0.2 * (1 + 4 * RF_CRAWL_EMPHASIS)) < 1e-5, "a carrier is boosted by the emphasis")
}

@(test)
test_the_decode_scales_the_colour_trails_it_and_a_mistuned_set_loses_some :: proc(t: ^testing.T) {
    width :: 32
    ctx: Context = {horizontal_scale = 1}
    storage: [3 * width]f32
    scratch: [width]f32
    rows: Rows = {width = width, count = 1, y = storage[0:width], i = storage[width:2 * width], q = storage[2 * width:3 * width], scratch = scratch[:]}
    for x in 0 ..< width { rows.y[x] = 0.5; rows.i[x] = 0; rows.q[x] = 0 }
    for x in 10 ..< 14 { rows.i[x] = 0.2 }
    passRfDecode(&ctx, &rows, {enabled = true, color = 2})
    testing.expect_value(t, rows.i[11], f32(0.4))                                // the colour knob
    for x in 0 ..< width { rows.i[x] = 0 }
    for x in 10 ..< 14 { rows.i[x] = 0.2 }
    passRfDecode(&ctx, &rows, {enabled = true, color = 1, smear = 1})
    testing.expect(t, rows.i[14] > 0.05 && rows.i[9] == 0, "the colour trails to the right and not to the left")
    for x in 0 ..< width { rows.i[x] = 0.2; rows.q[x] = 0 }
    passRfDecode(&ctx, &rows, {enabled = true, color = 1, offset = 1})
    testing.expect(t, rows.i[5] * rows.i[5] + rows.q[5] * rows.q[5] < 0.2 * 0.2 * 0.95, "a mistuned set loses colour")
}
