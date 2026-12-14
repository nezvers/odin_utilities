package ntsc

// The picture played from a VHS tape in a VCR: the Deck and Tape knobs of the Glitch stage of NTSCRT. There the tape is recorded as an FM signal on slanted tracks, read by two spinning heads and
// followed through time (what the heads collected, how the tape sat on the guides a second ago). Here every defect is drawn directly and decided from the frame and a cassette number alone, so a
// frame renders without the ones before it, in bands, on any number of threads; the knobs have the ids and meaning of NTSCRT, the shapes and numbers are ours, and so is what moves from field
// to field: creases sweep up the picture a little each frame, the two heads take turns field by field (one can be clogged while the other is clear), flaws are somewhere new every field.
//
// The tape: wear adds grain, generation and speed soften the picture; oxide flaws are short dropouts (the deck fills them from the line above, or they are
// black and white streaks), scratches and creases are where NTSCRT's tape has them (vcr_tape.odin): thin lines of lost signal, folds that climb the picture with a timing jump, edge damage, mold and vaseline lose signal
// where NTSCRT's tape has them too, and sticky shed drags the tape: the picture skews and then lurches. The deck: head wear weakens the signal (a rippling grain), dirt clogs a head (every other field),
// head mismatch makes the two heads read differently, head switching jumps the bottom lines, back tension skews or sways the top, flutter bows the picture, tracking drowns the picture in grain and colour noise, search puts noise bars in
// the picture.
//
// Two passes: the rows (every row alone, with the row's own copy of the planes in the scratch), and the dropouts (they read the row above: into the scratch and stored).

import "core:math"
import "core:testing"

VcrSpeed :: enum u8 {
    SP,
    LP,
    EP,
}

Vcr :: struct {
    enabled: bool,
    seed: int,                      // the cassette: where its flaws are
    speed: VcrSpeed,
    generation: int,                // 0 .. 3
    wear, flaws, scratches, creases, edge_damage, mold, sticky, vaseline: f32,
    head_wear, head_dirt, dirt_buildup, head_mismatch: f32,
    head_switch: f32,               // microseconds
    back_tension: f32,              // -1 .. 1
    flutter: f32,
    tracking: f32,                  // -1 .. 1
    search: f32,                    // 1 .. 9
    compensation: bool,             // the deck fills a dropout from the line above
}

VCR_SPEED_FACTOR := [VcrSpeed]f32{.SP = 1, .LP = 2, .EP = 3}         // how much longer a flaw takes to pass and how much less a tracking error is forgiven
VCR_SPEED_LOSS := [VcrSpeed]f32{.SP = 0, .LP = 0.12, .EP = 0.25}      // the softness of a slower tape
VCR_ACTIVE_MICROSECONDS :: 52.66                                      // the active part of a line

// A number between 0 and 1 from the cassette and three keys: the same every frame unless a key is the frame
vcrUnit :: proc(seed, a, b, c: int) -> f32 {
    rng: Rng = RngMix(RngMix(RngMix({u64(seed) + 0x5643}, u64(a)), u64(b)), u64(c))
    return RngFloat(&rng)
}

// What a row of the picture is made to suffer
VcrRow :: struct {
    shift: f32,                     // a share of the width, to the right
    noise: f32,                     // the grain of the luma added to this row (the colour has half of it)
    chroma_gain: f32,
    luma_gain: f32,
}

// The row `row` of `total` at the frame `frame` of the field: everything that depends on where in the picture it is
vcrRow :: proc(vcr: Vcr, frame, row, total: int) -> (r: VcrRow) {
    r = {chroma_gain = 1, luma_gain = 1}
    at: f32 = (f32(row) + 0.5) / f32(total)
    head: int = frame & 1
    speed: f32 = VCR_SPEED_FACTOR[vcr.speed]
    seed: int = vcr.seed
    if vcr.back_tension != 0 {
        // the knob as NTSCRT reads it: up to half it is the tension, above half it goes four times as far (a tape pulled tight leans the whole picture, measured at 320 wide:
        // a constant shift of 0.0078 of the width for each unit of tension above half, and a hook at the top that is a little more)
        sign: f32 = 1 if vcr.back_tension > 0 else -1
        k: f32 = abs(vcr.back_tension)
        tension: f32 = k if k <= 0.5 else k + 3 * (k - 0.5) / 0.5
        r.shift += sign * max(tension - 0.5, 0) * 0.0078
        if sign > 0 {
            r.shift += tension * 0.0023 * (1 + 0.3 * (speed - 1)) * math.exp(-at / 0.07)
        } else {
            r.shift -= tension * 0.004 * math.exp(-at / 0.07)
            r.shift += -sign * 0.03 * k * math.sin(at * 38 + f32(frame) * 0.8) * math.exp(-at / 0.25)
            r.noise += k * 0.08 * math.exp(-at / 0.06)
        }
    }
    if vcr.flutter > 0 {
        r.shift += vcr.flutter * 0.012 * (math.sin(2 * math.PI * (at * 1.3 + f32(frame) * 0.11)) + 0.5 * math.sin(2 * math.PI * (at * 3.1 - f32(frame) * 0.23)))
    }
    if vcr.head_switch > 0 {
        // measured against NTSCRT at 640 and 320 wide: the last 1.4% of the rows jump to the left by about 0.93 of the knob's microseconds (the mean of six fields), the TV's AFC pulling the jump back as the rows go by,
        // and what is left of it bends the top of the next picture a little to the right. The jump differs by about 15% from field to field.
        bottom: int = max(int(f32(total) * 0.0141 + 0.5), 1)
        wobble: f32 = 1 + 0.52 * (vcrUnit(seed, 700, frame, 0) - 0.5)
        if row >= total - bottom {
            passed: f32 = f32(row - (total - bottom)) / f32(total)
            r.shift -= 0.93 * vcr.head_switch / VCR_ACTIVE_MICROSECONDS * wobble * math.exp(-passed / 0.031)
        }
        r.shift += 0.00085 * vcr.head_switch * wobble * math.exp(-at / 0.04)
    }
    if vcr.dirt_buildup > 0 {
        // what the tape sheds collects on the head: a clog of a few fields, rare on a clean tape and likely when the tape sheds (mold, wear, flaws, sticky shed)
        shed: f32 = vcr.wear + vcr.mold + vcr.flaws + vcr.sticky * vcr.sticky * 4
        grime: f32 = vcr.dirt_buildup * clamp(shed, 0, 1)                             // a film that builds on the head, slight grain on a tape that sheds
        r.noise += 0.04 * grime
        r.chroma_gain *= 1 - 0.2 * grime
        chance: f32 = clamp(vcr.dirt_buildup * 0.03 * (0.3 + shed), 0, 0.95)
        if vcrUnit(seed, 400 + head, frame / 6, 0) < chance {
            r.noise += 0.3
            r.chroma_gain *= 0.3
            r.luma_gain *= 0.8
        }
    }
    if vcr.head_mismatch > 0 && head == 1 {
        r.luma_gain *= 1 - vcr.head_mismatch * 0.3
        r.noise += vcr.head_mismatch * 0.03
    }
    if vcr.search > 1.0001 {
        // each sweep of a head crosses vcr.search - 1 tracks of the other azimuth: bars of noise with no colour that drift between the speeds
        phase: f32 = at * vcr.search + f32(frame) * 0.37 * (vcr.search - math.floor(vcr.search + 0.5))
        phase -= math.floor(phase)
        if phase >= 1 / vcr.search {
            r.noise += 0.3
            r.chroma_gain = 0
        }
    }
    return
}

VCR_BANDWIDTH_SIGMA := [4]f32{0.0015, 0.0056, 0.0066, 0.0075}      // of the width, by generation

// Half width of the running mean whose three passes blur with `sigma` (samples); 0 when the blur is under a third of a sample
vcrBoxReach :: proc(sigma: f32) -> int {
    return min(int((math.sqrt(4 * sigma * sigma + 1) - 1) * 0.5 + 0.5), 31)
}

// `dst` = the mean of `src` over `reach` samples each side (the edge sample repeats)
vcrBoxPass :: proc(dst, src: []f32, reach: int) {
    n: int = len(src)
    sum: f32 = f32(reach + 1) * src[0]
    for k in 1 ..< reach + 1 { sum += src[min(k, n - 1)] }
    scale: f32 = 1 / f32(2 * reach + 1)
    for x in 0 ..< n {
        dst[x] = sum * scale
        sum += src[min(x + reach + 1, n - 1)] - src[max(x - reach, 0)]
    }
}

// How far the deck spreads the brightness along a row (the variance in samples squared of its blurs together, as `passVcrRows` applies them): for a renderer with filters of its own
VcrLumaSpread :: proc(vcr: Vcr, width: int) -> f32 {
    blur: f32 = VCR_BANDWIDTH_SIGMA[clamp(vcr.generation, 0, 3)] * f32(width)
    reach: int = vcrBoxReach(blur)
    narrow: f32 = clamp(blur * blur * 0.5, 0, 0.33) if reach == 0 else 0
    // three running means of 2 reach + 1 samples, else the three taps; then the softness of a slow tape (1 2 1)
    spread: f32 = f32(reach * (reach + 1)) if reach > 0 else (2 * narrow if narrow > 0.01 else 0)
    return spread + 0.5 * clamp(VCR_SPEED_LOSS[vcr.speed], 0, 0.8)
}

// How many samples of a row the deck averages the colour over (1: none): a copy of a copy and a slow tape keep less of it
VcrChromaBlur :: proc(vcr: Vcr) -> int {
    return 1 + int(f32(vcr.generation) * 3 + VCR_SPEED_LOSS[vcr.speed] * 8)
}

// The tape and the heads on one row: softness, noise, scratches, mold, then the shift
// Noise on a coarse grid: independent values every `spacing` samples with straight lines between them, so neighbours go together. Adds `amplitude * (a [+ b]) ` to the line, the second
// generator being the line above (a colour comb averages two lines: half of the noise is shared with the neighbour). `amplitude` scales a draw of u + u - 1 (standard deviation 0.408).
@(private="file")
vcrGrain :: proc(line: []f32, spacing, amplitude: f32, own: ^Rng, above: ^Rng = nil) {
    node :: proc(own, above: ^Rng) -> f32 {
        value: f32 = RngFloat(own) + RngFloat(own) - 1
        if above != nil { value = (value + RngFloat(above) + RngFloat(above) - 1) * 0.70710678 }
        return value
    }
    step: f32 = 1 / max(spacing, 1)
    at: f32
    left: f32 = node(own, above)
    right: f32 = node(own, above)
    for x in 0 ..< len(line) {
        line[x] += amplitude * (left + (right - left) * at)
        at += step
        for at >= 1 {
            at -= 1
            left, right = right, node(own, above)
        }
    }
}

// What a deck adds to a tape that is new, against NTSCRT on a flat grey (320, 640 and 960 wide): a fine grain on the luma (standard deviation 1 of 255) and slow streaks of colour noise
// (2.7 in Cb, 1.9 in Cr: the same on I and Q), about 2% of the width long and shared by half with the line above.
VCR_LUMA_GRAIN :: 0.0123
VCR_LUMA_GRAIN_SHARE :: 0.004
VCR_CHROMA_GRAIN :: 0.028
VCR_CHROMA_GRAIN_SHARE :: 0.021
VCR_CHROMA_SPEED: [3]f32 = {1, 1.17, 1.32}      // the colour grain of the slower speeds (Cb 2.6 / 3.1 / 3.4)
// The grain of a copied tape by generation (standard deviation on a flat grey 1.3 / 1.5 / 1.7 of 255 against 1.04 of an original)
VCR_GENERATION_NOISE: [4]f32 = {0, 0.0076, 0.0101, 0.0135}

// Wear. NTSCRT weakens the FM carrier (to -18 dB) and the head's noise comes through the demodulator: measured on a flat grey, a band pass ripple along the row, independent from row to row,
// 1.15% of the width long (correlations at 320 to 1920 wide are those of a resonator with a pole radius of 0.82 at 640), the same at any tape generation, stronger at the slow speeds.
// The standard deviation (of 255) by tenths of the knob:
VCR_WEAR_GRAIN: [11]f32 = {0, 0.9, 2.4, 4.9, 8.4, 12.25, 16.4, 19.9, 23.2, 26.3, 29.3}
VCR_WEAR_SPEED: [3]f32 = {1, 1.22, 1.38}
VCR_WEAR_PERIOD :: 0.0115       // of the width
VCR_WEAR_RADIUS :: 0.82         // per sample at 640 wide

// Head wear and the tracking control weaken the signal too and give the same ripple (the same correlations along a row), with more colour noise. Measured on a flat grey, tape only, the mean of
// 14 frames, by tenths of the knob: added standard deviation (of 255) and how many times the colour grain of the deck. Head wear differs from frame to frame (0.72 to 1.3 of the mean).
// Tracking is the same to both sides; past 0.8 the colour killer takes the colour away (NTSCRT also tears the picture there, which is not drawn).
VCR_HEAD_GRAIN: [11]f32 = {0, 0.57, 0.99, 1.53, 2.23, 3.16, 4.38, 6.1, 8.1, 10.6, 13.65}
VCR_HEAD_CHROMA: [11]f32 = {1, 0.91, 0.95, 1.03, 1.11, 1.2, 1.29, 1.4, 1.51, 1.63, 1.75}
VCR_TRACKING_GRAIN: [11]f32 = {0, 0.64, 1.15, 1.9, 3, 5.17, 9.45, 22.6, 41, 52, 62}
VCR_TRACKING_CHROMA: [11]f32 = {1, 1.19, 1.5, 1.95, 2.64, 3.79, 5.89, 8.66, 6, 3, 0}
VCR_TRACKING_SPEED: [3]f32 = {1, 1.28, 0.9}        // the offset a slower tape behaves as if it had (narrower tracks at LP)

// A table over a knob of 0 .. 1 by tenths
vcrTenths :: proc(table: [11]f32, knob: f32) -> f32 {
    at: f32 = clamp(knob, 0, 1) * 10
    k: int = min(int(at), 9)
    table := table
    return table[k] + (table[k + 1] - table[k]) * (at - f32(k))
}

// The ripple of one frame: what wear, head wear and tracking add to the luma grain (their variances), and what they do to the colour grain
// `base_db` is what the whole picture has lost before any damage of the tape is added to it (wear and dirt).
vcrSignalLoss :: proc(vcr: Vcr, frame: int) -> (std, chroma, base_db: f32) {
    speed: int = int(vcr.speed)
    wear: f32 = vcrTenths(VCR_WEAR_GRAIN, vcr.wear) * VCR_WEAR_SPEED[speed]
    head: f32 = vcrTenths(VCR_HEAD_GRAIN, vcr.head_wear) * VCR_WEAR_SPEED[speed] * (0.72 + 0.58 * vcrUnit(vcr.seed, 320, frame, 0))
    offset: f32 = abs(vcr.tracking) * VCR_TRACKING_SPEED[speed]
    tracking: f32 = vcrTenths(VCR_TRACKING_GRAIN, offset)
    // dirt on a head is a gap between it and the tape, and losses add in dB: a worn tape on a dirty head is far worse than the two side by side
    base_db = vcrGrainLoss(wear) + 1.1 * VCR_DB_PER_MICROMETER * VcrHeadDirtGap(vcr, frame)       // 1.1: fitted, dirt and wear together
    worn: f32 = vcrLossGrain(base_db)
    std = math.sqrt(worn * worn + head * head + tracking * tracking)
    // wear takes a little off the colour grain of the deck (Cb 2.1 against 2.6 from a knob of 0.2 on)
    chroma = (1 - 0.21 * clamp(vcr.wear * 5, 0, 1)) * vcrTenths(VCR_HEAD_CHROMA, vcr.head_wear) * vcrTenths(VCR_TRACKING_CHROMA, offset) * (1 + 0.25 * vcr.head_dirt * vcr.head_dirt)
    return
}

// The demodulator loses the carrier for a moment: short black and white dashes. How many follows the loss of the signal in dB: against NTSCRT none under 21 dB, hundreds a picture at 24, thousands
// from 28 on. This is the loss the whole picture has: wear a little less than its grain says, the gap of the dirt on the head, and a little for the debris that a shedding tape leaves.
VcrClickBase :: proc(vcr: Vcr, frame: int) -> f32 {
    wear: f32 = vcrTenths(VCR_WEAR_GRAIN, vcr.wear) * VCR_WEAR_SPEED[int(vcr.speed)]
    shed: f32 = clamp(vcr.wear + vcr.mold + vcr.flaws + vcr.sticky * vcr.sticky * 4, 0, 1)
    return 0.9 * vcrGrainLoss(wear) + VCR_DB_PER_MICROMETER * VcrHeadDirtGap(vcr, frame) + 2.5 * vcr.dirt_buildup * shed
}

VCR_CLICK_DB: [6]f32 = {21.5, 23, 24.5, 26, 28.5, 32}
VCR_CLICK_COUNT: [6]f32 = {0, 30, 300, 1100, 3800, 6000}

// Dashes a picture for a row that has lost `row_db` more (a film, a fold), which counts as far as the signal is already weak: the damage alone is drawn by VcrDamageRow
VcrClicks :: proc(base_db, row_db: f32) -> f32 {
    db: f32 = base_db + row_db * clamp(base_db / 15, 0, 1)
    if db <= VCR_CLICK_DB[0] { return 0 }
    for k in 1 ..< len(VCR_CLICK_DB) {
        if db <= VCR_CLICK_DB[k] { return VCR_CLICK_COUNT[k - 1] + (VCR_CLICK_COUNT[k] - VCR_CLICK_COUNT[k - 1]) * (db - VCR_CLICK_DB[k - 1]) / (VCR_CLICK_DB[k] - VCR_CLICK_DB[k - 1]) }
    }
    return VCR_CLICK_COUNT[len(VCR_CLICK_COUNT) - 1]
}

// `expected` dashes on this row, three black for each white, about a sixtieth of the width long
VcrClickRow :: proc(y: []f32, expected: f32, rng: ^Rng) {
    if expected <= 0 { return }
    width: int = len(y)
    count: int = int(expected + RngFloat(rng))
    for _ in 0 ..< count {
        start: int = int(RngFloat(rng) * f32(width))
        length: int = max(int((0.5 + RngFloat(rng)) * 0.016 * f32(width)), 1)
        level: f32 = 1 if RngFloat(rng) < 0.28 else 0
        for x in start ..< min(start + length, width) { y[x] = level }
    }
}

// µm of dirt between head and tape (NTSCRT `baseline_dirt_at`): half a micrometer at full, one head dirtier than the other, and the layer shifts as the tape drags over it
VcrHeadDirtGap :: proc(vcr: Vcr, frame: int) -> f32 {
    if vcr.head_dirt <= 0 { return 0 }
    seed: u32 = u32(i64(vcr.seed) * 7919 + 17)
    head: u32 = u32(frame & 1)
    share: f32 = 1.2 if head == 0 else 0.5 + 0.8 * VcrTapeUni(seed, 90, 1, 0)
    field: f64 = f64(frame * 2 + VCR_FIELD_AT_ZERO)
    shifted: f32 = 1 + 0.15 * (2 * vcrTapeNoise(seed, 98 + head, field, 90) - 1) + 0.06 * (2 * vcrTapeNoise(seed, 100 + head, field, 16) - 1)
    return clamp(vcr.head_dirt, 0, 1) * 0.5 * share * shifted
}

VcrRipple :: struct {
    a1, a2, innovation: f32,        // y = a1 y1 + a2 y2 + innovation * (u + u - 1)
    warmup: int,
}

// The resonator for a width and a standard deviation (of 255); zero innovation when there is none
VcrRippleFor :: proc(std: f32, width: int) -> (ripple: VcrRipple) {
    if std <= 0 || width < 4 { return }
    radius: f32 = math.pow(f32(VCR_WEAR_RADIUS), 640 / f32(width))
    angle: f32 = min(math.TAU / (VCR_WEAR_PERIOD * f32(width)), 0.9 * math.PI)
    ripple.a1, ripple.a2 = 2 * radius * math.cos(angle), -radius * radius
    // the variance of the output for innovations of variance 1; u + u - 1 has 1/6
    gain: f32 = (1 - ripple.a2) / ((1 + ripple.a2) * ((1 - ripple.a2) * (1 - ripple.a2) - ripple.a1 * ripple.a1))
    ripple.innovation = std / 255 / math.sqrt(gain / 6)
    ripple.warmup = min(int(4 / max(1 - radius, 0.01)), 128)
    return
}

vcrRippleAdd :: proc(line: []f32, grain: VcrRipple, rng: ^Rng) {
    if grain.innovation <= 0 { return }
    y1, y2: f32
    for x in -grain.warmup ..< len(line) {
        value: f32 = grain.a1 * y1 + grain.a2 * y2 + grain.innovation * (RngFloat(rng) + RngFloat(rng) - 1)
        y1, y2 = value, y1
        if x >= 0 { line[x] += value }
    }
}

passVcrRows :: proc(ctx: ^Context, rows: ^Rows, vcr: Vcr, total: int) {
    width: int = rows.width
    if width < 4 { return }
    speed_loss: f32 = VCR_SPEED_LOSS[vcr.speed]
    soft: f32 = clamp(speed_loss, 0, 0.8)          // wear does not soften: an edge through NTSCRT is the same at any wear
    // the bandwidth of the tape against NTSCRT (fitted on a photo at 135, 270 and 540 wide): the blur is a share of the width, a copy of a copy loses more
    sigma_share: f32 = VCR_BANDWIDTH_SIGMA[clamp(vcr.generation, 0, 3)]
    blur: f32 = sigma_share * f32(width)
    reach: int = vcrBoxReach(blur)
    narrow: f32 = clamp(blur * blur * 0.5, 0, 0.33) if reach == 0 else 0           // under a sample and a half the three tap kernel (1 - 2a, a on each side) has the variance
    chroma_blur: int = VcrChromaBlur(vcr)
    base_noise: f32 = VCR_GENERATION_NOISE[clamp(vcr.generation, 0, 3)] + 0.036 * speed_loss
    signal_std, signal_chroma, base_db := vcrSignalLoss(vcr, ctx.frame)
    ripple: VcrRipple = VcrRippleFor(signal_std, width)
    chroma_grain: f32 = VCR_CHROMA_GRAIN * VCR_CHROMA_SPEED[int(vcr.speed)] * signal_chroma
    color_killer: f32 = 1 - clamp((abs(vcr.tracking) * VCR_TRACKING_SPEED[int(vcr.speed)] - 0.8) * 5, 0, 1)
    track: VcrTrack = VcrTrackFor(vcr, ctx.frame)
    click_db: f32 = VcrClickBase(vcr, ctx.frame)
    damage: VcrRipple = VcrRippleFor(1, width)       // a ripple of one step of 255: the damage scales it by its loss
    sticky: VcrSticky
    VcrStickyBegin(&sticky, vcr, ctx.frame, total)
    for row in 0 ..< rows.count {
        at_row: int = rows.first + row
        effects: VcrRow = vcrRow(vcr, ctx.frame, at_row, total)
        effects.shift += VcrFoldShift(&track, at_row, total) + VcrStickyRow(&sticky, at_row)
        rng: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row))
        y: []f32 = rows.y[row * width:(row + 1) * width]
        i: []f32 = rows.i[row * width:(row + 1) * width]
        q: []f32 = rows.q[row * width:(row + 1) * width]
        line: []f32 = rows.scratch[row * width:(row + 1) * width]
        if reach > 0 {
            // three running means of the same width are close to a Gaussian and cost the same at any width
            copy(line, y)
            vcrBoxPass(y, line, reach)
            vcrBoxPass(line, y, reach)
            vcrBoxPass(y, line, reach)
        }
        if narrow > 0.01 {
            copy(line, y)
            for x in 0 ..< width { y[x] = line[x] + narrow * (line[max(x - 1, 0)] + line[min(x + 1, width - 1)] - 2 * line[x]) }
        }
        if soft > 0 {
            copy(line, y)
            for x in 0 ..< width { y[x] = line[x] + soft * ((line[max(x - 1, 0)] + 2 * line[x] + line[min(x + 1, width - 1)]) * 0.25 - line[x]) }
        }
        if chroma_blur > 1 {
            for plane in ([2][]f32{i, q}) {
                copy(line, plane)
                // a running mean of `chroma_blur` samples centred on the sample
                half: int = chroma_blur / 2
                for x in 0 ..< width {
                    lo, hi := x - half, x + chroma_blur - half
                    total_w: f32
                    acc: f32
                    for k in max(lo, 0) ..< min(hi, width) { acc += line[k]; total_w += 1 }
                    plane[x] = acc / max(total_w, 1)
                }
            }
        }
        grain: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row) + 9000)
        vcrGrain(y, VCR_LUMA_GRAIN_SHARE * f32(width), VCR_LUMA_GRAIN, &grain)
        for plane, k in ([2][]f32{i, q}) {
            own: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row * 2 + k) + 20000)
            above: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row * 2 + k - 2) + 20000)
            vcrGrain(plane, VCR_CHROMA_GRAIN_SHARE * f32(width), chroma_grain, &own, &above)
        }
        worn: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row) + 30000)
        vcrRippleAdd(y, ripple, &worn)
        sigma: f32 = base_noise + effects.noise
        for x in 0 ..< width {
            if sigma > 0 {
                y[x] += sigma * (RngFloat(&rng) + RngFloat(&rng) - 1)
                i[x] += 0.2 * sigma * (RngFloat(&rng) + RngFloat(&rng) - 1)
                q[x] += 0.2 * sigma * (RngFloat(&rng) + RngFloat(&rng) - 1)
            }
            y[x] *= effects.luma_gain
            i[x] *= effects.chroma_gain * color_killer
            q[x] *= effects.chroma_gain * color_killer
        }
        hurt: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row) + 40000)
        row_db: f32 = VcrDamageRow(&track, y, i, q, line, at_row, total, base_db, damage, &hurt)
        click: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row) + 50000)
        VcrClickRow(y, VcrClicks(click_db, row_db) / f32(total), &click)
        if effects.shift != 0 {
            shift: f32 = effects.shift * f32(width)
            whole: f32 = math.floor(shift)
            share: f32 = shift - whole
            step: int = int(whole)
            for plane in ([3][]f32{y, i, q}) {
                copy(line, plane)
                for x in 0 ..< width {
                    a, b: int = x - step, x - step - 1
                    first: f32 = line[a] if a >= 0 && a < width else 0
                    second: f32 = line[b] if b >= 0 && b < width else 0
                    plane[x] = first * (1 - share) + second * share
                }
            }
        }
    }
}

// The oxide flaws of one plane into the scratch: short dropouts, somewhere new every field, more of them at the top. Measured against NTSCRT (640 wide, dropouts 0.2, 0.43, 0.8, the deck's
// compensator on and off): with compensation the deck fills a dropout from the line above and what shows is the spark at its start, a few broken black and white specks; without it a flaw
// leaves a long dashed streak (about a sixth of its pixels black or white) and shows on more rows. The number of flaws grows with the square of the knob. `whole` is read for the line above.
// The draws depend on the row only, so the three planes break in the same places.
passVcrDropouts :: proc(ctx: ^Context, whole: Rows, rows: ^Rows, vcr: Vcr, plane: int) {
    width: int = rows.width
    total: int = whole.count
    data: []f32 = workPlane(whole, plane)
    speed: f32 = VCR_SPEED_FACTOR[vcr.speed]
    speck: int = max(int(f32(width) * 0.012), 1)
    for row in 0 ..< rows.count {
        at_row: int = rows.first + row
        at: f32 = (f32(at_row) + 0.5) / f32(total)
        copy(rows.scratch[row * width:(row + 1) * width], data[at_row * width:(at_row + 1) * width])
        // worn coating flakes too: the dropouts of NTSCRT at a wear of 0.2 to 0.6 are those of about a third as much on the flaws knob
        wear_flaws: f32 = max(0.34 * vcr.wear - 0.015, 0)
        flaws: f32 = math.sqrt(vcr.flaws * vcr.flaws + wear_flaws * wear_flaws)
        if flaws <= 0 { continue }
        rng: Rng = RngMix(RngForPass(ctx, .VCR), u64(at_row) + 5000)
        chance: f32 = flaws * flaws * 0.22 * (1 + 3 * math.pow(1 - at, 3)) * (1 if vcr.compensation else 2.5)
        if RngFloat(&rng) >= chance { continue }
        start: int = int(RngFloat(&rng) * f32(width))
        share: f32 = 0.01 + 0.06 * RngFloat(&rng) if vcr.compensation else 0.5 + 0.5 * RngFloat(&rng)
        if !vcr.compensation { start = int(f32(start) * max(1 - share, 0)) }     // a long streak starts where it fits
        length: int = max(int(share * f32(width) * speed), 2)
        spark: int = max(int(f32(width) * 0.017), 2)
        above: int = max(at_row - 1, 0)
        x: int = start
        for x < min(start + length, width) {
            // one speck: black, white or left as the deck made it
            end: int = min(x + 1 + int(RngFloat(&rng) * f32(speck)), min(start + length, width))
            draw: f32 = RngFloat(&rng)
            broken: bool = draw < 0.17 if !vcr.compensation else x < start + spark && draw < 0.5
            white: bool = RngFloat(&rng) < 0.5
            for ; x < end; x += 1 {
                if broken {
                    rows.scratch[row * width + x] = 1 if plane == 0 && white else 0
                } else if vcr.compensation {
                    rows.scratch[row * width + x] = data[above * width + x]
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

@(private="file")
vcrDefault :: proc() -> Vcr {
    return SettingsDefault().vcr
}

@(test)
test_the_deck_puts_noise_where_the_tape_is_damaged_and_the_two_heads_take_turns :: proc(t: ^testing.T) {
    vcr: Vcr = vcrDefault()
    vcr.enabled = true
    total :: 100
    clean: VcrRow = vcrRow(vcr, 5, 40, total)
    testing.expect(t, clean.noise == 0 && clean.shift == 0 && clean.chroma_gain == 1 && clean.luma_gain == 1, "a good tape and deck leave every row alone")
    vcr = vcrDefault()
    vcr.back_tension = 1
    testing.expect(t, vcrRow(vcr, 0, 0, total).shift > vcrRow(vcr, 0, 60, total).shift + 0.005, "a tight tape hooks the top of the picture")
    testing.expect(t, abs(vcrRow(vcr, 0, 60, total).shift - 0.0078 * 3.5) < 0.001, "and leans the whole picture")
    vcr.back_tension = 0.5
    testing.expect(t, abs(vcrRow(vcr, 0, 60, total).shift) < 0.001, "up to half the knob it is the tension and the lean waits")
    vcr = vcrDefault()
    vcr.head_switch = 8
    testing.expect(t, vcrRow(vcr, 0, total - 1, total).shift < -0.08 && vcrRow(vcr, 0, 60, total).shift < 0.001, "the bottom lines jump to the left with the head switch")
    testing.expect(t, vcrRow(vcr, 0, 0, total).shift > 0.004, "and the top of the picture bends back to the right")
}

@(test)
test_the_rows_of_the_tape_soften_the_picture_and_a_dropout_is_filled_from_the_line_above :: proc(t: ^testing.T) {
    width, count :: 64, 8
    storage: [4 * width * count]f32
    plane: int = width * count
    rows: Rows = {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:]}
    for k in 0 ..< plane { rows.y[k] = 0.2 if k % width < 32 else 0.8 }
    ctx: Context = {horizontal_scale = 1}
    vcr: Vcr = vcrDefault()
    vcr.enabled, vcr.wear = true, 0                                              // nothing set: the rows stay
    passVcrRows(&ctx, &rows, vcr, count)
    testing.expect(t, abs(rows.y[31] - 0.2) < 0.02, "only the grain of the deck")
    vcr.generation = 3
    passVcrRows(&ctx, &rows, vcr, count)
    testing.expect(t, rows.y[31] > 0.2 || rows.y[32] < 0.8, "a third generation copy is softer at the edge")

    for k in 0 ..< plane { rows.y[k] = f32(k / width) * 0.1 }                    // every row has its own value: a dropout shows which row it was filled from
    vcr = vcrDefault()
    vcr.enabled, vcr.flaws, vcr.compensation = true, 1, true
    found: bool
    for frame in 0 ..< 30 {
        ctx = {horizontal_scale = 1, frame = frame}
        whole: Rows = rows
        passVcrDropouts(&ctx, whole, &rows, vcr, 0)
        for row in 1 ..< count {
            for x in 0 ..< width {
                value: f32 = rows.scratch[row * width + x]
                if value != rows.y[row * width + x] && value != 0 && value != 1 {    // 0 and 1: the specks of the spark
                    testing.expect_value(t, value, rows.y[(row - 1) * width + x])
                    found = true
                }
            }
        }
    }
    testing.expect(t, found, "a dropout is filled with the line above")
}

@(test)
test_a_picture_through_the_deck_is_the_same_in_bands_as_in_one_run :: proc(t: ^testing.T) {
    width, count :: 32, 24
    whole_storage, part_storage: [4 * width * count]f32
    plane: int = width * count
    fill :: proc(storage: []f32) {
        for k in 0 ..< len(storage) / 4 { storage[k] = f32((k * 11) % 17) / 17; storage[len(storage) / 4 + k] = 0.1 }
    }
    vcr: Vcr = vcrDefault()
    vcr.enabled, vcr.wear, vcr.creases, vcr.back_tension, vcr.head_wear, vcr.scratches, vcr.mold, vcr.generation, vcr.flutter = true, 0.6, 0.8, 0.5, 0.7, 0.9, 0.8, 2, 0.5
    ctx: Context = {horizontal_scale = 1, frame = 3}
    fill(whole_storage[:])
    fill(part_storage[:])
    a: Rows = {width = width, count = count, y = whole_storage[0:plane], i = whole_storage[plane:2 * plane], q = whole_storage[2 * plane:3 * plane], scratch = whole_storage[3 * plane:]}
    passVcrRows(&ctx, &a, vcr, count)
    for from in ([]int{0, 7, 16}) {
        to: int = 7 if from == 0 else 16 if from == 7 else count
        b: Rows = {width = width, count = to - from, first = from, y = part_storage[from * width:to * width], i = part_storage[plane + from * width:plane + to * width],
                   q = part_storage[2 * plane + from * width:2 * plane + to * width], scratch = part_storage[3 * plane + from * width:3 * plane + to * width]}
        passVcrRows(&ctx, &b, vcr, count)
    }
    same: bool = true
    for k in 0 ..< 3 * plane { if whole_storage[k] != part_storage[k] { same = false } }
    testing.expect(t, same, "every row is decided by its own place and the frame")
}

@(test)
test_the_grain_of_a_worn_tape_has_the_measured_strength_and_ripple_at_any_width :: proc(t: ^testing.T) {
    testing.expect_value(t, VcrRippleFor(0, 640).innovation, 0)
    for width in ([?]int{320, 640, 1920}) {
        grain: VcrRipple = VcrRippleFor(12.25, width)
        rng: Rng = {3}
        line: [1920]f32
        sum, squares, neighbours, count: f64
        for _ in 0 ..< 200 {
            line = {}
            vcrRippleAdd(line[:width], grain, &rng)
            for x in 1 ..< width {
                v: f64 = f64(line[x])
                sum, squares, neighbours, count = sum + v, squares + v * v, neighbours + v * f64(line[x - 1]), count + 1
            }
        }
        std: f64 = math.sqrt(squares / count) * 255
        testing.expectf(t, abs(std - 12.25) < 0.6, "standard deviation at %d wide: %.2f", width, std)
        // NTSCRT: neighbours go against nothing at 320 (0.00), together at 640 (0.64) and 1920 (0.94)
        expected: f64 = -0.1 if width == 320 else 0.64 if width == 640 else 0.95
        testing.expectf(t, abs(neighbours / squares - expected) < 0.08, "neighbour correlation at %d wide: %.2f", width, neighbours / squares)
        testing.expectf(t, abs(sum / count) * 255 < 0.5, "no shift of the level at %d wide", width)
    }
}

@(test)
test_a_worn_tape_has_dropouts_with_no_flaws_set :: proc(t: ^testing.T) {
    WIDTH, HEIGHT :: 160, 240
    values: ControlValues = ControlDefaults()
    PresetRead(`{"version": 4, "glitch": {"enabled": true, "values": {"vcr": 1, "tape_wear": 0.6}}}`, &values)
    source: []f32 = make([]f32, WIDTH * HEIGHT * 4)
    result: []f32 = make([]f32, WIDTH * HEIGHT * 4)
    defer delete(source)
    defer delete(result)
    for i in 0 ..< len(source) { source[i] = 0.5 }
    settings: Settings = SettingsFromValues(values)
    storage: []f32 = make([]f32, WorkspaceFloats(WIDTH, HEIGHT, false, false, true))
    defer delete(storage)
    rows: int
    for frame in 0 ..< 8 {
        workspace: Workspace = WorkspaceMake(storage, WIDTH, HEIGHT, true)
        field: Field = FieldOf(settings.use_field, frame)
        for y in 0 ..< HEIGHT { FieldLoadRow(&workspace, field, y, source[y * WIDTH * 4:(y + 1) * WIDTH * 4]) }
        EffectRun(&workspace, &settings, field, frame, {1, 1})
        for y in 0 ..< HEIGHT { FieldStoreRow(&workspace, y, result[y * WIDTH * 4:(y + 1) * WIDTH * 4]) }
        for y in 0 ..< HEIGHT {
            strong: int
            for x in 0 ..< WIDTH { if abs(result[(y * WIDTH + x) * 4 + 1] - 0.5) > 0.42 { strong += 1 } }
            if strong >= 2 { rows += 1 }
        }
    }
    testing.expectf(t, rows > 0, "no dropout in eight frames of a worn tape")
}

@(test)
test_head_wear_and_tracking_weaken_the_signal_by_the_measured_amounts :: proc(t: ^testing.T) {
    vcr: Vcr = {enabled = true}
    std, chroma, _ := vcrSignalLoss(vcr, 0)
    testing.expect_value(t, std, 0)
    testing.expect_value(t, chroma, 1)
    // head wear: 4.38 of 255 at 0.6 in the mean over frames
    vcr.head_wear = 0.6
    sum: f32
    for frame in 0 ..< 400 {
        one, _, _ := vcrSignalLoss(vcr, frame)
        sum += one
    }
    testing.expectf(t, abs(sum / 400 - 4.38) < 0.2, "mean grain of head wear: %v", sum / 400)
    // tracking: the same to both sides, stronger at LP
    vcr = {enabled = true, tracking = 0.6}
    right, right_chroma, _ := vcrSignalLoss(vcr, 3)
    vcr.tracking = -0.6
    left, _, _ := vcrSignalLoss(vcr, 3)
    testing.expect_value(t, left, right)
    testing.expectf(t, abs(right - 9.45) < 0.01 && abs(right_chroma - 5.89) < 0.01, "tracking 0.6: %v and %v", right, right_chroma)
    vcr.speed = .LP
    slow, _, _ := vcrSignalLoss(vcr, 3)
    testing.expect(t, slow > 2 * right)
}

@(test)
test_dirt_on_the_head_and_wear_of_the_tape_multiply :: proc(t: ^testing.T) {
    vcr: Vcr = {enabled = true, head_dirt = 0.4}
    dirt, _, _ := vcrSignalLoss(vcr, 0)
    vcr.head_dirt, vcr.wear = 0, 0.4
    wear, _, _ := vcrSignalLoss(vcr, 0)
    vcr.head_dirt = 0.4
    both, _, db := vcrSignalLoss(vcr, 0)
    testing.expectf(t, dirt > 1 && dirt < 5 && both > 2 * math.sqrt(wear * wear + dirt * dirt) * 0.8 && db > 20, "dirt %v, wear %v, both %v (%v dB)", dirt, wear, both, db)
}

@(test)
test_a_weak_signal_clicks_and_a_good_one_does_not :: proc(t: ^testing.T) {
    vcr: Vcr = {enabled = true, wear = 0.6}
    testing.expect_value(t, VcrClicks(VcrClickBase(vcr, 0), 0), 0)
    vcr.head_dirt = 0.8
    clicks: f32 = VcrClicks(VcrClickBase(vcr, 0), 0)
    testing.expectf(t, clicks > 100 && clicks <= 6000, "a worn tape on a dirty head: %v dashes", clicks)
    testing.expect_value(t, VcrClicks(0, 40), 0)           // damage on a good signal is drawn as damage, not as clicks
    testing.expect(t, VcrClicks(18, 8) > VcrClicks(18, 0), "a film over a weak signal clicks")
    line: [640]f32
    for &value in line { value = 0.5 }
    rng: Rng
    VcrClickRow(line[:], 3, &rng)
    changed: int
    for value in line { if value != 0.5 { changed += 1; testing.expect(t, value == 0 || value == 1) } }
    testing.expectf(t, changed > 5 && changed < 60, "three dashes: %d samples", changed)
}


@(test)
test_the_spread_of_the_deck_is_that_of_its_pass :: proc(t: ^testing.T) {
    width, count :: 640, 200
    storage: []f32 = make([]f32, 4 * width * count, context.temp_allocator)
    for generation in 0 ..< 3 {
        for &v in storage { v = 0 }
        plane: int = width * count
        rows: Rows = {width = width, count = count, y = storage[0:plane], i = storage[plane:2 * plane], q = storage[2 * plane:3 * plane], scratch = storage[3 * plane:4 * plane]}
        for row in 0 ..< count { rows.y[row * width + 320] = 20 }       // a spike far above the grain
        vcr: Vcr = {enabled = true, seed = 1, generation = generation}
        ctx: Context = {horizontal_scale = 1}
        passVcrRows(&ctx, &rows, vcr, count)
        sum, centre, spread: f32
        response: [41]f32
        for row in 0 ..< count { for k in -20 ..= 20 { response[k + 20] += rows.y[row * width + 320 + k] } }
        for v, k in response { sum += v; centre += v * f32(k - 20) }
        centre /= sum
        for v, k in response { spread += v * (f32(k - 20) - centre) * (f32(k - 20) - centre) }
        spread /= sum
        expected: f32 = VcrLumaSpread(vcr, width)
        testing.expectf(t, abs(spread - expected) < 0.15 * expected + 0.3, "generation %d: measured %v, said %v", generation, spread, expected)
    }
}
