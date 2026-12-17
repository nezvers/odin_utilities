package geometry3d

import "core:math"
import "core:math/linalg"

// A ray (unit direction) against a shape: the first hit no farther than `max_distance` along the ray. A ray that starts inside a solid hits at t = 0 with the normal turned against the
// ray. The normal always faces the ray.

RaycastPlane :: proc(r: Ray, p: Plane, max_distance: f32 = math.F32_MAX) -> (hit: Hit, ok: bool) {
    denominator: f32 = linalg.dot(p.normal, r.direction)
    if math.abs(denominator) < EPSILON { return }
    t: f32 = (p.distance - linalg.dot(p.normal, r.origin)) / denominator
    if t < 0 || t > max_distance { return }
    return {t, RayAt(r, t), p.normal if denominator < 0 else -p.normal}, true
}

RaycastSphere :: proc(r: Ray, s: Sphere, max_distance: f32 = math.F32_MAX) -> (hit: Hit, ok: bool) {
    m: vec3 = r.origin - s.centre
    b: f32 = linalg.dot(m, r.direction)
    c: f32 = linalg.dot(m, m) - s.radius * s.radius
    if c <= 0 { return {0, r.origin, -r.direction}, true }
    if b > 0 { return }
    discriminant: f32 = b * b - c
    if discriminant < 0 { return }
    t: f32 = -b - math.sqrt(discriminant)
    if t > max_distance { return }
    point: vec3 = RayAt(r, t)
    return {t, point, (point - s.centre) / s.radius}, true
}

// The slab method: the ray's interval inside each pair of parallel planes must overlap
RaycastBox :: proc(r: Ray, b: Box, max_distance: f32 = math.F32_MAX) -> (hit: Hit, ok: bool) {
    t_near: f32 = 0
    t_far: f32 = max_distance
    normal: vec3 = -r.direction      // used when the ray starts inside
    for axis in 0 ..< 3 {
        if math.abs(r.direction[axis]) < EPSILON {
            if r.origin[axis] < b.min[axis] || r.origin[axis] > b.max[axis] { return }
            continue
        }
        t1: f32 = (b.min[axis] - r.origin[axis]) / r.direction[axis]
        t2: f32 = (b.max[axis] - r.origin[axis]) / r.direction[axis]
        face: f32 = -1                // entering through the min face turns the normal to -axis
        if t1 > t2 {
            t1, t2 = t2, t1
            face = 1
        }
        if t1 > t_near {
            t_near = t1
            normal = {}
            normal[axis] = face
        }
        t_far = min(t_far, t2)
        if t_near > t_far { return }
    }
    return {t_near, RayAt(r, t_near), normal}, true
}

// Moller-Trumbore; both faces are hit
RaycastTriangle :: proc(r: Ray, t: Triangle, max_distance: f32 = math.F32_MAX) -> (hit: Hit, ok: bool) {
    ab: vec3 = t.b - t.a
    ac: vec3 = t.c - t.a
    p: vec3 = linalg.cross(r.direction, ac)
    determinant: f32 = linalg.dot(ab, p)
    if math.abs(determinant) < EPSILON { return }
    inverse: f32 = 1 / determinant
    s: vec3 = r.origin - t.a
    u: f32 = linalg.dot(s, p) * inverse
    if u < 0 || u > 1 { return }
    q: vec3 = linalg.cross(s, ab)
    v: f32 = linalg.dot(r.direction, q) * inverse
    if v < 0 || u + v > 1 { return }
    distance: f32 = linalg.dot(ac, q) * inverse
    if distance < 0 || distance > max_distance { return }
    n: vec3 = linalg.normalize0(linalg.cross(ab, ac))
    if linalg.dot(n, r.direction) > 0 { n = -n }
    return {distance, RayAt(r, distance), n}, true
}

// A capsule is a segment swept by a radius: the ray hits the cylinder part or one of the two end spheres
RaycastCapsule :: proc(r: Ray, c: Capsule, max_distance: f32 = math.F32_MAX) -> (hit: Hit, ok: bool) {
    best: Hit
    found: bool
    if inside := ContainsCapsulePoint(c, r.origin); inside { return {0, r.origin, -r.direction}, true }
    for end in ([2]vec3{c.a, c.b}) {
        if h, got := RaycastSphere(r, {end, c.radius}, max_distance); got && (!found || h.t < best.t) {
            best, found = h, true
        }
    }
    axis: vec3 = c.b - c.a
    length: f32 = linalg.length(axis)
    if length > EPSILON {
        axis /= length
        // the infinite cylinder, in the plane across the axis
        m: vec3 = r.origin - c.a
        d_perp: vec3 = r.direction - axis * linalg.dot(r.direction, axis)
        m_perp: vec3 = m - axis * linalg.dot(m, axis)
        a: f32 = linalg.dot(d_perp, d_perp)
        if a > EPSILON * EPSILON {
            b: f32 = linalg.dot(m_perp, d_perp)
            cc: f32 = linalg.dot(m_perp, m_perp) - c.radius * c.radius
            discriminant: f32 = b * b - a * cc
            if discriminant >= 0 {
                t: f32 = (-b - math.sqrt(discriminant)) / a
                if t >= 0 && t <= max_distance {
                    point: vec3 = RayAt(r, t)
                    along: f32 = linalg.dot(point - c.a, axis)
                    if along >= 0 && along <= length && (!found || t < best.t) {
                        best, found = {t, point, (point - (c.a + axis * along)) / c.radius}, true
                    }
                }
            }
        }
    }
    return best, found
}

// The nearest hit of a ray among a slice of spheres (index of the sphere, or -1): the loop a game writes first
RaycastSpheres :: proc(r: Ray, spheres: []Sphere, max_distance: f32 = math.F32_MAX) -> (hit: Hit, index: int) {
    index = -1
    limit: f32 = max_distance
    for s, i in spheres {
        if h, ok := RaycastSphere(r, s, limit); ok {
            hit, index, limit = h, i, h.t
        }
    }
    return
}
