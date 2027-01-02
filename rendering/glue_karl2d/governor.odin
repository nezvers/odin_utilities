package render_karl2d

import "core:testing"

// The governor of the 3D scene on a slow GPU (Android). A phone's GPU runs a frame as one job (the Mali-T830 of the test phone: 0.4 to 0.9 s
// for a 1080p frame of the Scene demo), and its kernel driver restarted the whole phone when the program was killed while such a job ran. So
// a frame is timed now and then between two exact GPU waits (`GpuWaitFor`), and `GovernDecide` takes a step when it is over the budget:
// the drawn side length first (every stage costs about the square of it), then MSAA, then the occlusion. A frame far under the budget
// goes back up a scale step (when no feature was taken away; what MSAA and the occlusion cost is not known without drawing them).

GOVERN_MS :: 100.0          // the budget of a frame
GOVERN_EVERY :: 16          // frames between two timed frames
GOVERN_WARM :: 32           // frames before the first one: programs compile, targets are made
GOVERN_SETTLE :: 3          // frames after a step before the next timed one (the new targets are made in the first)
GOVERN_RECOVER :: 4         // timed frames at one step before a way back up is tried
GOVERN_BACK :: 0.7          // go back up when the frame would cost less than this part of the budget at the bigger scale
GOVERN_SCALES :: [4]f32{1, 0.7, 0.5, 0.35}

Govern :: struct {
    step:   int,    // index of GOVERN_SCALES
    level:  int,    // 0: as asked, 1: without MSAA, 2: without MSAA and without the occlusion
    wait:   int,    // frames until the next timed one (0 at first: GOVERN_WARM is counted from the start)
    timed:  int,    // timed frames since the last change
    frames: int,
}

// Counts a frame and answers whether this one is to be timed
GovernFrame :: proc(g: ^Govern) -> bool {
    g.frames += 1
    if g.frames <= GOVERN_WARM { return false }
    if g.wait > 0 {
        g.wait -= 1
        return false
    }
    g.wait = GOVERN_EVERY - 1
    return true
}

// The side length over the view's that the governor asks for now
GovernScale :: proc(g: ^Govern) -> f32 {
    scales: [4]f32 = GOVERN_SCALES
    return scales[g.step]
}

// `ms`: the exact time of a timed frame. Takes a step down or up when that is due; answers whether the settings changed
GovernDecide :: proc(g: ^Govern, ms: f64) -> (changed: bool) {
    scales: [4]f32 = GOVERN_SCALES
    g.timed += 1
    if ms > GOVERN_MS {
        if g.step < len(scales) - 1 {
            g.step += 1
        } else if g.level < 2 {
            g.level += 1
        } else {
            return false
        }
        g.timed = 0
        g.wait = GOVERN_SETTLE
        return true
    }
    if g.level == 0 && g.step > 0 && g.timed >= GOVERN_RECOVER {
        ratio: f64 = f64(scales[g.step - 1] / scales[g.step])
        if ms * ratio * ratio < GOVERN_MS * GOVERN_BACK {
            g.step -= 1
            g.timed = 0
            g.wait = GOVERN_SETTLE
            return true
        }
    }
    return false
}

@(test)
test_the_governor_takes_scale_steps_then_msaa_then_the_occlusion :: proc(t: ^testing.T) {
    g: Govern
    for expected in ([?][2]int{{1, 0}, {2, 0}, {3, 0}, {3, 1}, {3, 2}}) {
        testing.expect(t, GovernDecide(&g, 400), "a frame over the budget takes a step")
        testing.expect_value(t, [2]int{g.step, g.level}, expected)
    }
    testing.expect(t, !GovernDecide(&g, 400), "nothing is left to take away")
    testing.expect_value(t, GovernScale(&g), 0.35)
}

@(test)
test_the_governor_goes_back_up_only_when_the_bigger_frame_fits :: proc(t: ^testing.T) {
    g: Govern = {step = 2}
    // at 0.5 a frame of 40 ms would cost 40 * (0.7 / 0.5)^2 = 78 ms at 0.7: over 70 % of the budget, stay
    for _ in 0 ..< GOVERN_RECOVER + 2 { testing.expect(t, !GovernDecide(&g, 40)) }
    testing.expect_value(t, g.step, 2)
    // 30 ms would cost 59 ms: back up, but not before GOVERN_RECOVER timed frames at the step
    g = {step = 2}
    for _ in 0 ..< GOVERN_RECOVER - 1 { testing.expect(t, !GovernDecide(&g, 30)) }
    testing.expect(t, GovernDecide(&g, 30))
    testing.expect_value(t, g.step, 1)
    // a feature that was taken away stays away
    g = {step = 2, level = 1}
    for _ in 0 ..< GOVERN_RECOVER + 2 { testing.expect(t, !GovernDecide(&g, 5)) }
    testing.expect_value(t, g.step, 2)
}

@(test)
test_the_governor_times_a_frame_every_so_often_and_settles_after_a_step :: proc(t: ^testing.T) {
    g: Govern
    timed: int
    for _ in 0 ..< GOVERN_WARM + 3 * GOVERN_EVERY { if GovernFrame(&g) { timed += 1 } }
    testing.expect_value(t, timed, 3)
    testing.expect(t, GovernDecide(&g, 500))
    gap: int
    for !GovernFrame(&g) { gap += 1 }
    testing.expect_value(t, gap, GOVERN_SETTLE)
}
