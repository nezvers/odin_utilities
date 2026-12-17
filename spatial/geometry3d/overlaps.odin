package geometry3d

import "core:math"
import "core:math/linalg"

// Yes or no: do two shapes share a point (touching counts). Where they meet is in intersects, how deep in penetration.

OverlapsSphereSphere :: proc(a, b: Sphere) -> bool {
    d: vec3 = b.centre - a.centre
    return linalg.dot(d, d) <= square(a.radius + b.radius)
}

OverlapsBoxBox :: proc(a, b: Box) -> bool {
    return a.min.x <= b.max.x && a.max.x >= b.min.x && a.min.y <= b.max.y && a.max.y >= b.min.y && a.min.z <= b.max.z && a.max.z >= b.min.z
}

OverlapsSphereBox :: proc(s: Sphere, b: Box) -> bool {
    return DistanceBoxPoint2(b, s.centre) <= s.radius * s.radius
}

OverlapsSpherePlane :: proc(s: Sphere, p: Plane) -> bool {
    return math.abs(PlaneDistance(p, s.centre)) <= s.radius
}

// A box crosses a plane when the plane is nearer to the centre than the box's reach along the normal
OverlapsBoxPlane :: proc(b: Box, p: Plane) -> bool {
    reach: f32 = linalg.dot(BoxHalfSize(b), abs_vec(p.normal))
    return math.abs(PlaneDistance(p, BoxCentre(b))) <= reach
}

OverlapsSphereTriangle :: proc(s: Sphere, t: Triangle) -> bool {
    d: vec3 = s.centre - ClosestTrianglePoint(t, s.centre)
    return linalg.dot(d, d) <= s.radius * s.radius
}

OverlapsTrianglePlane :: proc(t: Triangle, p: Plane) -> bool {
    da: f32 = PlaneDistance(p, t.a)
    db: f32 = PlaneDistance(p, t.b)
    dc: f32 = PlaneDistance(p, t.c)
    return !(da > 0 && db > 0 && dc > 0) && !(da < 0 && db < 0 && dc < 0)
}

// A triangle and a box by the separating axis test: the three box axes, the triangle's normal and the nine cross products of box axes and triangle edges (Akenine-Moller)
OverlapsBoxTriangle :: proc(b: Box, t: Triangle) -> bool {
    centre: vec3 = BoxCentre(b)
    h: vec3 = BoxHalfSize(b)
    v: [3]vec3 = {t.a - centre, t.b - centre, t.c - centre}
    edges: [3]vec3 = {v[1] - v[0], v[2] - v[1], v[0] - v[2]}
    for e in edges {
        axes: [3]vec3 = {{0, -e.z, e.y}, {e.z, 0, -e.x}, {-e.y, e.x, 0}}
        for axis in axes {
            p0: f32 = linalg.dot(v[0], axis)
            p1: f32 = linalg.dot(v[1], axis)
            p2: f32 = linalg.dot(v[2], axis)
            reach: f32 = linalg.dot(h, abs_vec(axis))
            if min(p0, p1, p2) > reach || max(p0, p1, p2) < -reach { return false }
        }
    }
    for axis in 0 ..< 3 {
        lowest: f32 = min(v[0][axis], v[1][axis], v[2][axis])
        highest: f32 = max(v[0][axis], v[1][axis], v[2][axis])
        if lowest > h[axis] || highest < -h[axis] { return false }
    }
    n: vec3 = linalg.cross(edges[0], edges[1])
    return math.abs(linalg.dot(n, v[0])) <= linalg.dot(h, abs_vec(n))
}

OverlapsCapsuleSphere :: proc(c: Capsule, s: Sphere) -> bool {
    d: vec3 = s.centre - ClosestLinePoint({c.a, c.b}, s.centre)
    return linalg.dot(d, d) <= square(c.radius + s.radius)
}

OverlapsCapsuleCapsule :: proc(a, b: Capsule) -> bool {
    _, _, distance2 := ClosestLineLine({a.a, a.b}, {b.a, b.b})
    return distance2 <= square(a.radius + b.radius)
}

OverlapsLineSphere :: proc(l: Line, s: Sphere) -> bool {
    d: vec3 = s.centre - ClosestLinePoint(l, s.centre)
    return linalg.dot(d, d) <= s.radius * s.radius
}

// A segment crosses a plane when its ends are not on the same side
OverlapsLinePlane :: proc(l: Line, p: Plane) -> bool {
    da: f32 = PlaneDistance(p, l.a)
    db: f32 = PlaneDistance(p, l.b)
    return !(da > 0 && db > 0) && !(da < 0 && db < 0)
}

OverlapsLineBox :: proc(l: Line, b: Box) -> bool {
    if ContainsBoxPoint(b, l.a) { return true }
    length: f32 = LineLength(l)
    if length < EPSILON { return false }
    _, hit := RaycastBox({l.a, (l.b - l.a) / length}, b, length)
    return hit
}

// A capsule touches a convex shape when some point of its segment is within the radius of it: a sphere (the radius) is swept along the segment, which is exact and also
// catches a segment that passes through the shape between its two ends
OverlapsCapsuleBox :: proc(c: Capsule, b: Box) -> bool {
    if DistanceBoxPoint2(b, c.a) <= square(c.radius) || DistanceBoxPoint2(b, c.b) <= square(c.radius) { return true }
    _, ok := SweepSphereBox({c.a, c.radius}, c.b - c.a, b)
    return ok
}

OverlapsCapsuleObb :: proc(c: Capsule, o: Obb) -> bool {
    return OverlapsCapsuleBox({ObbToLocal(o, c.a), ObbToLocal(o, c.b), c.radius}, obbLocalBox(o))
}

OverlapsCapsuleTriangle :: proc(c: Capsule, t: Triangle) -> bool {
    if DistanceTrianglePoint(t, c.a) <= c.radius || DistanceTrianglePoint(t, c.b) <= c.radius { return true }
    _, ok := SweepSphereTriangle({c.a, c.radius}, c.b - c.a, t)
    return ok
}

// The segment is within the radius of the plane, or its ends are on different sides
OverlapsCapsulePlane :: proc(c: Capsule, p: Plane) -> bool {
    da: f32 = PlaneDistance(p, c.a)
    db: f32 = PlaneDistance(p, c.b)
    return math.abs(da) <= c.radius || math.abs(db) <= c.radius || (da < 0) != (db < 0)
}

// The separating axis test (touching counts): the two normals, the nine pairs of edges and, for triangles in one plane, the in plane normals of the edges
OverlapsTriangleTriangle :: proc(a, b: Triangle) -> bool {
    ea: [3]vec3 = {a.b - a.a, a.c - a.b, a.a - a.c}
    eb: [3]vec3 = {b.b - b.a, b.c - b.b, b.a - b.c}
    na: vec3 = linalg.cross(ea[0], ea[1])
    nb: vec3 = linalg.cross(eb[0], eb[1])
    va: [3]vec3 = {a.a, a.b, a.c}
    vb: [3]vec3 = {b.a, b.b, b.c}
    axes: [17]vec3
    count: int
    axes[count] = na
    count += 1
    axes[count] = nb
    count += 1
    for i in 0 ..< 3 {
        for j in 0 ..< 3 {
            axes[count] = linalg.cross(ea[i], eb[j])
            count += 1
        }
        axes[count] = linalg.cross(na, ea[i])
        count += 1
        axes[count] = linalg.cross(nb, eb[i])
        count += 1
    }
    for k in 0 ..< count {
        axis: vec3 = axes[k]
        length2: f32 = linalg.dot(axis, axis)
        if length2 < 1e-12 { continue }
        axis /= math.sqrt(length2)
        low_a, high_a: f32 = math.F32_MAX, -math.F32_MAX
        low_b, high_b: f32 = math.F32_MAX, -math.F32_MAX
        for i in 0 ..< 3 {
            pa: f32 = linalg.dot(axis, va[i])
            pb: f32 = linalg.dot(axis, vb[i])
            low_a, high_a = min(low_a, pa), max(high_a, pa)
            low_b, high_b = min(low_b, pb), max(high_b, pb)
        }
        if high_a < low_b || high_b < low_a { return false }
    }
    return true
}
