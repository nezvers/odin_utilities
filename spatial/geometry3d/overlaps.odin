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
