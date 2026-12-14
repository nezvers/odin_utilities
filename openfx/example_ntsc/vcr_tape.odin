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

// The loss (dB) that shows as a grain of `grain`: the table read the other way
vcrGrainLoss :: proc(grain: f32) -> f32 {
    if grain <= 0 { return 0 }
    for k in 1 ..< len(VCR_LOSS_GRAIN) {
        if grain <= VCR_LOSS_GRAIN[k] { return VCR_LOSS_DB[k - 1] + (VCR_LOSS_DB[k] - VCR_LOSS_DB[k - 1]) * (grain - VCR_LOSS_GRAIN[k - 1]) / (VCR_LOSS_GRAIN[k] - VCR_LOSS_GRAIN[k - 1]) }
    }
    return VCR_LOSS_DB[len(VCR_LOSS_DB) - 1]
}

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

VcrEdgeAmount :: proc(knob: f32) -> f32 {
    curve: [11]f32 = {0, 0.703, 0.743, 0.800, 0.888, 0.934, 0.987, 1.056, 1.190, 1.329, 1.45}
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

vcrTapeNoise2 :: proc(s, k: u32, x, size: f64, y: f32) -> f32 {
    cell: f64 = math.floor(x / size)
    f: f32 = f32(x / size - cell)
    row: f32 = math.floor(y)
    g: f32 = y - row
    i, j: i32 = i32(cell), i32(row)
    a, b: f32 = VcrTapeUni(s, k, i, j), VcrTapeUni(s, k, i + 1, j)
    c, d: f32 = VcrTapeUni(s, k, i, j + 1), VcrTapeUni(s, k, i + 1, j + 1)
    u, v: f32 = f * f * (3 - 2 * f), g * g * (3 - 2 * g)
    low, high: f32 = a + (b - a) * u, c + (d - c) * u
    return low + (high - low) * v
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
    scratches, creases, edge, mold, vaseline: f32,      // amounts, not knobs
    head_width: f64,            // mm: 58 µm at SP, the narrow heads of 26 µm at the slow speeds
    grease: f32,                // µm of film on the head
    folds: [VCR_FOLDS]VcrFold,
    fold_count: int,
}

VcrTrackFor :: proc(vcr: Vcr, frame: int) -> (track: VcrTrack) {
    track.seed = u32(i64(vcr.seed) * 7919 + 17)
    track.start = f64(frame * 2 + VCR_FIELD_AT_ZERO) * VCR_TAPE_ADVANCE / f64(int(vcr.speed) + 1)
    track.scratches = VcrScratchAmount(vcr.scratches)
    track.creases = VcrCreaseAmount(vcr.creases)
    track.edge = VcrEdgeAmount(vcr.edge_damage)
    track.mold, track.vaseline = clamp(vcr.mold, 0, 1), clamp(vcr.vaseline, 0, 1)
    track.head_width = 0.058 if vcr.speed == .SP else 0.026
    if track.vaseline > 0 { track.grease = vcrGrease(track.seed, frame * 2 + VCR_FIELD_AT_ZERO, int(vcr.speed), track.vaseline) }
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

// A greasy film over parts of stretches of 60 mm, in streaks (µm)
vcrFilm :: proc(s: u32, x: f64, y, vaseline: f32) -> f32 {
    stretch: f64 = math.floor(x / 60)
    sx: i32 = i32(stretch)
    fx: f32 = f32(x / 60 - stretch)
    if VcrTapeUni(s, 71, sx, 0) >= 0.2 + 0.8 * vaseline { return 0 }
    a: f32 = 0.4 * VcrTapeUni(s, 72, sx, 0)
    b: f32 = 0.6 + 0.4 * VcrTapeUni(s, 73, sx, 0)
    taper: f32 = vcrSmoothstep(a, a + 0.05, fx) * vcrSmoothstep(b, b - 0.05, fx)
    if taper <= 0 { return 0 }
    return vaseline * 1.8 * (0.25 + 0.75 * math.pow(vcrTapeNoise2(s, 74, x, 8, y * 5), 1.5)) * taper
}

// What the head of `field` carries: it takes the film up fast (a fifth of the difference each turn) and wipes it off slowly (`deck.rs`, `step`). Found again from the last 300 turns of this head,
// so a frame does not depend on the frames rendered before it.
vcrGrease :: proc(s: u32, field, speed: int, vaseline: f32) -> (grease: f32) {
    for g := max(field - 600, field & 1); g <= field; g += 2 {
        start: f64 = f64(g) * VCR_TAPE_ADVANCE / f64(speed + 1)
        film: f32
        for k in 0 ..< 12 {
            along: f64 = (f64(k) + 0.5) / 12 * VCR_TRACK_LENGTH
            film += vcrFilm(s, start + along * math.cos(f64(VCR_TRACK_ANGLE)), f32(VCR_TRACK_START + along * math.sin(f64(VCR_TRACK_ANGLE))), vaseline)
        }
        film /= 12
        grease += (film - grease) * (0.2 if film > grease else 0.003)
    }
    return
}

// The loss (dB) of what the head reads at `along` mm of the track: it is as wide as the track, so a scratch narrower than that takes only a part (four places across it, as NTSCRT does)
VcrTrackLoss :: proc(track: ^VcrTrack, along: f64) -> f32 {
    if !VcrTrackDamaged(track) { return 0 }
    amplitude: f32
    for k in 0 ..< 4 { amplitude += math.pow(f32(10), -vcrPointLoss(track, along, (f64(k) - 1.5) * 0.25 * track.head_width) / 20) }
    return max(-20 * math.log10(max(amplitude * 0.25, 0.001)), 0)
}

VcrTrackDamaged :: proc(track: ^VcrTrack) -> bool {
    return track.scratches > 0 || track.creases > 0 || track.edge > 0 || track.mold > 0 || track.vaseline > 0
}

// The loss (dB) at one point of the tape, `across` mm off the middle of the track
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
    if track.edge > 0 {
        // the edges of the tape crinkle over stretches of it: up to a few millimeters from either side
        for side in 0 ..< 2 {
            k: u32 = u32(51 + side * 4)
            yy: f32 = y if side == 0 else VCR_TAPE_WIDTH - y
            damaged: f32 = vcrSmoothstep(track.edge * 0.85, track.edge * 0.85 - 0.1, vcrTapeNoise(s, k, x, 60))
            if damaged <= 0 { continue }
            reach: f32 = 0.3 + 1.9 * track.edge * (0.5 + 0.5 * vcrTapeNoise(s, k + 1, x, 20))
            if yy >= reach { continue }
            crinkle: f32 = vcrTapeNoise(s, k + 2, x, 1.2)
            lift += damaged * track.edge * (1 + 2.5 * crinkle * crinkle) * math.pow(1 - yy / reach, 0.7)
        }
    }
    if track.mold > 0 {
        // colonies of mold in cells of 4 mm, more near the edges: ragged round patches that hold the tape off and have eaten some of the coating
        cx: i32 = i32(math.floor(x / 4))
        cy: i32 = i32(math.floor(y / 4))
        for j in i32(-1) ..= 1 {
            for i in i32(-1) ..= 1 {
                ci, cj: i32 = cx + i, cy + j
                center: f32 = (f32(cj) + VcrTapeUni(s, 63, ci, cj)) * 4
                if center <= -1 || center >= VCR_TAPE_WIDTH + 1 { continue }
                edge_near: f32 = 1 - min(min(abs(center), abs(VCR_TAPE_WIDTH - center)) / 6.3, 1)
                if VcrTapeUni(s, 61, ci, cj) >= min(track.mold * (0.3 + 1.3 * edge_near), 0.95) { continue }
                ddx: f32 = f32((f64(ci) + f64(VcrTapeUni(s, 62, ci, cj))) * 4 - x)
                ddy: f32 = center - y
                d: f32 = math.sqrt(ddx * ddx + ddy * ddy)
                big: f32 = (0.35 + 2 * math.pow(VcrTapeUni(s, 64, ci, cj), 1.3)) * (0.6 + 0.4 * track.mold)
                if d >= big * 1.4 { continue }
                turn: f32 = (math.atan2(ddy, ddx) / math.TAU + 0.5) * 6
                ti: i32 = i32(math.floor(turn))
                a0: f32 = VcrTapeUni(s, 65, ci * 7 + ti % 6, cj)
                a1: f32 = VcrTapeUni(s, 65, ci * 7 + (ti + 1) % 6, cj)
                part: f32 = turn - f32(ti)
                radius: f32 = big * (0.7 + 0.6 * (a0 + (a1 - a0) * part * part * (3 - 2 * part)))
                density: f32 = 1 - vcrSmoothstep(radius * 0.35, radius, d)
                if density <= 0 { continue }
                density *= 0.55 + 0.45 * vcrTapeNoise2(s, 66, x, 0.3, y * 3.3)
                lift += density * (0.5 + 2.5 * track.mold)
                output *= 1 - 0.55 * density
            }
        }
    }
    // vaseline: the film on the tape here, or what the head still carries of it
    if track.vaseline > 0 { lift += max(vcrFilm(s, x, y, track.vaseline), track.grease) }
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
VcrDamageRow :: proc(track: ^VcrTrack, y, i, q, line: []f32, row, total: int, base_db: f32, ripple: VcrRipple, rng: ^Rng) -> (row_db: f32) {
    if !VcrTrackDamaged(track) { return }
    width: int = len(y)
    start: f64 = VcrAlong(row, total)
    loss: [VCR_SEGMENTS]f32
    worst: f32
    for k in 0 ..< VCR_SEGMENTS {
        loss[k] = VcrTrackLoss(track, start + (f64(k) + 0.5) / VCR_SEGMENTS * VCR_LINE_LENGTH)
        worst = max(worst, loss[k])
        row_db += min(loss[k], 20) / VCR_SEGMENTS
    }
    if worst < 1 { return }
    for x in 0 ..< width { line[x] = 0 }
    vcrRippleAdd(line[:width], ripple, rng)
    speck: int = max(width / 90, 1)
    already: f32 = vcrLossGrain(base_db)     // the grain the whole row has: only what the damage adds to it is drawn here
    // a damaged stretch of an already weak signal: the demodulator wanders, broad blobs of black and white over the grain
    // (one pattern over the rows of the field, so a blob is as tall as the band it is in)
    blob_row: f32 = f32(row) / f32(total) * 40
    weak: f32 = clamp((base_db - 6) / 12, 0, 1)
    x: int = 0
    for x < width {
        end: int = min(x + 1 + int(RngFloat(rng) * f32(speck)), width)
        at: f32 = clamp((f32(x) + 0.5) / f32(width) * VCR_SEGMENTS - 0.5, 0, VCR_SEGMENTS - 1)
        k: int = min(int(at), VCR_SEGMENTS - 2)
        db: f32 = loss[k] + (loss[k + 1] - loss[k]) * (at - f32(k))
        // deep losses (a fold takes 40 dB and more, a scratch seldom over 34) show less than their dB would say: the demodulator holds on to what it had
        full: f32 = vcrLossGrain(base_db + db) * (1 - clamp((db - 34) / 30, 0, 0.6))
        grain: f32 = math.sqrt(max(full * full - already * already, 0))
        // past about 28 dB the demodulator loses the carrier for stretches: black (more often) or white
        broken: bool = RngFloat(rng) < clamp((db - 28) / 40, 0, 0.6) * (1 - clamp((db - 34) / 12, 0, 0.9))
        white: bool = RngFloat(rng) < 0.35
        color: f32 = 1 - clamp((db - 28) / 20, 0, 1)      // the colour carrier is low: it outlasts the luma
        blob: f32 = 0.55 * weak * clamp((db - 10) / 14, 0, 1)
        for ; x < end; x += 1 {
            y[x] += grain * line[x]
            if blob > 0 { y[x] += blob * clamp(3 * vcrTapeNoise2(track.seed, 120, track.start + f64(x) / f64(width) * 12, 1, blob_row) - 1.5, -1, 1) }
            i[x] *= color
            q[x] *= color
            if broken { y[x] = 1 if white else 0 }
        }
    }
    return
}

// Sticky shed (`transport::sticky`): gummy patches along the tape, at most one to 10 mm of it. While a patch holds, the tape stretches more and more (the strain), then it tears loose and rings.
// Mold is a little tacky too.
vcrMix :: proc(value: u64) -> u64 {
    z: u64 = value + 0x9E3779B97F4A7C15
    z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * 0x94D049BB133111EB
    return z ~ (z >> 31)
}

vcrDeckUniform :: proc(seed, purpose: u64, a: i64) -> f64 {
    return f64(vcrMix(seed ~ vcrMix(purpose ~ vcrMix(u64(a) ~ vcrMix(0)))) >> 11) * (1.0 / 9007199254740992.0)
}

// The extra stretch of the tape at `x` mm
// How likely a stretch of 10 mm of tape grips
@(private="file")
vcrStickyChance :: proc(stickiness: f64) -> f64 {
    return min(math.pow(stickiness, 1.6), 1)
}

// Whether `VcrStickyStrain` can be anything but zero between `from` and `to`: it looks at the stretch of a place and the one before it
@(private="file")
vcrStickyGrips :: proc(seed: u64, stickiness, from, to: f64) -> bool {
    chance: f64 = vcrStickyChance(stickiness)
    for k in i64(math.floor(from / 10)) - 1 ..= i64(math.floor(to / 10)) {
        if vcrDeckUniform(seed, 101, k) < chance { return true }
    }
    return false
}

VcrStickyStrain :: proc(seed: u64, stickiness, x: f64) -> (strain: f64) {
    if stickiness <= 0 { return }
    chance: f64 = vcrStickyChance(stickiness)
    stretch: i64 = i64(math.floor(x / 10))
    for k in stretch - 1 ..= stretch {
        if vcrDeckUniform(seed, 101, k) >= chance { continue }
        length: f64 = (2 + 7 * vcrDeckUniform(seed, 102, k)) * (0.5 + 0.5 * stickiness)
        start: f64 = (f64(k) + 0.9 * vcrDeckUniform(seed, 103, k)) * 10
        grip: f64 = (0.35 + 0.65 * stickiness) * (0.5 + 0.5 * vcrDeckUniform(seed, 104, k))
        if x < start { continue }
        if x < start + length {
            q: f64 = (x - start) / length
            strain += 2.2e-3 * grip * q * q
        } else {
            d: f64 = x - start - length
            if d >= 4 { continue }
            fall: f64 = 1 - min(d / 0.025, 1)
            ring: f64 = -0.35 * (1 - fall) * math.exp(-d / 0.5) * math.cos(math.TAU * d / 0.8)
            strain += 2.2e-3 * grip * (fall * fall * (3 - 2 * fall) + ring)
        }
    }
    return
}

// The errors of the last lines a row looks back over, kept so that every line's is made once for the rows of a field that are asked for one after another
VCR_STICKY_HISTORY :: 1024

VcrSticky :: struct {
    on: bool,                       // this field passes tape that grips
    seed: u64,
    stickiness, field, advance, tau: f64,
    blanking, lines, back: int,     // `back`: the lines a row looks back over
    made: int,                      // the last line whose error is in `errors`
    errors: [VCR_STICKY_HISTORY]f64,        // by line, a ring
    weights: [VCR_STICKY_HISTORY]f64,       // exp(-back / tau)
}

VcrStickyBegin :: proc(sticky: ^VcrSticky, vcr: Vcr, frame, total: int) {
    sticky.on = false
    stickiness: f64 = min(f64(vcr.sticky) + 0.25 * f64(vcr.mold), 1)
    if stickiness <= 0 || total <= 0 { return }
    seed: u64 = u64(u32(i64(vcr.seed) * 7919 + 17))
    // Most fields pass no tape that grips (a little mold is enough to make a tape "sticky" and almost never grip): then every error below is zero, and the sum over some 75 lines a row can be skipped.
    // A field reads the tape from `field * advance` to `(field + 1) * advance`.
    passed: f64 = f64(frame * 2 + VCR_FIELD_AT_ZERO) * VCR_TAPE_ADVANCE / f64(int(vcr.speed) + 1)
    if !vcrStickyGrips(seed, stickiness, passed, passed + VCR_TAPE_ADVANCE / f64(int(vcr.speed) + 1)) { return }
    sticky.on = true
    sticky.seed, sticky.stickiness = seed, stickiness
    sticky.blanking = max(int(f64(total) * 20 / 242.5 + 0.5), 12)
    sticky.advance = VCR_TAPE_ADVANCE / f64(int(vcr.speed) + 1)
    sticky.field = f64(frame * 2 + VCR_FIELD_AT_ZERO)
    sticky.tau = 0.031 * f64(total)
    sticky.lines = total + sticky.blanking
    sticky.back = min(int(5 * sticky.tau) + 1, VCR_STICKY_HISTORY - 1)
    sticky.made = min(int)
    for &weight, back in sticky.weights[:sticky.back] { weight = math.exp(-f64(back) / sticky.tau) }
}

// The sideways shift of a row (of the width) from the stretch of a sticky tape: the time error grows along the field, the television follows with the same lag as after the head switch
VcrStickyRow :: proc(sticky: ^VcrSticky, row: int) -> f32 {
    if !sticky.on { return 0 }
    line: int = row + sticky.blanking
    // the time error (µs) of the lines up to this one that are not made yet (none before the field)
    for at in max(sticky.made + 1 if sticky.made <= line else 0, line - sticky.back, 0) ..= line {
        share: f64 = f64(at) / f64(sticky.lines)
        sticky.errors[at % VCR_STICKY_HISTORY] = VcrStickyStrain(sticky.seed, sticky.stickiness, (sticky.field + share) * sticky.advance) * share * 262.5 * 63.556
    }
    sticky.made = line
    shift: f64
    after: f64 = sticky.errors[line % VCR_STICKY_HISTORY]
    for back in 0 ..< min(sticky.back, line + 1) {
        at: int = line - back - 1
        before: f64 = sticky.errors[at % VCR_STICKY_HISTORY] if at >= 0 else 0
        shift += (after - before) * sticky.weights[back]
        after = before
    }
    return f32(shift / VCR_ACTIVE_MICROSECONDS)
}

// The shift of one row on its own
VcrStickyShift :: proc(vcr: Vcr, frame, row, total: int) -> f32 {
    sticky: VcrSticky
    VcrStickyBegin(&sticky, vcr, frame, total)
    return VcrStickyRow(&sticky, row)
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

@(test)
test_edges_mold_and_vaseline_lose_signal_and_a_sticky_tape_skews :: proc(t: ^testing.T) {
    for kind in 0 ..< 3 {
        vcr: Vcr = {enabled = true, seed = 4}
        switch kind {
        case 0: vcr.edge_damage = 0.8
        case 1: vcr.mold = 0.8
        case 2: vcr.vaseline = 0.8
        }
        damaged: int
        for frame in 0 ..< 40 {
            track: VcrTrack = VcrTrackFor(vcr, frame * 3)
            for row in 0 ..< 240 { if VcrTrackLoss(&track, VcrAlong(row, 240)) > 6 { damaged += 1 } }
        }
        testing.expectf(t, damaged > 0 && (damaged < 40 * 240 || kind == 2), "kind %d: %d rows damaged", kind, damaged)       // grease stays on the head: every row can be
    }
    vcr: Vcr = {enabled = true, seed = 4}
    testing.expect_value(t, VcrStickyShift(vcr, 0, 100, 240), 0)
    vcr.sticky = 1
    most: f32
    for frame in 0 ..< 60 { for row in 0 ..< 240 { most = max(most, abs(VcrStickyShift(vcr, frame, row, 240))) } }
    testing.expectf(t, most > 0.01 && most < 0.5, "the largest shift of a sticky tape: %v of the width", most)
}

