package marching_squares

// Ray casts and circle sweeps against the outline of a field, without making the outline first: they walk the cells the ray or the sweep touches and
// test the segments of those cells only. For bullets, a character that moves over editable terrain, a camera that must not enter the ground.
// Limits: the start of a ray that is inside of the terrain is a hit at distance 0 (decided with MarchingSquaresInside, the outline itself; the bilinear `MarchingSquaresSolid` can
// differ from the outline by a fraction of a cell); a sweep costs in proportion to the area it covers, so sweep per frame, not across the map.

import "core:math"

Hit :: struct {
    hit: bool,
    distance: f32,          // along the ray (in the units of the direction given, which is normalised: sample units); a sweep: 0 .. 1 of the move
    point: Vec2,            // the contact point
    normal: Vec2,           // out of the terrain
    position: Vec2,         // a sweep: where the center of the circle is at the contact
}

// The segments of a cell as points, outward normal included.
@(private)
cellSegments :: proc(field: []f32, size: Vec2i, iso: f32, x, y: int, smooth: bool) -> (segments: [2]Segment, count: int) {
    crossings, n := cellCrossings(field, size, x, y, iso)
    for i in 0 ..< n {
        segments[i] = {
            sideOfEdge(field, size, x, y, crossings[i].from, iso, smooth),
            sideOfEdge(field, size, x, y, crossings[i].to, iso, smooth),
        }
    }
    return segments, n
}

// The normal pointing out of the terrain for a segment (the inside is on the positive cross side, so out is the other one).
@(private)
outward :: proc(segment: Segment) -> Vec2 {
    d: Vec2 = segment.to - segment.from
    length: f32 = math.hypot(d.x, d.y)
    if length == 0 { return {} }
    return {d.y, -d.x} / length
}

// The first hit of the ray from `origin` along `direction` (any length, not zero), up to `max_distance`.
MarchingSquaresRay :: proc(field: []f32, size: Vec2i, iso: f32, origin, direction: Vec2, max_distance: f32, smooth: bool = true) -> Hit {
    assert(size.x >= 2 && size.y >= 2)
    length: f32 = math.hypot(direction.x, direction.y)
    assert(length > 0, "a ray needs a direction")
    dir: Vec2 = direction / length
    if MarchingSquaresInside(field, size, iso, origin) {
        return {hit = true, distance = 0, point = origin, normal = MarchingSquaresNormal(field, size, origin), position = origin}
    }
    // clip the ray to the field (outside of it nothing is solid)
    enter: f32 = 0
    leave: f32 = max_distance
    low: Vec2 = {0, 0}
    high: Vec2 = {f32(size.x - 1), f32(size.y - 1)}
    for axis in 0 ..< 2 {
        if dir[axis] == 0 {
            if origin[axis] < low[axis] || origin[axis] > high[axis] { return {} }
            continue
        }
        t0: f32 = (low[axis] - origin[axis]) / dir[axis]
        t1: f32 = (high[axis] - origin[axis]) / dir[axis]
        enter = max(enter, min(t0, t1))
        leave = min(leave, max(t0, t1))
    }
    if enter > leave { return {} }
    // walk the cells (Amanatides and Woo): the cell of the entry point, then the nearest cell border again and again
    start: Vec2 = origin + dir * enter
    cell: Vec2i = {clamp(int(start.x), 0, size.x - 2), clamp(int(start.y), 0, size.y - 2)}
    step: Vec2i = {1 if dir.x > 0 else -1, 1 if dir.y > 0 else -1}
    next_border: [2]f32
    delta: [2]f32
    for axis in 0 ..< 2 {
        if dir[axis] == 0 {
            next_border[axis] = max(f32)
            delta[axis] = max(f32)
            continue
        }
        border: f32 = f32(cell[axis] + (1 if step[axis] > 0 else 0))
        next_border[axis] = (border - origin[axis]) / dir[axis]
        delta[axis] = f32(step[axis]) / dir[axis]
    }
    for {
        segments, count := cellSegments(field, size, iso, cell.x, cell.y, smooth)
        best: Hit
        for i in 0 ..< count {
            t, ok := rayVsSegment(origin, dir, segments[i])
            if ok && t <= leave && (!best.hit || t < best.distance) {
                best = {hit = true, distance = t, point = origin + dir * t, normal = outward(segments[i])}
                best.position = best.point
            }
        }
        exit: f32 = min(next_border.x, next_border.y)
        if best.hit && best.distance <= exit + 1e-4 {
            return best
        }
        if exit > leave { return {} }
        axis: int = 0 if next_border.x < next_border.y else 1
        cell[axis] += step[axis]
        next_border[axis] += abs(delta[axis])
        if cell.x < 0 || cell.y < 0 || cell.x > size.x - 2 || cell.y > size.y - 2 { return {} }
    }
}

@(private)
rayVsSegment :: proc(origin, dir: Vec2, segment: Segment) -> (t: f32, ok: bool) {
    edge: Vec2 = segment.to - segment.from
    denominator: f32 = dir.x * edge.y - dir.y * edge.x
    if abs(denominator) < 1e-9 { return }
    offset: Vec2 = segment.from - origin
    t = (offset.x * edge.y - offset.y * edge.x) / denominator
    along: f32 = (offset.x * dir.y - offset.y * dir.x) / denominator
    return t, t >= 0 && along >= -1e-5 && along <= 1 + 1e-5
}

// Where a point moving along `dir` (unit) first comes within `radius` of `center`.
@(private)
rayVsCircle :: proc(origin, dir, center: Vec2, radius: f32) -> (t: f32, ok: bool) {
    to_center: Vec2 = origin - center
    b: f32 = to_center.x * dir.x + to_center.y * dir.y
    c: f32 = to_center.x * to_center.x + to_center.y * to_center.y - radius * radius
    if c <= 0 { return 0, true }
    discriminant: f32 = b * b - c
    if b >= 0 || discriminant < 0 { return }
    return -b - math.sqrt(discriminant), true
}

// Moves a circle of `radius` from `from` to `to` and reports where it first touches the terrain: `distance` is the fraction of the move (0 .. 1), `position`
// the center there (a character stops, or slides along `normal`), `point` the contact. A circle that starts inside of the terrain or overlapping the outline hits at 0.
MarchingSquaresSweepCircle :: proc(field: []f32, size: Vec2i, iso: f32, from, to: Vec2, radius: f32, smooth: bool = true) -> Hit {
    assert(size.x >= 2 && size.y >= 2)
    assert(radius > 0)
    if MarchingSquaresInside(field, size, iso, from) {
        return {hit = true, distance = 0, point = from, position = from, normal = MarchingSquaresNormal(field, size, from)}
    }
    move: Vec2 = to - from
    move_length: f32 = math.hypot(move.x, move.y)
    dir: Vec2 = move / move_length if move_length > 0 else Vec2{1, 0}
    area: Cells = clampCells(size, {
        {int(math.floor(min(from.x, to.x) - radius)) - 1, int(math.floor(min(from.y, to.y) - radius)) - 1},
        {int(math.ceil(max(from.x, to.x) + radius)) + 1, int(math.ceil(max(from.y, to.y) + radius)) + 1},
    })
    best: Hit
    best_t: f32 = max(f32)
    for y in area.min.y ..< area.max.y {
        for x in area.min.x ..< area.max.x {
            segments, count := cellSegments(field, size, iso, x, y, smooth)
            for i in 0 ..< count {
                t, contact, normal, ok := sweepVsSegment(from, dir, move_length, radius, segments[i])
                if ok && t < best_t {
                    best_t = t
                    best = {hit = true, distance = t / move_length if move_length > 0 else 0, normal = normal, point = contact, position = from + dir * t}
                }
            }
        }
    }
    return best
}

// The first contact of a circle moving along `dir` for `length` with one segment: its two end points and the line pushed out by the radius (the outside only).
@(private)
sweepVsSegment :: proc(from, dir: Vec2, length, radius: f32, segment: Segment) -> (t: f32, contact: Vec2, normal: Vec2, ok: bool) {
    t = max(f32)
    // already touching: the nearest point of the segment is within the radius
    near: f32 = distanceToSegment(from, segment.from, segment.to)
    if near <= radius {
        axis: Vec2 = segment.to - segment.from
        length_squared: f32 = axis.x * axis.x + axis.y * axis.y
        u: f32 = clamp(((from.x - segment.from.x) * axis.x + (from.y - segment.from.y) * axis.y) / length_squared, 0, 1) if length_squared > 0 else 0
        point: Vec2 = segment.from + axis * u
        away: Vec2 = from - point
        away_length: f32 = math.hypot(away.x, away.y)
        n: Vec2 = away / away_length if away_length > 1e-6 else outward(segment)
        return 0, point, n, true
    }
    for end in ([2]Vec2{segment.from, segment.to}) {
        hit_t, hit_ok := rayVsCircle(from, dir, end, radius)
        if hit_ok && hit_t <= length && hit_t < t {
            at: Vec2 = from + dir * hit_t
            away: Vec2 = at - end
            t = hit_t
            contact = end
            normal = away / max(math.hypot(away.x, away.y), 1e-9)
            ok = true
        }
    }
    out: Vec2 = outward(segment)
    shifted: Segment = {segment.from + out * radius, segment.to + out * radius}
    hit_t, hit_ok := rayVsSegment(from, dir, shifted)
    if hit_ok && hit_t <= length && hit_t < t && dir.x * out.x + dir.y * out.y < 0 {
        t = hit_t
        contact = from + dir * hit_t - out * radius
        normal = out
        ok = true
    }
    return
}
