package heightmap

// A lake the artist draws: a closed outline (points in x and z, in order, at most the caller's storage), one water level, a depth in the middle, the width over which the shore
// slopes to it and a bank that blends the ground into the shore. Like the rivers it is the artist's shape, not a generator: the points stay where they are put. `HeightmapCarveLake`
// cuts the basin (only lowers), `HeightmapLakeMask` marks the samples under the water, `HeightmapLakeWater` answers a game, `HeightmapLakeFitLevel` takes the level from the lowest
// ground on the outline so the water would not run out over a lower rim.

import "core:math"

HeightmapLake :: struct {
    points: [][2]f32,   // the outline, at least 3, not closed by repeating the first
    level:  f32,        // the height of the water surface
    depth:  f32,        // how far the bed lies under the level at its deepest
    shore:  f32,        // the distance from the edge over which the bed sinks to that depth (0 = a wall)
    bank:   f32,        // how far outside the edge the ground blends into the level
}

HeightmapLakeWaterInfo :: HeightmapRiverWaterInfo

// Is the point inside the outline (the even odd rule)? And how far is it from the outline.
HeightmapLakeContains :: proc(lake: ^HeightmapLake, x, z: f32) -> bool {
    inside: bool
    count: int = len(lake.points)
    for i in 0 ..< count {
        a, b: [2]f32 = lake.points[i], lake.points[(i + 1) % count]
        if (a.y > z) != (b.y > z) && x < (b.x - a.x) * (z - a.y) / (b.y - a.y) + a.x { inside = !inside }
    }
    return inside
}

HeightmapLakeEdgeDistance :: proc(lake: ^HeightmapLake, x, z: f32) -> f32 {
    best: f32 = math.F32_MAX
    count: int = len(lake.points)
    for i in 0 ..< count {
        a, b: [2]f32 = lake.points[i], lake.points[(i + 1) % count]
        edge: [2]f32 = b - a
        length2: f32 = edge.x * edge.x + edge.y * edge.y
        u: f32 = 0 if length2 < 1e-12 else clamp(((x - a.x) * edge.x + (z - a.y) * edge.y) / length2, 0, 1)
        dx, dz: f32 = x - (a.x + edge.x * u), z - (a.y + edge.y * u)
        best = min(best, dx * dx + dz * dz)
    }
    return math.sqrt(best)
}

@(private = "file")
lakeBounds :: proc(lake: ^HeightmapLake, extra: f32) -> (low, high: [2]f32) {
    low, high = {math.F32_MAX, math.F32_MAX}, {-math.F32_MAX, -math.F32_MAX}
    for p in lake.points {
        low, high = {min(low.x, p.x), min(low.y, p.y)}, {max(high.x, p.x), max(high.y, p.y)}
    }
    return low - extra, high + extra
}

// The samples of the map inside a rectangle of the world (clamped to the map)
@(private = "file")
sampleRange :: proc(map_: ^Heightmap, low, high: [2]f32) -> (x0, x1, z0, z1: int, any: bool) {
    x0 = max(int(math.ceil((low.x - map_.origin.x) / map_.cell)), 0)
    x1 = min(int(math.floor((high.x - map_.origin.x) / map_.cell)), map_.width - 1)
    z0 = max(int(math.ceil((low.y - map_.origin.y) / map_.cell)), 0)
    z1 = min(int(math.floor((high.y - map_.origin.y) / map_.cell)), map_.depth - 1)
    return x0, x1, z0, z1, x0 <= x1 && z0 <= z1
}

// Sets the level to the lowest ground along the outline minus `sink` (the water stands at the lowest rim, a little under it) and returns where that rim is: the outflow, the place where
// a river leaves the lake (`HeightmapRiverFromLake`). The outline is sampled every half cell. Call it before carving: afterwards the edge is cut down to the level.
HeightmapLakeFitLevel :: proc(map_: ^Heightmap, lake: ^HeightmapLake, sink: f32 = 0) -> (outflow: [2]f32) {
    lowest: f32 = math.F32_MAX
    count: int = len(lake.points)
    for i in 0 ..< count {
        a, b: [2]f32 = lake.points[i], lake.points[(i + 1) % count]
        edge: [2]f32 = b - a
        steps: int = max(1, int(math.ceil(math.sqrt(edge.x * edge.x + edge.y * edge.y) / (map_.cell * 0.5))))
        for k in 0 ..< steps {
            p: [2]f32 = a + edge * (f32(k) / f32(steps))
            h, _ := HeightmapHeight(map_, p.x, p.y)
            if h < lowest { lowest, outflow = h, p }
        }
    }
    lake.level = lowest - sink
    return
}

// The points of a river that leaves the lake at `outflow` (from `HeightmapLakeFitLevel`) and runs down the way the water flows (`drain` of `HeightmapFlow`, computed on the uncarved
// map): the first point is the outflow with the lake's level, then a point every `every` samples of the flow path, until the outlet or until `points` is full. Levels come from the ground
// less `sink` and never rise downstream. Returns how many points; `HeightmapRiverInit` them. Edit them freely afterwards: this is a start.
HeightmapRiverFromLake :: proc(map_: ^Heightmap, lake: ^HeightmapLake, outflow: [2]f32, drain: []i32, points: []HeightmapRiverPoint, width, depth, bank: f32, every: int = 10, sink: f32 = 1) -> int {
    TRACE :: 64
    assert(len(points) <= TRACE)
    trace: [TRACE][2]f32
    count: int = HeightmapFlowTrace(map_, drain, outflow.x, outflow.y, trace[:len(points)], every)
    if count == 0 { return 0 }
    trace[0] = outflow
    for i in 0 ..< count {
        ground, _ := HeightmapHeight(map_, trace[i].x, trace[i].y)
        points[i] = {trace[i], width, depth, ground - sink, bank}
        if i > 0 { points[i].level = min(points[i].level, points[i - 1].level) } else { points[i].level = lake.level }
    }
    return count
}

// Lets a river cross a lake: its points inside the outline get the lake's level and no extra depth (the lake's bed is the river's there), the points upstream are raised to at least
// that level and the levels downstream never exceed it. Call it after `HeightmapRiverFitLevels` and `HeightmapLakeFitLevel`, before carving.
HeightmapRiverThroughLake :: proc(river: ^HeightmapRiver, lake: ^HeightmapLake) {
    first, last: int = -1, -1
    for &p, i in river.points {
        if HeightmapLakeContains(lake, p.position.x, p.position.y) {
            p.level, p.depth = lake.level, 0
            if first < 0 { first = i }
            last = i
        }
    }
    if first < 0 { return }
    for i in 0 ..< first { river.points[i].level = max(river.points[i].level, lake.level) }
    for i in 1 ..< len(river.points) { river.points[i].level = min(river.points[i].level, river.points[i - 1].level) }
}

// Cuts the basin: inside the outline the bed is `level - depth * s` with s easing from 0 at the edge to 1 `shore` in; outside, over `bank`, the ground blends from the level up to itself.
// Only lowers, so ground already under the bed stays and no banks are built where the ground is lower. Calls `HeightmapRefresh`.
HeightmapCarveLake :: proc(map_: ^Heightmap, lake: ^HeightmapLake) {
    if len(lake.points) < 3 { return }
    low, high := lakeBounds(lake, max(lake.bank, 0))
    x0, x1, z0, z1, any := sampleRange(map_, low, high)
    if !any { return }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            x: f32 = map_.origin.x + f32(ix) * map_.cell
            z: f32 = map_.origin.y + f32(iz) * map_.cell
            d: f32 = HeightmapLakeEdgeDistance(lake, x, z)
            i: int = iz * map_.width + ix
            target: f32
            if HeightmapLakeContains(lake, x, z) {
                u: f32 = 1 if lake.shore <= 0 else clamp(d / lake.shore, 0, 1)
                target = lake.level - lake.depth * (u * u * (3 - 2 * u))
            } else if d < lake.bank {
                u: f32 = d / lake.bank
                target = lake.level + (map_.heights[i] - lake.level) * (u * u * (3 - 2 * u))
            } else {
                continue
            }
            map_.heights[i] = min(map_.heights[i], target)
        }
    }
    HeightmapRefresh(map_)
}

// Writes `id` to `mask` (one byte per sample) for every sample inside the outline
HeightmapLakeMask :: proc(map_: ^Heightmap, lake: ^HeightmapLake, mask: []u8, id: u8) {
    assert(len(mask) >= map_.width * map_.depth)
    if len(lake.points) < 3 { return }
    low, high := lakeBounds(lake, 0)
    x0, x1, z0, z1, any := sampleRange(map_, low, high)
    if !any { return }
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            if HeightmapLakeContains(lake, map_.origin.x + f32(ix) * map_.cell, map_.origin.y + f32(iz) * map_.cell) { mask[iz * map_.width + ix] = id }
        }
    }
}

// What a game asks about a point: is it in the lake, how deep is the water over the (carved) ground, the level; `distance` is from the shore. No current.
HeightmapLakeWater :: proc(map_: ^Heightmap, lake: ^HeightmapLake, x, z: f32) -> HeightmapLakeWaterInfo {
    ground, _ := HeightmapHeight(map_, x, z)
    info: HeightmapLakeWaterInfo = {level = lake.level, distance = HeightmapLakeEdgeDistance(lake, x, z)}
    if HeightmapLakeContains(lake, x, z) && ground < lake.level {
        info.in_water = true
        info.depth = lake.level - ground
    }
    return info
}
