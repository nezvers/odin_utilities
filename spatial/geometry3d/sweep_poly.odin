package geometry3d

import "core:math/linalg"

// Oriented boxes and triangles moving against oriented boxes and triangles (same answer as sweep.odin: `t` the fraction of `delta`, `point` on the still shape, `normal` toward the
// mover). Two convex solids touch first with a corner of one on a face of the other, or with an edge of one across an edge of the other, so the sweep is
//   - every corner of the mover as a ray along `delta` against the still solid,
//   - every corner of the still solid as a ray along `-delta` against the mover,
//   - every edge pair: `sweepSegments` with radius 0 (the segment of one sweeps a parallelogram, the other edge has to cross it).
// A triangle is a flat solid with two faces. Shapes that start touching or overlapping stop a move into them at t = 0 and let a move away or along them go; for a pair that holds a
// triangle the start normal is the triangle's face normal (against the move), for two boxes the shallowest way out.

SweepObbObb :: proc(mover: Obb, delta: vec3, still: Obb) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if contact, overlapping := PenetrationObbObb(mover, still); overlapping {
        n: vec3 = -contact.normal
        if linalg.dot(n, delta) < 0 { return {0, ClosestObbPoint(still, mover.centre), n}, true }
        return
    }
    if !sweepMayMeet(ObbBounds(mover), delta, ObbBounds(still)) { return }
    return sweepSolids(Solid(mover), obbCorners(mover), obbEdges(), Solid(still), obbCorners(still), obbEdges(), delta, direction, length)
}

SweepObbBox :: proc(mover: Obb, delta: vec3, still: Box) -> (hit: SweepHit, ok: bool) {
    return SweepObbObb(mover, delta, ObbFromBox(still))
}

SweepObbTriangle :: proc(mover: Obb, delta: vec3, still: Triangle) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if OverlapsObbTriangle(mover, still) { return flatStart(delta, still, ClosestTrianglePoint(still, mover.centre)) }
    if !sweepMayMeet(ObbBounds(mover), delta, TriangleBounds(still)) { return }
    return sweepSolids(Solid(mover), obbCorners(mover), obbEdges(), Solid(still), triangleCorners(still), triangleEdges(), delta, direction, length)
}

SweepTriangleObb :: proc(mover: Triangle, delta: vec3, still: Obb) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if OverlapsObbTriangle(still, mover) { return flatStart(delta, mover, ClosestObbPoint(still, mover.a)) }
    if !sweepMayMeet(TriangleBounds(mover), delta, ObbBounds(still)) { return }
    return sweepSolids(Solid(mover), triangleCorners(mover), triangleEdges(), Solid(still), obbCorners(still), obbEdges(), delta, direction, length)
}

SweepTriangleTriangle :: proc(mover: Triangle, delta: vec3, still: Triangle) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if OverlapsTriangleTriangle(mover, still) { return flatStart(delta, still, ClosestTrianglePoint(still, mover.a)) }
    if !sweepMayMeet(TriangleBounds(mover), delta, TriangleBounds(still)) { return }
    return sweepSolids(Solid(mover), triangleCorners(mover), triangleEdges(), Solid(still), triangleCorners(still), triangleEdges(), delta, direction, length)
}

OverlapsObbTriangle :: proc(o: Obb, t: Triangle) -> bool {
    local: Triangle = {ObbToLocal(o, t.a), ObbToLocal(o, t.b), ObbToLocal(o, t.c)}
    return OverlapsBoxTriangle(obbLocalBox(o), local)
}

// ------------------------------------------------------------------------------------------------------------------------

@(private = "file")
Solid :: union {
    Obb,
    Triangle,
}

@(private = "file")
Corners :: struct {
    points: [8]vec3,
    count:  int,
}

@(private = "file")
Edges :: struct {
    pairs: [12][2]u8,
    count: int,
}

@(private = "file")
obbCorners :: proc(o: Obb) -> Corners {
    return {ObbCorners(o), 8}
}

@(private = "file")
triangleCorners :: proc(t: Triangle) -> Corners {
    return {{t.a, t.b, t.c, {}, {}, {}, {}, {}}, 3}
}

// The corners are numbered like BoxCorners: an edge joins two that differ in one bit
@(private = "file")
obbEdges :: proc() -> (edges: Edges) {
    for i in 0 ..< 8 {
        for bit in ([3]int{1, 2, 4}) {
            if i & bit != 0 { continue }
            edges.pairs[edges.count] = {u8(i), u8(i | bit)}
            edges.count += 1
        }
    }
    return
}

@(private = "file")
triangleEdges :: proc() -> Edges {
    return {{{0, 1}, {1, 2}, {2, 0}, {}, {}, {}, {}, {}, {}, {}, {}, {}}, 3}
}

@(private = "file")
raySolid :: proc(s: Solid, r: Ray, max_distance: f32) -> (hit: Hit, ok: bool) {
    switch v in s {
    case Obb: return RaycastObb(r, v, max_distance)
    case Triangle: return RaycastTriangle(r, v, max_distance)
    }
    return
}

// Already touching: a flat shape is in the pair, so the way out is its face normal, against the move
@(private = "file")
flatStart :: proc(delta: vec3, flat: Triangle, point: vec3) -> (hit: SweepHit, ok: bool) {
    n: vec3 = TriangleNormal(flat)
    if linalg.dot(n, delta) > 0 { n = -n }
    if linalg.dot(n, delta) < 0 { return {0, point, n}, true }
    return
}

@(private = "file")
sweepSolids :: proc(mover: Solid, a: Corners, a_edges: Edges, still: Solid, b: Corners, b_edges: Edges, delta, direction: vec3, length: f32) -> (hit: SweepHit, ok: bool) {
    best: f32 = length                 // distance along the move of the best contact so far
    for i in 0 ..< a.count {
        if h, got := raySolid(still, {a.points[i], direction}, best); got && h.t <= best {
            best, hit, ok = h.t, SweepHit{h.t / length, h.point, h.normal}, true
        }
    }
    for i in 0 ..< b.count {
        // the still corner travels backwards through the mover; its normal faces the corner, the mover's side is the other way
        if h, got := raySolid(mover, {b.points[i], -direction}, best); got && h.t <= best {
            best, hit, ok = h.t, SweepHit{h.t / length, b.points[i], -h.normal}, true
        }
    }
    for ea in 0 ..< a_edges.count {
        a0: vec3 = a.points[a_edges.pairs[ea][0]]
        a1: vec3 = a.points[a_edges.pairs[ea][1]]
        // the edge as far as it can travel before the best contact so far; a still edge outside of that box is not tested
        travel: vec3 = delta * (best / length)
        swept: Box = {linalg.min(a0, a1) + linalg.min(travel, vec3{}), linalg.max(a0, a1) + linalg.max(travel, vec3{})}
        for eb in 0 ..< b_edges.count {
            b0: vec3 = b.points[b_edges.pairs[eb][0]]
            b1: vec3 = b.points[b_edges.pairs[eb][1]]
            if !OverlapsBoxBox(swept, BoxGrow({linalg.min(b0, b1), linalg.max(b0, b1)}, 1e-4)) { continue }
            d, got := sweepSegments(a0, a1, b0, b1, 0, direction, best)
            if !got || d > best { continue }
            n: vec3 = linalg.normalize0(linalg.cross(a1 - a0, b1 - b0))
            if n == {} { n = -direction }
            if linalg.dot(n, delta) > 0 { n = -n }
            on_first, on_second, _ := ClosestLineLine({a0 + direction * d, a1 + direction * d}, {b0, b1})
            _ = on_first
            best, hit, ok = d, SweepHit{d / length, on_second, n}, true
        }
    }
    // touching and leaving cannot happen here (starts in contact were handled), but a contact at 0 that is not into the surface is no hit
    if ok && hit.t <= 0 && linalg.dot(hit.normal, delta) >= 0 { return {}, false }
    return
}
