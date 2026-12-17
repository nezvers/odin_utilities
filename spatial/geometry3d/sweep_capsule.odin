package geometry3d

import "core:math"
import "core:math/linalg"

// A capsule (segment and radius) moving against a still shape; the same answer as the sphere sweeps in sweep.odin (`t` the fraction of `delta`, `point` on the still shape,
// `normal` toward the mover). A capsule touches a convex solid first with an end cap (a sphere sweep) or with its side against an edge of the solid. The side against an edge is
// a ray: the points `e - a` of the two segments form a parallelogram, and the capsules are in contact when the origin, moved by `delta`, is within the radius of it, which
// is a ray against two planes and four capsules around the parallelogram.
//
// Starting in contact: a move into the shape hits at t = 0, a move away or along it does not. The normal then comes from the closest feature, or is zero when the segment lies in
// the solid (a triangle gives its face normal). That start normal is the closest of the ends and of the edges, which is right for resting contacts and approximate for a segment
// that crosses a shape.

// Two segments, one moving by `length` along `direction`, in contact at some distance along the way (none when they pass each other); a point is a segment with e0 == e1
@(private = "package")
sweepSegments :: proc(a0, a1, e0, e1: vec3, radius: f32, direction: vec3, length: f32, flat_only := false) -> (distance: f32, ok: bool) {
    u: vec3 = e1 - e0
    v: vec3 = a0 - a1
    p00: vec3 = e0 - a0
    p10: vec3 = e1 - a0
    p01: vec3 = e0 - a1
    p11: vec3 = e1 - a1
    ray: Ray = {{}, direction}
    best: f32 = length
    sides: [4][2]vec3 = {{p00, p10}, {p01, p11}, {p00, p01}, {p10, p11}}
    // a radius of 0 (solid against solid, sweep_poly.odin) has only the flat part: the corners are rays of their own there
    for side in sides {
        if radius <= 0 || flat_only { break }
        if h, got := RaycastCapsule(ray, {side[0], side[1], radius}, best); got && h.t <= best {
            best, ok = h.t, true
        }
    }
    n: vec3 = linalg.cross(u, v)
    length2: f32 = linalg.dot(n, n)
    if length2 > 1e-10 {
        n /= math.sqrt(length2)
        s0: f32 = -linalg.dot(n, p00)
        side: f32 = -1 if s0 < 0 else 1
        closing: f32 = -side * linalg.dot(n, direction)
        if math.abs(s0) >= radius && closing > EPSILON {
            d: f32 = (math.abs(s0) - radius) / closing
            if d <= best {
                w: vec3 = direction * d - n * (side * radius) - p00
                a: f32 = linalg.dot(u, u)
                b: f32 = linalg.dot(u, v)
                c: f32 = linalg.dot(v, v)
                e: f32 = linalg.dot(w, u)
                f: f32 = linalg.dot(w, v)
                determinant: f32 = a * c - b * b
                if determinant > 0 {
                    s: f32 = (e * c - f * b) / determinant
                    q: f32 = (f * a - e * b) / determinant
                    if s >= 0 && s <= 1 && q >= 0 && q <= 1 { best, ok = d, true }
                }
            }
        }
    }
    return best, ok
}

// The contact of a capsule with a still segment (radius `still_radius`, 0 for an edge of a solid), from where the capsule stops
@(private = "file")
capsuleContact :: proc(c: Capsule, delta: vec3, fraction: f32, e0, e1: vec3, still_radius: f32) -> (hit: SweepHit, ok: bool) {
    on_first, on_second, _ := ClosestLineLine({c.a + delta * fraction, c.b + delta * fraction}, {e0, e1})
    normal: vec3 = linalg.normalize0(on_first - on_second)
    if normal == {} { normal = -linalg.normalize0(delta) }
    if fraction <= 0 && linalg.dot(normal, delta) >= 0 { return }
    return {max(fraction, 0), on_second + normal * still_radius, normal}, true
}

// The capsule already overlaps: the nearest end or edge says which way is out
@(private = "file")
capsuleStart :: proc(c: Capsule, delta: vec3, edges: [][2]vec3, end_closest: [2]vec3, fallback: vec3) -> (hit: SweepHit, ok: bool) {
    best: f32 = math.F32_MAX
    normal, point: vec3
    for e in edges {
        on_first, on_second, d2 := ClosestLineLine({c.a, c.b}, {e[0], e[1]})
        if d2 < best { best, normal, point = d2, on_first - on_second, on_second }
    }
    ends: [2]vec3 = {c.a, c.b}
    for i in 0 ..< 2 {
        d: vec3 = ends[i] - end_closest[i]
        if d2 := linalg.dot(d, d); d2 < best { best, normal, point = d2, d, end_closest[i] }
    }
    if best < 1e-8 {
        if fallback == {} { return {0, point, {}}, true }
        n: vec3 = fallback
        if linalg.dot(n, delta) > 0 { n = -n }
        return {0, point, n}, true
    }
    normal = linalg.normalize0(normal)
    if linalg.dot(normal, delta) < 0 { return {0, point, normal}, true }
    return
}

@(private = "file")
sweepCapsuleSegment :: proc(c: Capsule, delta: vec3, e0, e1: vec3, still_radius: f32, overlapping: bool) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if !sweepMayMeet(CapsuleBounds(c), delta, BoxGrow(BoxMerge({e0, e0}, {e1, e1}), still_radius)) && !overlapping { return }
    if overlapping { return capsuleStart(c, delta, [][2]vec3{{e0, e1}}, {ClosestLinePoint({e0, e1}, c.a), ClosestLinePoint({e0, e1}, c.b)}, {}) }
    d, found := sweepSegments(c.a, c.b, e0, e1, c.radius + still_radius, direction, length)
    if !found { return }
    return capsuleContact(c, delta, d / length, e0, e1, still_radius)
}

SweepCapsuleSphere :: proc(c: Capsule, delta: vec3, s: Sphere) -> (hit: SweepHit, ok: bool) {
    return sweepCapsuleSegment(c, delta, s.centre, s.centre, s.radius, OverlapsCapsuleSphere(c, s))
}

SweepCapsuleCapsule :: proc(c: Capsule, delta: vec3, other: Capsule) -> (hit: SweepHit, ok: bool) {
    return sweepCapsuleSegment(c, delta, other.a, other.b, other.radius, OverlapsCapsuleCapsule(c, other))
}

// Either end cap reaches the plane first (a distance to a plane is linear along the segment); a segment that crosses it starts in contact
SweepCapsulePlane :: proc(c: Capsule, delta: vec3, p: Plane) -> (hit: SweepHit, ok: bool) {
    if linalg.dot(delta, delta) < EPSILON * EPSILON { return }
    da: f32 = PlaneDistance(p, c.a)
    db: f32 = PlaneDistance(p, c.b)
    if (da < 0) != (db < 0) {
        n: vec3 = p.normal
        if linalg.dot(n, delta) > 0 { n = -n }
        if linalg.dot(n, delta) < 0 { return {0, ClosestPlanePoint(p, c.a), n}, true }
        return
    }
    first, got := SweepSpherePlane({c.a, c.radius}, delta, p)
    second, got2 := SweepSpherePlane({c.b, c.radius}, delta, p)
    if got2 && (!got || second.t < first.t) { return second, true }
    return first, got
}

@(private = "file")
corners_sign :: proc(corner: int, axis: uint) -> f32 {
    return 1 if corner & (1 << axis) != 0 else -1
}

@(private = "file")
boxEdges :: proc(corners: [8]vec3) -> (edges: [12][2]vec3) {
    n: int
    for i in 0 ..< 8 {
        for bit in ([3]int{1, 2, 4}) {
            if i & bit != 0 { continue }
            edges[n] = {corners[i], corners[i | bit]}
            n += 1
        }
    }
    return
}

// Shared by the box and the triangle: end caps are sphere sweeps (they also cover the capsule's ends against the edges and corners), what is left is the capsule's side: against a
// corner of the solid (a ray from the corner back through the capsule) and against the flat part of an edge pair (sweepSegments without its capsules, which the end caps and the corner
// rays cover). Corners are not tested once per edge.
@(private = "file")
sweepCapsuleEdges :: proc(c: Capsule, delta: vec3, corners: []vec3, edges: [][2]vec3, cap_a, cap_b: SweepHit, got_a, got_b: bool) -> (hit: SweepHit, ok: bool) {
    direction, length, _ := sweepDirection(delta)
    best: f32 = math.F32_MAX
    first, second: vec3                 // the contact's still segment when a side wins
    side_wins: bool
    if got_a { best, hit, ok = cap_a.t, cap_a, true }
    if got_b && cap_b.t < best { best, hit, ok = cap_b.t, cap_b, true }
    for v in corners {
        reach: f32 = 1 if !ok else best
        if !sweepMayMeet(CapsuleBounds(c), delta * reach, {v, v}) { continue }
        if h, got := RaycastCapsule({v, -direction}, c, reach * length); got && h.t / length < best {
            best, first, second, side_wins = h.t / length, v, v, true
        }
    }
    for e in edges {
        // an edge that the capsule, travelling only as far as the best contact so far, cannot reach is skipped without a ray
        reach: f32 = 1 if !ok && !side_wins else best
        if !sweepMayMeet(CapsuleBounds(c), delta * reach, {linalg.min(e[0], e[1]), linalg.max(e[0], e[1])}) { continue }
        d, found := sweepSegments(c.a, c.b, e[0], e[1], c.radius, direction, reach * length, true)
        if found && d / length < best {
            best, first, second, side_wins = d / length, e[0], e[1], true
        }
    }
    if side_wins { return capsuleContact(c, delta, best, first, second, 0) }
    return hit, ok
}

SweepCapsuleBox :: proc(c: Capsule, delta: vec3, b: Box) -> (hit: SweepHit, ok: bool) {
    if linalg.dot(delta, delta) < EPSILON * EPSILON { return }
    if !sweepMayMeet(CapsuleBounds(c), delta, b) { return }
    corners: [8]vec3 = BoxCorners(b)
    if OverlapsCapsuleBox(c, b) {
        edges: [12][2]vec3 = boxEdges(corners)
        return capsuleStart(c, delta, edges[:], {ClosestBoxPoint(b, c.a), ClosestBoxPoint(b, c.b)}, {})
    }
    cap_a, got_a := SweepSphereBox({c.a, c.radius}, delta, b)
    cap_b, got_b := SweepSphereBox({c.b, c.radius}, delta, b)
    // only the edges that can have a contact against the move (see boxEdgeFaces)
    facing: [12][2]vec3
    count: int
    for i in 0 ..< 8 {
        for bit in ([3]int{1, 2, 4}) {
            if i & bit != 0 || !boxEdgeFaces(i, bit, delta) { continue }
            facing[count] = {corners[i], corners[i | bit]}
            count += 1
        }
    }
    // a corner matters only when one of its three faces faces against the move
    seen: [8]vec3
    seen_count: int
    for i in 0 ..< 8 {
        if (corners_sign(i, 0) * delta.x < 0) || (corners_sign(i, 1) * delta.y < 0) || (corners_sign(i, 2) * delta.z < 0) {
            seen[seen_count] = corners[i]
            seen_count += 1
        }
    }
    return sweepCapsuleEdges(c, delta, seen[:seen_count], facing[:count], cap_a, cap_b, got_a, got_b)
}

SweepCapsuleTriangle :: proc(c: Capsule, delta: vec3, t: Triangle) -> (hit: SweepHit, ok: bool) {
    if linalg.dot(delta, delta) < EPSILON * EPSILON { return }
    if !sweepMayMeet(CapsuleBounds(c), delta, TriangleBounds(t)) { return }
    edges: [3][2]vec3 = {{t.a, t.b}, {t.b, t.c}, {t.c, t.a}}
    if OverlapsCapsuleTriangle(c, t) {
        return capsuleStart(c, delta, edges[:], {ClosestTrianglePoint(t, c.a), ClosestTrianglePoint(t, c.b)}, TriangleNormal(t))
    }
    cap_a, got_a := SweepSphereTriangle({c.a, c.radius}, delta, t)
    cap_b, got_b := SweepSphereTriangle({c.b, c.radius}, delta, t)
    corners: [3]vec3 = {t.a, t.b, t.c}
    return sweepCapsuleEdges(c, delta, corners[:], edges[:], cap_a, cap_b, got_a, got_b)
}

SweepCapsuleObb :: proc(c: Capsule, delta: vec3, o: Obb) -> (hit: SweepHit, ok: bool) {
    local, got := SweepCapsuleBox({ObbToLocal(o, c.a), ObbToLocal(o, c.b), c.radius}, ObbDirectionToLocal(o, delta), obbLocalBox(o))
    if !got { return }
    return {local.t, ObbToWorld(o, local.point), ObbDirectionToWorld(o, local.normal)}, true
}
