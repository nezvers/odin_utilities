package splats

import "core:math"

// How many splats to draw: the front of the importance order (SplatsOrder), sized each frame from the time the last frame took.
// A proportional controller on the count, not a fixed number: the cost of a frame depends on the view (a splat that is off screen
// costs a few instructions, a big one costs its whole fill), so the same count is cheap from one side and dear from another.
// dcsplat measures the chip's render time each frame and draws as many splats as fit 15 fps; this is that loop with the damping
// it needs to not hunt.
//
// Limits: it sees only the time you give it (one number a frame): it cannot tell the CPU part from the GPU part; a time with
// large spikes (a window that was moved, a load) moves the count by at most one step.

BUDGET_GROW :: 1.25    // most the count rises in one frame
BUDGET_SHRINK :: 0.5   // most it falls in one frame
BUDGET_DEADBAND :: 0.04 // within this fraction of the target the count stays (no hunting)

Budget :: struct {
    count:     int,    // splats to draw this frame
    minimum:   int,
    maximum:   int,
    target_ms: f32,
}

BudgetMake :: proc(target_ms: f32, minimum, maximum: int, start: int) -> Budget {
    assert(minimum >= 1 && maximum >= minimum && target_ms > 0)
    return Budget{count = clamp(start, minimum, maximum), minimum = minimum, maximum = maximum, target_ms = target_ms}
}

// Takes the time the frame with `b.count` splats took and returns the count for the next one. The change is the square root of
// target / measured (the time is about proportional to the count, a full correction would overshoot on a noisy time), limited
// to BUDGET_GROW and BUDGET_SHRINK, and none inside the dead band.
BudgetUpdate :: proc(b: ^Budget, measured_ms: f32) -> int {
    ratio: f32 = BUDGET_GROW
    if measured_ms > 1e-6 {
        ratio = min(math.sqrt(b.target_ms / measured_ms), BUDGET_GROW)
    }
    ratio = max(ratio, BUDGET_SHRINK)
    if abs(measured_ms / b.target_ms - 1) > BUDGET_DEADBAND {
        next: int = int(f32(b.count) * ratio)
        // A count that cannot move (a rounding at small counts) still takes one step toward the target.
        if next == b.count {
            next += 1 if ratio > 1 else -1
        }
        b.count = clamp(next, b.minimum, b.maximum)
    }
    return b.count
}
