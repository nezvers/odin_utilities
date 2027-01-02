#+build !js
package render_karl2d

import "core:testing"

// The steps of the governor (governor.odin); a separate file because core:testing does not build for the web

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
    // a feature that was taken away stays away until its retry period has passed
    g = {step = 2, level = 1, retry = GOVERN_RETRY, gap = GOVERN_RETRY}
    for _ in 0 ..< GOVERN_RETRY - 1 { testing.expect(t, !GovernDecide(&g, 5)) }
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

@(test)
test_a_feature_that_was_taken_comes_back_when_its_trial_frame_fits :: proc(t: ^testing.T) {
    g: Govern = {step = 3, level = 2, retry = GOVERN_RETRY, gap = GOVERN_RETRY}
    for _ in 0 ..< GOVERN_RETRY - 1 { testing.expect(t, !GovernDecide(&g, 40) && !g.trial) }
    testing.expect(t, !GovernDecide(&g, 40))
    testing.expect(t, g.trial, "the try is asked for")
    testing.expect_value(t, GovernLevel(&g), 1)          // the occlusion is drawn for the timed frame that comes
    testing.expect(t, GovernDecide(&g, 60), "a frame under the budget keeps it")
    testing.expect_value(t, g.level, 1)
    testing.expect(t, !g.trial)
    testing.expect_value(t, GovernLevel(&g), 1)
}

@(test)
test_a_trial_that_is_too_slow_is_tried_again_twice_as_late :: proc(t: ^testing.T) {
    g: Govern = {step = 3, level = 1, retry = 1, gap = GOVERN_RETRY}
    testing.expect(t, !GovernDecide(&g, 40))
    testing.expect(t, g.trial)
    testing.expect(t, !GovernDecide(&g, 300), "over the budget: nothing changes")
    testing.expect_value(t, g.level, 1)
    testing.expect_value(t, GovernLevel(&g), 1)
    testing.expect_value(t, g.retry, 2 * GOVERN_RETRY)
    // the gap is capped
    for _ in 0 ..< 10 {
        g.retry, g.trial = 1, false
        GovernDecide(&g, 40)
        GovernDecide(&g, 300)
    }
    testing.expect_value(t, g.gap, GOVERN_RETRY_MAX)
}
