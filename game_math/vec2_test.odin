#+build !js
package game_math

import "core:math"
import "core:testing"

// --- Tests ---

@(private="file")
near :: proc(a, b: f32, epsilon: f32 = 1e-5) -> bool {
    return abs(a - b) <= epsilon
}

@(test)
test_vec2_measures :: proc(t: ^testing.T) {
    v: [2]f32 = {3, 4}
    testing.expect_value(t, Vec2Mag(v), f32(5))
    testing.expect_value(t, Vec2Mag2(v), f32(25))
    testing.expect_value(t, Vec2Mag2([2]int{3, 4}), 25)
    testing.expect_value(t, Vec2Area([2]int{3, 4}), 12)
    testing.expect_value(t, Vec2Sign([2]f32{-2, 0}), [2]f32{-1, 0})
    testing.expect_value(t, Vec2Abs([2]int{-2, 5}), [2]int{2, 5})
    testing.expect(t, near(Vec2Angle([2]f32{0, 2}), math.PI / 2))
    testing.expect_value(t, Vec2Dot([2]f32{1, 2}, [2]f32{3, 4}), f32(11))
    testing.expect_value(t, Vec2Cross([2]f32{1, 0}, [2]f32{0, 1}), f32(1))         // counter clockwise is positive
    testing.expect_value(t, Vec2Cross([2]f32{0, 1}, [2]f32{1, 0}), f32(-1))
    testing.expect_value(t, Vec2Equal([2]int{1, 2}, [2]int{1, 2}), true)
    testing.expect_value(t, Vec2Equal([2]int{1, 2}, [2]int{1, 3}), false)
}

@(test)
test_vec2_construction_and_rounding :: proc(t: ^testing.T) {
    n: [2]f32 = Vec2Norm([2]f32{0, 5})
    testing.expect(t, near(n.x, 0) && near(n.y, 1))
    testing.expect(t, near(Vec2Mag(Vec2Norm([2]f32{3, 4})), 1))
    testing.expect_value(t, Vec2Perp([2]int{2, 5}), [2]int{-5, 2})
    testing.expect_value(t, Vec2Floor([2]f32{1.7, -1.2}), [2]f32{1, -2})
    testing.expect_value(t, Vec2Ceil([2]f32{1.2, -1.7}), [2]f32{2, -1})
    testing.expect_value(t, Vec2Round([2]f32{1.5, -1.4}), [2]f32{2, -1})

    r: [2]f32 = Vec2Rotate([2]f32{1, 0}, math.PI / 2)
    testing.expect(t, near(r.x, 0) && near(r.y, 1), "a quarter turn counter clockwise")
    testing.expect(t, near(Vec2Mag(Vec2Rotate([2]f32{3, 4}, 1.234)), 5), "rotation keeps the length")
}

@(test)
test_vec2_angles_and_coordinates :: proc(t: ^testing.T) {
    testing.expect(t, near(Vec2AngleTo([2]f32{1, 0}, [2]f32{0, 1}), math.PI / 2))
    testing.expect(t, near(Vec2AngleTo([2]f32{0, 1}, [2]f32{1, 0}), -math.PI / 2))
    testing.expect(t, near(Vec2AngleToPoint([2]f32{1, 1}, [2]f32{1, 5}), math.PI / 2))

    polar: [2]f32 = Vec2Polar([2]f32{0, 2})
    testing.expect(t, near(polar.x, 2) && near(polar.y, math.PI / 2))
    cartesian: [2]f32 = Vec2Cartisian([2]f32{2, math.PI / 2})
    testing.expect(t, near(cartesian.x, 0) && near(cartesian.y, 2))
    back: [2]f32 = Vec2Cartisian(Vec2Polar([2]f32{-3, 4}))
    testing.expect(t, near(back.x, -3) && near(back.y, 4), "polar and back")
}

@(test)
test_vec2_clamp_lerp_and_projection :: proc(t: ^testing.T) {
    testing.expect_value(t, Vec2Max([2]int{1, 9}, [2]int{4, 2}), [2]int{4, 9})
    testing.expect_value(t, Vec2Min([2]int{1, 9}, [2]int{4, 2}), [2]int{1, 2})
    testing.expect_value(t, Vec2Clamp([2]int{-5, 50}, [2]int{0, 0}, [2]int{10, 10}), [2]int{0, 10})
    testing.expect_value(t, Vec2Lerp([2]f32{0, 10}, [2]f32{10, 20}, 0.5), [2]f32{5, 15})
    testing.expect_value(t, Vec2Project([2]f32{3, 4}, [2]f32{2, 0}), [2]f32{3, 0})
}

@(test)
test_vec2_reflect_bounce_slide_limit :: proc(t: ^testing.T) {
    normal: [2]f32 = {0, 1}
    incident: [2]f32 = {1, -1}
    testing.expect_value(t, Vec2Reflect(incident, normal), [2]f32{-1, -1})      // 2(v.n)n - v, the mirror image through the normal
    testing.expect_value(t, Vec2Bounce(incident, normal), [2]f32{1, 1})         // a ball hitting a floor keeps its x and flips its y
    testing.expect_value(t, Vec2Slide([2]f32{3, -2}, normal), [2]f32{3, 0})     // the part along the surface

    limited: [2]f32 = Vec2LimitLength([2]f32{6, 8}, 5)
    testing.expect(t, near(limited.x, 3) && near(limited.y, 4))
    testing.expect_value(t, Vec2LimitLength([2]f32{3, 4}, 10), [2]f32{3, 4})     // shorter than the limit: unchanged
    testing.expect_value(t, Vec2LimitLength([2]f32{0, 0}, 1), [2]f32{0, 0})
}

@(test)
test_vec2_constrain_distance :: proc(t: ^testing.T) {
    // a stick held inside its radius follows the pointer, outside it stays on the ring
    testing.expect_value(t, Vec2ConstrainDistance({1, 0}, {0, 0}, 5), [2]f32{1, 0})
    testing.expect_value(t, Vec2ConstrainDistance({10, 0}, {0, 0}, 5), [2]f32{5, 0})
    testing.expect_value(t, Vec2ConstrainDistance({13, 4}, {10, 0}, 5), [2]f32{13, 4})
}
