// Moving boxes through the tree: a box (axis aligned or turned, `geometry3d.Obb`) that travels by `delta`, and a slide along what it hits.
package bsp3d

import "core:math"
import "core:math/linalg"
import gm "../geometry3d"

// The first contact of a box moving by `delta` (it does not turn on the way). Same answer as BspSphereSweep: `t` the fraction of `delta` (0 = touching and moving into a surface, or the
// centre inside a solid), `point` on the surface, `normal` toward the box (zero inside a solid). The box at the contact is `box.centre + delta * t`; make a box with
// `geometry3d.ObbFromBox` or `ObbFromQuaternion`.
//
// The pieces are tested with `geometry3d.SweepObbTriangle` (corners against faces and edges against edges, exact). A box that already overlaps a piece gets the piece's face normal
// when its move goes into it, which is approximate near the piece's edge.
BspBoxSweep :: proc(tree: ^Bsp3($S, $N), box: gm.Obb, delta: vec3) -> (hit: Hit, ok: bool) {
    if BspPointSolid(tree, box.centre) { return {0, box.centre, {}}, true }
    // only the centre is asked: a corner in a solid with the centre outside means a piece crosses the box, and SweepObbTriangle stops a move into an overlapped piece (eight more point walks
    // cost more than the rest of the sweep)
    sweep: BoxSweep = {box = box, delta = delta, best = 2}
    sweep.bounds = gm.BoxMerge(gm.ObbBounds(box), gm.ObbBounds({box.centre + delta, box.half, box.axes}))
    boxNode(tree, tree.root, &sweep)
    if sweep.best > 1 { return {}, false }
    return {sweep.best, sweep.point, sweep.normal}, true
}

// Move a box by `delta`, sliding along what it meets (like BspSphereSlide). Returns how far the box moved and whether anything was hit.
BspBoxSlide :: proc(tree: ^Bsp3($S, $N), box: gm.Obb, delta: vec3, iterations: int = 4) -> (moved: vec3, hit: bool) {
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        moving: gm.Obb = box
        moving.centre += moved
        h, ok := BspBoxSweep(tree, moving, remaining)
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
BoxSweep :: struct {
    box:    gm.Obb,
    delta:  vec3,
    bounds: gm.Box,       // where the box is anywhere on its way
    best:   f32,
    point:  vec3,
    normal: vec3,
}

@(private)
boxReach :: proc(box: gm.Obb, normal: vec3) -> f32 {
    reach: f32 = 0
    for i in 0 ..< 3 { reach += box.half[i] * math.abs(linalg.dot(normal, box.axes[i])) }
    return reach
}

@(private)
boxNode :: proc(tree: ^Bsp3($S, $N), ref: i32, sweep: ^BoxSweep) {
    if ref < 0 { return }
    node: ^Node = &tree.nodes[ref]
    if !gm.OverlapsBoxBox(sweep.bounds, gm.BoxGrow(node.bounds, 1e-3)) { return }
    // how far the box reaches from its centre across this plane
    reach: f32 = boxReach(sweep.box, node.normal)
    d1: f32 = planeDistance(node, sweep.box.centre)
    d2: f32 = planeDistance(node, sweep.box.centre + sweep.delta)
    low: f32 = min(d1, d2) - reach
    high: f32 = max(d1, d2) + reach
    // triangles on this plane can only be touched when the box touches the plane at some time
    if low <= 0 && high >= 0 {
        for i in node.first ..< node.first + node.count {
            t: Triangle = tree.triangles[i]
            if !gm.OverlapsBoxBox(sweep.bounds, gm.BoxGrow(gm.TriangleBounds(t), 1e-4)) { continue }
            h, ok := gm.SweepObbTriangle(sweep.box, sweep.delta, t)
            if ok && h.t < sweep.best { sweep.best, sweep.point, sweep.normal = h.t, h.point, h.normal }
        }
    }
    if high >= 0 { boxNode(tree, node.front, sweep) }
    if low <= 0 { boxNode(tree, node.back, sweep) }
}
