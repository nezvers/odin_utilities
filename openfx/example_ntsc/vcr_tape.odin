package ntsc

// Where creases and scratches are on the tape, and what a head loses over them: the arithmetic of NTSCRT's tape (`port/engine/src/glitch/tape.rs`: `uni`, `tape_at`, `folds`), so that a cassette
// has its damage in the same places at the same moments. Coordinates are millimeters: x along the tape, y across it from the lower edge. A track starts at the bottom and rises at 5.97 degrees,
// one field a track, so a height on the tape is a height in the picture; the tape moves on 0.56 mm a field (SP), so a fold climbs the picture by 3 rows of 480 each field.
// What the damage costs is a loss of the FM carrier in dB (the spacing of the tape from the head and the coating that is gone), which is shown as the grain a worn tape gives at that loss
// (`VCR_LOSS_GRAIN`, from the wear measurements) and, where almost nothing is left, as black and white specks. A fold also shortens its track: what follows arrives early.

import "core:math"
import "core:testing"

VCR_FIELD_RATE :: 60000.0 / 1001.0
VCR_TRACK_LENGTH :: 5.8 * 1000 / VCR_FIELD_RATE        // mm: the writing speed over a field
VCR_TAPE_ADVANCE :: 33.35 / VCR_FIELD_RATE             // mm a field at SP
VCR_TAPE_WIDTH :: 12.65
VCR_TRACK_START :: 1.0
VCR_TRACK_ANGLE :: 5.97 * math.PI / 180
VCR_LINE_LENGTH :: VCR_TRACK_LENGTH / 262.5
VCR_WRITING_SPEED :: 5.8                               // mm per ms, µm per µs
VCR_FIELD_AT_ZERO :: 118                               // the field NTSCRT shows at time 0 (it runs two seconds before the picture), fitted to where its creases and scratches are
VCR_DB_PER_MICROMETER :: 37.6                          // the spacing loss at 4 MHz
VCR_SEGMENTS :: 8                                      // the loss is found at this many places along a row
VCR_FOLDS :: 8

// Loss of the carrier (dB) to the standard deviation (of 255) of the ripple, from the wear knob (its curve gives the dB) and the grain measured at each tenth
VCR_LOSS_DB: [12]f32 = {0, 3.6, 8.9, 13.2, 16.6, 19.2, 21.3, 22.6, 23.8, 24.6, 25.5, 34}
VCR_LOSS_GRAIN: [12]f32 = {0, 0.9, 2.4, 4.9, 8.4, 12.25, 16.4, 19.9, 23.2, 26.3, 29.3, 60}

vcrLossGrain :: proc(db: f32) -> f32 {
    if db <= 0 { return 0 }
    for k in 1 ..< len(VCR_LOSS_DB) {
        if db <= VCR_LOSS_DB[k] { return VCR_LOSS_GRAIN[k - 1] + (VCR_LOSS_GRAIN[k] - VCR_LOSS_GRAIN[k - 1]) * (db - VCR_LOSS_DB[k - 1]) / (VCR_LOSS_DB[k] - VCR_LOSS_DB[k - 1]) }
    }
    return VCR_LOSS_GRAIN[len(VCR_LOSS_GRAIN) - 1]
}

// A slider of NTSCRT to the amount of damage: scratches follow a measured curve, creases are straight to half and four times as far above
VcrScratchAmount :: proc(knob: f32) -> f32 {
    curve: [11]f32 = {0, 0.759, 1.281, 1.822, 2.073, 2.289, 2.516, 2.777, 3.069, 3.430, 4.0}
    at: f32 = clamp(knob, 0, 1) * 10
    k: int = min(int(at), 9)
    return curve[k] + (curve[k + 1] - curve[k]) * (at - f32(k))
}

VcrCreaseAmount :: proc(knob: f32) -> f32 {
    k: f32 = clamp(knob, 0, 1)
    return k if k <= 0.5 else k + 4 * (k - 0.5) / 0.5
}

VcrTapeUni :: proc(a, b: u32, c, d: i32) -> f32 {
    h: u32 = (a * 0x8DA6B343) ~ (b * 0xD8163841) ~ (u32(c) * 0xCB1AB31F) ~ (u32(d) * 0x165667B1)
    h ~= h >> 15
    h *= 0x2C1B3C6D
    h ~= h >> 12
    h *= 0x297A2D39
    h ~= h >> 15
    return (f32(h >> 8) + 0.5) * (1.0 / 16777216.0)
}

vcrTapeNoise :: proc(s, k: u32, x, size: f64) -> f32 {
    cell: f64 = math.floor(x / size)
    f: f32 = f32(x / size - cell)
    a: f32 = VcrTapeUni(s, k, i32(cell), 0)
    b: f32 = VcrTapeUni(s, k, i32(cell) + 1, 0)
    return a + (b - a) * f * f * (3 - 2 * f)
}

vcrSmoothstep :: proc(from, to, x: f32) -> f32 {
    t: f32 = clamp((x - from) / (to - from), 0, 1)
    return t * t * (3 - 2 * t)
}

// A fold a track crosses
VcrFold :: struct {
    along: f32,         // mm up the track
    width: f32,         // mm
    shortening: f32,    // µm: what follows arrives this much early
}

// The tape of one field: its number, where its track starts and the folds the track crosses
VcrTrack :: struct {
    seed: u32,
    start: f64,                 // mm along the tape
    scratches, creases: f32,    // amounts, not knobs
    head_width: f64,            // mm: 58 µm at SP, the narrow heads of 26 µm at the slow speeds
    folds: [VCR_FOLDS]VcrFold,
    fold_count: int,
}

VcrTrackFor :: proc(vcr: Vcr, frame: int) -> (track: VcrTrack) {
    track.seed = u32(i64(vcr.seed) * 7919 + 17)
    track.start = f64(frame * 2 + VCR_FIELD_AT_ZERO) * VCR_TAPE_ADVANCE / f64(int(vcr.speed) + 1)
    track.scratches = VcrScratchAmount(vcr.scratches)
    track.creases = VcrCreaseAmount(vcr.creases)
    track.head_width = 0.058 if vcr.speed == .SP else 0.026
    if track.creases <= 0 { return }
    c, sn: f64 = math.cos(f64(VCR_TRACK_ANGLE)), math.sin(f64(VCR_TRACK_ANGLE))
    first: int = int(math.floor(track.start / 40)) - 1
    last: int = int(math.floor((track.start + VCR_TRACK_LENGTH) / 40)) + 1
    s: u32 = track.seed
    for index in first ..= last {
        ci: i32 = i32(index)
        if VcrTapeUni(s, 41, ci, 0) >= track.creases * 0.9 || track.fold_count == VCR_FOLDS { continue }
        xc: f64 = (f64(index) + f64(VcrTapeUni(s, 42, ci, 0))) * 40
        slant: f64 = math.tan(f64((VcrTapeUni(s, 43, ci, 0) - 0.5) * 0.7))
        from_bottom: bool = VcrTapeUni(s, 44, ci, 0) < 0.5
        extent: f64 = VCR_TAPE_WIDTH * f64(0.25 + 0.75 * VcrTapeUni(s, 45, ci, 0))
        width: f32 = 0.3 + 2.7 * math.pow(VcrTapeUni(s, 46, ci, 0), 1.5)
        peak: f32 = (0.5 + 3.5 * math.pow(VcrTapeUni(s, 47, ci, 0), 1.5)) * (0.4 + 0.6 * track.creases)
        along: f64 = (xc + VCR_TRACK_START * slant - track.start) / (c - sn * slant) if from_bottom else (xc + (VCR_TAPE_WIDTH - VCR_TRACK_START) * slant - track.start) / (c + sn * slant)
        if along < 0 || along > VCR_TRACK_LENGTH { continue }
        y: f64 = VCR_TRACK_START + along * sn
        yy: f64 = y if from_bottom else VCR_TAPE_WIDTH - y
        if yy >= extent { continue }
        reach: f32 = vcrSmoothstep(f32(extent), f32(extent) * 0.8, f32(yy))
        track.folds[track.fold_count] = {along = f32(along), width = width, shortening = 4 * peak * reach}
        track.fold_count += 1
    }
    return
}

// The loss (dB) of what the head reads at `along` mm of the track: it is as wide as the track, so a scratch narrower than that takes only a part (four places across it, as NTSCRT does)
VcrTrackLoss :: proc(track: ^VcrTrack, along: f64) -> f32 {
    if track.scratches <= 0 && track.creases <= 0 { return 0 }
    amplitude: f32
    for k in 0 ..< 4 { amplitude += math.pow(f32(10), -vcrPointLoss(track, along, (f64(k) - 1.5) * 0.25 * track.head_width) / 20) }
    return max(-20 * math.log10(max(amplitude * 0.25, 0.001)), 0)
}

// The loss (dB) at one point of the tape, `across` mm off the middle of the track: creases and scratches
@(private="file")
vcrPointLoss :: proc(track: ^VcrTrack, along, across: f64) -> f32 {
    s: u32 = track.seed
    x: f64 = track.start + along * math.cos(f64(VCR_TRACK_ANGLE)) - across * math.sin(f64(VCR_TRACK_ANGLE))
    y: f32 = f32(VCR_TRACK_START + along * math.sin(f64(VCR_TRACK_ANGLE)) + across * math.cos(f64(VCR_TRACK_ANGLE)))
    lift: f32
    output: f32 = 1
    if track.scratches > 0 {
        // lengthwise scratches from worn guides: lanes of a quarter millimeter, stretches of 300 mm, each weaving and skipping
        strong: f32 = min(track.scratches, 1)
        over: f32 = track.scratches - strong
        lane: i32 = i32(math.floor(y * 4))
        stretch: f64 = math.floor(x / 300)
        sx: i32 = i32(stretch)
        fx: f32 = f32(x / 300 - stretch)
        for l in i32(-1) ..= 1 {
            li: i32 = lane + l
            if VcrTapeUni(s, 31, li, sx) >= track.scratches * 0.3 { continue }
            a, b: f32 = VcrTapeUni(s, 32, li, sx), VcrTapeUni(s, 33, li, sx)
            if fx < min(a, b) * 0.6 || fx > 0.4 + max(a, b) * 0.6 { continue }
            ss: u32 = s ~ (u32(li) * 0x9E3779B9) ~ (u32(sx) * 0x85EBCA6B)
            weave: f32 = 0.03 * (2 * vcrTapeNoise(ss, 37, x, 8) - 1) + 0.012 * (2 * vcrTapeNoise(ss, 38, x, 1.5) - 1)
            center: f32 = (f32(li) + 0.15 + 0.7 * VcrTapeUni(s, 34, li, sx)) * 0.25 + weave
            u: f32 = VcrTapeUni(s, 35, li, sx)
            w: f32 = (0.006 + 0.074 * math.pow(u, 3 - 0.6667 * over)) * (0.6 + 0.4 * strong + 0.15 * over) * (0.5 + vcrTapeNoise(ss, 39, x, 20))
            depth: f32 = vcrSmoothstep(0.3, 0.55, vcrTapeNoise(ss, 40, x, 12))
            if depth <= 0 { continue }
            dy: f32 = abs(y - center)
            if dy < w * 0.5 {
                output *= 1 - 0.95 * depth
                lift += 0.15 * depth * strong
            } else if dy < w * 1.5 {
                lift += 0.35 * depth * strong * (1 - (dy - w * 0.5) / w)
            }
        }
    }
    if track.creases > 0 {
        cell: int = int(math.floor(x / 40))
        for k in -1 ..= 1 {
            ci: i32 = i32(cell + k)
            if VcrTapeUni(s, 41, ci, 0) >= track.creases * 0.9 { continue }
            off: f32 = f32((f64(cell + k) + f64(VcrTapeUni(s, 42, ci, 0))) * 40 - x)       // how far ahead the fold is
            slant: f32 = math.tan((VcrTapeUni(s, 43, ci, 0) - 0.5) * 0.7)
            from_bottom: bool = VcrTapeUni(s, 44, ci, 0) < 0.5
            extent: f32 = VCR_TAPE_WIDTH * (0.25 + 0.75 * VcrTapeUni(s, 45, ci, 0))
            yy: f32 = y if from_bottom else VCR_TAPE_WIDTH - y
            if yy >= extent { continue }
            reach: f32 = vcrSmoothstep(extent, extent * 0.8, yy)
            w: f32 = 0.3 + 2.7 * math.pow(VcrTapeUni(s, 46, ci, 0), 1.5)
            peak: f32 = (0.5 + 3.5 * math.pow(VcrTapeUni(s, 47, ci, 0), 1.5)) * (0.4 + 0.6 * track.creases)
            dd: f32 = (off + yy * slant) / w
            if abs(dd) >= 4 { continue }
            profile: f32 = math.exp(-dd * dd) * (0.75 + 0.25 * math.cos(dd * 9))
            lift += peak * profile * reach
            output *= 1 - 0.3 * profile * reach
        }
    }
    return VCR_DB_PER_MICROMETER * lift - 20 * math.log10(max(output, 0.01))
}

// Where along the track row `row` of `total` starts
VcrAlong :: proc(row, total: int) -> f64 {
    blanking: int = max(int(f64(total) * 20 / 242.5 + 0.5), 12)
    return (f64(row) + f64(blanking)) / f64(total + blanking) * VCR_TRACK_LENGTH
}

// The sideways jump of a row (of the width, negative: to the left) from the folds above it, which the television pulls back as the rows go by
VcrFoldShift :: proc(track: ^VcrTrack, row, total: int) -> (shift: f32) {
    along: f32 = f32(VcrAlong(row, total))
    per_row: f32 = f32(VCR_TRACK_LENGTH) / f32(total + max(int(f64(total) * 20 / 242.5 + 0.5), 12))
    for &fold in track.folds[:track.fold_count] {
        x: f32 = (along - fold.along) / max(fold.width, 0.05)
        if x <= -1 { continue }
        passed: f32 = 1 if x >= 1 else 0.5 + 0.5 * math.sin(x * math.PI / 2)
        rows_after: f32 = max(along - fold.along - fold.width, 0) / per_row
        shift -= fold.shortening / VCR_WRITING_SPEED / VCR_ACTIVE_MICROSECONDS * passed * math.exp(-rows_after / (0.031 * f32(total)))
    }
    return
}

// The grain and the specks of the damage on one row (the colour goes where much of the signal is lost). `ripple` has a standard deviation of 1 (of 255); `line` is scratch of the row's length.
VcrDamageRow :: proc(track: ^VcrTrack, y, i, q, line: []f32, row, total: int, ripple: VcrRipple, rng: ^Rng) {
    if track.scratches <= 0 && track.fold_count == 0 && track.creases <= 0 { return }
    width: int = len(y)
    start: f64 = VcrAlong(row, total)
    loss: [VCR_SEGMENTS]f32
    worst: f32
    for k in 0 ..< VCR_SEGMENTS {
        loss[k] = VcrTrackLoss(track, start + (f64(k) + 0.5) / VCR_SEGMENTS * VCR_LINE_LENGTH)
        worst = max(worst, loss[k])
    }
    if worst < 1 { return }
    for x in 0 ..< width { line[x] = 0 }
    vcrRippleAdd(line[:width], ripple, rng)
    speck: int = max(width / 90, 1)
    x: int = 0
    for x < width {
        end: int = min(x + 1 + int(RngFloat(rng) * f32(speck)), width)
        at: f32 = clamp((f32(x) + 0.5) / f32(width) * VCR_SEGMENTS - 0.5, 0, VCR_SEGMENTS - 1)
        k: int = min(int(at), VCR_SEGMENTS - 2)
        db: f32 = loss[k] + (loss[k + 1] - loss[k]) * (at - f32(k))
        // deep losses (a fold takes 40 dB and more, a scratch seldom over 34) show less than their dB would say: the demodulator holds on to what it had
        grain: f32 = vcrLossGrain(db) * (1 - clamp((db - 34) / 30, 0, 0.6))
        // past about 28 dB the demodulator loses the carrier for stretches: black (more often) or white
        broken: bool = RngFloat(rng) < clamp((db - 28) / 40, 0, 0.6) * (1 - clamp((db - 34) / 12, 0, 0.9))
        white: bool = RngFloat(rng) < 0.35
        color: f32 = 1 - clamp((db - 20) / 12, 0, 1)
        for ; x < end; x += 1 {
            y[x] += grain * line[x]
            i[x] *= color
            q[x] *= color
            if broken { y[x] = 1 if white else 0 }
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(test)
test_creases_are_where_and_when_ntscrt_has_them :: proc(t: ^testing.T) {
    // measured with `ntscrt-cli` (crease 0.5, cassette 3, 480 rows): the middle of the band at these times
    seen: [5][2]f32 = {{0, 247.5}, {0.25, 199.5}, {0.5, 158.5}, {0.75, 110.5}, {1.0, 68}}
    vcr: Vcr = {enabled = true, seed = 3, creases = 0.5}
    for pair in seen {
        frame: int = int(pair[0] * 30)
        track: VcrTrack = VcrTrackFor(vcr, frame)
        // a frame is two fields, a quarter of a second is 7 or 8 frames: within two fields, 6 rows
        best: f32 = 1000
        peak: f32
        middle: int
        for row in 0 ..< 480 {
            db: f32 = VcrTrackLoss(&track, VcrAlong(row, 480))
            if db > peak { peak, middle = db, row }
        }
        best = abs(f32(middle) - pair[1])
        testing.expectf(t, peak > 10 && best <= 12, "at %v s the crease is at row %d (%.1f dB), NTSCRT has %v", pair[0], middle, peak, pair[1])
    }
}

@(test)
test_a_new_tape_loses_nothing_and_damage_grows_with_the_knobs :: proc(t: ^testing.T) {
    testing.expect_value(t, vcrLossGrain(0), 0)
    testing.expect(t, vcrLossGrain(13.2) == 4.9 && vcrLossGrain(100) == 60)
    vcr: Vcr = {enabled = true, seed = 3}
    track: VcrTrack = VcrTrackFor(vcr, 0)
    for row in 0 ..< 480 { testing.expect_value(t, VcrTrackLoss(&track, VcrAlong(row, 480)), 0) }
    damaged: [2]int
    for knob, k in ([2]f32{0.2, 1}) {
        vcr.scratches = knob
        for frame in 0 ..< 20 {
            track = VcrTrackFor(vcr, frame)
            for row in 0 ..< 480 { if VcrTrackLoss(&track, VcrAlong(row, 480)) > 6 { damaged[k] += 1 } }
        }
    }
    testing.expectf(t, damaged[1] > damaged[0] && damaged[0] > 0, "rows damaged by scratches: %v", damaged)
}
