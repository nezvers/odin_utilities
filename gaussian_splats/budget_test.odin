#+build !js
package splats

import "core:math/rand"
import "core:testing"

// A frame that costs a fixed part and a part per splat, with a little noise.
simulated :: proc(count: int, fixed, per_splat: f32, gen: rand.Generator) -> f32 {
    return (fixed + per_splat * f32(count)) * (1 + rand.float32_range(-0.03, 0.03, gen))
}

@(test)
budget_settles_at_the_target_and_follows_a_change_of_cost :: proc(t: ^testing.T) {
    state: rand.Default_Random_State = rand.create(2)
    gen: rand.Generator = rand.default_random_generator(&state)
    b: Budget = BudgetMake(8, 100, 20000, 500)
    per: f32 = 0.002
    for _ in 0 ..< 60 {
        BudgetUpdate(&b, simulated(b.count, 0.5, per, gen))
    }
    // (8 - 0.5) / 0.002 = 3750
    testing.expect(t, b.count > 3750 * 9 / 10 && b.count < 3750 * 11 / 10, "settles near the count that costs the target")
    // The view turns to a dearer side: twice the cost a splat. The count falls to about half.
    per = 0.004
    for _ in 0 ..< 60 {
        BudgetUpdate(&b, simulated(b.count, 0.5, per, gen))
    }
    testing.expect(t, b.count > 1875 * 9 / 10 && b.count < 1875 * 11 / 10, "follows a change of cost")
}

@(test)
budget_does_not_hunt_in_the_dead_band_and_stays_inside_its_limits :: proc(t: ^testing.T) {
    b: Budget = BudgetMake(10, 50, 1000, 400)
    testing.expect_value(t, BudgetUpdate(&b, 10.2), 400)   // 2 percent over: nothing changes
    testing.expect_value(t, BudgetUpdate(&b, 9.8), 400)
    // A huge spike moves the count by one step only (half), not to zero.
    testing.expect_value(t, BudgetUpdate(&b, 1000), 200)
    // Free frames grow it by a quarter a frame up to the maximum.
    for _ in 0 ..< 40 {
        BudgetUpdate(&b, 0)
    }
    testing.expect_value(t, b.count, 1000)
    for _ in 0 ..< 40 {
        BudgetUpdate(&b, 1e6)
    }
    testing.expect_value(t, b.count, 50)
}
