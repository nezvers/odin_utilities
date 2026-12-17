package csg3d

import "core:math"
import "core:math/linalg"
import gm "../geometry3d"

// Where a line is inside a solid: sorted, separate pairs of parameters with the surface normal (pointing out of the solid) at each end. A primitive gives one pair, the operators combine
// the lists of their children like sets of numbers.
Interval :: struct {
    t0, t1: f32,
    n0, n1: vec3,       // normals at the entry and the exit
}

Intervals :: struct {
    count: int,
    pairs: [MAX_PAIRS]Interval,
    full:  bool,        // false when a combination had more pairs than MAX_PAIRS and some were dropped
}

@(private)
INFINITE :: f32(1e30)

@(private)
push :: proc(set: ^Intervals, iv: Interval) {
    if iv.t1 <= iv.t0 { return }
    if set.count >= MAX_PAIRS { set.full = false; return }
    set.pairs[set.count] = iv
    set.count += 1
}

// The slab test of a box around the origin of its own frame: the part of the line a + t d inside it, with the axis of each end
@(private)
slabs :: proc(o, d, half: vec3) -> (t0, t1: f32, n0, n1: vec3, ok: bool) {
    t0, t1 = -INFINITE, INFINITE
    for axis in 0 ..< 3 {
        if abs(d[axis]) < 1e-12 {
            if abs(o[axis]) > half[axis] { return }
            continue
        }
        a: f32 = (-half[axis] - o[axis]) / d[axis]     // through the low face
        b: f32 = (half[axis] - o[axis]) / d[axis]      // through the high face
        low_sign: f32 = -1                             // the face met first points along -axis
        if a > b { a, b = b, a; low_sign = 1 }
        if a > t0 { t0 = a; n0 = {}; n0[axis] = low_sign }
        if b < t1 { t1 = b; n1 = {}; n1[axis] = -low_sign }
        if t0 > t1 { return }
    }
    ok = true
    return
}

@(private)
leafIntervals :: proc(n: ^Node, o, d: vec3) -> (iv: Interval, ok: bool) {
    switch n.shape {
    case .SPHERE:
        oc: vec3 = o - n.sphere.centre
        b: f32 = linalg.dot(oc, d)
        disc: f32 = b * b - (linalg.dot(oc, oc) - n.sphere.radius * n.sphere.radius)
        if disc < 0 { return }
        s: f32 = math.sqrt(disc)
        iv.t0, iv.t1 = -b - s, -b + s
        iv.n0 = (o + d * iv.t0 - n.sphere.centre) / n.sphere.radius
        iv.n1 = (o + d * iv.t1 - n.sphere.centre) / n.sphere.radius
        return iv, true
    case .BOX:
        c: vec3 = (n.box.min + n.box.max) * 0.5
        iv.t0, iv.t1, iv.n0, iv.n1, ok = slabs(o - c, d, (n.box.max - n.box.min) * 0.5)
        return
    case .OBB:
        local_n0, local_n1: vec3
        iv.t0, iv.t1, local_n0, local_n1, ok = slabs(gm.ObbToLocal(n.obb, o), gm.ObbDirectionToLocal(n.obb, d), n.obb.half)
        iv.n0, iv.n1 = gm.ObbDirectionToWorld(n.obb, local_n0), gm.ObbDirectionToWorld(n.obb, local_n1)
        return
    case .PLANE:
        facing: f32 = linalg.dot(n.plane.normal, d)
        distance: f32 = linalg.dot(n.plane.normal, o) - n.plane.distance
        if abs(facing) < 1e-12 {
            if distance > 0 { return }
            return {-INFINITE, INFINITE, n.plane.normal, n.plane.normal}, true
        }
        t: f32 = -distance / facing
        if facing > 0 { return {-INFINITE, t, n.plane.normal, n.plane.normal}, true }
        return {t, INFINITE, n.plane.normal, n.plane.normal}, true
    case .CAPSULE:
        return capsuleInterval(n.capsule, o, d)
    }
    return
}

// A capsule is the side of a cylinder between its end planes and two spheres: the spheres cover the end discs, so the pair is the union of the three (they overlap)
@(private)
capsuleInterval :: proc(c: gm.Capsule, o, d: vec3) -> (iv: Interval, ok: bool) {
    axis: vec3 = c.b - c.a
    length: f32 = linalg.length(axis)
    found: bool
    for end in ([2]vec3{c.a, c.b}) {
        node: Node = {shape = .SPHERE, sphere = {end, c.radius}}
        if got, hit := leafIntervals(&node, o, d); hit {
            if !found { iv, found = got, true } else {
                if got.t0 < iv.t0 { iv.t0, iv.n0 = got.t0, got.n0 }
                if got.t1 > iv.t1 { iv.t1, iv.n1 = got.t1, got.n1 }
            }
        }
    }
    if length > 1e-9 {
        u: vec3 = axis / length
        w: vec3 = o - c.a
        d_perp: vec3 = d - u * linalg.dot(d, u)
        w_perp: vec3 = w - u * linalg.dot(w, u)
        a: f32 = linalg.dot(d_perp, d_perp)
        b: f32 = linalg.dot(w_perp, d_perp)
        q: f32 = linalg.dot(w_perp, w_perp) - c.radius * c.radius
        t0, t1: f32 = -INFINITE, INFINITE
        valid: bool = true
        if a < 1e-12 {
            if q > 0 { valid = false }
        } else {
            disc: f32 = b * b - a * q
            if disc < 0 { valid = false } else {
                s: f32 = math.sqrt(disc)
                t0, t1 = (-b - s) / a, (-b + s) / a
            }
        }
        // between the end planes
        sa: f32 = linalg.dot(w, u)
        sd: f32 = linalg.dot(d, u)
        if abs(sd) < 1e-9 {
            if sa < 0 || sa > length { valid = false }
        } else {
            e0, e1: f32 = -sa / sd, (length - sa) / sd
            if e0 > e1 { e0, e1 = e1, e0 }
            t0, t1 = max(t0, e0), min(t1, e1)
        }
        if valid && t1 > t0 && t0 > -INFINITE * 0.5 && t1 < INFINITE * 0.5 {
            side :: proc(c: gm.Capsule, u: vec3, p: vec3) -> vec3 {
                r: vec3 = p - c.a
                return linalg.normalize0(r - u * linalg.dot(r, u))
            }
            n0: vec3 = side(c, u, o + d * t0)
            n1: vec3 = side(c, u, o + d * t1)
            // the sphere caps decide when they reach further (they always do at a flat end)
            if !found { iv, found = {t0, t1, n0, n1}, true } else {
                if t0 < iv.t0 - 1e-6 { iv.t0, iv.n0 = t0, n0 }
                if t1 > iv.t1 + 1e-6 { iv.t1, iv.n1 = t1, n1 }
            }
        }
    }
    return iv, found
}

// The pairs of the node along the line `o + t d` (`d` unit length), over all t, also behind the origin
CsgRayIntervals :: proc(csg: ^Csg, node: i32, o, d: vec3) -> Intervals {
    n: ^Node = &csg.nodes[node]
    result: Intervals = {full = true}
    if n.op == .LEAF {
        if iv, ok := leafIntervals(n, o, d); ok { push(&result, iv) }
        return result
    }
    a: Intervals = CsgRayIntervals(csg, n.left, o, d)
    b: Intervals = CsgRayIntervals(csg, n.right, o, d)
    result.full = a.full && b.full
    switch n.op {
    case .LEAF:
    case .UNION:
        // the two sorted lists merged by entry, then overlapping pairs joined
        i, j: int
        open: bool
        cur: Interval
        for i < a.count || j < b.count {
            next: Interval
            if j >= b.count || (i < a.count && a.pairs[i].t0 <= b.pairs[j].t0) { next = a.pairs[i]; i += 1 } else { next = b.pairs[j]; j += 1 }
            if !open { cur, open = next, true; continue }
            if next.t0 <= cur.t1 {
                if next.t1 > cur.t1 { cur.t1, cur.n1 = next.t1, next.n1 }
            } else {
                push(&result, cur)
                cur = next
            }
        }
        if open { push(&result, cur) }
    case .INTERSECT:
        for i in 0 ..< a.count {
            for j in 0 ..< b.count {
                p, q: Interval = a.pairs[i], b.pairs[j]
                lo: Interval = p if p.t0 >= q.t0 else q
                hi: Interval = p if p.t1 <= q.t1 else q
                push(&result, {lo.t0, hi.t1, lo.n0, hi.n1})
            }
        }
        // pairs of one side are disjoint and sorted, so the overlaps come out sorted by (i, j) only when one side has a single pair: sort by entry
        for x in 1 ..< result.count {
            y: int = x
            for y > 0 && result.pairs[y - 1].t0 > result.pairs[y].t0 {
                result.pairs[y - 1], result.pairs[y] = result.pairs[y], result.pairs[y - 1]
                y -= 1
            }
        }
    case .SUBTRACT:
        for i in 0 ..< a.count {
            cur: Interval = a.pairs[i]
            alive: bool = true
            for j in 0 ..< b.count {
                cut: Interval = b.pairs[j]
                if cut.t1 <= cur.t0 || cut.t0 >= cur.t1 { continue }
                if cut.t0 > cur.t0 { push(&result, {cur.t0, cut.t0, cur.n0, -cut.n0}) }
                if cut.t1 >= cur.t1 { alive = false; break }
                // what is left starts where the cut leaves: its surface faces into the cut
                cur.t0, cur.n0 = cut.t1, -cut.n1
            }
            if alive { push(&result, cur) }
        }
    }
    return result
}

// The first surface of the solid a ray meets within `max_distance`: `Hit{t, point, normal}` with t a distance along the unit direction, the normal pointing out of the solid. A ray that starts
// inside hits at 0 with a zero normal. `exact` is false when a combination had more than MAX_PAIRS pairs on this ray (some were dropped, the answer can then miss a surface).
CsgRaycast :: proc(csg: ^Csg, node: i32, origin, direction: vec3, max_distance: f32 = 1e9) -> (hit: gm.Hit, ok: bool, exact: bool) {
    set: Intervals = CsgRayIntervals(csg, node, origin, direction)
    exact = set.full
    for k in 0 ..< set.count {
        iv: Interval = set.pairs[k]
        if iv.t1 < 0 { continue }
        if iv.t0 <= 0 { return {0, origin, {}}, true, exact }
        if iv.t0 > max_distance { return {}, false, exact }
        return {iv.t0, origin + direction * iv.t0, iv.n0}, true, exact
    }
    return {}, false, exact
}
