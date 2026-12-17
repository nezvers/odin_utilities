package geometry3d

import "core:math"
import "core:math/linalg"

// A moving shape against a still one: the shape travels the straight line `delta` and the answer is the first contact. `t` is the FRACTION of `delta` (0 to 1: where the moving
// shape stops is `centre + delta * t`), `point` is on the still shape's surface and `normal` points from there toward the moving shape. Contacts on faces, edges and corners are
// exact (each is a ray against the still shape grown by the radius).
//
// Starting in contact: a sphere that overlaps a surface hits at t = 0 when its move goes into it and does not hit when it moves away or along it, so a slide that stays on a wall
// is free. A sphere whose centre is inside a solid shape hits at 0 with a zero normal. A move of zero length never hits.

SweepHit :: struct {
    t:      f32,
    point:  vec3,
    normal: vec3,
}

@(private = "package")
sweepDirection :: proc(delta: vec3) -> (direction: vec3, length: f32, ok: bool) {
    length = linalg.length(delta)
    if length < EPSILON { return }
    return delta / length, length, true
}

// A sphere already inside the grown shape (closer than its radius to the shape): decided without a ray
@(private = "file")
sweepStart :: proc(centre: vec3, radius: f32, closest: vec3, delta: vec3) -> (hit: SweepHit, ok: bool, done: bool) {
    d: vec3 = centre - closest
    length2: f32 = linalg.dot(d, d)
    if length2 >= radius * radius { return }
    done = true
    if length2 < EPSILON * EPSILON { return {0, centre, {}}, true, true }
    normal: vec3 = d / math.sqrt(length2)
    if linalg.dot(normal, delta) < 0 { return {0, closest, normal}, true, true }
    return {}, false, true
}

// The contact from the place the centre stops: the normal is found from the closest point of the still shape, so it is right on faces, edges and corners alike
@(private = "file")
sweepContact :: proc(delta: vec3, fraction: f32, at: vec3, point: vec3) -> (hit: SweepHit, ok: bool) {
    normal: vec3 = linalg.normalize0(at - point)
    if normal == {} { normal = -linalg.normalize0(delta) }
    // touching and leaving, or running along: not a hit
    if fraction <= 0 && linalg.dot(normal, delta) >= 0 { return }
    return {max(fraction, 0), point, normal}, true
}

// Can the mover's box, swept along `delta`, reach the still shape's box at all: the cheap reject before the rays (most pairs a broad phase hands over do not touch). The margin keeps a
// contact that rounding puts a hair outside of the box from being lost.
@(private = "package")
sweepMayMeet :: proc(moving: Box, delta: vec3, still: Box) -> bool {
    swept: Box = BoxMerge(moving, {moving.min + delta, moving.max + delta})
    return OverlapsBoxBox(swept, BoxGrow(still, 1e-4))
}

// Can the contact on this edge of a box oppose the move? The rounded edge has the normals between those of its two faces, so one of the faces has to face against `delta`.
// `corner` and `bit` name the edge as BoxCorners numbers it (the corner at its min end and the axis it runs along). Most edges of a box do not qualify for a given move.
@(private = "package")
boxEdgeFaces :: proc(corner: int, bit: int, delta: vec3) -> bool {
    for axis in 0 ..< 3 {
        if bit == 1 << uint(axis) { continue }
        sign: f32 = 1 if corner & (1 << uint(axis)) != 0 else -1
        if sign * delta[axis] < 0 { return true }
    }
    return false
}

SweepSphereSphere :: proc(s: Sphere, delta: vec3, other: Sphere) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if !sweepMayMeet(SphereBounds(s), delta, SphereBounds(other)) { return }
    if h, got, done := sweepStart(s.centre, s.radius, ClosestSpherePoint(other, s.centre), delta); done { return h, got }
    r, found := RaycastSphere({s.centre, direction}, {other.centre, other.radius + s.radius}, length)
    if !found { return }
    at: vec3 = s.centre + direction * r.t
    return sweepContact(delta, r.t / length, at, ClosestSpherePoint(other, at))
}

SweepSphereCapsule :: proc(s: Sphere, delta: vec3, c: Capsule) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if !sweepMayMeet(SphereBounds(s), delta, CapsuleBounds(c)) { return }
    if h, got, done := sweepStart(s.centre, s.radius, ClosestCapsulePoint(c, s.centre), delta); done { return h, got }
    r, found := RaycastCapsule({s.centre, direction}, {c.a, c.b, c.radius + s.radius}, length)
    if !found { return }
    at: vec3 = s.centre + direction * r.t
    return sweepContact(delta, r.t / length, at, ClosestCapsulePoint(c, at))
}

// The plane has two sides: the sphere stops on the side it comes from
SweepSpherePlane :: proc(s: Sphere, delta: vec3, p: Plane) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    side: f32 = -1 if PlaneDistance(p, s.centre) < 0 else 1
    normal: vec3 = p.normal * side
    d0: f32 = PlaneDistance(p, s.centre) * side
    if d0 < s.radius {
        if linalg.dot(normal, delta) < 0 { return {0, ClosestPlanePoint(p, s.centre), normal}, true }
        return
    }
    closing: f32 = -linalg.dot(normal, direction)
    if closing < EPSILON { return }
    distance: f32 = (d0 - s.radius) / closing
    if distance > length { return }
    at: vec3 = s.centre + direction * distance
    return {distance / length, ClosestPlanePoint(p, at), normal}, true
}

// The box grown by the radius is a rounded box: flat faces, a quarter cylinder along every edge, an eighth of a sphere at every corner. The ray enters the grown box at a face
// when it hits it over the original box; elsewhere (past an edge or a corner) the 12 edge capsules, whose end caps are the corners, give the contact.
SweepSphereBox :: proc(s: Sphere, delta: vec3, b: Box) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if !sweepMayMeet(SphereBounds(s), delta, b) { return }
    if h, got, done := sweepStart(s.centre, s.radius, ClosestBoxPoint(b, s.centre), delta); done { return h, got }
    r, found := RaycastBox({s.centre, direction}, BoxGrow(b, s.radius), length)
    if !found { return }
    best: f32 = r.t
    outside: int
    for axis in 0 ..< 3 {
        if r.point[axis] < b.min[axis] || r.point[axis] > b.max[axis] { outside += 1 }
    }
    if outside > 1 {
        best = math.F32_MAX
        corners: [8]vec3 = BoxCorners(b)
        for i in 0 ..< 8 {
            for bit in ([3]int{1, 2, 4}) {
                if i & bit != 0 || !boxEdgeFaces(i, bit, delta) { continue }
                // the capsule around an edge lies in its box grown by the radius: a ray that misses the box (or meets it after the best contact) cannot touch the edge, and a slab
                // test costs a fraction of the capsule test
                edge_box: Box = {linalg.min(corners[i], corners[i | bit]) - s.radius, linalg.max(corners[i], corners[i | bit]) + s.radius}
                reach: f32 = min(length, best)
                if _, near := RaycastBox({s.centre, direction}, edge_box, reach); !near { continue }
                e, got := RaycastCapsule({s.centre, direction}, {corners[i], corners[i | bit], s.radius}, reach)
                if got && e.t < best { best = e.t }
            }
        }
        if best == math.F32_MAX { return }
    }
    at: vec3 = s.centre + direction * best
    return sweepContact(delta, best / length, at, ClosestBoxPoint(b, at))
}

// The face is a plane moved by the radius toward the sphere (the contact has to be over the triangle), the edges are capsules (their ends are the corners)
SweepSphereTriangle :: proc(s: Sphere, delta: vec3, tri: Triangle) -> (hit: SweepHit, ok: bool) {
    direction, length, moving := sweepDirection(delta)
    if !moving { return }
    if !sweepMayMeet(SphereBounds(s), delta, TriangleBounds(tri)) { return }
    if h, got, done := sweepStart(s.centre, s.radius, ClosestTrianglePoint(tri, s.centre), delta); done {
        result: SweepHit = h
        if got && result.normal == {} {
            // the centre lies on the triangle: leave by the face the move goes against
            result.normal = TriangleNormal(tri)
            if linalg.dot(result.normal, delta) > 0 { result.normal = -result.normal }
        }
        return result, got
    }
    best: f32 = math.F32_MAX
    n: vec3 = TriangleNormal(tri)
    if linalg.dot(n, s.centre - tri.a) < 0 { n = -n }
    d0: f32 = linalg.dot(n, s.centre - tri.a)
    closing: f32 = -linalg.dot(n, direction)
    if closing > EPSILON {
        distance: f32 = (d0 - s.radius) / closing
        if distance >= 0 && distance <= length {
            q: vec3 = s.centre + direction * distance - n * s.radius
            if ContainsTrianglePoint(tri, q, 1e-4) { best = distance }
        }
    }
    corners: [3]vec3 = {tri.a, tri.b, tri.c}
    for i in 0 ..< 3 {
        e, got := RaycastCapsule({s.centre, direction}, {corners[i], corners[(i + 1) % 3], s.radius}, min(length, best))
        if got && e.t < best { best = e.t }
    }
    if best == math.F32_MAX { return }
    at: vec3 = s.centre + direction * best
    return sweepContact(delta, best / length, at, ClosestTrianglePoint(tri, at))
}

// An oriented box: the sphere, its move and the answer go through the box's own frame
SweepSphereObb :: proc(s: Sphere, delta: vec3, o: Obb) -> (hit: SweepHit, ok: bool) {
    local, got := SweepSphereBox({ObbToLocal(o, s.centre), s.radius}, ObbDirectionToLocal(o, delta), obbLocalBox(o))
    if !got { return }
    return {local.t, ObbToWorld(o, local.point), ObbDirectionToWorld(o, local.normal)}, true
}

// A box that keeps its orientation moves against a box: the still box grown by the moving one's half size is hit by the moving centre as a ray (exact). A box already touching or
// overlapping stops a move into it at t = 0 (the normal of the shallowest way out) and lets one that leaves or runs along it go.
SweepBoxBox :: proc(moving: Box, delta: vec3, other: Box) -> (hit: SweepHit, ok: bool) {
    direction, length, isMoving := sweepDirection(delta)
    if !isMoving { return }
    centre: vec3 = BoxCentre(moving)
    if OverlapsBoxBox(moving, other) {
        contact, _ := PenetrationBoxBox(other, moving)
        if linalg.dot(contact.normal, delta) < 0 { return {0, ClosestBoxPoint(other, centre), contact.normal}, true }
        return
    }
    half: vec3 = BoxHalfSize(moving)
    r, found := RaycastBox({centre, direction}, Box{other.min - half, other.max + half}, length)
    if !found { return }
    return {r.t / length, ClosestBoxPoint(other, centre + direction * r.t), r.normal}, true
}
