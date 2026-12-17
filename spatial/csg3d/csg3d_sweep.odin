package csg3d

import "core:math/linalg"
import gm "../geometry3d"

// Sweeping a sphere through a tree. The tree gives a bound on the distance to the solid (exact for one primitive, a lower bound for intersections and subtractions: the same rules as a
// signed distance field), and the sphere walks along its path by that distance minus its radius, which cannot step into the solid. No planes of a mesh are needed, so this works on a
// tree that was never built into triangles, and it follows whatever the operators cut.

// The step at which the walk counts as touching, and the most steps one sweep takes: a ray that skims along a surface needs many, and then stops early (`exact` false) instead of looping.
SWEEP_TOUCH :: 1e-4
SWEEP_STEPS :: 256
@(private="file")
SLIDE_SKIN :: 2e-3
@(private="file")
GRADIENT_STEP :: 1e-3

// Distance from p to the solid of `node`, negative inside; exact outside a union of primitives, never larger than the true distance elsewhere.
CsgDistance :: proc(csg: ^Csg, node: i32, p: vec3) -> f32 {
    n: ^Node = &csg.nodes[node]
    switch n.op {
    case .UNION: return min(CsgDistance(csg, n.left, p), CsgDistance(csg, n.right, p))
    case .INTERSECT: return max(CsgDistance(csg, n.left, p), CsgDistance(csg, n.right, p))
    case .SUBTRACT: return max(CsgDistance(csg, n.left, p), -CsgDistance(csg, n.right, p))
    case .LEAF: return leafDistance(n, p)
    }
    return 0
}

@(private)
leafDistance :: proc(n: ^Node, p: vec3) -> f32 {
    switch n.shape {
    case .SPHERE: return linalg.length(p - n.sphere.centre) - n.sphere.radius
    case .BOX: return boxDistance(p - gm.BoxCentre(n.box), gm.BoxHalfSize(n.box))
    case .OBB:
        d: vec3 = p - n.obb.centre
        local: vec3 = {linalg.dot(d, n.obb.axes[0]), linalg.dot(d, n.obb.axes[1]), linalg.dot(d, n.obb.axes[2])}
        return boxDistance(local, n.obb.half)
    case .CAPSULE:
        ab: vec3 = n.capsule.b - n.capsule.a
        len2: f32 = linalg.dot(ab, ab)
        s: f32 = 0 if len2 == 0 else clamp(linalg.dot(p - n.capsule.a, ab) / len2, 0, 1)
        return linalg.length(p - (n.capsule.a + ab * s)) - n.capsule.radius
    case .PLANE: return linalg.dot(n.plane.normal, p) - n.plane.distance
    }
    return 0
}

@(private)
boxDistance :: proc(local, half: vec3) -> f32 {
    q: vec3 = {abs(local.x) - half.x, abs(local.y) - half.y, abs(local.z) - half.z}
    outside: f32 = linalg.length(vec3{max(q.x, 0), max(q.y, 0), max(q.z, 0)})
    return outside + min(max(q.x, max(q.y, q.z)), 0)
}

// Direction away from the solid at p (the gradient of the distance by central differences), unit length, zero where the field is flat.
@(private="file")
gradient :: proc(csg: ^Csg, node: i32, p: vec3) -> vec3 {
    h: f32 = GRADIENT_STEP
    g: vec3 = {
        CsgDistance(csg, node, p + {h, 0, 0}) - CsgDistance(csg, node, p - {h, 0, 0}),
        CsgDistance(csg, node, p + {0, h, 0}) - CsgDistance(csg, node, p - {0, h, 0}),
        CsgDistance(csg, node, p + {0, 0, h}) - CsgDistance(csg, node, p - {0, 0, h}),
    }
    if linalg.length2(g) < 1e-12 { return {} }
    return linalg.normalize(g)
}

// The first touch of a sphere (centre, radius) moving by `delta` against the solid of `node`: t is the fraction of delta, point the touching point, normal points away from the solid.
// A centre inside the solid is a hit at 0 with no normal; a sphere that already touches only hits when the move goes into the solid. `exact` is false when the step budget ran out (the
// hit is where the walk stopped, never past the solid).
CsgSphereSweep :: proc(csg: ^Csg, node: i32, centre: vec3, radius: f32, delta: vec3) -> (hit: gm.SweepHit, ok: bool, exact: bool) {
    length: f32 = linalg.length(delta)
    if length == 0 { return {}, false, true }
    direction: vec3 = delta / length
    d0: f32 = CsgDistance(csg, node, centre)
    if d0 < 0 { return {0, centre, {}}, true, true }
    travelled: f32
    for _ in 0 ..< SWEEP_STEPS {
        p: vec3 = centre + direction * travelled
        d: f32 = CsgDistance(csg, node, p)
        if d <= radius + SWEEP_TOUCH {
            normal: vec3 = gradient(csg, node, p)
            if linalg.dot(normal, direction) < 0 {
                return {travelled / length, p - normal * radius, normal}, true, true
            }
            // touching but moving away (or along): walk on a little
            travelled += max(SWEEP_TOUCH * 10, 0.01 * radius)
        } else {
            travelled += d - radius
        }
        if travelled >= length { return {}, false, true }
    }
    p: vec3 = centre + direction * travelled
    return {travelled / length, p, gradient(csg, node, p)}, true, false
}

// Move a sphere by `delta` and slide along what it meets (up to `iterations` surfaces), like `BspSphereSlide`. `hit` says whether anything stopped it.
CsgSphereSlide :: proc(csg: ^Csg, node: i32, centre: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (position: vec3, hit: bool) {
    position = centre
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok, _ := CsgSphereSweep(csg, node, position, radius, remaining)
        if !ok { return position + remaining, hit }
        hit = true
        if h.normal == {} { return position, true }
        position += remaining * h.t + h.normal * SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    return position, hit
}

// What sweeps besides a sphere: a capsule (a segment and a radius) or a turned box. The clearance of a probe is the least distance from its points to the solid (minus the radius for the
// capsule), found by branch and bound on the Lipschitz 1 field: a piece of the probe whose centre is `d` away cannot hold a point closer than `d` minus its reach.
Probe :: struct {
    kind:    enum u8 {CAPSULE, BOX},
    capsule: gm.Capsule,
    obb:     gm.Obb,
}

// Least distance from the probe moved by `offset` to the solid: `safe` is never more than the true value, `best` is a distance that really occurs (so `best` is an upper bound), `at` is the point
// where it occurs. A probe far from the solid is answered by one bound (no refinement); near it, pieces are split until the bound closes to SLACK of the probe's reach.
@(private="file")
Clearance :: struct {
    safe, best: f32,
    at:         vec3,
}

// Refinement stops when a piece is this fraction of the probe's reach: contact is called that much early, never late, and the work is bounded for a flat face lying on the solid
// (every piece of it is equally near).
SWEEP_SLACK :: 0.04
CAPSULE_SLACK :: 0.02

@(private="file")
segmentRefine :: proc(csg: ^Csg, node: i32, a, b: vec3, da, db: f32, best: ^f32, at: ^vec3, slack: f32) {
    length: f32 = linalg.length(b - a)
    if (da + db - length) / 2 >= best^ - slack { return }
    mid: vec3 = (a + b) / 2
    dm: f32 = CsgDistance(csg, node, mid)
    if dm < best^ { best^, at^ = dm, mid }
    if length / 2 < slack { return }
    segmentRefine(csg, node, a, mid, da, dm, best, at, slack)
    segmentRefine(csg, node, mid, b, dm, db, best, at, slack)
}

@(private="file")
boxRefine :: proc(csg: ^Csg, node: i32, centre: vec3, axes: [3]vec3, half: vec3, best: ^f32, at: ^vec3, slack: f32, budget: ^int) {
    reach: f32 = linalg.length(half)
    dc: f32 = CsgDistance(csg, node, centre)
    if dc < best^ { best^, at^ = dc, centre }
    if dc - reach >= best^ - slack || reach < slack || budget^ <= 0 { return }
    budget^ -= 1
    for sx in ([2]f32{-1, 1}) {
        for sy in ([2]f32{-1, 1}) {
            for sz in ([2]f32{-1, 1}) {
                child_half: vec3 = half / 2
                child: vec3 = centre + axes[0] * (sx * child_half.x) + axes[1] * (sy * child_half.y) + axes[2] * (sz * child_half.z)
                boxRefine(csg, node, child, axes, child_half, best, at, slack, budget)
            }
        }
    }
}

@(private="file")
clearanceOf :: proc(csg: ^Csg, node: i32, probe: ^Probe, offset: vec3) -> Clearance {
    switch probe.kind {
    case .CAPSULE:
        a, b: vec3 = probe.capsule.a + offset, probe.capsule.b + offset
        length: f32 = linalg.length(b - a)
        da, db: f32 = CsgDistance(csg, node, a), CsgDistance(csg, node, b)
        // the exact distance of the segment with the solid's nearest point, when the tree gives them: no search
        bound, exact, point := bodyBound(csg, node, {a = a, b = b})
        if exact && bound > 0 {
            ab: vec3 = b - a
            along: f32 = 0 if length == 0 else clamp(linalg.dot(point - a, ab) / (length * length), 0, 1)
            return {safe = bound, best = bound, at = a + ab * along}
        }
        result: Clearance = {safe = max((da + db - length) / 2, bound), best = min(da, db), at = a if da < db else b}
        if length == 0 { result.safe = da }
        // far: the step the bound allows is more than the capsule's own reach (a bound that is only just past the radius is no answer: the sweep would call it contact)
        if result.safe - probe.capsule.radius > max(length / 2, probe.capsule.radius) { return result }
        best: f32 = result.best
        at: vec3 = result.at
        slack: f32 = max(1e-4, CAPSULE_SLACK * probe.capsule.radius)
        if length > 0 { segmentRefine(csg, node, a, b, da, db, &best, &at, slack) }
        // exact but overlapping (the signed distance is the depth) is the truth for `best`; for a bound that is not exact the better lower bound
        if exact { return {safe = bound, best = min(best, bound), at = at} }
        return {safe = max(bound, best - slack), best = best, at = at}
    case .BOX:
        moved: gm.Obb = probe.obb
        moved.centre += offset
        reach: f32 = linalg.length(moved.half)
        bound, exact, point := bodyBound(csg, node, {is_box = true, obb = moved})
        // the exact distance and the nearest point of the solid, when the tree gives them: no search (a touching point is on the surface, the gradient there is its normal)
        // the point where the gradient is asked is the box's own nearest point (outside the solid), not the solid's: at a carved edge the field there is a mix of two surfaces
        if exact && bound > 0 { return {safe = bound, best = bound, at = gm.ClosestObbPoint(moved, point)} }
        dc: f32 = CsgDistance(csg, node, moved.centre)
        if !exact && dc - reach > reach { return {safe = max(bound, dc - reach), best = dc, at = moved.centre} }
        best: f32 = max(f32)
        at: vec3
        slack: f32 = SWEEP_SLACK * reach
        budget: int = 4000
        boxRefine(csg, node, moved.centre, moved.axes, moved.half, &best, &at, slack, &budget)
        // exact: the true distance (also the depth when overlapping) with the point where the grid found the nearest approach; else the better of the two lower bounds
        if exact { return {safe = bound, best = bound, at = at} }
        return {safe = max(bound, best - slack), best = best, at = at}
    }
    return {}
}

// Does the probe reach into the solid (by more than 1e-3)? Exact enough for the cases a sample of points misses: a thin wall between a bore and a surface passes between the samples.
// A capsule with both ends equal is a sphere.
CsgProbeOverlaps :: proc(csg: ^Csg, node: i32, probe: ^Probe) -> bool {
    radius: f32 = probe.capsule.radius if probe.kind == .CAPSULE else 0
    return clearanceOf(csg, node, probe, {}).best - radius < -1e-3
}

// The first touch of a probe moved by `delta` against the solid of `node`. Same results as `CsgSphereSweep`: t is the fraction of delta, `point` is where the probe meets the solid, the
// normal points away from it; a probe overlapping the solid is a hit at 0 with no normal.
CsgProbeSweep :: proc(csg: ^Csg, node: i32, probe: ^Probe, delta: vec3) -> (hit: gm.SweepHit, ok: bool, exact: bool) {
    length: f32 = linalg.length(delta)
    if length == 0 { return {}, false, true }
    direction: vec3 = delta / length
    radius: f32 = probe.capsule.radius if probe.kind == .CAPSULE else 0
    start: Clearance = clearanceOf(csg, node, probe, {})
    if start.best - radius < -1e-3 { return {0, start.at, {}}, true, true }
    travelled: f32
    for _ in 0 ..< SWEEP_STEPS {
        c: Clearance = clearanceOf(csg, node, probe, direction * travelled)
        if c.safe - radius <= SWEEP_TOUCH {
            normal: vec3 = gradient(csg, node, c.at)
            if linalg.dot(normal, direction) < 0 {
                return {travelled / length, c.at - normal * radius, normal}, true, true
            }
            travelled += max(SWEEP_TOUCH * 10, 0.01 * max(radius, 0.1))
        } else {
            travelled += c.safe - radius
        }
        if travelled >= length { return {}, false, true }
    }
    c: Clearance = clearanceOf(csg, node, probe, direction * travelled)
    return {travelled / length, c.at, gradient(csg, node, c.at)}, true, false
}

CsgCapsuleSweep :: proc(csg: ^Csg, node: i32, capsule: gm.Capsule, delta: vec3) -> (hit: gm.SweepHit, ok: bool, exact: bool) {
    probe: Probe = {kind = .CAPSULE, capsule = capsule}
    return CsgProbeSweep(csg, node, &probe, delta)
}

CsgBoxSweep :: proc(csg: ^Csg, node: i32, box: gm.Obb, delta: vec3) -> (hit: gm.SweepHit, ok: bool, exact: bool) {
    probe: Probe = {kind = .BOX, obb = box}
    return CsgProbeSweep(csg, node, &probe, delta)
}

// Move a probe by `delta` and slide along what it meets; returns the offset moved.
CsgProbeSlide :: proc(csg: ^Csg, node: i32, probe: ^Probe, delta: vec3, iterations: int = 4) -> (moved: vec3, hit: bool) {
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        shifted: Probe = probe^
        shifted.capsule.a += moved
        shifted.capsule.b += moved
        shifted.obb.centre += moved
        h, ok, _ := CsgProbeSweep(csg, node, &shifted, remaining)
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
