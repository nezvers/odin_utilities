#+build !js
package heightmap

import "core:math"
import "core:testing"

@(private = "file")
square :: proc() -> [4][2]f32 { return {{20, 20}, {60, 20}, {60, 50}, {20, 50}} }

@(test)
test_a_point_is_in_a_lake_by_the_even_odd_rule :: proc(t: ^testing.T) {
    outline := square()
    lake: HeightmapLake = {points = outline[:]}
    testing.expect(t, HeightmapLakeContains(&lake, 40, 35) && HeightmapLakeContains(&lake, 21, 49))
    testing.expect(t, !HeightmapLakeContains(&lake, 19, 35) && !HeightmapLakeContains(&lake, 40, 51) && !HeightmapLakeContains(&lake, 61, 20))
    testing.expect(t, abs(HeightmapLakeEdgeDistance(&lake, 40, 35) - 15) < 1e-4 && abs(HeightmapLakeEdgeDistance(&lake, 10, 35) - 10) < 1e-4)
    // a concave outline (an L): the notch is outside
    l: [6][2]f32 = {{0, 0}, {30, 0}, {30, 10}, {10, 10}, {10, 30}, {0, 30}}
    lake.points = l[:]
    testing.expect(t, HeightmapLakeContains(&lake, 5, 20) && HeightmapLakeContains(&lake, 20, 5) && !HeightmapLakeContains(&lake, 20, 20))
}

@(test)
test_a_carved_lake_has_a_shore_a_bed_and_a_bank :: proc(t: ^testing.T) {
    store: [90 * 70]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], 90, 70, 1)
    for &h in map_.heights { h = 10 }
    HeightmapRefresh(&map_)
    outline := square()
    lake: HeightmapLake = {points = outline[:], depth = 4, shore = 8, bank = 6}
    HeightmapLakeFitLevel(&map_, &lake, 1)
    testing.expect(t, lake.level == 9, "level at the lowest rim less the sink")
    HeightmapCarveLake(&map_, &lake)
    // the deepest in the middle (15 from the nearest edge, past the shore width of 8): level - depth
    testing.expectf(t, abs(HeightmapAt(&map_, 40, 35) - 5) < 1e-4, "bed %v", HeightmapAt(&map_, 40, 35))
    // along a line across the west shore the ground only rises going out: bed, the shore, the level at the edge, the bank, the old ground
    previous: f32 = -1e9
    for x := 40; x >= 10; x -= 1 {
        h: f32 = HeightmapAt(&map_, x, 35)
        testing.expectf(t, h >= previous - 1e-4 && h <= 10 + 1e-5, "the profile dips at %v", x)
        previous = h
    }
    testing.expect(t, abs(HeightmapAt(&map_, 20, 35) - 9) < 0.01, "at the edge the ground is at the level")
    testing.expect(t, HeightmapAt(&map_, 13, 35) == 10 && HeightmapAt(&map_, 40, 60) == 10, "past the bank nothing changed")
    // the mask is the inside, and the game's question
    mask: [90 * 70]u8
    HeightmapLakeMask(&map_, &lake, mask[:], 3)
    count: int
    for m in mask { if m == 3 { count += 1 } }
    testing.expectf(t, count >= 40 * 30 - 80 && count <= 41 * 31, "%v samples", count)
    info := HeightmapLakeWater(&map_, &lake, 40, 35)
    testing.expect(t, info.in_water && abs(info.depth - 4) < 1e-3 && info.level == 9)
    shore := HeightmapLakeWater(&map_, &lake, 21, 35)
    testing.expect(t, shore.in_water && shore.depth < 0.3, "a thin film of water at the edge")
    land := HeightmapLakeWater(&map_, &lake, 10, 35)
    testing.expect(t, !land.in_water && abs(land.distance - 10) < 1e-4)
    // ground that is lower than the bed stays: no banks are built
    for &h in map_.heights { h = 2 }
    HeightmapRefresh(&map_)
    HeightmapCarveLake(&map_, &lake)
    for h in map_.heights { testing.expect(t, h == 2) }
}

@(test)
test_a_tributary_joins_the_main_river :: proc(t: ^testing.T) {
    main_points: [3]HeightmapRiverPoint = {{{0, 40}, 8, 3, 10, 4}, {{40, 40}, 8, 3, 9, 4}, {{80, 40}, 8, 3, 8, 4}}
    branch_points: [3]HeightmapRiverPoint = {{{30, 0}, 4, 2, 9.5, 3}, {{38, 20}, 4, 2, 9.2, 3}, {{44, 36}, 4, 2, 9.4, 3}}
    main, branch: HeightmapRiver
    HeightmapRiverInit(&main, main_points[:])
    HeightmapRiverInit(&branch, branch_points[:])
    at, ok := HeightmapRiverJoin(&branch, &main)
    testing.expect(t, ok && at > 0.9 && at < 1.2, "joined near the second point of the main river")
    end := branch_points[2]
    here := HeightmapRiverAt(&main, at)
    testing.expect(t, abs(end.position.x - here.position.x) < 1e-3 && abs(end.position.y - here.position.y) < 1e-3, "the end lies on the main river")
    testing.expect(t, end.level == here.level && end.depth == here.depth && end.width == here.width, "and has its numbers")
    // the levels of the branch never rise downstream and none is lower than the join
    for i in 1 ..< 3 { testing.expect(t, branch_points[i].level <= branch_points[i - 1].level) }
    for p in branch_points { testing.expect(t, p.level >= here.level - 1e-5) }
    // carved together there is no step at the junction: the ground at the join is the main river's bed
    store: [90 * 60]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], 90, 60, 1)
    for &h in map_.heights { h = 11 }
    HeightmapRefresh(&map_)
    HeightmapCarveRiver(&map_, &main)
    HeightmapCarveRiver(&map_, &branch)
    bed: f32 = here.level - here.depth
    testing.expectf(t, abs(HeightmapAt(&map_, int(math.round(here.position.x)), int(math.round(here.position.y))) - bed) < 0.3, "the junction is at the bed: %v", HeightmapAt(&map_, int(math.round(here.position.x)), int(math.round(here.position.y))))
}

@(test)
test_a_river_leaves_the_lake_at_its_lowest_rim :: proc(t: ^testing.T) {
    // a plane that falls toward x = 0 (a little toward z = 0 too, so every sample drains), a lake across it
    W, D :: 80, 50
    store: [W * D]f32
    flow: [W * D]f32
    drain: [W * D]i32
    ints: [2 * W * D]i32
    floats: [W * D]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], W, D, 1)
    for iz in 0 ..< D { for ix in 0 ..< W { map_.heights[iz * W + ix] = 10 + f32(ix) * 0.2 + f32(iz) * 0.01 } }
    HeightmapRefresh(&map_)
    HeightmapFlow(&map_, flow[:], drain[:], ints[:], floats[:])
    outline: [4][2]f32 = {{30, 15}, {50, 15}, {50, 35}, {30, 35}}
    lake: HeightmapLake = {points = outline[:], depth = 3, shore = 5, bank = 4}
    outflow := HeightmapLakeFitLevel(&map_, &lake, 0.5)
    testing.expectf(t, abs(outflow.x - 30) < 1e-3 && abs(outflow.y - 15) < 1e-3, "the lowest rim is the south west corner: %v", outflow)
    testing.expect(t, abs(lake.level - (10 + 30 * 0.2 + 15 * 0.01 - 0.5)) < 1e-3)
    points: [12]HeightmapRiverPoint
    count := HeightmapRiverFromLake(&map_, &lake, outflow, drain[:], points[:], 6, 2, 4, 4, 0.5)
    testing.expect(t, count >= 3, "a river runs on")
    testing.expect(t, points[0].position == outflow && points[0].level == lake.level, "it starts at the outflow with the lake's level")
    for i in 1 ..< count {
        testing.expect(t, points[i].level <= points[i - 1].level + 1e-5, "levels never rise")
        testing.expect(t, points[i].position.x <= points[i - 1].position.x + 1e-4, "it runs downhill")
    }
    testing.expect(t, points[count - 1].position.x < 2 || points[count - 1].position.y < 2, "to the border")
}

@(test)
test_a_river_can_cross_a_lake :: proc(t: ^testing.T) {
    outline: [4][2]f32 = {{30, 15}, {50, 15}, {50, 35}, {30, 35}}
    lake: HeightmapLake = {points = outline[:], level = 8, depth = 3, shore = 5}
    points: [5]HeightmapRiverPoint = {{{5, 25}, 4, 2, 9.5, 3}, {{20, 25}, 4, 2, 8.5, 3}, {{40, 25}, 4, 2, 8.2, 3}, {{60, 25}, 4, 2, 7.9, 3}, {{75, 25}, 4, 2, 7, 3}}
    river: HeightmapRiver
    HeightmapRiverInit(&river, points[:])
    HeightmapRiverThroughLake(&river, &lake)
    testing.expect(t, points[2].level == 8 && points[2].depth == 0, "inside the lake the river has the lake's level and no extra depth")
    testing.expect(t, points[1].level >= 8 && points[0].level >= 8, "upstream stays at least at the lake's level")
    testing.expect(t, points[3].level <= 8 && points[4].level <= points[3].level, "downstream never above it")
    for i in 1 ..< 5 { testing.expect(t, points[i].level <= points[i - 1].level) }
    // no lake on the path changes nothing
    far: [3][2]f32 = {{200, 200}, {210, 200}, {210, 210}}
    lake.points = far[:]
    before := points
    HeightmapRiverThroughLake(&river, &lake)
    testing.expect(t, before == points)
}
