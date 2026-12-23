package splats

// Back to front order of the projected splats: a counting sort on 1/z quantised into SORT_BUCKETS over this frame's own range
// (what dcsplat measured as 4 to 5 times faster than a per pixel sort on the PowerVR). O(n), stable, no comparisons, and the
// caller gives all storage. 1/z is the key because it is what a depth buffer holds: the buckets are even in screen space, so near
// splats, which overlap the most, get the finer steps.
//
// Limits: the order is exact only down to one bucket (two splats closer than the range / 4 096 in 1/z may swap); a splat very
// near the camera widens the range and coarsens everyone else (a caller can cull to a larger `near` or clamp depths first).

SORT_BUCKETS :: 4096

// Fills `order[:len(projected)]` with indices into `projected`, farthest first. `keys` takes one u16 per splat, `order` one u32.
SplatsSort :: proc(projected: []Projected, order: []u32, keys: []u16, counts: ^[SORT_BUCKETS]u32) {
    n: int = len(projected)
    assert(len(order) >= n && len(keys) >= n)
    if n == 0 {
        return
    }
    low: f32 = 1 / projected[0].depth
    high: f32 = low
    for p in projected[1:] {
        inverse: f32 = 1 / p.depth
        low = min(low, inverse)
        high = max(high, inverse)
    }
    scale: f32 = f32(SORT_BUCKETS - 1) / (high - low + 1e-12)
    counts^ = {}
    for i in 0 ..< n {
        key: u16 = u16((1 / projected[i].depth - low) * scale)
        keys[i] = key
        counts[key] += 1
    }
    // Prefix sums: counts[b] becomes the first output slot of bucket b (small 1/z = far = first).
    total: u32 = 0
    for b in 0 ..< SORT_BUCKETS {
        c: u32 = counts[b]
        counts[b] = total
        total += c
    }
    for i in 0 ..< n {
        order[counts[keys[i]]] = u32(i)
        counts[keys[i]] += 1
    }
}
