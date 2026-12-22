#+build !js
package foliage

import "core:math"
import "core:testing"
import geo "../geometry3d"

// a flat world with a slope on the east side and a hole in the middle of cell (0, 0)
Flat :: struct { slope_from: f32 }

flatHeight :: proc(user: rawptr, x, z: f32) -> (f32, bool) {
    if x > 4 && x < 6 && z > 4 && z < 6 { return 0, false }
    return 1, true
}
flatNormal :: proc(user: rawptr, x, z: f32) -> vec3 {
    flat: ^Flat = cast(^Flat)user
    if x > flat.slope_from { return normalize({1, 1, 0}) }
    return {0, 1, 0}
}
flatRange :: proc(user: rawptr, low, high: [2]f32) -> (f32, f32) { return 1, 1 }

testLayer :: proc() -> Layer {
    layer: Layer = {seed = 7, cell = 10, per_cell = 200, scale_min = 1, scale_max = 2, slope_max = 0.5, height_min = -10, height_max = 10, variants = 3, height_pad = 2}
    LayerLods(&layer, {30, 60, 120})
    return layer
}

@(test)
test_a_cell_makes_the_same_instances_every_time :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    flat: Flat = {slope_from = 1e9}
    ground: Ground = {user = &flat, height = flatHeight, normal = flatNormal}
    a, b: [200]Instance
    na: int = Scatter(&layer, ground, nil, 3, -2, 0, a[:])
    nb: int = Scatter(&layer, ground, nil, 3, -2, 0, b[:])
    testing.expect(t, na > 100 && na == nb)
    for i in 0 ..< na { testing.expect(t, a[i] == b[i]) }
    for i in 0 ..< na {
        testing.expect(t, a[i].position.x >= 30 && a[i].position.x < 40 && a[i].position.z >= -20 && a[i].position.z < -10)
        testing.expect(t, a[i].scale >= 1 && a[i].scale <= 2 && a[i].variant < 3)
    }
}

@(test)
test_levels_keep_a_subset_and_grow_what_stays :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    flat: Flat = {slope_from = 1e9}
    ground: Ground = {user = &flat, height = flatHeight, normal = flatNormal}
    l0, l2: [200]Instance
    n0: int = Scatter(&layer, ground, nil, 1, 1, 0, l0[:])
    n2: int = Scatter(&layer, ground, nil, 1, 1, 2, l2[:])
    testing.expect(t, n2 > 0 && n2 < n0 / 2 + 20)
    for i in 0 ..< n2 {
        found: bool = false
        for j in 0 ..< n0 {
            if l0[j].position == l2[i].position {
                found = true
                testing.expect(t, abs(l2[i].scale - l0[j].scale * 2) < 1e-4)    // sqrt(4)
            }
        }
        testing.expect(t, found)
    }
}

@(test)
test_ground_rules_drop_candidates :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    flat: Flat = {slope_from = 1e9}
    ground: Ground = {user = &flat, height = flatHeight, normal = flatNormal}
    out: [200]Instance
    n: int = Scatter(&layer, ground, nil, 0, 0, 0, out[:])            // the hole is in this cell
    for i in 0 ..< n { testing.expect(t, !(out[i].position.x > 4 && out[i].position.x < 6 && out[i].position.z > 4 && out[i].position.z < 6)) }
    full: int = Scatter(&layer, ground, nil, 5, 5, 0, out[:])
    testing.expect(t, n < full)
    steep: Flat = {slope_from = 0}                                    // normal 45 degrees, limit 0.5 rad
    steep_ground: Ground = ground
    steep_ground.user = &steep
    testing.expect_value(t, Scatter(&layer, steep_ground, nil, 5, 5, 0, out[:]), 0)
    layer.height_min = 2
    testing.expect_value(t, Scatter(&layer, ground, nil, 5, 5, 0, out[:]), 0)
}

@(test)
test_painting_changes_only_the_cells_it_touches :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    flat: Flat = {slope_from = 1e9}
    ground: Ground = {user = &flat, height = flatHeight, normal = flatNormal}
    store: [41 * 41]u8
    mask: Mask
    MaskInit(&mask, store[:], 41, 41, 5, {0, 0})                      // 200 m, full
    near, far, before: [200]Instance
    nbefore: int = Scatter(&layer, ground, &mask, 15, 15, 0, before[:])
    low, high: [2]f32 = MaskPaint(&mask, {20, 20}, 8, 0, 1)
    testing.expect(t, low.x <= 12 && high.x >= 28)
    nfar: int = Scatter(&layer, ground, &mask, 15, 15, 0, far[:])
    testing.expect_value(t, nfar, nbefore)
    for i in 0 ..< nfar { testing.expect(t, far[i] == before[i]) }
    nnear: int = Scatter(&layer, ground, &mask, 2, 2, 0, near[:])
    // the middle of the brush is erased (the density falls bilinearly to the rim), the far map is not touched
    testing.expect_value(t, MaskAt(&mask, 20, 20), f32(0))
    testing.expect_value(t, MaskAt(&mask, 150, 150), f32(1))
    for i in 0 ..< nnear {
        d: f32 = math.sqrt((near[i].position.x - 20) * (near[i].position.x - 20) + (near[i].position.z - 20) * (near[i].position.z - 20))
        testing.expect(t, d > 1)
    }
    testing.expect(t, mask.version == 1)
}

@(test)
test_select_matches_a_brute_force_and_is_nearest_first :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    flat: Flat = {slope_from = 1e9}
    ground: Ground = {user = &flat, height = flatHeight, normal = flatNormal, range = flatRange}
    eye: vec3 = {55, 5, 55}
    view: View = {eye = eye, use_frustum = true, frustum = geo.FrustumFromCamera(eye, {1, 0, 0.3}, {0, 1, 0}, 1.2, 1.5, 0.1, 500)}
    cells: [dynamic]CellRef
    out: []CellRef = make([]CellRef, SelectCapacity(&layer))
    defer delete(out)
    n: int = Select(&layer, ground, view, 0, out)
    testing.expect(t, n > 0)
    for i in 1 ..< n { testing.expect(t, out[i - 1].distance <= out[i].distance) }
    // brute force over a wide square
    expected: int = 0
    for cz in -20 ..= 30 {
        for cx in -20 ..= 30 {
            low: [2]f32 = {f32(cx) * 10, f32(cz) * 10}
            dx: f32 = max(low.x - eye.x, 0, eye.x - (low.x + 10))
            dz: f32 = max(low.y - eye.z, 0, eye.z - (low.y + 10))
            if math.sqrt(dx * dx + dz * dz) >= 120 { continue }
            if geo.OverlapsFrustumBox(view.frustum, {{low.x, 1, low.y}, {low.x + 10, 3, low.y + 10}}) { expected += 1 }
        }
    }
    testing.expect_value(t, n, expected)
    view.use_frustum = false
    all: int = Select(&layer, ground, view, 0, out)
    testing.expect(t, all > n)
    // a budget keeps the nearest and stops where the estimates run out
    limited: int = Select(&layer, ground, view, 1000, out)
    sum: int = 0
    for i in 0 ..< limited { sum += out[i].estimate }
    testing.expect(t, limited < all && sum <= 1000 + out[limited - 1].estimate)
    testing.expect_value(t, out[0].lod, u8(0))
    testing.expect_value(t, out[all - 1].lod, u8(LayerLod(&layer, out[all - 1].distance)))
    _ = cells
}

cache_slots: [64]CacheSlot
cache_store: [64 * 200]Instance

@(test)
test_the_cache_returns_what_scatter_makes_and_forgets_on_request :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    flat: Flat = {slope_from = 1e9}
    ground: Ground = {user = &flat, height = flatHeight, normal = flatNormal}
    cache: Cache
    CacheInit(&cache, cache_slots[:], cache_store[:], 200)
    direct: [200]Instance
    n: int = Scatter(&layer, ground, nil, 4, 4, 1, direct[:])
    first := CacheGet(&cache, &layer, ground, nil, 4, 4, 1)
    testing.expect_value(t, len(first), n)
    for i in 0 ..< n { testing.expect(t, first[i] == direct[i]) }
    _ = CacheGet(&cache, &layer, ground, nil, 4, 4, 1)
    testing.expect_value(t, cache.hits, 1)
    testing.expect_value(t, cache.misses, 1)
    _ = CacheGet(&cache, &layer, ground, nil, 4, 4, 2)               // another level is another entry
    testing.expect_value(t, cache.misses, 2)
    CacheInvalidate(&cache, &layer, {41, 41}, {42, 42})
    _ = CacheGet(&cache, &layer, ground, nil, 4, 4, 2)
    testing.expect_value(t, cache.misses, 3)
}

@(test)
test_transforms_are_orthogonal_and_scaled :: proc(t: ^testing.T) {
    instance: Instance = {position = {1, 2, 3}, up = normalize({0.3, 1, -0.2}), yaw = 1.1, scale = 2.5}
    m: [FLOATS_PER_TRANSFORM]f32
    InstanceTransform(instance, &m)
    x: vec3 = {m[0], m[4], m[8]}
    y: vec3 = {m[1], m[5], m[9]}
    z: vec3 = {m[2], m[6], m[10]}
    testing.expect(t, abs(math.sqrt(x.x * x.x + x.y * x.y + x.z * x.z) - 2.5) < 1e-4)
    testing.expect(t, abs(x.x * y.x + x.y * y.y + x.z * y.z) < 1e-4)
    testing.expect(t, abs(z.x * y.x + z.y * y.y + z.z * y.z) < 1e-4)
    testing.expect(t, abs(x.x * z.x + x.y * z.y + x.z * z.z) < 1e-4)
    testing.expect(t, m[3] == 1 && m[7] == 2 && m[11] == 3)
    out: [24]f32
    testing.expect_value(t, PackTransforms({instance, instance, instance}, out[:]), 2)
}

@(test)
test_fade_and_levels :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    layer.fade = 20
    testing.expect_value(t, LayerFade(&layer, 50), f32(1))
    testing.expect_value(t, LayerFade(&layer, 110), f32(0.5))
    testing.expect_value(t, LayerFade(&layer, 130), f32(0))
    testing.expect_value(t, LayerLod(&layer, 29), 0)
    testing.expect_value(t, LayerLod(&layer, 30), 1)
    testing.expect_value(t, LayerLod(&layer, 500), 3)
}

@(test)
test_min_distance_holds_across_cells_and_keeps_the_subset_rule :: proc(t: ^testing.T) {
    layer: Layer = testLayer()
    layer.per_cell = 40
    layer.min_distance = 3
    flat: Flat = {slope_from = 1e9}
    ground: Ground = {user = &flat, height = flatHeight, normal = flatNormal}
    all: [dynamic]Instance
    defer delete(all)
    cell: [40]Instance
    for cz in 6 ..= 8 {
        for cx in 6 ..= 8 {
            n: int = Scatter(&layer, ground, nil, cx, cz, 0, cell[:])
            for i in 0 ..< n { append(&all, cell[i]) }
        }
    }
    testing.expect(t, len(all) > 15)
    for a, i in all {
        for b, j in all {
            if i >= j { continue }
            dx: f32 = a.position.x - b.position.x
            dz: f32 = a.position.z - b.position.z
            testing.expect(t, dx * dx + dz * dz >= 9)
        }
    }
    // fewer plants than without the rule, and the far level keeps a subset of the near level
    layer.min_distance = 0
    free: int = Scatter(&layer, ground, nil, 7, 7, 0, cell[:])
    layer.min_distance = 3
    ruled: int = Scatter(&layer, ground, nil, 7, 7, 0, cell[:])
    testing.expect(t, ruled < free)
    far: [40]Instance
    nfar: int = Scatter(&layer, ground, nil, 7, 7, 1, far[:])
    for i in 0 ..< nfar {
        found: bool = false
        for j in 0 ..< ruled { if cell[j].position == far[i].position { found = true } }
        testing.expect(t, found)
    }
    // painting a hole next to the cell leaves the plants of the cell as they were
    store: [41 * 41]u8
    mask: Mask
    MaskInit(&mask, store[:], 41, 41, 5, {0, 0})
    before: [40]Instance
    nbefore: int = Scatter(&layer, ground, &mask, 7, 7, 0, before[:])
    MaskPaint(&mask, {60, 80}, 8, 0, 1)                               // beside cell (7, 7) = x 70..80, z 70..80, and inside the 3 m reach of its edge
    after: [40]Instance
    nafter: int = Scatter(&layer, ground, &mask, 7, 7, 0, after[:])
    testing.expect(t, nafter <= nbefore)
    for i in 0 ..< nafter {
        found: bool = false
        for j in 0 ..< nbefore { if before[j].position == after[i].position { found = true } }
        testing.expect(t, found)
    }
}
