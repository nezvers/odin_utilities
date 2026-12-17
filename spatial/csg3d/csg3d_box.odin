package csg3d

import "core:math"
import "core:math/linalg"
import gm "../geometry3d"

// Distances from a turned box to the primitives of a tree. A leaf is answered exactly and signed (negative: the depth of the overlap), a tree of unions of leaves is exactly the least of them;
// intersections and subtractions give a lower bound (`BoxBound`'s `exact` is false then). The sweep uses the bound to skip work and the exact value to touch a union at its true distance.

// Signed distance between two boxes: separated, the nearest pair of features (a corner against a box, an edge against an edge); overlapping, minus the least penetration (the separating axis
// with the least overlap).
@(private)
obbObbDistance :: proc(a, b: gm.Obb) -> (distance: f32, on_b: vec3) {
    t: vec3 = b.centre - a.centre
    gap: f32 = -max(f32)
    test :: proc(axis: vec3, a, b: gm.Obb, t: vec3, gap: ^f32) {
        len2: f32 = linalg.dot(axis, axis)
        if len2 < 1e-8 { return }
        l: vec3 = axis / math.sqrt(len2)
        ra: f32 = a.half.x * abs(linalg.dot(a.axes[0], l)) + a.half.y * abs(linalg.dot(a.axes[1], l)) + a.half.z * abs(linalg.dot(a.axes[2], l))
        rb: f32 = b.half.x * abs(linalg.dot(b.axes[0], l)) + b.half.y * abs(linalg.dot(b.axes[1], l)) + b.half.z * abs(linalg.dot(b.axes[2], l))
        gap^ = max(gap^, abs(linalg.dot(t, l)) - ra - rb)
    }
    for i in 0 ..< 3 {
        test(a.axes[i], a, b, t, &gap)
        test(b.axes[i], a, b, t, &gap)
        for j in 0 ..< 3 { test(linalg.cross(a.axes[i], b.axes[j]), a, b, t, &gap) }
    }
    if gap <= 0 { return gap, b.centre }
    // separated: the nearest features
    least: f32 = max(f32)
    nearest: vec3
    ca, cb: [8]vec3 = gm.ObbCorners(a), gm.ObbCorners(b)
    for p in ca {
        q: vec3 = gm.ClosestObbPoint(b, p)
        if d: f32 = linalg.length(q - p); d < least { least, nearest = d, q }
    }
    for p in cb {
        if d: f32 = linalg.length(gm.ClosestObbPoint(a, p) - p); d < least { least, nearest = d, p }
    }
    for i in 0 ..< 8 {
        for bit in ([3]int{1, 2, 4}) {
            if i & bit != 0 { continue }
            for k in 0 ..< 8 {
                for bit2 in ([3]int{1, 2, 4}) {
                    if k & bit2 != 0 { continue }
                    if d, q := segmentDistance(ca[i], ca[i | bit], cb[k], cb[k | bit2]); d < least { least, nearest = d, q }
                }
            }
        }
    }
    return least, nearest
}

// Distance between segments p1-q1 and p2-q2 (the closest points of two segments, clamped)
@(private)
segmentDistance :: proc(p1, q1, p2, q2: vec3) -> (distance: f32, on_second: vec3) {
    d1, d2, r: vec3 = q1 - p1, q2 - p2, p1 - p2
    a, e, f: f32 = linalg.dot(d1, d1), linalg.dot(d2, d2), linalg.dot(d2, r)
    s, t: f32
    if a <= 1e-12 && e <= 1e-12 { return linalg.length(r), p2 }
    if a <= 1e-12 {
        t = clamp(f / e, 0, 1)
    } else {
        c: f32 = linalg.dot(d1, r)
        if e <= 1e-12 {
            s = clamp(-c / a, 0, 1)
        } else {
            b: f32 = linalg.dot(d1, d2)
            denom: f32 = a * e - b * b
            s = clamp((b * f - c * e) / denom, 0, 1) if denom > 1e-12 else 0
            t = (b * s + f) / e
            if t < 0 {
                t, s = 0, clamp(-c / a, 0, 1)
            } else if t > 1 {
                t, s = 1, clamp((b - c) / a, 0, 1)
            }
        }
    }
    return linalg.length((p1 + d1 * s) - (p2 + d2 * t)), p2 + d2 * t
}

@(private)
boxDistanceSigned :: proc(o: gm.Obb, p: vec3) -> f32 {
    d: vec3 = p - o.centre
    return boxDistance({linalg.dot(d, o.axes[0]), linalg.dot(d, o.axes[1]), linalg.dot(d, o.axes[2])}, o.half)
}

// Signed distance from the turned box `o` to the primitive of a leaf, and (when the two are apart) the point of the primitive nearest to the box
@(private)
leafBoxDistance :: proc(n: ^Node, o: gm.Obb) -> (distance: f32, nearest: vec3) {
    switch n.shape {
    case .SPHERE:
        c: vec3 = n.sphere.centre
        d: f32 = boxDistanceSigned(o, c)
        p: vec3 = gm.ClosestObbPoint(o, c)
        return d - n.sphere.radius, c + linalg.normalize0(p - c) * n.sphere.radius
    case .BOX: return obbObbDistance(o, gm.ObbFromBox(n.box))
    case .OBB: return obbObbDistance(o, n.obb)
    case .CAPSULE:
        // the signed distance of a box is convex along a segment, so a ternary search finds its least
        lo, hi: f32 = 0, 1
        for _ in 0 ..< 40 {
            m1, m2: f32 = lo + (hi - lo) / 3, hi - (hi - lo) / 3
            if boxDistanceSigned(o, n.capsule.a + (n.capsule.b - n.capsule.a) * m1) < boxDistanceSigned(o, n.capsule.a + (n.capsule.b - n.capsule.a) * m2) { hi = m2 } else { lo = m1 }
        }
        c: vec3 = n.capsule.a + (n.capsule.b - n.capsule.a) * ((lo + hi) / 2)
        p: vec3 = gm.ClosestObbPoint(o, c)
        return boxDistanceSigned(o, c) - n.capsule.radius, c + linalg.normalize0(p - c) * n.capsule.radius
    case .PLANE:
        least: f32 = max(f32)
        corner: vec3
        for c in gm.ObbCorners(o) { if d: f32 = linalg.dot(n.plane.normal, c) - n.plane.distance; d < least { least, corner = d, c } }
        return least, corner - n.plane.normal * least
    }
    return 0, {}
}

// What a distance is measured from: a turned box, or the segment a-b of a capsule (its radius is the caller's business)
@(private)
Body :: struct {
    is_box: bool,
    obb:    gm.Obb,
    a, b:   vec3,
}

// The nearest point of a leaf's primitive to a point outside it
@(private)
leafClosest :: proc(n: ^Node, p: vec3) -> vec3 {
    switch n.shape {
    case .SPHERE: return n.sphere.centre + linalg.normalize0(p - n.sphere.centre) * n.sphere.radius
    case .BOX: return gm.ClosestBoxPoint(n.box, p)
    case .OBB: return gm.ClosestObbPoint(n.obb, p)
    case .CAPSULE:
        ab: vec3 = n.capsule.b - n.capsule.a
        len2: f32 = linalg.dot(ab, ab)
        s: f32 = 0 if len2 == 0 else clamp(linalg.dot(p - n.capsule.a, ab) / len2, 0, 1)
        c: vec3 = n.capsule.a + ab * s
        return c + linalg.normalize0(p - c) * n.capsule.radius
    case .PLANE: return p - n.plane.normal * (linalg.dot(n.plane.normal, p) - n.plane.distance)
    }
    return p
}

// Signed distance from a body to a leaf and the leaf's nearest point. A segment: the signed distance of a convex primitive is convex along any line, so a ternary search finds the least.
@(private)
leafBodyDistance :: proc(n: ^Node, body: Body) -> (distance: f32, nearest: vec3) {
    if body.is_box { return leafBoxDistance(n, body.obb) }
    lo, hi: f32 = 0, 1
    if body.a != body.b {
        for _ in 0 ..< 40 {
            m1, m2: f32 = lo + (hi - lo) / 3, hi - (hi - lo) / 3
            if leafDistance(n, body.a + (body.b - body.a) * m1) < leafDistance(n, body.a + (body.b - body.a) * m2) { hi = m2 } else { lo = m1 }
        }
    }
    p: vec3 = body.a + (body.b - body.a) * ((lo + hi) / 2)
    d: f32 = leafDistance(n, p)
    return d, leafClosest(n, p)
}

// How deep the body lies inside the subtracted node: the most any of its points is inside it (minus the largest signed distance), and the body point that is deepest. A leaf's signed distance is
// convex, so its largest value over a box is at a corner and over a segment at an end; any other node falls back to the 1-Lipschitz bound from the middle (no point, the bound is not exact).
@(private)
insideDepth :: proc(csg: ^Csg, node: i32, body: Body) -> (depth: f32, deepest: vec3) {
    n: ^Node = &csg.nodes[node]
    if n.op == .LEAF {
        largest: f32 = -max(f32)
        if body.is_box {
            for c in gm.ObbCorners(body.obb) { if d: f32 = leafDistance(n, c); d > largest { largest, deepest = d, c } }
        } else {
            da, db: f32 = leafDistance(n, body.a), leafDistance(n, body.b)
            if da >= db { largest, deepest = da, body.a } else { largest, deepest = db, body.b }
        }
        return -largest, deepest
    }
    if body.is_box { return -(CsgDistance(csg, node, body.obb.centre) + linalg.length(body.obb.half)), {} }
    return -(CsgDistance(csg, node, (body.a + body.b) / 2) + linalg.length(body.b - body.a) / 2), {}
}

// The point of a leaf's surface nearest to a point inside it (a box: on the nearest face; the others: the formula of `leafClosest` is the same from inside)
@(private)
leafSurface :: proc(n: ^Node, p: vec3) -> vec3 {
    if n.shape != .BOX && n.shape != .OBB { return leafClosest(n, p) }
    o: gm.Obb = gm.ObbFromBox(n.box) if n.shape == .BOX else n.obb
    local: vec3 = gm.ObbToLocal(o, p)
    gap: vec3 = o.half - {abs(local.x), abs(local.y), abs(local.z)}
    axis: int = 0
    if gap.y < gap[axis] { axis = 1 }
    if gap.z < gap[axis] { axis = 2 }
    local[axis] = o.half[axis] if local[axis] >= 0 else -o.half[axis]
    return gm.ObbToWorld(o, local)
}

// A lower bound of the distance from the box to the solid of `node` (signed: negative when the box overlaps what it can tell), and whether it is the true value. A leaf is exact; so is a union
// whose nearer part is exact. Intersection and subtraction are exact when the nearest point of an exact part, which lies in the solid of that part, also satisfies the other part (inside the
// intersected one, outside the subtracted one): that point belongs to the result and nothing of the part is nearer. Otherwise the intersection gives the larger of the two bounds and the
// subtraction the larger of the left bound and the depth inside the right, not exact.
BoxBound :: proc(csg: ^Csg, node: i32, o: gm.Obb) -> (distance: f32, exact: bool) {
    d, e, _ := bodyBound(csg, node, {is_box = true, obb = o})
    return d, e
}

// The same for the segment of a capsule (distance from the segment, not minus the radius)
SegmentBound :: proc(csg: ^Csg, node: i32, a, b: vec3) -> (distance: f32, exact: bool) {
    d, e, _ := bodyBound(csg, node, {a = a, b = b})
    return d, e
}

// The same with the point where the distance occurs (`point` is valid when `exact` and the distance is positive)
@(private)
bodyBound :: proc(csg: ^Csg, node: i32, o: Body) -> (distance: f32, exact: bool, point: vec3) {
    MARGIN :: f32(1e-4)
    n: ^Node = &csg.nodes[node]
    switch n.op {
    case .LEAF:
        d, q := leafBodyDistance(n, o)
        return d, true, q
    case .UNION:
        da, ea, qa := bodyBound(csg, n.left, o)
        db, eb, qb := bodyBound(csg, n.right, o)
        if da <= db { return da, ea, qa }
        return db, eb, qb
    case .INTERSECT:
        da, ea, qa := bodyBound(csg, n.left, o)
        db, eb, qb := bodyBound(csg, n.right, o)
        if ea && da > 0 && da >= db && CsgDistance(csg, n.right, qa) < -MARGIN { return da, true, qa }
        if eb && db > 0 && db >= da && CsgDistance(csg, n.left, qb) < -MARGIN { return db, true, qb }
        return max(da, db), false, {}
    case .SUBTRACT:
        da, ea, qa := bodyBound(csg, n.left, o)
        if ea && da > 0 && CsgDistance(csg, n.right, qa) > MARGIN { return da, true, qa }
        depth, deepest := insideDepth(csg, n.right, o)
        // inside a bore: the nearest point of the result is on the surface of the subtracted leaf (from the deepest point of the body), when that surface point is in the left part and the body
        // is no nearer to the left part than that: nothing of the complement of the leaf is nearer than `depth`, and the surface point is as near
        if csg.nodes[n.right].op == .LEAF && depth > 0 && depth >= da {
            x0: vec3 = leafSurface(&csg.nodes[n.right], deepest)
            if CsgDistance(csg, n.left, x0) <= MARGIN { return depth, true, x0 }
        }
        return max(da, depth), false, {}
    }
    return 0, false, {}
}
