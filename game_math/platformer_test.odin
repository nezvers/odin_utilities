#+build !js
package cool_math

import "core:math"
import "core:testing"

// --- Tests ---

@(private="file")
near :: proc(a, b: f32, epsilon: f32 = 1e-5) -> bool {
    return abs(a - b) <= epsilon
}

@(test)
test_platformer_formulas_are_consistent :: proc(t: ^testing.T) {
    gravity, height: f32 = 20, 3
    impulse: f32 = get_impulse_height(gravity, height)
    testing.expect(t, near(impulse, math.sqrt(f32(120))))
    testing.expect(t, near(get_height(impulse, gravity), height, 1e-4), "the height of that impulse is the height it came from")

    rise_time: f32 = get_time(impulse, gravity)                      // up and down
    testing.expect(t, near(rise_time, 2 * impulse / gravity))
    testing.expect(t, near(get_gravity_time(impulse, rise_time), gravity, 1e-4), "gravity from the impulse and the time")
    testing.expect(t, near(get_impulse_time(gravity, rise_time), impulse, 1e-4), "impulse from the gravity and the time")
}
