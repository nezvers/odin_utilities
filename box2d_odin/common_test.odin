#+build !js
package box2d_odin

import b2 "vendor:box2d"
import "core:sync"
import "core:testing"

// Box2D keeps world creation and the random generator in global state, so tests that use them take turns
@(private)
test_box2d_lock: sync.Mutex

@(test)
test_position_conversion_round_trip :: proc(t: ^testing.T) {
    size: Vec2 = {4, 6}
    center: b2.Vec2 = pos_to_b2({10, 20}, size)
    testing.expect_value(t, center, b2.Vec2{12, -23})                                      // the centre of the rectangle, y flipped
    testing.expect_value(t, b2_to_pos(center, size), Vec2{10, 20})                         // and back to the corner

    testing.expect_value(t, b2_to_pos(pos_to_b2({-3, 7}, {10, 2}), {10, 2}), Vec2{-3, 7})
    testing.expect_value(t, b2_to_pos(pos_to_b2({5, 5}, {}), {}), Vec2{5, 5})              // a point has no size to account for
}
