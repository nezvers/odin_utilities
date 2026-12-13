#+build !js
package game_math

import "core:math"
import "core:testing"

// --- Tests ---

@(private="file")
simulate :: proc(params: DampedSpringMotionParams, start, target: f32, steps: int) -> (position: f32, peak: f32) {
    params := params
    position = start
    velocity: f32
    peak = start
    for _ in 0 ..< steps {
        UpdateDampedSpringMotion(&position, &velocity, target, &params)
        peak = max(peak, position)
    }
    return
}

@(test)
test_exp_decay_is_frame_rate_independent :: proc(t: ^testing.T) {
    testing.expect_value(t, ExpDecay(f32(10), 0, 5, 0), f32(10))
    testing.expect(t, abs(ExpDecay(f32(10), 0, math.ln(f32(2)), 1) - 5) < 1e-4, "half way after one half-life")
    once: f32 = ExpDecay(f32(10), 0, 3, 1)
    twice: f32 = ExpDecay(ExpDecay(f32(10), 0, 3, 0.5), 0, 3, 0.5)
    testing.expect(t, abs(once - twice) < 1e-5)
}

@(test)
test_inertia_spring_settles :: proc(t: ^testing.T) {
    position, velocity: f32 = 0, 0
    for _ in 0 ..< 600 { InertiaSpring(&position, &velocity, 10, 1, 20, 1.0 / 60) }
    testing.expect(t, abs(position - 10) < 0.05, "arrives at the target")
    testing.expect(t, abs(velocity) < 0.05, "and stops there")
}

@(test)
test_box2d_spring_damper :: proc(t: ^testing.T) {
    testing.expect_value(t, SpringDamper(2, 0.5, 0, 0, 1.0 / 60), f32(0))         // at rest on the target
    testing.expect(t, SpringDamper(2, 0.5, 1, 0, 1.0 / 60) < 0, "pushed back toward the target")
    testing.expect(t, SpringDamper(2, 0.5, -1, 0, 1.0 / 60) > 0)

    length, velocity: f32 = 3, 0
    for _ in 0 ..< 600 {
        velocity = SpringDamper(1, 1, length - 1, velocity, 1.0 / 60)
        length += velocity / 60
    }
    testing.expect(t, abs(length - 1) < 0.01, "a critically damped spring settles on its rest length")
}

@(test)
test_damped_spring_params_edge_cases :: proc(t: ^testing.T) {
    params: DampedSpringMotionParams
    CalcDampedSpringMotionParams(&params, 0.1, 0, 1)                               // no frequency: nothing moves
    testing.expect_value(t, params.posPosCoef, f32(1))
    testing.expect_value(t, params.velVelCoef, f32(0))

    for ratio in ([]f32{0.3, 1, 3}) {
        CalcDampedSpringMotionParams(&params, 0, 10, ratio)                        // no time passed: identity
        testing.expect(t, abs(params.posPosCoef - 1) < 1e-5 && abs(params.velVelCoef - 1) < 1e-5)
        testing.expect(t, abs(params.posVelCoef) < 1e-5 && abs(params.velPosCoef) < 1e-5)
    }
}

@(test)
test_damped_spring_regimes :: proc(t: ^testing.T) {
    params: DampedSpringMotionParams

    CalcDampedSpringMotionParams(&params, 1.0 / 60, 10, 1)                         // critically damped
    position, peak := simulate(params, 0, 1, 600)
    testing.expect(t, abs(position - 1) < 1e-3, "critical: arrives")
    testing.expect(t, peak <= 1 + 1e-4, "critical: never overshoots")

    CalcDampedSpringMotionParams(&params, 1.0 / 60, 10, 3)                         // over damped
    position, peak = simulate(params, 0, 1, 1200)
    testing.expect(t, abs(position - 1) < 1e-3, "over damped: arrives")
    testing.expect(t, peak <= 1 + 1e-4, "over damped: never overshoots")

    CalcDampedSpringMotionParams(&params, 1.0 / 60, 10, 0.2)                       // under damped
    position, peak = simulate(params, 0, 1, 1200)
    testing.expect(t, abs(position - 1) < 1e-3, "under damped: arrives")
    testing.expect(t, peak > 1.2, "under damped: overshoots")
}

@(test)
test_damped_spring_matches_closed_form :: proc(t: ^testing.T) {
    // the stepped spring and the analytic solution describe the same motion
    omega: f32 = 8
    cases: []struct { ratio: f32, category: SpringCategory } = {
        {0.25, .UnderdampedUnstable},
        {1, .CriticallyDamped},
        {2.5, .Overdamped},
    }
    for c in cases {
        params: DampedSpringMotionParams
        CalcDampedSpringMotionParams(&params, 1.0 / 60, omega, c.ratio)
        position: f32 = 1                                                          // one unit away from the target at 0
        velocity: f32 = 0
        for _ in 0 ..< 30 { UpdateDampedSpringMotion(&position, &velocity, 0, &params) }

        closed: SpringParams = {k = omega * omega, m = 1, zeta = c.ratio, omega = omega, category = c.category}
        expected: f32 = SpringMaddHattPatt(&closed, 0.5, 1, 0)
        testing.expect(t, abs(position - expected) < 1e-3, "same position after half a second")
    }
}

@(test)
test_spring_closed_form_starts_at_x0 :: proc(t: ^testing.T) {
    for category in SpringCategory {
        zeta: f32 = 0.5
        if category == .CriticallyDamped { zeta = 1 }
        if category == .Overdamped { zeta = 2 }
        if category == .UndampedFrictionless { zeta = 0 }
        params: SpringParams = {k = 100, m = 1, zeta = zeta, omega = 10, category = category}
        testing.expect(t, abs(SpringMaddHattPatt(&params, 0, 2, 0) - 2) < 1e-4, "the spring starts at x0")
    }
    frictionless: SpringParams = {k = 100, m = 1, zeta = 0, omega = 10, category = .UndampedFrictionless}
    testing.expect(t, abs(SpringMaddHattPatt(&frictionless, math.TAU / 10, 2, 0) - 2) < 1e-3, "and comes back after one period")
}
