// Moving circles through the tree: where a circle that travels from its centre by `delta` first touches a solid, and a slide along what it hits.
package bsp2d

import "core:math"

// How far a slide stays off the surface it hit (rounding must not push the circle into it)
SLIDE_SKIN :: f32(1e-3)

// The first contact of a circle of `radius` moving from `centre` to `centre + delta`. `t` is the fraction of `delta` where it touches (0 = already touching, moving into the wall, or inside a
// solid), `point` the touching point on the wall and `normal` the wall's front, toward the circle (zero when the centre is inside a solid). The circle's centre at the contact is
// `centre + delta * t`.
//
// It is exact for the stored wall pieces (faces and ends, so a circle rounds a corner as it should). A circle that already overlaps a wall and moves away from it does not hit that wall.
// The walk visits the nodes whose line is within the radius of the path, the pieces of those are tested one by one.
BspCircleSweep :: proc(tree: ^Bsp2($S, $N), centre: Vec2, radius: f32, delta: Vec2) -> (hit: Hit, ok: bool) {
    if BspPointSolid(tree, centre) { return {0, centre, {}}, true }
    sweep: Sweep = {centre = centre, radius = radius, delta = delta, best = 2}
    end: Vec2 = centre + delta
    sweep.lo = {min(centre.x, end.x) - radius, min(centre.y, end.y) - radius}
    sweep.hi = {max(centre.x, end.x) + radius, max(centre.y, end.y) + radius}
    sweepNode(tree, tree.root, &sweep)
    if sweep.best > 1 { return {}, false }
    return {sweep.best, sweep.point, sweep.normal}, true
}

// Move a circle by `delta`, sliding along the walls it meets: the part of the movement that is left after a hit loses its component into the wall, up to `iterations` times.
// Returns the new centre and whether anything was hit.
BspCircleSlide :: proc(tree: ^Bsp2($S, $N), centre: Vec2, radius: f32, delta: Vec2, iterations: int = 4) -> (position: Vec2, hit: bool) {
    position = centre
    remaining: Vec2 = delta
    for _ in 0 ..< iterations {
        h, ok := BspCircleSweep(tree, position, radius, remaining)
        if !ok { return position + remaining, hit }
        hit = true
        if h.normal == {} { return position, true }       // inside a solid: nowhere to go
        position += remaining * h.t + h.normal * SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * (remaining.x * h.normal.x + remaining.y * h.normal.y)
        if remaining.x * remaining.x + remaining.y * remaining.y < 1e-12 { break }
    }
    return position, hit
}

@(private)
Sweep :: struct {
    centre: Vec2,
    radius: f32,
    delta:  Vec2,
    lo, hi: Vec2,        // the box around the circle anywhere on its way
    best:   f32,         // the fraction of the best contact, 2 for none
    point:  Vec2,
    normal: Vec2,
}

@(private)
dot :: proc(a, b: Vec2) -> f32 {
    return a.x * b.x + a.y * b.y
}

@(private)
sweepNode :: proc(tree: ^Bsp2($S, $N), ref: i32, sweep: ^Sweep) {
    if ref < 0 { return }
    node: ^Node = &tree.nodes[ref]
    if sweep.hi.x < node.lo.x - 1e-3 || sweep.lo.x > node.hi.x + 1e-3 || sweep.hi.y < node.lo.y - 1e-3 || sweep.lo.y > node.hi.y + 1e-3 { return }
    d1: f32 = planeDistance(tree, node, sweep.centre)
    d2: f32 = planeDistance(tree, node, sweep.centre + sweep.delta)
    low, high: f32 = min(d1, d2), max(d1, d2)
    // walls on this line can only be touched when the path comes within the radius of it
    if low <= sweep.radius && high >= -sweep.radius {
        for i in node.first ..< node.first + node.count { sweepWall(tree.walls[i], sweep) }
    }
    if high + sweep.radius >= 0 { sweepNode(tree, node.front, sweep) }
    if low - sweep.radius <= 0 { sweepNode(tree, node.back, sweep) }
}

@(private)
sweepOffer :: proc(sweep: ^Sweep, fraction: f32, point, normal: Vec2) {
    if fraction < sweep.best { sweep.best, sweep.point, sweep.normal = fraction, point, normal }
}

@(private)
sweepWall :: proc(w: Wall, sweep: ^Sweep) {
    // the box of the whole path against the wall's box: most pieces of a node the path came near are far from it
    if sweep.hi.x < min(w.a.x, w.b.x) - 1e-4 || sweep.lo.x > max(w.a.x, w.b.x) + 1e-4 || sweep.hi.y < min(w.a.y, w.b.y) - 1e-4 || sweep.lo.y > max(w.a.y, w.b.y) + 1e-4 { return }
    edge: Vec2 = w.b - w.a
    edge_length2: f32 = dot(edge, edge)
    u: f32 = clamp(dot(sweep.centre - w.a, edge) / edge_length2, 0, 1)
    nearest: Vec2 = w.a + edge * u
    away: Vec2 = sweep.centre - nearest
    n: Vec2 = WallNormal(w)
    if dot(away, away) < sweep.radius * sweep.radius {
        // already overlapping: it blocks only a movement into the wall
        toward: Vec2 = away
        length: f32 = math.sqrt(dot(away, away))
        toward = away / length if length > 0 else n
        if dot(sweep.delta, toward) < 0 { sweepOffer(sweep, 0, nearest, toward) }
        return
    }
    // the face: the centre meets the line moved by the radius toward the circle, within the segment
    line_distance: f32 = dot(n, sweep.centre - w.a)
    s: f32 = 1 if line_distance >= 0 else -1
    rate: f32 = s * dot(n, sweep.delta)
    if rate < 0 {
        fraction: f32 = (s * line_distance - sweep.radius) / -rate
        if fraction >= 0 && fraction <= 1 {
            contact: Vec2 = sweep.centre + sweep.delta * fraction - n * (s * sweep.radius)
            along: f32 = dot(contact - w.a, edge) / edge_length2
            if along >= 0 && along <= 1 { sweepOffer(sweep, fraction, contact, n * s) }
        }
    }
    // the ends: the path against a circle of the radius around each end
    for end in ([2]Vec2{w.a, w.b}) {
        offset: Vec2 = sweep.centre - end
        a: f32 = dot(sweep.delta, sweep.delta)
        if a == 0 { continue }
        b: f32 = dot(offset, sweep.delta)
        c: f32 = dot(offset, offset) - sweep.radius * sweep.radius
        discriminant: f32 = b * b - a * c
        if discriminant < 0 { continue }
        fraction: f32 = (-b - math.sqrt(discriminant)) / a
        if fraction < 0 || fraction > 1 { continue }
        centre_then: Vec2 = sweep.centre + sweep.delta * fraction
        out: Vec2 = centre_then - end
        out_length: f32 = math.sqrt(dot(out, out))
        sweepOffer(sweep, fraction, end, out / out_length)
    }
}
