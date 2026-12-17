package geometry3d

import "core:math"
import "core:math/linalg"

// How deep two shapes sit in each other and along which direction to push them apart: moving the second by `normal * depth` separates them (the normal points from the first to the
// second). Shapes that do not overlap give ok = false. Coincident centres pick the +y axis (spheres) or the shallowest axis (boxes).

PenetrationSphereSphere :: proc(a, b: Sphere) -> (contact: Contact, ok: bool) {
    d: vec3 = b.centre - a.centre
    length: f32 = linalg.length(d)
    reach: f32 = a.radius + b.radius
    if length > reach { return }
    normal: vec3 = {0, 1, 0}
    if length > EPSILON { normal = d / length }
    return {normal, reach - length}, true
}

PenetrationSphereBox :: proc(s: Sphere, b: Box) -> (contact: Contact, ok: bool) {
    q: vec3 = ClosestBoxPoint(b, s.centre)
    d: vec3 = s.centre - q
    length2: f32 = linalg.dot(d, d)
    if length2 > s.radius * s.radius { return }
    if length2 > EPSILON * EPSILON {
        length: f32 = math.sqrt(length2)
        // the box moves away from the sphere: opposite to the way the sphere sits outside the box
        return {-d / length, s.radius - length}, true
    }
    // the centre is inside the box: leave by the nearest face
    best_axis: int
    best_depth: f32 = math.F32_MAX
    best_sign: f32 = 1
    for axis in 0 ..< 3 {
        to_min: f32 = s.centre[axis] - b.min[axis]
        to_max: f32 = b.max[axis] - s.centre[axis]
        depth: f32 = min(to_min, to_max)
        if depth < best_depth {
            best_depth, best_axis = depth, axis
            best_sign = -1 if to_min < to_max else 1       // the sphere leaves through the nearer face, the box goes the other way
        }
    }
    normal: vec3
    normal[best_axis] = -best_sign
    return {normal, best_depth + s.radius}, true
}

PenetrationBoxBox :: proc(a, b: Box) -> (contact: Contact, ok: bool) {
    if !OverlapsBoxBox(a, b) { return }
    best_depth: f32 = math.F32_MAX
    normal: vec3
    for axis in 0 ..< 3 {
        toward_b: f32 = a.max[axis] - b.min[axis]     // pushing b up the axis
        toward_a: f32 = b.max[axis] - a.min[axis]     // pushing b down the axis
        depth: f32 = min(toward_b, toward_a)
        if depth < best_depth {
            best_depth = depth
            normal = {}
            normal[axis] = 1 if toward_b < toward_a else -1
        }
    }
    return {normal, best_depth}, true
}
