package marching_squares

// A box (a platformer character) moving over the terrain: where it first touches the outline, and a slide along what it meets. The box does not rotate (its sides are
// parallel to the axes), `half` is half its width and height. Each outline segment is grown by the box (the hull of the segment's two ends with the four corners of the box,
// a convex polygon) and the centre of the box travels as a ray through those polygons: exact for the outline, no stepping, nothing tunnels. Like the circle sweep it works
// on the cells the move touches only.

import "core:math"

// The convex hull of the 8 points (two segment ends, each with the four corners of the box around it), counter clockwise. Returns the number of points.
@(private)
growSegment :: proc(segment: Segment, half: Vec2, out: ^[8]Vec2) -> int {
    points: [8]Vec2
    n: int
    for end in ([2]Vec2{segment.from, segment.to}) {
        for corner in ([4]Vec2{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}) {
            points[n] = end + corner * half
            n += 1
        }
    }
    // insertion sort by x then y, then the monotone chain
    for i in 1 ..< n {
        p: Vec2 = points[i]
        j: int = i - 1
        for j >= 0 && (points[j].x > p.x || (points[j].x == p.x && points[j].y > p.y)) {
            points[j + 1] = points[j]
            j -= 1
        }
        points[j + 1] = p
    }
    cross :: proc(o, a, b: Vec2) -> f32 {
        return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }
    hull: [16]Vec2
    count: int
    for i in 0 ..< n {
        for count >= 2 && cross(hull[count - 2], hull[count - 1], points[i]) <= 0 { count -= 1 }
        hull[count] = points[i]
        count += 1
    }
    lower: int = count + 1
    for i := n - 2; i >= 0; i -= 1 {
        for count >= lower && cross(hull[count - 2], hull[count - 1], points[i]) <= 0 { count -= 1 }
        hull[count] = points[i]
        count += 1
    }
    count -= 1
    for i in 0 ..< count { out[i] = hull[i] }
    return count
}

// The first contact of a ray (the centre of the box) with the polygon, `from + dir * t` for t in 0 .. length. A start inside or on the polygon hits at 0 only when the move
// goes into it, so a box that rests on the ground and moves along it or away is free.
@(private)
rayVsPolygon :: proc(from, dir: Vec2, length: f32, polygon: []Vec2) -> (t: f32, normal: Vec2, ok: bool) {
    enter: f32 = -max(f32)
    leave: f32 = max(f32)
    enter_normal: Vec2
    deepest: f32 = -max(f32)
    deepest_normal: Vec2
    inside: bool = true
    for i in 0 ..< len(polygon) {
        a: Vec2 = polygon[i]
        b: Vec2 = polygon[(i + 1) % len(polygon)]
        edge: Vec2 = b - a
        edge_length: f32 = math.hypot(edge.x, edge.y)
        if edge_length < 1e-9 { continue }
        n: Vec2 = {edge.y, -edge.x} / edge_length                  // outward for a counter clockwise polygon
        distance: f32 = n.x * (from.x - a.x) + n.y * (from.y - a.y)
        speed: f32 = n.x * dir.x + n.y * dir.y
        if distance > 0 { inside = false }
        if distance > deepest {
            deepest = distance
            deepest_normal = n
        }
        if speed == 0 {
            // parallel: outside, or just grazing the side, is no hit
            if distance >= -1e-5 { return }
            continue
        }
        hit_t: f32 = -distance / speed
        if speed < 0 {
            if hit_t > enter {
                enter = hit_t
                enter_normal = n
            }
        } else {
            leave = min(leave, hit_t)
        }
    }
    if inside {
        // on or inside: only a move into the nearest side counts
        if deepest_normal.x * dir.x + deepest_normal.y * dir.y < -1e-6 { return 0, deepest_normal, true }
        return
    }
    if enter > leave || enter > length || leave < 0 || enter < 0 { return }
    return enter, enter_normal, true
}

// Moves a box of half size `half` from the centre `from` to `to` and reports where it first touches the terrain: `distance` is the fraction of the move (0 .. 1),
// `position` the centre there (a character stops, or slides along `normal`), `point` the nearest point of the outline. A box whose centre starts inside the terrain hits at
// 0 with the normal of the field there; one that touches the outline hits at 0 only when it moves into it.
MarchingSquaresSweepBox :: proc(field: []f32, size: Vec2i, iso: f32, from, to: Vec2, half: Vec2, smooth: bool = true) -> Hit {
    assert(size.x >= 2 && size.y >= 2)
    assert(half.x > 0 && half.y > 0)
    if MarchingSquaresInside(field, size, iso, from) {
        return {hit = true, distance = 0, point = from, position = from, normal = MarchingSquaresNormal(field, size, from)}
    }
    move: Vec2 = to - from
    move_length: f32 = math.hypot(move.x, move.y)
    if move_length < 1e-9 { return {} }
    dir: Vec2 = move / move_length
    area: Cells = clampCells(size, {
        {int(math.floor(min(from.x, to.x) - half.x)) - 1, int(math.floor(min(from.y, to.y) - half.y)) - 1},
        {int(math.ceil(max(from.x, to.x) + half.x)) + 1, int(math.ceil(max(from.y, to.y) + half.y)) + 1},
    })
    best: Hit
    best_t: f32 = max(f32)
    for y in area.min.y ..< area.max.y {
        for x in area.min.x ..< area.max.x {
            segments, count := cellSegments(field, size, iso, x, y, smooth)
            for i in 0 ..< count {
                polygon: [8]Vec2
                n: int = growSegment(segments[i], half, &polygon)
                t, normal, ok := rayVsPolygon(from, dir, move_length, polygon[:n])
                if !ok || t >= best_t { continue }
                best_t = t
                at: Vec2 = from + dir * t
                u: f32 = 0
                axis: Vec2 = segments[i].to - segments[i].from
                axis_squared: f32 = axis.x * axis.x + axis.y * axis.y
                if axis_squared > 0 { u = clamp(((at.x - segments[i].from.x) * axis.x + (at.y - segments[i].from.y) * axis.y) / axis_squared, 0, 1) }
                best = {hit = true, distance = t / move_length, normal = normal, point = segments[i].from + axis * u, position = at}
            }
        }
    }
    return best
}

// Moves the box by `move` and slides along the outline it meets: after a hit the part of the move that is left loses its component into the surface (`normal`), up to
// `iterations` times. Returns the new centre, whether anything was hit and the normal of the last hit (a platformer is on the ground when it points up, y negative
// when y grows downwards). A box is kept `skin` off the surface it hit so rounding does not push it in.
MarchingSquaresSlideBox :: proc(
    field: []f32, size: Vec2i, iso: f32, from: Vec2, move: Vec2, half: Vec2, iterations: int = 3, skin: f32 = 0.001, smooth: bool = true,
) -> (position: Vec2, hit: bool, normal: Vec2) {
    position = from
    remaining: Vec2 = move
    for _ in 0 ..< iterations {
        h: Hit = MarchingSquaresSweepBox(field, size, iso, position, position + remaining, half, smooth)
        if !h.hit { return position + remaining, hit, normal }
        hit = true
        normal = h.normal
        if h.normal == {0, 0} { return position, true, normal }
        position += remaining * h.distance + h.normal * skin
        remaining *= 1 - h.distance
        remaining -= h.normal * (remaining.x * h.normal.x + remaining.y * h.normal.y)
        if remaining.x * remaining.x + remaining.y * remaining.y < 1e-12 { break }
    }
    return position, hit, normal
}
