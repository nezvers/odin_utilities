package geometry3d

import "core:math"
import "core:math/linalg"

// The closest point of a shape to a point `p`: for a solid shape (sphere, box, capsule, triangle, line) the point of the shape itself, so a point inside a solid is its own closest point.

ClosestLinePoint :: proc(l: Line, p: vec3) -> vec3 {
    ab: vec3 = l.b - l.a
    length2: f32 = linalg.dot(ab, ab)
    if length2 < EPSILON * EPSILON { return l.a }
    return l.a + ab * clamp(linalg.dot(p - l.a, ab) / length2, 0, 1)
}

ClosestPlanePoint :: proc(pl: Plane, p: vec3) -> vec3 {
    return p - pl.normal * PlaneDistance(pl, p)
}

ClosestSpherePoint :: proc(s: Sphere, p: vec3) -> vec3 {
    d: vec3 = p - s.centre
    length: f32 = linalg.length(d)
    if length <= s.radius { return p }
    return s.centre + d * (s.radius / length)
}

ClosestBoxPoint :: proc(b: Box, p: vec3) -> vec3 {
    return linalg.clamp(p, b.min, b.max)
}

ClosestCapsulePoint :: proc(c: Capsule, p: vec3) -> vec3 {
    on_axis: vec3 = ClosestLinePoint({c.a, c.b}, p)
    d: vec3 = p - on_axis
    length: f32 = linalg.length(d)
    if length <= c.radius { return p }
    return on_axis + d * (c.radius / length)
}

// The closest point of a triangle (Ericson, Real-Time Collision Detection 5.1.5: the Voronoi regions of the corners, edges and face)
ClosestTrianglePoint :: proc(t: Triangle, p: vec3) -> vec3 {
    ab: vec3 = t.b - t.a
    ac: vec3 = t.c - t.a
    ap: vec3 = p - t.a
    d1: f32 = linalg.dot(ab, ap)
    d2: f32 = linalg.dot(ac, ap)
    if d1 <= 0 && d2 <= 0 { return t.a }
    bp: vec3 = p - t.b
    d3: f32 = linalg.dot(ab, bp)
    d4: f32 = linalg.dot(ac, bp)
    if d3 >= 0 && d4 <= d3 { return t.b }
    vc: f32 = d1 * d4 - d3 * d2
    if vc <= 0 && d1 >= 0 && d3 <= 0 { return t.a + ab * (d1 / (d1 - d3)) }
    cp: vec3 = p - t.c
    d5: f32 = linalg.dot(ab, cp)
    d6: f32 = linalg.dot(ac, cp)
    if d6 >= 0 && d5 <= d6 { return t.c }
    vb: f32 = d5 * d2 - d1 * d6
    if vb <= 0 && d2 >= 0 && d6 <= 0 { return t.a + ac * (d2 / (d2 - d6)) }
    va: f32 = d3 * d6 - d5 * d4
    if va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0 {
        return t.b + (t.c - t.b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))
    }
    denominator: f32 = 1 / (va + vb + vc)
    return t.a + ab * (vb * denominator) + ac * (vc * denominator)
}

// The closest points of two segments, one on each, and their squared distance (Ericson 5.1.9; parallel segments pick the start of the first)
ClosestLineLine :: proc(l1, l2: Line) -> (on_first, on_second: vec3, distance2: f32) {
    d1: vec3 = l1.b - l1.a
    d2: vec3 = l2.b - l2.a
    r: vec3 = l1.a - l2.a
    a: f32 = linalg.dot(d1, d1)
    e: f32 = linalg.dot(d2, d2)
    f: f32 = linalg.dot(d2, r)
    s, t: f32
    if a <= EPSILON * EPSILON && e <= EPSILON * EPSILON {
        return l1.a, l2.a, linalg.dot(r, r)
    }
    if a <= EPSILON * EPSILON {
        t = clamp(f / e, 0, 1)
    } else {
        c: f32 = linalg.dot(d1, r)
        if e <= EPSILON * EPSILON {
            s = clamp(-c / a, 0, 1)
        } else {
            b: f32 = linalg.dot(d1, d2)
            denominator: f32 = a * e - b * b
            if denominator > EPSILON * a * e {
                s = clamp((b * f - c * e) / denominator, 0, 1)
            }
            t = (b * s + f) / e
            if t < 0 {
                t = 0
                s = clamp(-c / a, 0, 1)
            } else if t > 1 {
                t = 1
                s = clamp((b - c) / a, 0, 1)
            }
        }
    }
    on_first = l1.a + d1 * s
    on_second = l2.a + d2 * t
    return on_first, on_second, linalg.dot(on_first - on_second, on_first - on_second)
}

// The squared distance between a point and a box (0 inside)
DistanceBoxPoint2 :: proc(b: Box, p: vec3) -> f32 {
    d: vec3 = p - ClosestBoxPoint(b, p)
    return linalg.dot(d, d)
}

// The distance from a point to a triangle
DistanceTrianglePoint :: proc(t: Triangle, p: vec3) -> f32 {
    d: vec3 = p - ClosestTrianglePoint(t, p)
    return math.sqrt(linalg.dot(d, d))
}
