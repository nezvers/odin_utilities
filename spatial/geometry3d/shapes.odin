package geometry3d

import "core:math"
import "core:math/linalg"

// The shapes are plain structs of f32 vectors, nothing is allocated. Directions of a Ray and normals of a Plane are unit length: make them with RayMake and
// PlaneFromPoints (a hand written struct is trusted, the procs do not normalise again).

vec3 :: [3]f32

EPSILON :: 1e-6

// A segment from a to b
Line :: struct {
    a, b: vec3,
}

// An infinite half line
Ray :: struct {
    origin:    vec3,
    direction: vec3,
}

// The points p with dot(normal, p) == distance; the normal says which side is in front
Plane :: struct {
    normal:   vec3,
    distance: f32,
}

Sphere :: struct {
    centre: vec3,
    radius: f32,
}

// Axis aligned box between two corners (min <= max on every axis)
Box :: struct {
    min, max: vec3,
}

Triangle :: struct {
    a, b, c: vec3,
}

// A segment a to b swept by a radius
Capsule :: struct {
    a, b:   vec3,
    radius: f32,
}

// Where a ray met a shape: the distance along the ray, the point and the surface normal, turned against the ray
Hit :: struct {
    t:      f32,
    point:  vec3,
    normal: vec3,
}

// How two overlapping shapes sit in each other: moving the second shape by normal * depth (the normal points from the first to the second) separates them
Contact :: struct {
    normal: vec3,
    depth:  f32,
}

// A ray from `origin` towards the point `toward` (a zero length gives a ray along +x)
RayMake :: proc(origin, toward: vec3) -> Ray {
    d: vec3 = toward - origin
    length: f32 = linalg.length(d)
    if length < EPSILON { return {origin, {1, 0, 0}} }
    return {origin, d / length}
}

RayAt :: proc(r: Ray, t: f32) -> vec3 {
    return r.origin + r.direction * t
}

// The plane through three points; the normal follows the right hand rule a, b, c (a degenerate triangle gives the zero normal)
PlaneFromPoints :: proc(a, b, c: vec3) -> Plane {
    n: vec3 = linalg.normalize0(linalg.cross(b - a, c - a))
    return {n, linalg.dot(n, a)}
}

PlaneFromPointNormal :: proc(point, normal: vec3) -> Plane {
    n: vec3 = linalg.normalize0(normal)
    return {n, linalg.dot(n, point)}
}

// Signed distance: positive in front of the plane
PlaneDistance :: proc(p: Plane, point: vec3) -> f32 {
    return linalg.dot(p.normal, point) - p.distance
}

TriangleNormal :: proc(t: Triangle) -> vec3 {
    return linalg.normalize0(linalg.cross(t.b - t.a, t.c - t.a))
}

TriangleBounds :: proc(t: Triangle) -> Box {
    return {linalg.min(t.a, linalg.min(t.b, t.c)), linalg.max(t.a, linalg.max(t.b, t.c))}
}

BoxFromCentre :: proc(centre, half_size: vec3) -> Box {
    return {centre - half_size, centre + half_size}
}

BoxCentre :: proc(b: Box) -> vec3 {
    return (b.min + b.max) * 0.5
}

BoxHalfSize :: proc(b: Box) -> vec3 {
    return (b.max - b.min) * 0.5
}

BoxVolume :: proc(b: Box) -> f32 {
    s: vec3 = b.max - b.min
    return s.x * s.y * s.z
}

// The smallest box that holds both
BoxMerge :: proc(a, b: Box) -> Box {
    return {linalg.min(a.min, b.min), linalg.max(a.max, b.max)}
}

BoxGrow :: proc(b: Box, amount: f32) -> Box {
    return {b.min - amount, b.max + amount}
}

SphereBounds :: proc(s: Sphere) -> Box {
    return {s.centre - s.radius, s.centre + s.radius}
}

CapsuleBounds :: proc(c: Capsule) -> Box {
    return {linalg.min(c.a, c.b) - c.radius, linalg.max(c.a, c.b) + c.radius}
}

LineLength :: proc(l: Line) -> f32 {
    return linalg.length(l.b - l.a)
}

// The eight corners of a box, bit 0 of the index picks x, bit 1 y, bit 2 z (1 = max)
BoxCorners :: proc(b: Box) -> (corners: [8]vec3) {
    for i in 0 ..< 8 {
        corners[i] = {b.max.x if i & 1 != 0 else b.min.x, b.max.y if i & 2 != 0 else b.min.y, b.max.z if i & 4 != 0 else b.min.z}
    }
    return
}

@(private="package")
square :: proc(v: f32) -> f32 {
    return v * v
}

@(private="package")
abs_vec :: proc(v: vec3) -> vec3 {
    return {math.abs(v.x), math.abs(v.y), math.abs(v.z)}
}
