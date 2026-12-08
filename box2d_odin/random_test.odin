#+build !js
package box2d_odin

import "core:sync"
import "core:testing"

// --- Tests ---

@(test)
test_random_is_deterministic_and_in_range :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    RandomReset()
    first: [8]i32
    for &value in first { value = RandomInt() }
    RandomReset()
    for value in first { testing.expect_value(t, RandomInt(), value) }                     // the same sequence after a reset

    for _ in 0 ..< 2000 {
        value: i32 = RandomInt()
        testing.expect(t, value >= 0 && value <= RAND_LIMIT)
        ranged: i32 = RandomIntRange(-3, 4)
        testing.expect(t, ranged >= -3 && ranged <= 4)
        unit: f32 = RandomFloat()
        testing.expect(t, unit >= -1 && unit <= 1)
        spread: f32 = RandomFloatRange(2, 5)
        testing.expect(t, spread >= 2 && spread <= 5)
        point: Vec2 = RandomVec2(-1, 1)
        testing.expect(t, point.x >= -1 && point.x <= 1 && point.y >= -1 && point.y <= 1)
    }

    RandomReset()
    seen: map[i32]bool
    defer delete(seen)
    for _ in 0 ..< 500 { seen[RandomIntRange(1, 6)] = true }
    testing.expect_value(t, len(seen), 6)                                                  // every face of the die shows up
    RandomReset()
}
