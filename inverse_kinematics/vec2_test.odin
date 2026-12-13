#+build !js
package fabrik

import "core:testing"

// --- Tests ---

@(test)
test_fabrik_vec2 :: proc(t: ^testing.T) {
    testing.expect_value(t, vec2_mag({3, 4}), f32(5))
    testing.expect_value(t, vec2_mag2({3, 4}), f32(25))
    normal: vec2 = vec2_norm({0, 7})
    testing.expect_value(t, normal, vec2{0, 1})

    // a stick held inside its radius follows the pointer, outside it stays on the ring
    testing.expect_value(t, vec2_constrain_distance({1, 0}, {0, 0}, 5), vec2{1, 0})
    testing.expect_value(t, vec2_constrain_distance({10, 0}, {0, 0}, 5), vec2{5, 0})
    testing.expect_value(t, vec2_constrain_distance({13, 4}, {10, 0}, 5), vec2{13, 4})
}
