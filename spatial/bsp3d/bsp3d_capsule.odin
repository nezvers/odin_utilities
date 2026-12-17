// Moving capsules through the tree: a character (a segment with a radius) walking into a level of triangles.
package bsp3d

import "core:math/linalg"
import gm "../geometry3d"

// The first contact of a capsule (the segment `a` to `b`, `radius`) moving by `delta`. Same answer as BspSphereSweep: `t` the fraction of `delta` (0 = touching and moving into a
// surface, or an end inside a solid), `point` on the surface, `normal` toward the capsule (zero inside a solid); the capsule at the contact is a and b plus `delta * t`.
//
// The pieces are tested with `geometry3d.SweepCapsuleTriangle` (end caps and sides, exact). A capsule that already overlaps a piece gets the approximate start normal of that proc; a
// segment that lies inside a solid with both ends outside it is not noticed unless it touches a piece.
BspCapsuleSweep :: proc(tree: ^Bsp3($S, $N), a, b: vec3, radius: f32, delta: vec3) -> (hit: Hit, ok: bool) {
    if BspPointSolid(tree, a) { return {0, a, {}}, true }
    if BspPointSolid(tree, b) { return {0, b, {}}, true }
    sweep: CapsuleSweep = {capsule = {a, b, radius}, delta = delta, best = 2}
    sweep.bounds = gm.BoxMerge(gm.CapsuleBounds(sweep.capsule), gm.CapsuleBounds({a + delta, b + delta, radius}))
    capsuleNode(tree, tree.root, &sweep)
    if sweep.best > 1 { return {}, false }
    return {sweep.best, sweep.point, sweep.normal}, true
}

// Move a capsule by `delta`, sliding along what it meets (like BspSphereSlide). Returns how far it moved, so a and b both move by it, and whether anything was hit.
BspCapsuleSlide :: proc(tree: ^Bsp3($S, $N), a, b: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (moved: vec3, hit: bool) {
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := BspCapsuleSweep(tree, a + moved, b + moved, radius, remaining)
        if !ok { return moved + remaining, hit }
        hit = true
        if h.normal == {} { return moved, true }
        moved += remaining * h.t + h.normal * SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    return moved, hit
}

@(private)
CapsuleSweep :: struct {
    capsule: gm.Capsule,
    delta:   vec3,
    bounds:  gm.Box,       // where the capsule is anywhere on its way
    best:    f32,
    point:   vec3,
    normal:  vec3,
}

@(private)
capsuleNode :: proc(tree: ^Bsp3($S, $N), ref: i32, sweep: ^CapsuleSweep) {
    if ref < 0 { return }
    node: ^Node = &tree.nodes[ref]
    if !gm.OverlapsBoxBox(sweep.bounds, gm.BoxGrow(node.bounds, 1e-3)) { return }
    c: gm.Capsule = sweep.capsule
    // the four end positions bound the distances of the whole sweep to the plane (it is linear)
    d: [4]f32 = {planeDistance(node, c.a), planeDistance(node, c.b), planeDistance(node, c.a + sweep.delta), planeDistance(node, c.b + sweep.delta)}
    low: f32 = min(d[0], d[1], d[2], d[3])
    high: f32 = max(d[0], d[1], d[2], d[3])
    if low <= c.radius && high >= -c.radius {
        for i in node.first ..< node.first + node.count {
            if !gm.OverlapsBoxBox(sweep.bounds, gm.BoxGrow(gm.TriangleBounds(tree.triangles[i]), 1e-4)) { continue }
            h, ok := gm.SweepCapsuleTriangle(c, sweep.delta, tree.triangles[i])
            if ok && h.t < sweep.best { sweep.best, sweep.point, sweep.normal = h.t, h.point, h.normal }
        }
    }
    if high + c.radius >= 0 { capsuleNode(tree, node.front, sweep) }
    if low - c.radius <= 0 { capsuleNode(tree, node.back, sweep) }
}
