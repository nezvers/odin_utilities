// A solid leaf BSP tree for 3D triangle meshes, without allocations: the 3D counterpart of bsp2d. The space is cut by the planes of the triangles until every cell is empty or solid.
// Built once from a list of triangles (a level), it answers "is this point inside a solid", "what does this ray hit first", "can A see B" and walks the triangles near to far from a viewpoint.
//
// A triangle's FRONT is the side its normal points to, (b - a) x (c - a) (counter clockwise seen from the front), and is empty; the back is solid. A closed mesh with outward normals is a solid
// obstacle, with inward normals a room you stand in. Solids must not overlap each other. Triangles that cross a cutting plane are split; the tree stores the pieces. Memory is fixed arrays
// (`Bsp3($S, $N)`: S stored triangle pieces, N nodes); building needs a scratch of your own.
package bsp3d

import "core:math/linalg"
import gm "../geometry3d"

vec3 :: gm.vec3
Triangle :: gm.Triangle
Hit :: gm.Hit

// Child references: a node index, or one of the two leaves
LEAF_EMPTY :: i32(-1)
LEAF_SOLID :: i32(-2)

// Points closer than this to a cutting plane count as on it
EPSILON :: f32(1e-4)

// A list longer than this is judged by about this many of its triangles when a splitter is chosen
SPLITTER_SAMPLE :: 256

// A triangle with a smaller normal than this (the square of twice its area: a cross product shorter than 1e-6) is dropped by the build. It was 1e-8, which dropped the small triangles
// around the bore of a boolean and left holes in the stored surface (found with a closedness check); small triangles are kept now and only never chosen as a splitter while a larger
// candidate exists, because the plane of a tiny triangle is mostly rounding.
MIN_AREA2 :: f32(1e-12)
SPLITTER_MIN_AREA2 :: f32(1e-8)

// The scratch holds the list being cut and the lists of every level below it: this many triangles per input triangle, plus some
SCRATCH_PER_TRIANGLE :: 12

// The triangles the cell of the node is cut by: `first`..`first + count` of the tree's pieces lie on the plane (normal, distance)
@(private)
Node :: struct {
    normal:   vec3,
    distance: f32,
    first:    i32,
    count:    i32,
    front:    i32,
    back:     i32,
    bounds:   gm.Box,       // every triangle piece of this node and below: the sweeps skip a subtree that their path cannot reach
}

// S = stored triangle pieces (the input plus the pieces the cuts make), N = nodes
Bsp3 :: struct($S: uint, $N: uint) {
    triangles:      [S]Triangle,
    triangle_count: i32,
    nodes:          [N]Node,
    node_count:     i32,
    root:           i32,        // a node, or a leaf for an empty tree
}

BspScratchSize :: proc(count: int) -> int {
    return count * SCRATCH_PER_TRIANGLE + 64
}

// Build the tree from `triangles`. Returns false (the tree is empty) when the pieces, the nodes or the scratch run out. `scratch` is only used during the call.
BspBuild :: proc(tree: ^Bsp3($S, $N), triangles: []Triangle, scratch: []Triangle) -> bool {
    tree.triangle_count, tree.node_count = 0, 0
    tree.root = LEAF_EMPTY
    count: int
    for t in triangles {
        if len(scratch) <= count { return false }
        if linalg.length2(linalg.cross(t.b - t.a, t.c - t.a)) < MIN_AREA2 { continue }
        scratch[count] = t
        count += 1
    }
    if count == 0 { return true }
    root, ok := buildNode(tree, scratch, 0, count, count, true)
    if !ok {
        tree.triangle_count, tree.node_count = 0, 0
        return false
    }
    tree.root = root
    return true
}

// True when the point is inside a solid (on a surface counts as empty)
BspPointSolid :: proc(tree: ^Bsp3($S, $N), point: vec3) -> bool {
    ref: i32 = tree.root
    for ref >= 0 {
        node: ^Node = &tree.nodes[ref]
        ref = node.front if planeDistance(node, point) >= 0 else node.back
    }
    return ref == LEAF_SOLID
}

// The first solid a ray enters within `max_distance` (direction unit length). A ray that starts inside a solid hits at 0 with a zero normal. The walk goes down the tree with the ray cut at each
// plane it crosses, near side first; the normal is the front of the crossed triangle's plane, toward the ray.
BspRaycast :: proc(tree: ^Bsp3($S, $N), origin: vec3, direction: vec3, max_distance: f32 = 1e6) -> (hit: Hit, ok: bool) {
    return trace(tree, tree.root, origin, origin + direction * max_distance, 0, max_distance, {})
}

// Nothing solid between the two points
BspLineOfSight :: proc(tree: ^Bsp3($S, $N), a, b: vec3) -> bool {
    d: vec3 = b - a
    length: f32 = linalg.length(d)
    if length == 0 { return !BspPointSolid(tree, a) }
    _, blocked := BspRaycast(tree, a, d / length, length)
    return !blocked
}

// True when a sphere touches a solid. It looks at both sides of every plane that is nearer than the radius, so it can report a touch where the sphere only comes near the extension of a surface
// (never the other way round: a sphere that touches a solid is always reported).
BspSphereBlocked :: proc(tree: ^Bsp3($S, $N), centre: vec3, radius: f32) -> bool {
    return sphereWalk(tree, tree.root, centre, radius)
}

// Called for every triangle piece by BspVisit
BspTriangleProc :: proc(user: rawptr, triangle: Triangle)

// Every triangle piece in order of distance from `viewpoint`: the ones on the viewpoint's side of each plane first (or last with `back_to_front`, the painter's order). A piece that faces away from
// the viewpoint is still given: test its normal if you only want front faces.
BspVisit :: proc(tree: ^Bsp3($S, $N), viewpoint: vec3, user: rawptr, visit: BspTriangleProc, back_to_front: bool = false) {
    visitNode(tree, tree.root, viewpoint, user, visit, back_to_front)
}

BspTriangleCount :: proc(tree: ^Bsp3($S, $N)) -> int {
    return int(tree.triangle_count)
}

BspNodeCount :: proc(tree: ^Bsp3($S, $N)) -> int {
    return int(tree.node_count)
}

// ------------------------------------------------------------------------------------------------------------------------

@(private)
planeDistance :: proc(node: ^Node, point: vec3) -> f32 {
    return linalg.dot(node.normal, point) - node.distance
}

@(private)
side :: proc(distance: f32) -> int {
    if distance > EPSILON { return 1 }
    if distance < -EPSILON { return -1 }
    return 0
}

@(private)
Kind :: enum {ON, FRONT, BACK, SPAN}

// Where a triangle lies against the plane without making the pieces: the build asks this for every triangle of every candidate splitter and again to count, so it stays small.
// `fronts` and `backs` are how many triangles a spanning one makes on each side (a polygon of n corners is n - 2 triangles).
@(private)
kindOf :: proc(t: Triangle, normal: vec3, distance: f32) -> (kind: Kind, fronts, backs: int) {
    s0: int = side(linalg.dot(normal, t.a) - distance)
    s1: int = side(linalg.dot(normal, t.b) - distance)
    s2: int = side(linalg.dot(normal, t.c) - distance)
    front_any: bool = s0 > 0 || s1 > 0 || s2 > 0
    back_any: bool = s0 < 0 || s1 < 0 || s2 < 0
    if !front_any && !back_any {
        if linalg.dot(gm.TriangleNormal(t), normal) > 0 { return .ON, 0, 0 }
        return .BACK, 0, 0
    }
    if !back_any { return .FRONT, 0, 0 }
    if !front_any { return .BACK, 0, 0 }
    crossings: int = int(s0 * s1 < 0) + int(s1 * s2 < 0) + int(s2 * s0 < 0)
    on_or_front: int = int(s0 >= 0) + int(s1 >= 0) + int(s2 >= 0)
    on_or_back: int = int(s0 <= 0) + int(s1 <= 0) + int(s2 <= 0)
    return .SPAN, on_or_front + crossings - 2, on_or_back + crossings - 2
}

// Where a triangle lies against the plane (normal, distance); a spanning triangle comes back as the pieces on each side
@(private)
classify :: proc(t: Triangle, normal: vec3, distance: f32) -> (kind: Kind, fronts: [2]Triangle, front_count: int, backs: [2]Triangle, back_count: int) {
    v: [3]vec3 = {t.a, t.b, t.c}
    d: [3]f32
    s: [3]int
    front_any, back_any: bool
    for i in 0 ..< 3 {
        d[i] = linalg.dot(normal, v[i]) - distance
        s[i] = side(d[i])
        if s[i] > 0 { front_any = true }
        if s[i] < 0 { back_any = true }
    }
    if !front_any && !back_any {
        // on the plane: the same facing belongs to the node, the opposite one is solid space behind it
        if linalg.dot(gm.TriangleNormal(t), normal) > 0 { return .ON, {}, 0, {}, 0 }
        return .BACK, {}, 0, {}, 0
    }
    if !back_any { return .FRONT, {}, 0, {}, 0 }
    if !front_any { return .BACK, {}, 0, {}, 0 }
    // the polygon of each side, walking the edges; a vertex on the plane is on both
    front_poly, back_poly: [4]vec3
    nf, nb: int
    for i in 0 ..< 3 {
        j: int = (i + 1) % 3
        if s[i] >= 0 { front_poly[nf] = v[i]; nf += 1 }
        if s[i] <= 0 { back_poly[nb] = v[i]; nb += 1 }
        if s[i] * s[j] < 0 {
            m: vec3 = v[i] + (v[j] - v[i]) * (d[i] / (d[i] - d[j]))
            front_poly[nf] = m; nf += 1
            back_poly[nb] = m; nb += 1
        }
    }
    for i in 1 ..< nf - 1 {
        fronts[front_count] = {front_poly[0], front_poly[i], front_poly[i + 1]}
        front_count += 1
    }
    for i in 1 ..< nb - 1 {
        backs[back_count] = {back_poly[0], back_poly[i], back_poly[i + 1]}
        back_count += 1
    }
    return .SPAN, fronts, front_count, backs, back_count
}

// The splitter that cuts the fewest triangles and leaves the two sides about even, out of a few candidates spread over the list
@(private)
chooseSplitter :: proc(list: []Triangle) -> int {
    candidates: int = min(len(list), 24)
    stride: int = max(1, len(list) / SPLITTER_SAMPLE)
    best: int
    best_score: int = max(int)
    big: bool
    for c in 0 ..< candidates {
        t: Triangle = list[c * len(list) / candidates]
        if linalg.length2(linalg.cross(t.b - t.a, t.c - t.a)) >= SPLITTER_MIN_AREA2 { big = true; break }
    }
    for c in 0 ..< candidates {
        index: int = c * len(list) / candidates
        if big {
            t: Triangle = list[index]
            if linalg.length2(linalg.cross(t.b - t.a, t.c - t.a)) < SPLITTER_MIN_AREA2 { continue }
        }
        n: vec3 = gm.TriangleNormal(list[index])
        dist: f32 = linalg.dot(n, list[index].a)
        front, back, cuts: int
        // a long list is judged by an even sample of it: the candidates are compared with each other on the same triangles, which is all that matters
        for i := c % stride; i < len(list); i += stride {
            kind, _, _ := kindOf(list[i], n, dist)
            switch kind {
            case .FRONT: front += 1
            case .BACK: back += 1
            case .SPAN: cuts += 1
            case .ON:
            }
            // the cuts alone already lose against the best candidate: the rest of the list cannot change that
            if cuts * 4 >= best_score { break }
        }
        score: int = cuts * 4 + abs(front - back)
        if score < best_score { best, best_score = index, score }
    }
    return best
}

// Make the node of the triangles `scratch[from:to]` and its two sides. The front and back lists are written from `free` on, one after the other, and the recursion goes on above them.
// `front_side`: the cell is in front of its parent's plane (an empty list then is an empty leaf, else a solid one).
@(private)
buildNode :: proc(tree: ^Bsp3($S, $N), scratch: []Triangle, from, to, free: int, front_side: bool) -> (ref: i32, ok: bool) {
    if to == from { return LEAF_EMPTY if front_side else LEAF_SOLID, true }
    if int(tree.node_count) >= int(N) { return 0, false }
    splitter: Triangle = scratch[from + chooseSplitter(scratch[from:to])]
    n: vec3 = gm.TriangleNormal(splitter)
    dist: f32 = linalg.dot(n, splitter.a)
    index: i32 = tree.node_count
    tree.node_count += 1
    tree.nodes[index] = {normal = n, distance = dist, first = tree.triangle_count, front = LEAF_EMPTY, back = LEAF_SOLID}
    front_total, back_total: int
    for i in from ..< to {
        kind, nf, nb := kindOf(scratch[i], n, dist)
        switch kind {
        case .ON:
        case .FRONT: front_total += 1
        case .BACK: back_total += 1
        case .SPAN:
            front_total += nf
            back_total += nb
        }
    }
    if free + front_total + back_total > len(scratch) { return 0, false }
    front_at: int = free
    back_at: int = free + front_total
    for i in from ..< to {
        kind, fronts, nf, backs, nb := classify(scratch[i], n, dist)
        switch kind {
        case .ON:
            if int(tree.triangle_count) >= int(S) { return 0, false }
            tree.triangles[tree.triangle_count] = scratch[i]
            tree.triangle_count += 1
            tree.nodes[index].count += 1
        case .FRONT:
            scratch[front_at] = scratch[i]
            front_at += 1
        case .BACK:
            scratch[back_at] = scratch[i]
            back_at += 1
        case .SPAN:
            for k in 0 ..< nf { scratch[front_at] = fronts[k]; front_at += 1 }
            for k in 0 ..< nb { scratch[back_at] = backs[k]; back_at += 1 }
        }
    }
    // the list of this node is used up (what lies on its plane is stored): when the two new lists are no longer than it they move down over it, so a level costs nothing and a chain
    // of single cuts (a convex mesh) takes memory of the order of the list, not of its square. A level that grows keeps its lists above, where the siblings are not touched.
    total: int = front_total + back_total
    list_from, next_free: int = free, free + total
    if total <= to - from {
        copy(scratch[from:from + total], scratch[free:free + total])
        list_from, next_free = from, free
    }
    front_ref := buildNode(tree, scratch, list_from, list_from + front_total, next_free, true) or_return
    back_ref := buildNode(tree, scratch, list_from + front_total, list_from + total, next_free, false) or_return
    tree.nodes[index].front = front_ref
    tree.nodes[index].back = back_ref
    bounds: gm.Box = gm.TriangleBounds(tree.triangles[tree.nodes[index].first])
    for i in tree.nodes[index].first ..< tree.nodes[index].first + tree.nodes[index].count { bounds = gm.BoxMerge(bounds, gm.TriangleBounds(tree.triangles[i])) }
    if front_ref >= 0 { bounds = gm.BoxMerge(bounds, tree.nodes[front_ref].bounds) }
    if back_ref >= 0 { bounds = gm.BoxMerge(bounds, tree.nodes[back_ref].bounds) }
    tree.nodes[index].bounds = bounds
    return index, true
}

@(private)
trace :: proc(tree: ^Bsp3($S, $N), ref: i32, p1, p2: vec3, t1, t2: f32, crossed: vec3) -> (hit: Hit, ok: bool) {
    if ref < 0 {
        if ref == LEAF_SOLID { return {t1, p1, crossed}, true }
        return
    }
    node: ^Node = &tree.nodes[ref]
    d1: f32 = planeDistance(node, p1)
    d2: f32 = planeDistance(node, p2)
    if d1 >= 0 && d2 >= 0 { return trace(tree, node.front, p1, p2, t1, t2, crossed) }
    if d1 < 0 && d2 < 0 { return trace(tree, node.back, p1, p2, t1, t2, crossed) }
    // the ray crosses the plane: the near part first, then the far part from the crossing on
    fraction: f32 = d1 / (d1 - d2)
    mid: vec3 = p1 + (p2 - p1) * fraction
    tm: f32 = t1 + (t2 - t1) * fraction
    if d1 >= 0 {
        if h, got := trace(tree, node.front, p1, mid, t1, tm, crossed); got { return h, true }
        return trace(tree, node.back, mid, p2, tm, t2, node.normal)
    }
    if h, got := trace(tree, node.back, p1, mid, t1, tm, crossed); got { return h, true }
    return trace(tree, node.front, mid, p2, tm, t2, -node.normal)
}

@(private)
sphereWalk :: proc(tree: ^Bsp3($S, $N), ref: i32, centre: vec3, radius: f32) -> bool {
    if ref < 0 { return ref == LEAF_SOLID }
    node: ^Node = &tree.nodes[ref]
    d: f32 = planeDistance(node, centre)
    if d > radius { return sphereWalk(tree, node.front, centre, radius) }
    if d < -radius { return sphereWalk(tree, node.back, centre, radius) }
    return sphereWalk(tree, node.front, centre, radius) || sphereWalk(tree, node.back, centre, radius)
}

@(private)
visitNode :: proc(tree: ^Bsp3($S, $N), ref: i32, viewpoint: vec3, user: rawptr, visit: BspTriangleProc, back_to_front: bool) {
    if ref < 0 { return }
    node: ^Node = &tree.nodes[ref]
    in_front: bool = planeDistance(node, viewpoint) >= 0
    near: i32 = node.front if in_front else node.back
    far: i32 = node.back if in_front else node.front
    if back_to_front { near, far = far, near }
    visitNode(tree, near, viewpoint, user, visit, back_to_front)
    for i in node.first ..< node.first + node.count { visit(user, tree.triangles[i]) }
    visitNode(tree, far, viewpoint, user, visit, back_to_front)
}
