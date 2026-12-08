#+build !js
package box2d_odin

import b2 "vendor:box2d"
import "core:sync"
import "core:testing"

// --- Tests ---

@(test)
test_parse_path_absolute_and_relative :: proc(t: ^testing.T) {
    points: [8]Vec2
    count: int = ParsePath("M 0,0 L 10,0 V 5 H 2 h -2 z", {}, points[:], 1, false)
    testing.expect_value(t, count, 5)
    testing.expect_value(t, points[0], Vec2{0, 0})
    testing.expect_value(t, points[1], Vec2{10, 0})
    testing.expect_value(t, points[2], Vec2{10, -5})                                       // the y axis is flipped
    testing.expect_value(t, points[3], Vec2{2, -5})
    testing.expect_value(t, points[4], Vec2{0, -5})

    relative: int = ParsePath("m 1,1 l 2,0 v 3", {}, points[:], 1, false)                  // relative moves add up
    testing.expect_value(t, relative, 3)
    testing.expect_value(t, points[2], Vec2{3, -4})
}

@(test)
test_parse_path_scale_offset_reverse_and_capacity :: proc(t: ^testing.T) {
    points: [8]Vec2
    count: int = ParsePath("M 1,2 L 3,4", {10, 20}, points[:], 0.5, false)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, points[0], Vec2{5.5, -11})                                     // scale * (point + offset)
    testing.expect_value(t, points[1], Vec2{6.5, -12})

    reversed: int = ParsePath("M 1,0 L 2,0 L 3,0", {}, points[:], 1, true)
    testing.expect_value(t, reversed, 3)
    testing.expect_value(t, points[0].x, f32(3))
    testing.expect_value(t, points[2].x, f32(1))

    tiny: [2]Vec2
    testing.expect_value(t, ParsePath("M 0,0 L 1,0 L 2,0 L 3,0", {}, tiny[:], 1, false), 2)   // stops at the buffer end
    testing.expect_value(t, ParsePath("", {}, points[:], 1, false), 0)
    testing.expect_value(t, ParsePath("Q 1,1", {}, points[:], 1, false), 0)                // unsupported command
}

@(test)
test_random_polygon_is_convex_and_valid :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    RandomReset()
    for _ in 0 ..< 50 {
        polygon: b2.Polygon = RandomPolygon(2)
        testing.expect(t, polygon.count >= 3 && polygon.count <= b2.MAX_POLYGON_VERTICES)
        testing.expect(t, b2.ComputePolygonMass(polygon, 1).mass > 0, "a real polygon with area")
    }
    RandomReset()
}
