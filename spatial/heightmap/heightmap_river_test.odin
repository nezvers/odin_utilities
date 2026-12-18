#+build !js
package heightmap

import "core:math"
import "core:math/rand"
import "core:testing"

@(private = "file")
straight :: proc(points: []HeightmapRiverPoint) {
    // x runs 10 .. 50 at z = 20: width 8, depth 3, level 10, bank 4
    for &p, i in points { p = {{10 + f32(i) * 40 / f32(len(points) - 1), 20}, 8, 3, 10, 4} }
}

@(test)
test_the_spline_passes_through_its_points :: proc(t: ^testing.T) {
    points: [4]HeightmapRiverPoint = {{{0, 0}, 4, 1, 9, 2}, {{10, 5}, 8, 2, 8, 3}, {{22, 3}, 6, 2.5, 7, 1}, {{30, 12}, 10, 3, 5, 4}}
    river: HeightmapRiver
    HeightmapRiverInit(&river, points[:])
    for p, i in points {
        s := HeightmapRiverAt(&river, f32(i))
        testing.expectf(t, abs(s.position.x - p.position.x) < 1e-4 && abs(s.position.y - p.position.y) < 1e-4 && s.width == p.width && s.depth == p.depth && s.level == p.level && s.bank == p.bank, "point %v is %v", i, s)
        testing.expect(t, abs(math.sqrt(s.tangent.x * s.tangent.x + s.tangent.y * s.tangent.y) - 1) < 1e-4)
    }
    // between two points the numbers stay between them (eased, no swing), and the level falls all the way
    last: f32 = 1e9
    for k in 0 ..= 60 {
        s := HeightmapRiverAt(&river, f32(k) / 20)
        testing.expect(t, s.level <= last + 1e-5 && s.width >= 4 - 1e-4 && s.width <= 10 + 1e-4)
        last = s.level
    }
    testing.expect(t, HeightmapRiverLength(&river) > 30)
}

@(test)
test_a_carved_river_has_its_bed_and_banks_where_the_artist_put_them :: proc(t: ^testing.T) {
    store: [64 * 40]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], 64, 40, 1)
    for &h in map_.heights { h = 10 }
    HeightmapRefresh(&map_)
    points: [3]HeightmapRiverPoint
    straight(points[:])
    river: HeightmapRiver
    HeightmapRiverInit(&river, points[:])
    HeightmapCarveRiver(&map_, &river)
    // the middle is the bed: level - depth
    testing.expectf(t, abs(HeightmapAt(&map_, 30, 20) - 7) < 0.05, "the bed is at %v", HeightmapAt(&map_, 30, 20))
    // across the river the ground rises with the distance: bed, the water's edge at the level, the bank up to the ground, then untouched
    previous: f32 = -1e9
    for dz in 0 ..= 10 {
        h: f32 = HeightmapAt(&map_, 30, 20 + dz)
        testing.expectf(t, h >= previous - 1e-4 && h <= 10 + 1e-5, "the profile dips at %v: %v after %v", dz, h, previous)
        previous = h
    }
    testing.expect(t, abs(HeightmapAt(&map_, 30, 24) - 10) < 0.05, "the water's edge (4 from the middle) is at the level")
    testing.expect(t, HeightmapAt(&map_, 30, 31) == 10 && HeightmapAt(&map_, 30, 9) == 10, "far from the river nothing changed")
    // before the first point and after the last the river does not reach
    testing.expect(t, HeightmapAt(&map_, 3, 20) == 10 && HeightmapAt(&map_, 58, 20) == 10)
    // ground that is already lower than the bed stays as it is: no banks are built
    for &h in map_.heights { h = 5 }
    HeightmapRefresh(&map_)
    HeightmapCarveRiver(&map_, &river)
    for h in map_.heights { testing.expect(t, h == 5) }
}

@(test)
test_the_mask_marks_the_water :: proc(t: ^testing.T) {
    store: [64 * 40]f32
    mask: [64 * 40]u8
    map_: Heightmap
    HeightmapInit(&map_, store[:], 64, 40, 1)
    points: [3]HeightmapRiverPoint
    straight(points[:])
    river: HeightmapRiver
    HeightmapRiverInit(&river, points[:])
    HeightmapRiverMask(&map_, &river, mask[:], 7)
    // 9 rows are within 4 of the line z = 20 (16 .. 24), over the x range 10 .. 50 (41 columns, the ends round)
    for iz in 0 ..< 40 { testing.expectf(t, (mask[iz * 64 + 30] == 7) == (iz >= 16 && iz <= 24), "row %v of the middle column is %v", iz, mask[iz * 64 + 30]) }
    count: int
    for m in mask { if m == 7 { count += 1 } }
    testing.expectf(t, count > 330 && count < 420, "%v samples marked", count)
}

@(test)
test_the_nearest_point_agrees_with_a_dense_walk :: proc(t: ^testing.T) {
    points: [5]HeightmapRiverPoint = {{{0, 0}, 4, 1, 9, 2}, {{10, 8}, 8, 2, 8, 3}, {{22, 3}, 6, 2.5, 7, 1}, {{30, 14}, 10, 3, 5, 4}, {{41, 9}, 5, 2, 4, 2}}
    river: HeightmapRiver
    HeightmapRiverInit(&river, points[:])
    state: rand.Default_Random_State = rand.create(101)
    gen: rand.Generator = rand.default_random_generator(&state)
    for _ in 0 ..< 200 {
        x, z: f32 = rand.float32_range(-5, 46, gen), rand.float32_range(-5, 20, gen)
        _, distance, _, ok := HeightmapRiverNearest(&river, x, z)
        brute: f32 = math.F32_MAX
        for k in 0 ..= 4000 {
            at := HeightmapRiverAt(&river, f32(k) / 1000).position
            brute = min(brute, math.sqrt((at.x - x) * (at.x - x) + (at.y - z) * (at.y - z)))
        }
        testing.expectf(t, ok && abs(distance - brute) < 5e-3, "nearest %v, dense walk %v", distance, brute)
    }
}

@(test)
test_a_game_asks_the_river :: proc(t: ^testing.T) {
    store: [64 * 40]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], 64, 40, 1)
    for &h in map_.heights { h = 10 }
    HeightmapRefresh(&map_)
    points: [3]HeightmapRiverPoint
    straight(points[:])
    river: HeightmapRiver
    HeightmapRiverInit(&river, points[:])
    HeightmapCarveRiver(&map_, &river)
    info, ok := HeightmapRiverWater(&map_, &river, 30, 20)
    testing.expect(t, ok && info.in_water && abs(info.depth - 3) < 0.06 && abs(info.level - 10) < 1e-4)
    testing.expect(t, info.current.x > 0.99 && abs(info.current.y) < 1e-3, "the current runs downstream")
    // on the bank and away from the river: not in the water, but the numbers are there
    bank, _ := HeightmapRiverWater(&map_, &river, 30, 26)
    testing.expect(t, !bank.in_water && abs(bank.distance - 6) < 1e-3)
    far, _ := HeightmapRiverWater(&map_, &river, 30, 35)
    testing.expect(t, !far.in_water)
    // levels from the ground: they never rise downstream, whatever the ground does
    for iz in 0 ..< 40 { for ix in 0 ..< 64 { map_.heights[iz * 64 + ix] = 10 + 3 * math.sin(f32(ix) * 0.4) } }
    HeightmapRefresh(&map_)
    HeightmapRiverFitLevels(&map_, &river, 0.5)
    for i in 1 ..< 3 { testing.expect(t, points[i].level <= points[i - 1].level) }
}

@(test)
test_a_flow_trace_gives_points_to_start_from :: proc(t: ^testing.T) {
    // a plane falling toward x = 0, every sample drains to the border column
    store: [20 * 9]f32
    flow: [20 * 9]f32
    drain: [20 * 9]i32
    ints: [2 * 20 * 9]i32
    floats: [20 * 9]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], 20, 9, 2)
    for iz in 0 ..< 9 { for ix in 0 ..< 20 { map_.heights[iz * 20 + ix] = f32(ix) * 0.5 + f32(iz) * 0.01 } }
    HeightmapRefresh(&map_)
    HeightmapFlow(&map_, flow[:], drain[:], ints[:], floats[:])
    out: [32][2]f32
    n := HeightmapFlowTrace(&map_, drain[:], 36, 8, out[:], 1)
    testing.expectf(t, n >= 4, "points along the way: %v %v", n, out[:n])
    for i in 1 ..< n { testing.expect(t, out[i].x <= out[i - 1].x + 1e-4, "downhill") }
    testing.expect(t, out[n - 1].x < 0.01 || out[n - 1].y < 0.01, "ends at the border, the outlet")
}
