package geometry3d

import "core:math"
import "core:math/linalg"

// A capsule or a box pressed into one triangle, for a solver: the way out (`normal`, from the triangle toward the shape, as every `Contact`: moving the shape by `normal * depth`
// separates them) and how far. The triangle is a flat plate with two faces. `prefer` (a zero vector means none) names the side a shape may be pushed out to when it is cut by the
// triangle's plane or when the face axis is the shallowest: a terrain passes up, so a shape that sank through the surface comes out on top, not under it.

// The segment of the capsule against the triangle: the closest points are an end against the face, or the segment against an edge; a segment that crosses the face is pushed
// out of the shallower side.
PenetrationCapsuleTriangle :: proc(c: Capsule, t: Triangle, prefer: vec3 = {}) -> (contact: Contact, ok: bool) {
    n: vec3 = TriangleNormal(t)
    da: f32 = linalg.dot(c.a - t.a, n)
    db: f32 = linalg.dot(c.b - t.a, n)
    if da * db <= 0 && da != db {
        p: vec3 = c.a + (c.b - c.a) * (da / (da - db))
        if ContainsTrianglePoint(t, p, 1e-5) {
            up: f32 = c.radius - min(da, db)         // the whole segment on the front side, radius clear of the plane
            down: f32 = c.radius + max(da, db)       // and on the back side
            front: bool = up <= down
            if prefer != {} { front = linalg.dot(n, prefer) >= 0 }
            return {n if front else -n, up if front else down}, true
        }
    }
    best: f32 = math.F32_MAX
    from, to: vec3
    for end in ([2]vec3{c.a, c.b}) {
        q: vec3 = ClosestTrianglePoint(t, end)
        if d2 := linalg.length2(end - q); d2 < best { best, from, to = d2, end, q }
    }
    edges: [3]Line = {{t.a, t.b}, {t.b, t.c}, {t.c, t.a}}
    for edge in edges {
        on_segment, on_edge, d2 := ClosestLineLine({c.a, c.b}, edge)
        if d2 < best { best, from, to = d2, on_segment, on_edge }
    }
    if best >= c.radius * c.radius { return }
    distance: f32 = math.sqrt(best)
    if distance < 1e-6 {
        // touching the plate itself: out of the side the middle of the capsule is on
        side: vec3 = n if linalg.dot((c.a + c.b) * 0.5 - t.a, n) >= 0 else -n
        if prefer != {} { side = n if linalg.dot(n, prefer) >= 0 else -n }
        return {side, c.radius}, true
    }
    return {(from - to) / distance, c.radius - distance}, true
}

// An oriented box against the triangle: the separating axis test over the box's three axes, the triangle's normal and the nine edge pairs; the least overlap is the way out. An edge
// axis has to be 5 % shallower than the best face axis to win (it keeps the normal from flickering between nearly equal axes, like `PenetrationObbObb`).
PenetrationObbTriangle :: proc(o: Obb, t: Triangle, prefer: vec3 = {}) -> (contact: Contact, ok: bool) {
    n: vec3 = TriangleNormal(t)
    edges: [3]vec3 = {t.b - t.a, t.c - t.b, t.a - t.c}
    axes: [13]vec3
    count: int = 4
    axes[0], axes[1], axes[2], axes[3] = o.axes[0], o.axes[1], o.axes[2], n
    for i in 0 ..< 3 {
        for e in edges {
            cross: vec3 = linalg.cross(o.axes[i], e)
            length2: f32 = linalg.dot(cross, cross)
            if length2 < 1e-10 { continue }
            axes[count] = cross / math.sqrt(length2)
            count += 1
        }
    }
    score, depth: f32 = math.F32_MAX, 0
    normal: vec3
    for k in 0 ..< count {
        axis: vec3 = axes[k]
        reach: f32 = o.half.x * abs(linalg.dot(o.axes[0], axis)) + o.half.y * abs(linalg.dot(o.axes[1], axis)) + o.half.z * abs(linalg.dot(o.axes[2], axis))
        centre: f32 = linalg.dot(o.centre, axis)
        pa, pb, pc: f32 = linalg.dot(t.a, axis), linalg.dot(t.b, axis), linalg.dot(t.c, axis)
        low: f32 = min(pa, pb, pc)
        high: f32 = max(pa, pb, pc)
        if centre + reach < low || centre - reach > high { return }
        // pushed toward +axis the box's low end has to clear the triangle's high end; toward -axis its high end the triangle's low end
        toward: f32 = high - (centre - reach)
        away: f32 = centre + reach - low
        positive: bool = toward <= away
        // an axis that lies mostly along the preferred direction (the plate's face, the box's own matching axis) pushes out to the preferred side
        if prefer != {} && abs(linalg.dot(axis, prefer)) > 0.5 * linalg.length(prefer) { positive = linalg.dot(axis, prefer) >= 0 }
        overlap: f32 = toward if positive else away
        // an edge axis counts as 5 % deeper than it is, for the comparison only
        compared: f32 = overlap if k <= 3 else overlap / 0.95
        if compared < score {
            score, depth = compared, overlap
            normal = axis if positive else -axis
        }
    }
    return {normal, depth}, true
}
