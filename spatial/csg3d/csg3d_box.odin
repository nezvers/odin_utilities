package csg3d

import "core:math"
import "core:math/linalg"
import gm "../geometry3d"

// Distances from a turned box to the primitives of a tree. A leaf is answered exactly and signed (negative: the depth of the overlap), a tree of unions of leaves is exactly the least of them;
// intersections and subtractions give a lower bound (`BoxBound`'s `exact` is false then). The sweep uses the bound to skip work and the exact value to touch a union at its true distance.

// Signed distance between two boxes: separated, the nearest pair of features (a corner against a box, an edge against an edge); overlapping, minus the least penetration (the separating axis
// with the least overlap).
@(private)
obbObbDistance :: proc(a, b: gm.Obb) -> f32 {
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
    if gap <= 0 { return gap }
    // separated: the nearest features
    least: f32 = max(f32)
    ca, cb: [8]vec3 = gm.ObbCorners(a), gm.ObbCorners(b)
    for p in ca { least = min(least, linalg.length(gm.ClosestObbPoint(b, p) - p)) }
    for p in cb { least = min(least, linalg.length(gm.ClosestObbPoint(a, p) - p)) }
    for i in 0 ..< 8 {
        for bit in ([3]int{1, 2, 4}) {
            if i & bit != 0 { continue }
            for k in 0 ..< 8 {
                for bit2 in ([3]int{1, 2, 4}) {
                    if k & bit2 != 0 { continue }
                    least = min(least, segmentDistance(ca[i], ca[i | bit], cb[k], cb[k | bit2]))
                }
            }
        }
    }
    return least
}

// Distance between segments p1-q1 and p2-q2 (the closest points of two segments, clamped)
@(private)
segmentDistance :: proc(p1, q1, p2, q2: vec3) -> f32 {
    d1, d2, r: vec3 = q1 - p1, q2 - p2, p1 - p2
    a, e, f: f32 = linalg.dot(d1, d1), linalg.dot(d2, d2), linalg.dot(d2, r)
    s, t: f32
    if a <= 1e-12 && e <= 1e-12 { return linalg.length(r) }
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
    return linalg.length((p1 + d1 * s) - (p2 + d2 * t))
}

@(private)
boxDistanceSigned :: proc(o: gm.Obb, p: vec3) -> f32 {
    d: vec3 = p - o.centre
    return boxDistance({linalg.dot(d, o.axes[0]), linalg.dot(d, o.axes[1]), linalg.dot(d, o.axes[2])}, o.half)
}

// Signed distance from the turned box `o` to the primitive of a leaf
@(private)
leafBoxDistance :: proc(n: ^Node, o: gm.Obb) -> f32 {
    switch n.shape {
    case .SPHERE: return boxDistanceSigned(o, n.sphere.centre) - n.sphere.radius
    case .BOX: return obbObbDistance(o, gm.ObbFromBox(n.box))
    case .OBB: return obbObbDistance(o, n.obb)
    case .CAPSULE:
        // the signed distance of a box is convex along a segment, so a ternary search finds its least
        lo, hi: f32 = 0, 1
        for _ in 0 ..< 40 {
            m1, m2: f32 = lo + (hi - lo) / 3, hi - (hi - lo) / 3
            if boxDistanceSigned(o, n.capsule.a + (n.capsule.b - n.capsule.a) * m1) < boxDistanceSigned(o, n.capsule.a + (n.capsule.b - n.capsule.a) * m2) { hi = m2 } else { lo = m1 }
        }
        return boxDistanceSigned(o, n.capsule.a + (n.capsule.b - n.capsule.a) * ((lo + hi) / 2)) - n.capsule.radius
    case .PLANE:
        least: f32 = max(f32)
        for c in gm.ObbCorners(o) { least = min(least, linalg.dot(n.plane.normal, c) - n.plane.distance) }
        return least
    }
    return 0
}

// How deep the box lies inside the subtracted node: the most any box point is inside it (minus the largest of its signed distances). A leaf's signed distance is convex, so its largest value over
// the box is at a corner; any other node falls back to the 1-Lipschitz bound from the centre.
@(private)
insideDepth :: proc(csg: ^Csg, node: i32, o: gm.Obb) -> f32 {
    n: ^Node = &csg.nodes[node]
    if n.op == .LEAF {
        largest: f32 = -max(f32)
        for c in gm.ObbCorners(o) { largest = max(largest, leafDistance(n, c)) }
        return -largest
    }
    return -(CsgDistance(csg, node, o.centre) + linalg.length(o.half))
}

// A lower bound of the distance from the box to the solid of `node` (signed: negative when the box overlaps what it can tell), and whether it is the true value (a tree of unions only):
// union the least of the two, intersection the larger (a point of both is in each), subtraction the larger of the left bound and the depth inside the right.
BoxBound :: proc(csg: ^Csg, node: i32, o: gm.Obb) -> (distance: f32, exact: bool) {
    n: ^Node = &csg.nodes[node]
    switch n.op {
    case .LEAF: return leafBoxDistance(n, o), true
    case .UNION:
        da, ea := BoxBound(csg, n.left, o)
        db, eb := BoxBound(csg, n.right, o)
        return min(da, db), ea && eb
    case .INTERSECT:
        da, _ := BoxBound(csg, n.left, o)
        db, _ := BoxBound(csg, n.right, o)
        return max(da, db), false
    case .SUBTRACT:
        da, _ := BoxBound(csg, n.left, o)
        return max(da, insideDepth(csg, n.right, o)), false
    }
    return 0, false
}
