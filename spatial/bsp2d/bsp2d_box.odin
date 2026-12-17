// Moving boxes through the tree: an axis aligned box that travels by `delta`, and a slide along what it hits.
package bsp2d

// The first contact of the box around `centre` with half sizes `half` moving to `centre + delta`. Same answer as BspCircleSweep: `t` the fraction of `delta` (0 = already touching and
// moving into a wall, or the centre inside a solid), `point` on the wall, `normal` the wall's side toward the box (zero when the centre is inside a solid).
//
// Two convex shapes meet first with a corner of one on an edge of the other: the four corners of the box are rays along `delta` against each wall, and the two ends of the wall are rays
// along `-delta` against the box (exact). A box that already overlaps a wall (not just touches it) is stopped by a move into it with the wall's normal, which is approximate when
// only the end of the wall is inside the box.
BspBoxSweep :: proc(tree: ^Bsp2($S, $N), centre, half: Vec2, delta: Vec2) -> (hit: Hit, ok: bool) {
    if BspPointSolid(tree, centre) { return {0, centre, {}}, true }
    // only the centre is asked: a corner in a solid with the centre outside means a wall crosses the box, which the walls' own overlap test below stops (four more point walks cost as much
    // as the whole sweep)
    sweep: BoxSweep = {centre = centre, half = half, delta = delta, best = 2}
    end: Vec2 = centre + delta
    sweep.lo = {min(centre.x, end.x) - half.x, min(centre.y, end.y) - half.y}
    sweep.hi = {max(centre.x, end.x) + half.x, max(centre.y, end.y) + half.y}
    boxNode(tree, tree.root, &sweep)
    if sweep.best > 1 { return {}, false }
    return {sweep.best, sweep.point, sweep.normal}, true
}

// Move a box by `delta`, sliding along the walls it meets (like BspCircleSlide). Returns the new centre and whether anything was hit.
BspBoxSlide :: proc(tree: ^Bsp2($S, $N), centre, half: Vec2, delta: Vec2, iterations: int = 4) -> (position: Vec2, hit: bool) {
    position = centre
    remaining: Vec2 = delta
    for _ in 0 ..< iterations {
        h, ok := BspBoxSweep(tree, position, half, remaining)
        if !ok { return position + remaining, hit }
        hit = true
        if h.normal == {} { return position, true }
        position += remaining * h.t + h.normal * SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * dot(remaining, h.normal)
        if dot(remaining, remaining) < 1e-12 { break }
    }
    return position, hit
}

@(private)
BoxSweep :: struct {
    centre: Vec2,
    half:   Vec2,
    delta:  Vec2,
    lo, hi: Vec2,        // the box around the whole movement
    best:   f32,         // the fraction of the best contact, 2 for none
    point:  Vec2,
    normal: Vec2,
}

@(private)
boxNode :: proc(tree: ^Bsp2($S, $N), ref: i32, sweep: ^BoxSweep) {
    if ref < 0 { return }
    node: ^Node = &tree.nodes[ref]
    if sweep.hi.x < node.lo.x - 1e-3 || sweep.lo.x > node.hi.x + 1e-3 || sweep.hi.y < node.lo.y - 1e-3 || sweep.lo.y > node.hi.y + 1e-3 { return }
    wall: Wall = tree.walls[node.first]
    n: Vec2 = WallNormal(wall)
    // how far the box reaches from its centre across this line
    reach: f32 = abs(n.x) * sweep.half.x + abs(n.y) * sweep.half.y
    d1: f32 = planeDistance(tree, node, sweep.centre)
    d2: f32 = planeDistance(tree, node, sweep.centre + sweep.delta)
    low: f32 = min(d1, d2) - reach
    high: f32 = max(d1, d2) + reach
    // walls on this line can only be touched when the box touches the line at some time
    if low <= 0 && high >= 0 {
        for i in node.first ..< node.first + node.count { boxWall(tree.walls[i], sweep) }
    }
    if high >= 0 { boxNode(tree, node.front, sweep) }
    if low <= 0 { boxNode(tree, node.back, sweep) }
}

@(private)
boxOffer :: proc(sweep: ^BoxSweep, fraction: f32, point, normal: Vec2) {
    // touching and leaving, or running along: not a hit
    if fraction <= 0 && dot(normal, sweep.delta) >= 0 { return }
    if fraction < sweep.best { sweep.best, sweep.point, sweep.normal = max(fraction, 0), point, normal }
}

// The wall's segment inside the box shrunk by a hair: the part of the wall that is really inside it
@(private)
wallInsideBox :: proc(w: Wall, centre, half: Vec2) -> bool {
    lo: Vec2 = centre - half + 1e-4
    hi: Vec2 = centre + half - 1e-4
    d: Vec2 = w.b - w.a
    t0, t1: f32 = 0, 1
    for axis in 0 ..< 2 {
        if abs(d[axis]) < 1e-9 {
            if w.a[axis] < lo[axis] || w.a[axis] > hi[axis] { return false }
            continue
        }
        ta: f32 = (lo[axis] - w.a[axis]) / d[axis]
        tb: f32 = (hi[axis] - w.a[axis]) / d[axis]
        if ta > tb { ta, tb = tb, ta }
        t0, t1 = max(t0, ta), min(t1, tb)
        if t0 > t1 { return false }
    }
    return true
}

@(private)
boxWall :: proc(w: Wall, sweep: ^BoxSweep) {
    wall_box_lo: Vec2 = {min(w.a.x, w.b.x), min(w.a.y, w.b.y)}
    wall_box_hi: Vec2 = {max(w.a.x, w.b.x), max(w.a.y, w.b.y)}
    if sweep.hi.x < wall_box_lo.x - 1e-4 || sweep.lo.x > wall_box_hi.x + 1e-4 || sweep.hi.y < wall_box_lo.y - 1e-4 || sweep.lo.y > wall_box_hi.y + 1e-4 { return }
    n: Vec2 = WallNormal(w)
    edge: Vec2 = w.b - w.a
    if wallInsideBox(w, sweep.centre, sweep.half) {
        // already overlapping: the wall's side the box centre is on, a move into it is stopped
        if dot(n, sweep.centre - w.a) < 0 { n = -n }
        if dot(n, sweep.delta) < 0 {
            u: f32 = clamp(dot(sweep.centre - w.a, edge) / dot(edge, edge), 0, 1)
            boxOffer(sweep, 0, w.a + edge * u, n)
        }
        return
    }
    if dot(sweep.delta, sweep.delta) == 0 { return }
    // the corners of the box against the wall: the corner's ray along the move meets the segment
    wall_normal: Vec2 = n if dot(n, sweep.delta) < 0 else -n
    // only the corner that leads toward the wall (the support point against its normal; both corners of a face that runs along it) can meet the segment first: a later corner that meets it
    // means the wall's end was inside the box already, and the end test below finds that earlier
    xs: [2]f32 = {-sweep.half.x, sweep.half.x}
    ys: [2]f32 = {-sweep.half.y, sweep.half.y}
    x_from, x_to: int = 0, 2
    y_from, y_to: int = 0, 2
    if wall_normal.x > 1e-6 { x_from, x_to = 0, 1 } else if wall_normal.x < -1e-6 { x_from, x_to = 1, 2 }
    if wall_normal.y > 1e-6 { y_from, y_to = 0, 1 } else if wall_normal.y < -1e-6 { y_from, y_to = 1, 2 }
    for xi in x_from ..< x_to {
        for yi in y_from ..< y_to {
            corner: Vec2 = sweep.centre + {xs[xi], ys[yi]}
            den: f32 = sweep.delta.x * edge.y - sweep.delta.y * edge.x
            if abs(den) < 1e-12 { continue }
            q: Vec2 = w.a - corner
            t: f32 = (q.x * edge.y - q.y * edge.x) / den
            u: f32 = (q.x * sweep.delta.y - q.y * sweep.delta.x) / den
            if t < 0 || t > 1 || u < 0 || u > 1 { continue }
            boxOffer(sweep, t, w.a + edge * u, wall_normal)
        }
    }
    // the ends of the wall against the box: each travels backwards through it
    for end in ([2]Vec2{w.a, w.b}) {
        // an end outside the box of the whole path is never met
        if end.x < sweep.lo.x - 1e-4 || end.x > sweep.hi.x + 1e-4 || end.y < sweep.lo.y - 1e-4 || end.y > sweep.hi.y + 1e-4 { continue }
        // an end that is in the box (or on its boundary: rounding leaves a resting box a hair inside, which the shrunk overlap test above does not call overlapping): the way out
        // is the nearest face, and only a move back toward the end is stopped
        if end.x >= sweep.centre.x - sweep.half.x && end.x <= sweep.centre.x + sweep.half.x && end.y >= sweep.centre.y - sweep.half.y && end.y <= sweep.centre.y + sweep.half.y {
            depth: f32 = max(f32)
            inside_normal: Vec2
            for axis in 0 ..< 2 {
                to_low: f32 = end[axis] - (sweep.centre[axis] - sweep.half[axis])
                to_high: f32 = (sweep.centre[axis] + sweep.half[axis]) - end[axis]
                if min(to_low, to_high) < depth {
                    depth = min(to_low, to_high)
                    inside_normal = {}
                    inside_normal[axis] = 1 if to_low < to_high else -1     // the end is near the low face: the box lies on the +axis side of it
                }
            }
            boxOffer(sweep, 0, end, inside_normal)
            continue
        }
        t_near: f32 = 0
        t_far: f32 = 1
        axis_hit: int = -1
        sign_hit: f32
        miss: bool
        for axis in 0 ..< 2 {
            d: f32 = -sweep.delta[axis]
            lo: f32 = sweep.centre[axis] - sweep.half[axis]
            hi: f32 = sweep.centre[axis] + sweep.half[axis]
            if abs(d) < 1e-12 {
                if end[axis] < lo || end[axis] > hi { miss = true }
                continue
            }
            t1: f32 = (lo - end[axis]) / d
            t2: f32 = (hi - end[axis]) / d
            face: f32 = -1         // entering through the low face: the box face looks toward -axis
            if t1 > t2 { t1, t2 = t2, t1; face = 1 }
            if t1 > t_near { t_near, axis_hit, sign_hit = t1, axis, face }
            t_far = min(t_far, t2)
            if t_near > t_far { miss = true }
        }
        if miss || axis_hit < 0 { continue }
        normal: Vec2
        normal[axis_hit] = -sign_hit    // from the wall's end toward the box: opposite to the outward normal of the face that the end meets
        boxOffer(sweep, t_near, end, normal)
    }
}
