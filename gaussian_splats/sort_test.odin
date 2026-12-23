#+build !js
package splats

import "core:math/rand"
import "core:slice"
import "core:testing"

random_projected :: proc(n: int, near, far: f32, seed: u64) -> [dynamic]Projected {
    state: rand.Default_Random_State = rand.create(seed)
    gen: rand.Generator = rand.default_random_generator(&state)
    out: [dynamic]Projected
    for _ in 0 ..< n {
        append(&out, Projected{depth = rand.float32_range(near, far, gen)})
    }
    return out
}

@(test)
sort_is_far_to_near_and_matches_an_exact_sort_within_a_bucket :: proc(t: ^testing.T) {
    projected: [dynamic]Projected = random_projected(5000, 1, 50, 3)
    defer delete(projected)
    order: [dynamic]u32
    keys: [dynamic]u16
    defer delete(order)
    defer delete(keys)
    resize(&order, len(projected))
    resize(&keys, len(projected))
    counts: [SORT_BUCKETS]u32
    SplatsSort(projected[:], order[:], keys[:], &counts)

    exact: [dynamic]f32
    defer delete(exact)
    for p in projected {
        append(&exact, 1 / p.depth)
    }
    slice.sort(exact[:])
    low, high: f32 = exact[0], exact[len(exact) - 1]
    width: f32 = (high - low) / f32(SORT_BUCKETS - 1)
    seen: [dynamic]bool
    defer delete(seen)
    resize(&seen, len(projected))
    for i in 0 ..< len(order) {
        seen[order[i]] = true
        // Slot i holds the splat whose 1/z is within one bucket of the i-th smallest.
        got: f32 = 1 / projected[order[i]].depth
        testing.expect(t, abs(got - exact[i]) <= width * 1.01)
    }
    for s in seen {
        testing.expect(t, s)
    }
}

@(test)
sort_is_stable_and_handles_equal_depths_and_empty_input :: proc(t: ^testing.T) {
    counts: [SORT_BUCKETS]u32
    projected: [4]Projected = {{depth = 5}, {depth = 5}, {depth = 2}, {depth = 5}}
    order: [4]u32
    keys: [4]u16
    SplatsSort(projected[:], order[:], keys[:], &counts)
    // Farthest first: the three at 5 in input order, then the one at 2 (nearest, drawn last).
    testing.expect_value(t, order, [4]u32{0, 1, 3, 2})
    same: [3]Projected = {{depth = 7}, {depth = 7}, {depth = 7}}
    order3: [3]u32
    keys3: [3]u16
    SplatsSort(same[:], order3[:], keys3[:], &counts)
    testing.expect_value(t, order3, [3]u32{0, 1, 2})
    SplatsSort(nil, nil, nil, &counts)
}
