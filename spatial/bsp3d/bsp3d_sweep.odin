// Moving spheres through the tree: where a sphere that travels from its centre by `delta` first touches a solid, and a slide along what it hits.
package bsp3d

import "core:math/linalg"
import gm "../geometry3d"

// How far a slide stays off the surface it hit (rounding must not push the sphere into it)
SLIDE_SKIN :: f32(1e-3)

// The first contact of a sphere of `radius` moving from `centre` to `centre + delta`. `t` is the fraction of `delta` where it touches (0 = already touching, moving into the surface, or inside a
// solid), `point` the touching point on the surface and `normal` the surface's front, toward the sphere (zero when the centre is inside a solid). The sphere's centre at the contact is
// `centre + delta * t`.
//
// It is exact for the stored triangle pieces (faces, edges and corners, so a sphere rounds a corner as it should). A sphere that already overlaps a surface and moves away from it does not
// hit that surface. The walk visits the nodes whose plane is within the radius of the path, the pieces of those are tested one by one.
BspSphereSweep :: proc(tree: ^Bsp3($S, $N), centre: vec3, radius: f32, delta: vec3) -> (hit: Hit, ok: bool) {
    if BspPointSolid(tree, centre) { return {0, centre, {}}, true }
    sweep: Sweep = {centre = centre, radius = radius, delta = delta, length = linalg.length(delta), best = 2}
    sweep.bounds = gm.BoxMerge(gm.SphereBounds({centre, radius}), gm.SphereBounds({centre + delta, radius}))
    if sweep.length > 0 { sweep.direction = delta / sweep.length }
    sweepNode(tree, tree.root, &sweep)
    if sweep.best > 1 { return {}, false }
    return {sweep.best, sweep.point, sweep.normal}, true
}

// Move a sphere by `delta`, sliding along the surfaces it meets: the part of the movement that is left after a hit loses its component into the surface, up to `iterations` times.
// Returns the new centre and whether anything was hit.
BspSphereSlide :: proc(tree: ^Bsp3($S, $N), centre: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (position: vec3, hit: bool) {
    position = centre
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := BspSphereSweep(tree, position, radius, remaining)
        if !ok { return position + remaining, hit }
        hit = true
        if h.normal == {} { return position, true }       // inside a solid: nowhere to go
        position += remaining * h.t + h.normal * SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    return position, hit
}

@(private)
Sweep :: struct {
    centre:    vec3,
    radius:    f32,
    delta:     vec3,
    direction: vec3,
    length:    f32,
    bounds:    gm.Box,       // where the sphere is anywhere on its way
    best:      f32,          // the fraction of the best contact, 2 for none
    point:     vec3,
    normal:    vec3,
}

@(private)
sweepNode :: proc(tree: ^Bsp3($S, $N), ref: i32, sweep: ^Sweep) {
    if ref < 0 { return }
    node: ^Node = &tree.nodes[ref]
    if !gm.OverlapsBoxBox(sweep.bounds, gm.BoxGrow(node.bounds, 1e-3)) { return }
    d1: f32 = planeDistance(node, sweep.centre)
    d2: f32 = planeDistance(node, sweep.centre + sweep.delta)
    low, high: f32 = min(d1, d2), max(d1, d2)
    // triangles on this plane can only be touched when the path comes within the radius of it
    if low <= sweep.radius && high >= -sweep.radius {
        for i in node.first ..< node.first + node.count { sweepTriangle(tree.triangles[i], sweep) }
    }
    if high + sweep.radius >= 0 { sweepNode(tree, node.front, sweep) }
    if low - sweep.radius <= 0 { sweepNode(tree, node.back, sweep) }
}

@(private)
sweepOffer :: proc(sweep: ^Sweep, fraction: f32, point, normal: vec3) {
    if fraction < sweep.best { sweep.best, sweep.point, sweep.normal = fraction, point, normal }
}

@(private)
sweepTriangle :: proc(t: Triangle, sweep: ^Sweep) {
    // the box of the whole path (radius included) against the triangle's box: most pieces of a node the path came near are far from it
    if !gm.OverlapsBoxBox(sweep.bounds, gm.BoxGrow(gm.TriangleBounds(t), 1e-4)) { return }
    nearest: vec3 = gm.ClosestTrianglePoint(t, sweep.centre)
    away: vec3 = sweep.centre - nearest
    if linalg.length2(away) < sweep.radius * sweep.radius {
        // already overlapping: it blocks only a movement into the surface
        n: vec3 = linalg.normalize0(away)
        if n == {} { n = gm.TriangleNormal(t) }
        if linalg.dot(sweep.delta, n) < 0 { sweepOffer(sweep, 0, nearest, n) }
        return
    }
    if sweep.length == 0 { return }
    // the face: the centre meets the plane moved by the radius toward the sphere, inside the triangle
    n: vec3 = gm.TriangleNormal(t)
    plane_distance: f32 = linalg.dot(n, sweep.centre - t.a)
    s: f32 = 1 if plane_distance >= 0 else -1
    rate: f32 = s * linalg.dot(n, sweep.delta)
    if rate < 0 {
        fraction: f32 = (s * plane_distance - sweep.radius) / -rate
        if fraction >= 0 && fraction <= 1 {
            contact: vec3 = sweep.centre + sweep.delta * fraction - n * s * sweep.radius
            if gm.ContainsTrianglePoint(t, contact, 1e-4) { sweepOffer(sweep, fraction, contact, n * s) }
        }
    }
    // the edges and the corners: the path against a capsule around each edge
    corners: [3]vec3 = {t.a, t.b, t.c}
    ray: gm.Ray = {sweep.centre, sweep.direction}
    for k in 0 ..< 3 {
        h, got := gm.RaycastCapsule(ray, {corners[k], corners[(k + 1) % 3], sweep.radius}, sweep.length)
        if got { sweepOffer(sweep, h.t / sweep.length, sweep.centre + sweep.delta * (h.t / sweep.length) - h.normal * sweep.radius, h.normal) }
    }
}
