package ui_timeline

import ui "../.."
import "core:math"

// The shapes of the curve between two points of an automation, as functions: x from 0 to 1 along the segment, the answer from 0 to 1 (the part of the way from the value of the first
// point to the value of the second). One function for everything that needs them: the line the lane draws, the value the program reads for a time (TimelineAutomationValue) and
// the audio thread's block renderer (timeline_automation.odin), so what is drawn is what plays.
//
// The shapes are cheap on purpose: no pow, no exp, no log. LINEAR and HOLD are free, SMOOTH is a cubic (two multiplies and a subtract more than linear), CURVE and S_CURVE are the
// rational functions of Schlick (the bias and the gain function): one division, always monotonic, the end points are exact, and a single number says how bent the curve is.

CurveShape :: enum u8 {
    LINEAR,             // a straight line
    HOLD,               // the value of the first point until the second one: a step
    SMOOTH,             // 3x^2 - 2x^3: slow at both ends, no bend to set
    CURVE,              // Schlick's bias: `curve` above 0 goes fast first and slows down (ease out), below 0 starts slowly and speeds up (ease in), 0 is a line
    S_CURVE,            // Schlick's gain: `curve` above 0 is steeper in the middle and flat at both ends, below 0 is flat in the middle, 0 is a line
    EXP,                // an exponential: `curve` above 0 grows slowly first and fast at the end (the way pitch and decibels are heard), below 0 the other way, 0 is a line (see CURVE_EXP_RANGE)
    HERMITE,            // a cubic with a slope at each end (the tangents of the points: TimelinePointTangents): the control points of a Bezier curve at a third of the width of the segment, two handles
    // The shapes that repeat: `curve` is not a bend but how many times (CurveCount: 1 to 30, growing with the square of `curve` so the small counts are easy to set).
    STAIRS,             // that many steps (at least 2) from the first value to the second
    SMOOTH_STAIRS,      // the same steps, each one eased
    PULSE,              // a square wave of that many cycles between the two values, below 0 it starts at the second value
    TRIANGLE,           // a line that goes there and back (an odd number of runs, so it ends at the second value)
    WAVE,               // the same with a cosine ease: a sine like wave
}

// The exponent of EXP at the limit of `curve`: the steepness e^8 is a factor of about 3000 between the end and the start of the curve (70 dB).
CURVE_EXP_RANGE :: f32(8)

// The slope at an end of a HERMITE segment is a part of the slope of the straight line between the points (1: that slope, 0: flat), kept within 0 .. TANGENT_LIMIT: with those the curve
// never goes below the first value or above the second one and never turns back (the monotone cubics of Fritsch and Carlson).
TANGENT_LIMIT :: f32(3)

CURVE_LIMIT :: f32(0.98)            // `curve` is kept within -CURVE_LIMIT .. CURVE_LIMIT: at 1 the bias is a jump

// The number a segment keeps for its shape (compute it once for a segment, it costs a division): the coefficient of Schlick's bias for CURVE, that of the shape number one minus it for S_CURVE
// (the gain is two such curves), 0 for the others. The bias of x for a shape number `a` in (0, 1) is x / ((1 / a - 2) * (1 - x) + 1): 0.5 is the identity, and it is the cheap form
// of x ^ (log a / log 0.5).
CurveCoefficient :: proc(shape: CurveShape, curve: f32) -> f32 {
    a: f32 = 0.5 + 0.5 * clamp(curve, -CURVE_LIMIT, CURVE_LIMIT)
    #partial switch shape {
    case .CURVE: return 1 / a - 2
    case .S_CURVE: return 1 / (1 - a) - 2
    case .EXP: return CURVE_EXP_RANGE * clamp(curve, -CURVE_LIMIT, CURVE_LIMIT)       // the exponent: (e^(c x) - 1) / (e^c - 1)
    case .STAIRS, .SMOOTH_STAIRS, .PULSE, .TRIANGLE, .WAVE:
        // the count, negative when `curve` is (the variant of a pulse)
        return f32(CurveCount(curve)) * (-1 if curve < 0 else 1)
    }
    return 0
}

// How many steps, cycles or runs a `curve` number means for the shapes that repeat (1 at 0, 30 at the limit).
CurveCount :: proc(curve: f32) -> int {
    c: f32 = clamp(curve, -CURVE_LIMIT, CURVE_LIMIT)
    return 1 + int(c * c * 31)
}

// Whether the `curve` number of a shape is a count (the shapes that repeat) and not a bend.
CurveIsCounted :: proc(shape: CurveShape) -> bool {
    return shape >= .STAIRS
}

// Whether a segment of the shape has a handle that sets its `curve` (a step has nothing to bend).
CurveHasHandle :: proc(shape: CurveShape) -> bool {
    return shape != .HOLD
}

CURVE_EXP_LINEAR :: f32(1e-4)       // an exponent this small is a line (the division by e^c - 1 would lose everything)

@(private)
bias :: proc(x: f32, coefficient: f32) -> f32 {
    return x / (coefficient * (1 - x) + 1)
}

// The cubic through (0, 0) and (1, 1) with the slopes `start` and `end` there: Horner's form, three multiplies and three adds. The same as 3x^2 - 2x^3 when both are 0, a line when both are 1.
CurveEvalTangents :: proc(start: f32, end: f32, x: f32) -> f32 {
    return ((start + end - 2) * x * x + (3 - 2 * start - end) * x + start) * x
}

// The shape at x (0 .. 1) with the coefficient of CurveCoefficient; `coefficient2` is the slope at the end of a HERMITE segment (`coefficient` is the one at the start).
CurveEvalCoefficient :: proc(shape: CurveShape, coefficient: f32, x: f32, coefficient2: f32 = 0) -> f32 {
    switch shape {
    case .HERMITE: return CurveEvalTangents(coefficient, coefficient2, x)
    case .LINEAR: return x
    case .HOLD: return 0 if x < 1 else 1
    case .SMOOTH: return x * x * (3 - 2 * x)
    case .CURVE: return bias(x, coefficient)
    case .S_CURVE:
        if x < 0.5 { return 0.5 * bias(2 * x, coefficient) }
        return 1 - 0.5 * bias(2 - 2 * x, coefficient)
    case .EXP:
        if abs(coefficient) < CURVE_EXP_LINEAR { return x }
        return (math.exp(coefficient * x) - 1) / (math.exp(coefficient) - 1)
    case .STAIRS:
        n: f32 = max(abs(coefficient), 2)
        return min(math.floor(x * n) / (n - 1), 1)
    case .SMOOTH_STAIRS:
        n: f32 = abs(coefficient)
        k: f32 = min(math.floor(x * n), n - 1)
        f: f32 = x * n - k
        return (k + f * f * (3 - 2 * f)) / n
    case .PULSE:
        if x >= 1 { return 1 }
        n: f32 = abs(coefficient)
        high: bool = x * n - math.floor(x * n) >= 0.5
        return 1 if high == (coefficient >= 0) else 0
    case .TRIANGLE, .WAVE:
        runs: f32 = 2 * abs(coefficient) - 1
        p: f32 = x * runs
        k: f32 = min(math.floor(p), runs - 1)
        f: f32 = p - k
        if shape == .WAVE { f = 0.5 - 0.5 * math.cos(math.PI * f) }
        return f if int(k) % 2 == 0 else 1 - f
    }
    return x
}

// The shape at x for a `curve` number (-1 .. 1); for many x of one segment use CurveCoefficient once and CurveEvalCoefficient.
CurveEval :: proc(shape: CurveShape, curve: f32, x: f32) -> f32 {
    return CurveEvalCoefficient(shape, CurveCoefficient(shape, curve), clamp(x, 0, 1))
}

// The next shape of a list a click cycles through.
CurveShapeNext :: proc(shape: CurveShape) -> CurveShape {
    switch shape {
    case .LINEAR: return .SMOOTH
    case .SMOOTH: return .CURVE
    case .CURVE: return .S_CURVE
    case .S_CURVE: return .EXP
    case .EXP: return .HERMITE
    case .HERMITE: return .STAIRS
    case .STAIRS: return .SMOOTH_STAIRS
    case .SMOOTH_STAIRS: return .PULSE
    case .PULSE: return .TRIANGLE
    case .TRIANGLE: return .WAVE
    case .WAVE: return .HOLD
    case .HOLD: return .LINEAR
    }
    return .LINEAR
}

// The line of a segment as straight pieces between the screen points `a` and `b` (the value and the time are mapped linearly onto the screen): HOLD is the corner, LINEAR one piece, the
// curved shapes as many pieces as their width allows (about every 4 pixels, at least 4, at most 64). Writes the points after `a` into `out` (so the line starts at `a`) and returns them.
CurveSegmentPoints :: proc(shape: CurveShape, curve: f32, a: ui.Vec2, b: ui.Vec2, out: []ui.Vec2, tangents: [2]f32 = {}) -> []ui.Vec2 {
    switch shape {
    case .HOLD:
        if len(out) < 2 { return out[:0] }
        out[0], out[1] = {b.x, a.y}, b
        return out[:2]
    case .LINEAR:
        if len(out) < 1 { return out[:0] }
        out[0] = b
        return out[:1]
    case .SMOOTH, .CURVE, .S_CURVE, .EXP, .HERMITE, .STAIRS, .SMOOTH_STAIRS, .PULSE, .TRIANGLE, .WAVE:
        // a counted shape needs a piece for every edge: at least 8 per cycle (a step or a pulse is cut at its edges by the sampling, which is fine for a line on a screen)
        pieces: int = clamp(int(abs(b.x - a.x) / 4), 4, 64)
        if CurveIsCounted(shape) { pieces = clamp(CurveCount(curve) * 8, pieces, len(out)) }
        pieces = min(pieces, len(out))
        coefficient: f32 = CurveCoefficient(shape, curve)
        if shape == .HERMITE { coefficient = clamp(tangents[0], 0, TANGENT_LIMIT) }
        second: f32 = clamp(tangents[1], 0, TANGENT_LIMIT)
        for i in 1 ..= pieces {
            x: f32 = f32(i) / f32(pieces)
            out[i - 1] = {a.x + (b.x - a.x) * x, a.y + (b.y - a.y) * CurveEvalCoefficient(shape, coefficient, x, second)}
        }
        return out[:pieces]
    }
    return out[:0]
}

// Where the handle that bends a segment is: a part of the way along the segment, and the part of the value that the curve has covered there (0 .. 1).
// CURVE and EXP: the handle sits where HALF of the change is done, and it is pulled ALONG the segment: pulled towards the end (right) the half is reached late, so the change is fast
// at the end; pulled towards the start (left) it is fast at the start. That is the same for a segment that rises and one that falls (before, the height of the handle told the bend,
// and a fall and a rise behaved opposite). The S shape has the handle a quarter of the way (at the middle it is always half way) and is pulled up and down, the counted shapes have it
// in the middle with the count as its height.
CurveHandle :: proc(shape: CurveShape, curve: f32) -> (along: f32, covered: f32) {
    // a counted shape: the handle is in the middle and its height is the count (more cycles higher), the position of the line there means nothing
    if CurveIsCounted(shape) { return 0.5, abs(clamp(curve, -CURVE_LIMIT, CURVE_LIMIT)) }
    if CurveHandleAlong(shape) { return curveHalfWay(shape, curve), 0.5 }
    along = 0.25 if shape == .S_CURVE else 0.5
    return along, CurveEvalCoefficient(shape, CurveCoefficient(shape, curve), along)
}

// Whether the handle of the shape is pulled along the segment (see CurveHandle) and not up and down.
CurveHandleAlong :: proc(shape: CurveShape) -> bool {
    return shape == .CURVE || shape == .EXP
}

// How far along the segment half of the change is done: Schlick's bias reaches 0.5 at (c + 1) / (c + 2) = (1 - curve) / 2, the exponential at ln((e^c + 1) / 2) / c.
@(private)
curveHalfWay :: proc(shape: CurveShape, curve: f32) -> f32 {
    k: f32 = clamp(curve, -CURVE_LIMIT, CURVE_LIMIT)
    if shape == .CURVE { return 0.5 - 0.5 * k }
    c: f32 = CURVE_EXP_RANGE * k
    if abs(c) < CURVE_EXP_LINEAR { return 0.5 }
    return math.ln((math.exp(c) + 1) * 0.5) / c
}

// The `curve` number for the handle at `pulled`: the part of the segment's width for CURVE and EXP (the inverse of CurveHandle), the part of the value covered for the others (at a quarter the
// gain is half of the opposite number).
CurveFromHandle :: proc(shape: CurveShape, pulled: f32) -> f32 {
    if CurveIsCounted(shape) { return clamp(pulled, 0, CURVE_LIMIT) }
    if shape == .CURVE { return clamp(1 - 2 * pulled, -CURVE_LIMIT, CURVE_LIMIT) }
    if shape == .EXP {
        // the half way point grows with the number: a bisection (only a dragged handle asks)
        low, high: f32 = -CURVE_LIMIT, CURVE_LIMIT
        for _ in 0 ..< 24 {
            middle: f32 = (low + high) * 0.5
            if curveHalfWay(.EXP, middle) < pulled { low = middle } else { high = middle }
        }
        return (low + high) * 0.5
    }
    if shape == .S_CURVE { return clamp(1 - 4 * pulled, -CURVE_LIMIT, CURVE_LIMIT) }
    return clamp(2 * pulled - 1, -CURVE_LIMIT, CURVE_LIMIT)
}

// The handles of a segment between the screen points `a` and `b`, for a style to draw and a widget to pick: one for the shapes that bend (CurveHandle), two for HERMITE (the control points of
// the Bezier curve it is: a third of the way along, at the height the slope gives), none for a step. `tangents` are the slope that leaves `a` and the slope that arrives at `b`.
CurveHandles :: proc(shape: CurveShape, curve: f32, tangents: [2]f32, a: ui.Vec2, b: ui.Vec2) -> (positions: [2]ui.Vec2, count: int) {
    if !CurveHasHandle(shape) { return }
    if shape == .HERMITE {
        third: f32 = (b.x - a.x) / 3
        positions[0] = {a.x + third, a.y + clamp(tangents[0], 0, TANGENT_LIMIT) * (b.y - a.y) / 3}
        positions[1] = {b.x - third, b.y - clamp(tangents[1], 0, TANGENT_LIMIT) * (b.y - a.y) / 3}
        return positions, 2
    }
    along, covered := CurveHandle(shape, curve)
    positions[0] = {a.x + (b.x - a.x) * along, a.y + (b.y - a.y) * covered}
    return positions, 1
}
