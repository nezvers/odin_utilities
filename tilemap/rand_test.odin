#+build !js
package tilemap

import "core:testing"

// --- Tests ---

@(test)
test_rnd_is_repeatable :: proc(t: ^testing.T) {
    a, b: u32 = 42, 42
    for _ in 0 ..< 16 { testing.expect_value(t, rnd(&a), rnd(&b)) }
    testing.expect_value(t, a, b)
    testing.expect(t, a != 42, "the seed is advanced")

    first, second: u32 = 1, 2
    testing.expect(t, rnd(&first) != rnd(&second), "different seeds, different numbers")
}

@(test)
test_rnd_int_range :: proc(t: ^testing.T) {
    seed: u32 = 7
    counts: [5]int
    for _ in 0 ..< 1000 {
        value: int = rnd_int(&seed, 2, 7)
        testing.expect(t, value >= 2 && value < 7, "the maximum is exclusive")
        counts[value - 2] += 1
    }
    for count in counts { testing.expect(t, count > 100, "every value shows up often") }
}

@(test)
test_cash_hash :: proc(t: ^testing.T) {
    testing.expect_value(t, cash(5, 1, 2), cash(5, 1, 2))
    testing.expect(t, cash(5, 1, 2) != cash(5, 2, 1))
    testing.expect(t, cash(5, 1, 2) != cash(6, 1, 2))
    testing.expect(t, cash(5, 1, 2) != cash(5, 1, 3))
}
