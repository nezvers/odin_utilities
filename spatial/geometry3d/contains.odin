package geometry3d

import "core:math"
import "core:math/linalg"

ContainsSpherePoint :: proc(s: Sphere, p: vec3) -> bool {
    d: vec3 = p - s.centre
    return linalg.dot(d, d) <= s.radius * s.radius
}

ContainsBoxPoint :: proc(b: Box, p: vec3) -> bool {
    return p.x >= b.min.x && p.x <= b.max.x && p.y >= b.min.y && p.y <= b.max.y && p.z >= b.min.z && p.z <= b.max.z
}

ContainsCapsulePoint :: proc(c: Capsule, p: vec3) -> bool {
    d: vec3 = p - ClosestLinePoint({c.a, c.b}, p)
    return linalg.dot(d, d) <= c.radius * c.radius
}

// A point on the segment, within `tolerance` of it
ContainsLinePoint :: proc(l: Line, p: vec3, tolerance: f32 = 1e-4) -> bool {
    d: vec3 = p - ClosestLinePoint(l, p)
    return linalg.dot(d, d) <= tolerance * tolerance
}

// A point on the triangle's surface, within `tolerance` of it
ContainsTrianglePoint :: proc(t: Triangle, p: vec3, tolerance: f32 = 1e-4) -> bool {
    d: vec3 = p - ClosestTrianglePoint(t, p)
    return linalg.dot(d, d) <= tolerance * tolerance
}

// The point is on the plane (within `tolerance`)
ContainsPlanePoint :: proc(pl: Plane, p: vec3, tolerance: f32 = 1e-4) -> bool {
    return math.abs(PlaneDistance(pl, p)) <= tolerance
}

ContainsBoxBox :: proc(outer, inner: Box) -> bool {
    return ContainsBoxPoint(outer, inner.min) && ContainsBoxPoint(outer, inner.max)
}

ContainsSphereSphere :: proc(outer, inner: Sphere) -> bool {
    return linalg.length(inner.centre - outer.centre) + inner.radius <= outer.radius
}

ContainsSphereBox :: proc(s: Sphere, b: Box) -> bool {
    for corner in BoxCorners(b) {
        if !ContainsSpherePoint(s, corner) { return false }
    }
    return true
}

ContainsBoxSphere :: proc(b: Box, s: Sphere) -> bool {
    return ContainsBoxBox(b, SphereBounds(s))
}
