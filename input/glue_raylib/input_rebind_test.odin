#+build !js
package input_raylib

import "core:testing"

// --- Tests ---

@(test)
test_axis_sign_and_index :: proc(t: ^testing.T) {
    testing.expect_value(t, CalculateAxisSign(0.9), i8(1))
    testing.expect_value(t, CalculateAxisSign(-0.9), i8(-1))
    testing.expect_value(t, CalculateAxisSign(0.3), i8(0))                                 // inside the dead zone
    testing.expect_value(t, CalculateAxisSign(-0.5), i8(0))                                // the edge belongs to the dead zone
    testing.expect_value(t, CalculateAxisSign(0), i8(0))

    testing.expect_value(t, GetAxisIndex(0, 0), i32(0))
    testing.expect_value(t, GetAxisIndex(0, 5), i32(5))
    testing.expect_value(t, GetAxisIndex(1, 0), i32(AXIS_COUNT))
    testing.expect_value(t, GetAxisIndex(3, 5), i32(DEVICE_COUNT * AXIS_COUNT - 1))        // the last slot of the state arrays
}
