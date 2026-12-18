package heightmap

// Rivers the artist draws: a spline through control points that each give a position, a width, a depth, a water level and a bank. The spline is an artist's tool, not a generator: the
// points stay where they are put, the numbers between them are eased, and nothing in the map moves them. `HeightmapCarveRiver` cuts the bed and the banks into the heights (it only
// lowers the ground), `HeightmapRiverMask` marks the samples under the water (for a material or a colour), and `HeightmapRiverWater` answers a game: is this point in the water, how
// deep, which way does it flow. The points are the caller's storage; a river of one point is a pool, of none nothing. `HeightmapFlowTrace` (heightmap_flow.odin) can suggest points along
// the way the water would run, to start from.

import "core:math"

HeightmapRiverPoint :: struct {
    position: [2]f32,   // x and z
    width:    f32,      // of the water surface, edge to edge (a river much narrower than two cells does not show in the heights)
    depth:    f32,      // how far the bed lies under the water level in the middle
    level:    f32,      // the height of the water surface; `HeightmapRiverFitLevels` takes it from the ground
    bank:     f32,      // how far past the water's edge the bank blends into the ground
}

HeightmapRiver :: struct {
    points:  []HeightmapRiverPoint,
    tension: f32,        // 0 .. 1: how far the path swings through the points (0.5 is Catmull-Rom, 0 is straight lines)
}

// What the river is at one place along it
HeightmapRiverSample :: struct {
    position: [2]f32,
    tangent:  [2]f32,    // unit, downstream
    width:    f32,
    depth:    f32,
    level:    f32,
    bank:     f32,
}

HeightmapRiverInit :: proc(river: ^HeightmapRiver, points: []HeightmapRiverPoint, tension: f32 = 0.5) {
    river^ = {points, tension}
}

// The river as a function of `t`: 0 is the first point, 1 the second, and so on up to len(points) - 1. The path is a cubic Hermite spline through the points (tangents from the neighbours,
// scaled by `tension`); width, depth, level and bank are eased between the neighbouring points, so a value never swings beyond them and a level that falls along the points falls everywhere.
HeightmapRiverAt :: proc(river: ^HeightmapRiver, t: f32) -> HeightmapRiverSample {
    count: int = len(river.points)
    assert(count > 0)
    if count == 1 {
        p: HeightmapRiverPoint = river.points[0]
        return {p.position, {1, 0}, p.width, p.depth, p.level, p.bank}
    }
    clamped: f32 = clamp(t, 0, f32(count - 1))
    i: int = min(int(clamped), count - 2)
    u: f32 = clamped - f32(i)
    p0, p1 := river.points[max(i - 1, 0)], river.points[i]
    p2, p3 := river.points[i + 1], river.points[min(i + 2, count - 1)]
    m1: [2]f32 = (p2.position - p0.position) * river.tension
    m2: [2]f32 = (p3.position - p1.position) * river.tension
    u2, u3: f32 = u * u, u * u * u
    position: [2]f32 = p1.position * (2 * u3 - 3 * u2 + 1) + m1 * (u3 - 2 * u2 + u) + p2.position * (-2 * u3 + 3 * u2) + m2 * (u3 - u2)
    slope: [2]f32 = p1.position * (6 * u2 - 6 * u) + m1 * (3 * u2 - 4 * u + 1) + p2.position * (-6 * u2 + 6 * u) + m2 * (3 * u2 - 2 * u)
    length: f32 = math.sqrt(slope.x * slope.x + slope.y * slope.y)
    tangent: [2]f32 = slope / length if length > 1e-6 else [2]f32{1, 0}
    e: f32 = u2 * (3 - 2 * u)
    return {
        position, tangent,
        p1.width + (p2.width - p1.width) * e, p1.depth + (p2.depth - p1.depth) * e,
        p1.level + (p2.level - p1.level) * e, p1.bank + (p2.bank - p1.bank) * e,
    }
}

// The length of the path, measured along many small steps
HeightmapRiverLength :: proc(river: ^HeightmapRiver) -> (length: f32) {
    if len(river.points) < 2 { return 0 }
    STEPS :: 16
    last: [2]f32 = river.points[0].position
    for k in 1 ..= (len(river.points) - 1) * STEPS {
        at: [2]f32 = HeightmapRiverAt(river, f32(k) / STEPS).position
        d: [2]f32 = at - last
        length += math.sqrt(d.x * d.x + d.y * d.y)
        last = at
    }
    return
}

// Sets every point's level from the ground under it minus `sink` (so the banks stand above the water), then makes the levels never rise downstream: water does not flow uphill. Call it
// before carving, on the uncut map; set `level` by hand instead where the artist wants a particular height (a waterfall is two points with a drop between them).
HeightmapRiverFitLevels :: proc(map_: ^Heightmap, river: ^HeightmapRiver, sink: f32 = 0) {
    for &p, i in river.points {
        ground, _ := HeightmapHeight(map_, p.position.x, p.position.y)
        p.level = ground - sink
        if i > 0 { p.level = min(p.level, river.points[i - 1].level) }
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// the shape in the map

// The samples a stamp of reach `reach` around a position covers
@(private = "file")
stampRange :: proc(map_: ^Heightmap, at: [2]f32, reach: f32) -> (x0, x1, z0, z1: int, any: bool) {
    x0 = int(math.ceil((at.x - reach - map_.origin.x) / map_.cell))
    x1 = int(math.floor((at.x + reach - map_.origin.x) / map_.cell))
    z0 = int(math.ceil((at.y - reach - map_.origin.y) / map_.cell))
    z1 = int(math.floor((at.y + reach - map_.origin.y) / map_.cell))
    if x1 < 0 || z1 < 0 || x0 > map_.width - 1 || z0 > map_.depth - 1 { return }
    return max(x0, 0), min(x1, map_.width - 1), max(z0, 0), min(z1, map_.depth - 1), true
}

// Walks the river in steps of at most half a cell and gives each place to `visit`: the closest place to a sample is the one that matters, so the dense walk stands in for a distance to
// the path
@(private = "file")
walkRiver :: proc(map_: ^Heightmap, river: ^HeightmapRiver, user: rawptr, visit: proc(user: rawptr, sample: HeightmapRiverSample)) {
    if len(river.points) == 0 { return }
    if len(river.points) == 1 {
        visit(user, HeightmapRiverAt(river, 0))
        return
    }
    step: f32 = map_.cell * 0.5
    for i in 0 ..< len(river.points) - 1 {
        chord: [2]f32 = river.points[i + 1].position - river.points[i].position
        parts: int = max(8, int(math.ceil(math.sqrt(chord.x * chord.x + chord.y * chord.y) * 1.3 / step)))
        for k in 0 ..< parts { visit(user, HeightmapRiverAt(river, f32(i) + f32(k) / f32(parts))) }
    }
    visit(user, HeightmapRiverAt(river, f32(len(river.points) - 1)))
}

CarveContext :: struct {
    map_: ^Heightmap,
}

// Cuts the river into the heights: inside the water the bed is `level - depth * (1 - r^2)` (r = distance over half the width: a rounded bed, the water's depth in the middle), and from the
// water's edge the bank rises smoothly to the ground over `bank`. Only lowers (ground already under the bed stays, and a river over low ground does not build banks). Calls
// `HeightmapRefresh`. Carve before the heights are used for anything else, and on a copy or a fresh map when the river is going to be edited (carving again cuts deeper).
HeightmapCarveRiver :: proc(map_: ^Heightmap, river: ^HeightmapRiver) {
    context_: CarveContext = {map_}
    walkRiver(map_, river, &context_, proc(user: rawptr, s: HeightmapRiverSample) {
        map_: ^Heightmap = (^CarveContext)(user).map_
        half: f32 = max(s.width * 0.5, 1e-3)
        reach: f32 = half + max(s.bank, 0)
        x0, x1, z0, z1, any := stampRange(map_, s.position, reach)
        if !any { return }
        for iz in z0 ..= z1 {
            for ix in x0 ..= x1 {
                dx: f32 = map_.origin.x + f32(ix) * map_.cell - s.position.x
                dz: f32 = map_.origin.y + f32(iz) * map_.cell - s.position.y
                d: f32 = math.sqrt(dx * dx + dz * dz)
                i: int = iz * map_.width + ix
                ground: f32 = map_.heights[i]
                target: f32
                if d <= half {
                    r: f32 = d / half
                    target = s.level - s.depth * (1 - r * r)
                } else if d < reach {
                    u: f32 = (d - half) / (reach - half)
                    target = s.level + (ground - s.level) * (u * u * (3 - 2 * u))
                } else {
                    continue
                }
                map_.heights[i] = min(ground, target)
            }
        }
    })
    HeightmapRefresh(map_)
}

MaskContext :: struct {
    map_: ^Heightmap,
    mask: []u8,
    id:   u8,
}

// Writes `id` to `mask` (one byte per sample) for every sample under the water: closer to the path than half the width. For a colour, a material id, a swimming test by sample.
HeightmapRiverMask :: proc(map_: ^Heightmap, river: ^HeightmapRiver, mask: []u8, id: u8) {
    assert(len(mask) >= map_.width * map_.depth)
    context_: MaskContext = {map_, mask, id}
    walkRiver(map_, river, &context_, proc(user: rawptr, s: HeightmapRiverSample) {
        c: ^MaskContext = (^MaskContext)(user)
        half: f32 = max(s.width * 0.5, 1e-3)
        x0, x1, z0, z1, any := stampRange(c.map_, s.position, half)
        if !any { return }
        for iz in z0 ..= z1 {
            for ix in x0 ..= x1 {
                dx: f32 = c.map_.origin.x + f32(ix) * c.map_.cell - s.position.x
                dz: f32 = c.map_.origin.y + f32(iz) * c.map_.cell - s.position.y
                if dx * dx + dz * dz <= half * half { c.mask[iz * c.map_.width + ix] = c.id }
            }
        }
    })
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// asking the river

// The closest place of the path to a world point: `t` (for `HeightmapRiverAt`), the distance and the sample there. The path is walked in small steps and the best one refined.
HeightmapRiverNearest :: proc(river: ^HeightmapRiver, x, z: f32) -> (t, distance: f32, sample: HeightmapRiverSample, ok: bool) {
    count: int = len(river.points)
    if count == 0 { return }
    if count == 1 {
        sample = HeightmapRiverAt(river, 0)
        dx, dz: f32 = x - sample.position.x, z - sample.position.y
        return 0, math.sqrt(dx * dx + dz * dz), sample, true
    }
    STEPS :: 24
    best: f32 = math.F32_MAX
    for k in 0 ..= (count - 1) * STEPS {
        at: [2]f32 = HeightmapRiverAt(river, f32(k) / STEPS).position
        d2: f32 = (at.x - x) * (at.x - x) + (at.y - z) * (at.y - z)
        if d2 < best { best, t = d2, f32(k) / STEPS }
    }
    // a golden section search around the best step
    low: f32 = max(t - 1.0 / STEPS, 0)
    high: f32 = min(t + 1.0 / STEPS, f32(count - 1))
    ratio: f32 = 0.6180339887
    for _ in 0 ..< 20 {
        a: f32 = high - (high - low) * ratio
        b: f32 = low + (high - low) * ratio
        pa, pb := HeightmapRiverAt(river, a).position, HeightmapRiverAt(river, b).position
        if (pa.x - x) * (pa.x - x) + (pa.y - z) * (pa.y - z) < (pb.x - x) * (pb.x - x) + (pb.y - z) * (pb.y - z) { high = b } else { low = a }
    }
    t = (low + high) * 0.5
    sample = HeightmapRiverAt(river, t)
    dx, dz: f32 = x - sample.position.x, z - sample.position.y
    return t, math.sqrt(dx * dx + dz * dz), sample, true
}

HeightmapRiverWaterInfo :: struct {
    level:    f32,       // the water surface height there
    depth:    f32,       // from the surface to the ground (0 when the point is not in the water)
    current:  [2]f32,    // unit direction of the flow (x, z), downstream along the path
    distance: f32,       // from the path
    in_water: bool,      // inside the river's edges with ground under the surface
}

// What a game asks about a point: is it in the river, how deep is the water above the ground there (the map must hold the carved heights), and which way does the current run
HeightmapRiverWater :: proc(map_: ^Heightmap, river: ^HeightmapRiver, x, z: f32) -> (info: HeightmapRiverWaterInfo, ok: bool) {
    _, distance, sample, found := HeightmapRiverNearest(river, x, z)
    if !found { return }
    ground, _ := HeightmapHeight(map_, x, z)
    info = {level = sample.level, current = sample.tangent, distance = distance}
    if distance <= sample.width * 0.5 && ground < sample.level {
        info.in_water = true
        info.depth = sample.level - ground
    }
    return info, true
}

// Ends a tributary on another river: the last point of `river` moves to the closest place of `main`'s path and takes its width, depth, level and bank there, so the two beds meet
// without a step; the points before it are raised where they would lie below that level (water does not run uphill). Call it after `HeightmapRiverFitLevels` of both and before
// carving. Returns the `t` of `main` it joined at.
HeightmapRiverJoin :: proc(river: ^HeightmapRiver, main: ^HeightmapRiver) -> (t: f32, ok: bool) {
    count: int = len(river.points)
    if count < 1 || len(main.points) < 1 { return }
    last: ^HeightmapRiverPoint = &river.points[count - 1]
    sample: HeightmapRiverSample
    t, _, sample, ok = HeightmapRiverNearest(main, last.position.x, last.position.y)
    last^ = {sample.position, sample.width, sample.depth, sample.level, sample.bank}
    for i in 0 ..< count - 1 { river.points[i].level = max(river.points[i].level, sample.level) }
    for i in 1 ..< count { river.points[i].level = min(river.points[i].level, river.points[i - 1].level) }
    return t, true
}
