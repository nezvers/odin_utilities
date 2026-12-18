#+build !js
package heightmap

import "core:math"
import "core:testing"

@(private = "file")
Scratch :: struct($W, $D: int) {
    flow:   [W * D]f32,
    drain:  [W * D]i32,
    ints:   [2 * W * D]i32,
    floats: [W * D]f32,
}

@(private = "file")
checkEverySampleLeaves :: proc(t: ^testing.T, map_: ^Heightmap, drain: []i32, outlet: f32) {
    // following the drains from any sample ends at an outlet (the border or the sea) within as many steps as there are samples
    count: int = map_.width * map_.depth
    for start in 0 ..< count {
        at: int = start
        steps: int
        for drain[at] >= 0 && steps <= count {
            at = int(drain[at])
            steps += 1
        }
        ix, iz: int = at % map_.width, at / map_.width
        outlet_here: bool = ix == 0 || iz == 0 || ix == map_.width - 1 || iz == map_.depth - 1 || map_.heights[at] <= outlet
        testing.expectf(t, steps <= count && outlet_here, "sample %v does not reach an outlet (ended at %v after %v)", start, at, steps)
        if !(steps <= count && outlet_here) { return }
    }
}

@(test)
test_the_catchments_of_the_outlets_add_up_to_every_sample :: proc(t: ^testing.T) {
    store: [30 * 30]f32
    s: Scratch(30, 30)
    map_: Heightmap
    roughMap(&map_, store[:], 30, 30, 91)
    ints, floats := HeightmapFlowScratch(&map_)
    testing.expect(t, ints == len(s.ints) && floats == len(s.floats))
    HeightmapFlow(&map_, s.flow[:], s.drain[:], s.ints[:], s.floats[:])
    area: f32 = map_.cell * map_.cell
    total: f32
    for i in 0 ..< 900 {
        testing.expect(t, s.flow[i] >= area - 1e-4 && !math.is_nan(s.flow[i]))
        if s.drain[i] < 0 { total += s.flow[i] }
    }
    testing.expectf(t, abs(total - 900 * area) < 1e-2 * area, "the outlets hold %v of %v", total, 900 * area)
    checkEverySampleLeaves(t, &map_, s.drain[:], -math.F32_MAX)
}

@(test)
test_a_hollow_fills_and_drains_over_its_lowest_rim :: proc(t: ^testing.T) {
    // a plateau that falls toward the east with a round hollow in the middle (walls about 3 high): the hollow has no way out downhill, so its water has to leave over the lowest part of its
    // rim, the east one, and run on to the border; nothing is left standing in it
    W, D :: 31, 31
    store: [W * D]f32
    s: Scratch(31, 31)
    map_: Heightmap
    HeightmapInit(&map_, store[:], W, D, 1)
    for iz in 0 ..< D {
        for ix in 0 ..< W {
            d: f32 = math.sqrt(f32((ix - 15) * (ix - 15) + (iz - 15) * (iz - 15)))
            h: f32 = 12 - 0.15 * f32(ix)
            if d < 6 { h = 5 + d * 0.3 }
            map_.heights[iz * W + ix] = h
        }
    }
    HeightmapRefresh(&map_)
    HeightmapFlow(&map_, s.flow[:], s.drain[:], s.ints[:], s.floats[:])
    checkEverySampleLeaves(t, &map_, s.drain[:], -math.F32_MAX)
    // the hollow has about 113 samples and drains through the east rim: the samples just past the rim carry at least all of them
    carried: f32
    for ix in 20 ..< 26 { for iz in 13 ..< 18 { carried = max(carried, s.flow[iz * W + ix]) } }
    testing.expectf(t, carried > 113, "east of the hollow the most carried is %v", carried)
    testing.expect(t, s.drain[15 * W + 15] >= 0, "the bottom of the hollow is not an outlet")
    d := HeightmapFlowDirection(&map_, s.drain[:], 15, 15)
    testing.expect(t, math.abs(d.x) + math.abs(d.y) > 0.9, "a direction is given inside the hollow")
    testing.expect(t, HeightmapFlowAt(&map_, s.flow[:], 15, 15) >= 1 && HeightmapFlowAt(&map_, s.flow[:], -5, 15) == 0)
}

@(test)
test_the_sea_is_an_outlet :: proc(t: ^testing.T) {
    // an island that falls to a flat sea at 0 in the middle of a map that rises toward the border: the sea is the outlet, the island drains into it, not out over the rim
    W, D :: 41, 41
    store: [W * D]f32
    s: Scratch(41, 41)
    map_: Heightmap
    HeightmapInit(&map_, store[:], W, D, 1)
    for iz in 0 ..< D {
        for ix in 0 ..< W {
            d: f32 = math.sqrt(f32((ix - 20) * (ix - 20) + (iz - 20) * (iz - 20)))
            map_.heights[iz * W + ix] = max(0, 6 - abs(d - 8) * 1.2) + d * 0.5
        }
    }
    HeightmapRefresh(&map_)
    HeightmapFlow(&map_, s.flow[:], s.drain[:], s.ints[:], s.floats[:], 0.3)
    checkEverySampleLeaves(t, &map_, s.drain[:], 0.3)
}
