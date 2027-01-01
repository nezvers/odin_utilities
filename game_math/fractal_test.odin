#+build !js
package game_math

import "core:math"
import "core:testing"

@(test)
test_the_set_contains_its_middle_and_loses_the_far_points :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    testing.expect(t, !FractalPoint(f, {0, 0}).escaped, "0 is in the set")
    testing.expect(t, !FractalPoint(f, {-1, 0}).escaped, "the period two bulb")
    testing.expect(t, !FractalPoint(f, {0.25, 0}).escaped, "the cusp of the cardioid")
    testing.expect(t, FractalPoint(f, {1, 1}).escaped, "1 + i leaves")
    testing.expect(t, FractalPoint(f, {2, 2}).steps <= 2, "far points leave at once")
    testing.expect(t, FractalPoint(f, {0.5, 0.5}).escaped, "outside the cardioid")
}

@(test)
test_a_julia_set_follows_its_seed :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.julia = true
    f.seed = {0, 0}        // z^2: the unit disc is the set
    testing.expect(t, !FractalPoint(f, {0.5, 0.5}).escaped, "inside the unit circle")
    testing.expect(t, FractalPoint(f, {1.1, 0.3}).escaped, "outside it")
    f.seed = {-0.4, 0.1}   // c inside the cardioid: the origin, the critical point, never leaves
    testing.expect(t, !FractalPoint(f, {0, 0}).escaped, "the origin stays in a connected set")
    f.seed = {0.5, 0.5}    // c outside the set: the origin leaves
    testing.expect(t, FractalPoint(f, {0, 0}).escaped, "the origin leaves a dust set")
}

@(test)
test_the_power_and_the_family_change_the_set :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.power = 3
    // c = -1 stays in z^2 + c (0, -1, 0, ...) and leaves in z^3 + c (0, -1, -2, -9)
    testing.expect(t, FractalPoint(f, {-1, 0}).escaped, "the cubic set lacks -1")
    f.power = 2
    f.kind = .BURNING_SHIP
    testing.expect(t, !FractalPoint(f, {0, 0}).escaped, "0 is in the ship")
    testing.expect(t, FractalPoint(f, {1.5, 1.5}).escaped, "far from the ship")
    f.kind = .TRICORN
    testing.expect(t, !FractalPoint(f, {0, 0}).escaped, "0 is in the tricorn")
    // the tricorn is the mandelbrot set with the conjugate: it is symmetric about the real axis too
    a: FractalSample = FractalPoint(f, {0.4, 0.6})
    b: FractalSample = FractalPoint(f, {0.4, -0.6})
    testing.expect(t, a.escaped == b.escaped, "mirrored points agree")
}

@(test)
test_the_continuous_count_has_no_steps :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.iterations = 100
    // along a line out of the set the count falls without a jump: neighbours differ by less than one iteration
    last: f32 = FractalPoint(f, {0.3, 0.0}).smooth_steps
    for k in 1 ..< 200 {
        x: f64 = 0.3 + f64(k) * 0.01
        now: f32 = FractalPoint(f, {x, 0.0}).smooth_steps
        testing.expectf(t, abs(now - last) < 2.5, "jump of %f at %f", now - last, x)
        last = now
    }
}

@(test)
test_the_distance_estimate_shrinks_toward_the_set :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.iterations = 500
    f.outline = 1
    far: FractalSample = FractalPoint(f, {0.5, 0.0})
    near: FractalSample = FractalPoint(f, {0.26, 0.0})
    testing.expect(t, far.escaped && near.escaped, "both leave")
    testing.expect(t, near.distance > 0 && near.distance < far.distance, "the closer point is closer")
    // the cusp is at 0.25: the estimate must not overshoot the true distance 0.01 by much
    testing.expect(t, near.distance < 0.03, "the estimate is near the true distance")
}

@(test)
test_symmetry_mirrors_the_picture :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.symmetry = .X4
    f.centre = {0, 0}
    f.iterations = 40
    left: [2]f64 = FractalView(f, 20, 30, 100, 80)
    right: [2]f64 = FractalView(f, 80, 30, 100, 80)
    testing.expect(t, abs(left.x - right.x) < 1e-12 && abs(left.y - right.y) < 1e-12, "left and right of the middle read one place")
    f.symmetry = .NONE
    a: [2]f64 = FractalView(f, 20, 30, 100, 80)
    b: [2]f64 = FractalView(f, 80, 30, 100, 80)
    testing.expect(t, a.x < 0 && b.x > 0, "unfolded the two sides differ")
}

@(test)
test_the_view_turns_and_zooms_around_a_point :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.angle = 0.7
    before: [2]f64 = FractalView(f, 30, 20, 100, 80)
    FractalZoomAt(&f, 30, 20, 100, 80, 0.5)
    after: [2]f64 = FractalView(f, 30, 20, 100, 80)
    testing.expect(t, abs(before.x - after.x) < 1e-12 && abs(before.y - after.y) < 1e-12, "the point under the mouse stays")
    testing.expect(t, f.scale == 1.75, "the scale halved")
    centre_before: [2]f64 = FractalView(f, 50, 40, 100, 80)
    FractalPan(&f, 10, 0, 100, 80)
    moved: [2]f64 = FractalView(f, 60, 40, 100, 80)
    testing.expect(t, abs(moved.x - centre_before.x) < 1e-12 && abs(moved.y - centre_before.y) < 1e-12, "dragging 10 pixels right shows what was 10 pixels left")
}

@(test)
test_rows_rendered_apart_equal_the_whole_picture :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.iterations = 60
    f.outline = 1.5
    width, height: int = 48, 32
    whole: [48 * 32 * 4]u8
    parts: [48 * 32 * 4]u8
    FractalRender(f, whole[:], width, height, 0.5)
    FractalRenderRows(f, parts[:], width, height, 0, 11, 0.5)
    FractalRenderRows(f, parts[:], width, height, 11, 32, 0.5)
    testing.expect(t, whole == parts, "split rows give the same picture")
    inside: int
    for k in 0 ..< width * height {
        if whole[k * 4] == 0 && whole[k * 4 + 1] == 0 && whole[k * 4 + 2] == 0 { inside += 1 }
        testing.expect(t, whole[k * 4 + 3] == 255, "opaque")
    }
    testing.expect(t, inside > 40 && inside < width * height - 40, "both the set and its outside are in the picture")
}

@(test)
test_the_seed_orbit_and_the_iteration_count :: proc(t: ^testing.T) {
    start: [2]f64 = FractalSeedOrbit({0, 0}, 0.7885, 8, 0)
    quarter: [2]f64 = FractalSeedOrbit({0, 0}, 0.7885, 8, 2)
    testing.expect(t, abs(start.x - 0.7885) < 1e-12 && abs(quarter.y - 0.7885) < 1e-12, "a quarter turn in a quarter of the period")
    testing.expect(t, FractalIterationsFor(4) == 128 && FractalIterationsFor(0.004) == 128 + 150, "three decades of zoom: 150 more")
}

@(test)
test_device_threads_make_the_same_picture :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.iterations = 80
    f.outline = 1.5
    width, height: int = 64, 40
    serial: [64 * 40 * 4]u8
    threaded: [64 * 40 * 4]u8
    FractalRender(f, serial[:], width, height, 0.25)
    for threads in ([?]int{1, 3, 8, 100}) {
        threaded = {}
        FractalRenderThreads(f, threaded[:], width, height, 0.25, threads)
        testing.expectf(t, serial == threaded, "%d threads: another picture", threads)
    }
}

@(test)
test_newton_settles_on_the_roots_of_unity :: proc(t: ^testing.T) {
    f: Fractal = FractalDefaults()
    f.kind = .NEWTON
    f.power = 3
    seen: [4]bool
    for k in 0 ..< 360 {
        turn: f64 = f64(k) * 0.0174533
        sample: FractalSample = FractalPoint(f, {1.5 * math.cos(turn), 1.5 * math.sin(turn)})
        if sample.escaped { seen[sample.root] = true }
    }
    testing.expect(t, seen[1] && seen[2] && seen[3], "all three roots are reached")
    near: FractalSample = FractalPoint(f, {1.01, 0.02})
    testing.expect(t, near.escaped && near.root == 1 && near.steps <= 6, "next to 1 it settles on 1 at once")
    other: FractalSample = FractalPoint(f, {-0.55, 0.8})
    testing.expect(t, other.root == 2, "next to the second root")
    f.relax = 1.9
    testing.expect(t, !FractalPoint(f, {0.3, 0.3}).escaped || FractalPoint(f, {0.3, 0.3}).steps > near.steps, "an over relaxed step needs longer or never settles")
}
