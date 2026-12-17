// A solid leaf BSP tree for 2D walls, without allocations: the space is cut by the lines of the walls until every cell is either empty or solid. Built once from a list of walls (a level),
// it answers "is this point inside a solid", "what does this ray hit first", "can A see B" and walks the walls in order of distance from a viewpoint.
//
// A wall is a segment a to b. Its FRONT is the right hand side of the direction a to b and the space there is empty, the back side is solid: a counter clockwise polygon is a solid
// obstacle, a clockwise one a room you stand in. The walls must bound solids without overlapping each other (a solid that crosses another gives a tree that is wrong, not a crash).
// Walls that cross a cutting line are split; the tree stores the pieces. Memory is fixed arrays (`Bsp2($S, $N)`: S stored wall pieces, N nodes); building needs a scratch of your own.
package bsp2d

import "core:math"

Vec2 :: [2]f32

Wall :: struct {
    a, b: Vec2,
}

// Child references: a node index, or one of the two leaves
LEAF_EMPTY :: i32(-1)
LEAF_SOLID :: i32(-2)

// Points closer than this to a cutting line count as on it
EPSILON :: f32(1e-4)

// Walls shorter than this are dropped by the build (no line, blocks nothing)
MIN_LENGTH :: f32(1e-6)

// The walls the cell of the node is cut by: `first`..`first + count` of the tree's pieces lie on the node's line (the first of them gives the line)
@(private)
Node :: struct {
    first: i32,
    count: i32,
    front: i32,
    back:  i32,
    lo, hi: Vec2,        // the box around every wall piece of this node and below: the sweeps skip a subtree their path cannot reach
}

// S = stored wall pieces (the input walls plus the pieces the cuts make), N = nodes. Size N like S; a level of W walls takes about 1.3 W pieces.
Bsp2 :: struct($S: uint, $N: uint) {
    walls:      [S]Wall,
    wall_count: i32,
    nodes:      [N]Node,
    node_count: i32,
    root:       i32,        // a node, or a leaf for an empty tree
}

// What the tree needs as a scratch for `count` walls: the lists the build cuts them into, one on top of the other. Plenty for an ordinary level; the build returns false when it runs out.
BspScratchSize :: proc(count: int) -> int {
    return count * SCRATCH_PER_WALL + 64
}

SCRATCH_PER_WALL :: 8

// Build the tree from `walls`. Returns false (the tree is empty) when the pieces or the nodes or the scratch run out. `scratch` is only used during the call.
BspBuild :: proc(tree: ^Bsp2($S, $N), walls: []Wall, scratch: []Wall) -> bool {
    tree.wall_count, tree.node_count = 0, 0
    tree.root = LEAF_EMPTY
    if len(walls) == 0 { return true }
    if len(walls) > len(scratch) {
        return false
    }
    // a wall shorter than MIN_LENGTH has no line (its direction is rounding) and blocks nothing: it is left out, else it could be chosen as a splitter and stop the build
    count: int
    for w in walls {
        d: Vec2 = w.b - w.a
        if d.x * d.x + d.y * d.y < MIN_LENGTH * MIN_LENGTH { continue }
        scratch[count] = w
        count += 1
    }
    if count == 0 { return true }
    root, ok := buildNode(tree, scratch, 0, count, count, true)
    if !ok {
        tree.wall_count, tree.node_count = 0, 0
        tree.root = LEAF_EMPTY
        return false
    }
    tree.root = root
    return true
}

// The unit normal of a wall: toward its front
WallNormal :: proc(w: Wall) -> Vec2 {
    d: Vec2 = w.b - w.a
    length: f32 = math.sqrt(d.x * d.x + d.y * d.y)
    if length == 0 { return {} }
    return {d.y / length, -d.x / length}
}

// True when the point is inside a solid (on a wall counts as empty)
BspPointSolid :: proc(tree: ^Bsp2($S, $N), point: Vec2) -> bool {
    ref: i32 = tree.root
    for ref >= 0 {
        node: ^Node = &tree.nodes[ref]
        ref = node.front if planeDistance(tree, node, point) >= 0 else node.back
    }
    return ref == LEAF_SOLID
}

Hit :: struct {
    t:      f32,        // the distance along the ray
    point:  Vec2,
    normal: Vec2,       // the wall's front, toward the ray; zero when the ray starts inside a solid
}

// The first solid a ray enters within `max_distance` (direction unit length). A ray that starts inside a solid hits at 0. The walk goes down the tree with the ray cut at each line it crosses,
// near side first, and ends at the first solid cell.
BspRaycast :: proc(tree: ^Bsp2($S, $N), origin: Vec2, direction: Vec2, max_distance: f32 = 1e6) -> (hit: Hit, ok: bool) {
    return trace(tree, tree.root, origin, origin + direction * max_distance, 0, max_distance, {})
}

// Nothing solid between the two points
BspLineOfSight :: proc(tree: ^Bsp2($S, $N), a, b: Vec2) -> bool {
    d: Vec2 = b - a
    length: f32 = math.sqrt(d.x * d.x + d.y * d.y)
    if length == 0 { return !BspPointSolid(tree, a) }
    _, blocked := BspRaycast(tree, a, d / length, length)
    return !blocked
}

// True when a circle touches a solid. It looks at both sides of every line that is nearer than the radius, so it can report a touch where the circle only comes near the extension of a wall
// (never the other way round: a circle that touches a solid is always reported).
BspCircleBlocked :: proc(tree: ^Bsp2($S, $N), centre: Vec2, radius: f32) -> bool {
    return circleWalk(tree, tree.root, centre, radius)
}

// Called for every wall piece by BspVisit
BspWallProc :: proc(user: rawptr, wall: Wall)

// Every wall piece in order of distance from `viewpoint`: the ones on the viewpoint's side of each line first (or last with `back_to_front`, the painter's order). A piece that faces away
// from the viewpoint is still given: test its normal if you only want front faces.
BspVisit :: proc(tree: ^Bsp2($S, $N), viewpoint: Vec2, user: rawptr, visit: BspWallProc, back_to_front: bool = false) {
    visitNode(tree, tree.root, viewpoint, user, visit, back_to_front)
}

BspWallCount :: proc(tree: ^Bsp2($S, $N)) -> int {
    return int(tree.wall_count)
}

BspNodeCount :: proc(tree: ^Bsp2($S, $N)) -> int {
    return int(tree.node_count)
}

// ------------------------------------------------------------------------------------------------------------------------

@(private)
planeDistance :: proc(tree: ^Bsp2($S, $N), node: ^Node, point: Vec2) -> f32 {
    wall: Wall = tree.walls[node.first]
    n: Vec2 = WallNormal(wall)
    return n.x * (point.x - wall.a.x) + n.y * (point.y - wall.a.y)
}

@(private)
side :: proc(distance: f32) -> int {
    if distance > EPSILON { return 1 }
    if distance < -EPSILON { return -1 }
    return 0
}

@(private)
Kind :: enum {ON, FRONT, BACK, SPAN}

// Where a wall lies against the line of `splitter` (with its unit normal `n`); a spanning wall comes back as its two pieces
@(private)
classify :: proc(w: Wall, splitter: Wall, n: Vec2) -> (kind: Kind, front, back: Wall) {
    da: f32 = n.x * (w.a.x - splitter.a.x) + n.y * (w.a.y - splitter.a.y)
    db: f32 = n.x * (w.b.x - splitter.a.x) + n.y * (w.b.y - splitter.a.y)
    sa, sb := side(da), side(db)
    if sa == 0 && sb == 0 {
        wn: Vec2 = WallNormal(w)
        // on the line: the same facing belongs to the node, the opposite one is solid space behind it
        if wn.x * n.x + wn.y * n.y > 0 { return .ON, {}, {} }
        return .BACK, {}, w
    }
    if sa >= 0 && sb >= 0 { return .FRONT, w, {} }
    if sa <= 0 && sb <= 0 { return .BACK, {}, w }
    mid: Vec2 = w.a + (w.b - w.a) * (da / (da - db))
    if sa > 0 { return .SPAN, {w.a, mid}, {mid, w.b} }
    return .SPAN, {mid, w.b}, {w.a, mid}
}

// A list longer than this is judged by about this many of its walls when a splitter is chosen
SPLITTER_SAMPLE :: 256

// The splitter that cuts the fewest walls and leaves the two sides about even, out of a few candidates spread over the list
@(private)
chooseSplitter :: proc(list: []Wall) -> int {
    candidates: int = min(len(list), 24)
    stride: int = max(1, len(list) / SPLITTER_SAMPLE)
    best: int
    best_score: int = max(int)
    for c in 0 ..< candidates {
        index: int = c * len(list) / candidates
        n: Vec2 = WallNormal(list[index])
        front, back, cuts: int
        // a long list is judged by an even sample of it: the candidates are compared with each other on the same walls, which is all that matters
        for i := c % stride; i < len(list); i += stride {
            kind, _, _ := classify(list[i], list[index], n)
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

// Make the node of the walls `scratch[from:to]` and its two sides. The front and back lists are written from `free` on, one after the other, and the recursion goes on above them.
// `front_side`: the cell is in front of its parent's line (an empty list then is an empty leaf, else a solid one).
@(private)
buildNode :: proc(tree: ^Bsp2($S, $N), scratch: []Wall, from, to, free: int, front_side: bool) -> (ref: i32, ok: bool) {
    if to == from { return LEAF_EMPTY if front_side else LEAF_SOLID, true }
    if int(tree.node_count) >= int(N) { return 0, false }
    split_at: int = from + chooseSplitter(scratch[from:to])
    splitter: Wall = scratch[split_at]
    n: Vec2 = WallNormal(splitter)
    index: i32 = tree.node_count
    tree.node_count += 1
    // the node's line is that of its first stored piece, so the splitter goes first: a hair of a neighbour's wall that lands on the line (within EPSILON) must not define it
    if int(tree.wall_count) >= int(S) { return 0, false }
    tree.walls[tree.wall_count] = splitter
    tree.nodes[index] = {first = tree.wall_count, count = 1, front = LEAF_EMPTY, back = LEAF_SOLID}
    tree.wall_count += 1
    front_count, back_count: int
    for i in from ..< to {
        kind, _, _ := classify(scratch[i], splitter, n)
        switch kind {
        case .ON:
        case .FRONT: front_count += 1
        case .BACK: back_count += 1
        case .SPAN:
            front_count += 1
            back_count += 1
        }
    }
    if free + front_count + back_count > len(scratch) { return 0, false }
    front_at: int = free
    back_at: int = free + front_count
    for i in from ..< to {
        kind, front, back := classify(scratch[i], splitter, n)
        switch kind {
        case .ON:
            if i == split_at { continue }
            if int(tree.wall_count) >= int(S) { return 0, false }
            tree.walls[tree.wall_count] = scratch[i]
            tree.wall_count += 1
            tree.nodes[index].count += 1
        case .FRONT:
            scratch[front_at] = front
            front_at += 1
        case .BACK:
            scratch[back_at] = back
            back_at += 1
        case .SPAN:
            scratch[front_at] = front
            front_at += 1
            scratch[back_at] = back
            back_at += 1
        }
    }
    // the list of this node is used up (what lies on its plane is stored): when the two new lists are no longer than it they move down over it, so a level costs nothing and a chain
    // of single cuts (a convex mesh) takes memory of the order of the list, not of its square. A level that grows keeps its lists above, where the siblings are not touched.
    total: int = front_count + back_count
    list_from, next_free: int = free, free + total
    if total <= to - from {
        copy(scratch[from:from + total], scratch[free:free + total])
        list_from, next_free = from, free
    }
    front_ref := buildNode(tree, scratch, list_from, list_from + front_count, next_free, true) or_return
    back_ref := buildNode(tree, scratch, list_from + front_count, list_from + total, next_free, false) or_return
    tree.nodes[index].front = front_ref
    tree.nodes[index].back = back_ref
    lo: Vec2 = {max(f32), max(f32)}
    hi: Vec2 = {-max(f32), -max(f32)}
    for i in tree.nodes[index].first ..< tree.nodes[index].first + tree.nodes[index].count {
        w: Wall = tree.walls[i]
        lo = {min(lo.x, w.a.x, w.b.x), min(lo.y, w.a.y, w.b.y)}
        hi = {max(hi.x, w.a.x, w.b.x), max(hi.y, w.a.y, w.b.y)}
    }
    for child in ([2]i32{front_ref, back_ref}) {
        if child < 0 { continue }
        lo = {min(lo.x, tree.nodes[child].lo.x), min(lo.y, tree.nodes[child].lo.y)}
        hi = {max(hi.x, tree.nodes[child].hi.x), max(hi.y, tree.nodes[child].hi.y)}
    }
    tree.nodes[index].lo, tree.nodes[index].hi = lo, hi
    return index, true
}

@(private)
trace :: proc(tree: ^Bsp2($S, $N), ref: i32, p1, p2: Vec2, t1, t2: f32, crossed: Vec2) -> (hit: Hit, ok: bool) {
    if ref < 0 {
        if ref == LEAF_SOLID { return {t1, p1, crossed}, true }
        return
    }
    node: ^Node = &tree.nodes[ref]
    wall: Wall = tree.walls[node.first]
    n: Vec2 = WallNormal(wall)
    d1: f32 = n.x * (p1.x - wall.a.x) + n.y * (p1.y - wall.a.y)
    d2: f32 = n.x * (p2.x - wall.a.x) + n.y * (p2.y - wall.a.y)
    if d1 >= 0 && d2 >= 0 { return trace(tree, node.front, p1, p2, t1, t2, crossed) }
    if d1 < 0 && d2 < 0 { return trace(tree, node.back, p1, p2, t1, t2, crossed) }
    // the ray crosses the line: the near part first, then the far part from the crossing on, with the normal of the face it crossed (turned toward the ray)
    fraction: f32 = d1 / (d1 - d2)
    mid: Vec2 = p1 + (p2 - p1) * fraction
    tm: f32 = t1 + (t2 - t1) * fraction
    if d1 >= 0 {
        if h, got := trace(tree, node.front, p1, mid, t1, tm, crossed); got { return h, true }
        return trace(tree, node.back, mid, p2, tm, t2, n)
    }
    if h, got := trace(tree, node.back, p1, mid, t1, tm, crossed); got { return h, true }
    return trace(tree, node.front, mid, p2, tm, t2, -n)
}

@(private)
circleWalk :: proc(tree: ^Bsp2($S, $N), ref: i32, centre: Vec2, radius: f32) -> bool {
    if ref < 0 { return ref == LEAF_SOLID }
    node: ^Node = &tree.nodes[ref]
    d: f32 = planeDistance(tree, node, centre)
    if d > radius { return circleWalk(tree, node.front, centre, radius) }
    if d < -radius { return circleWalk(tree, node.back, centre, radius) }
    return circleWalk(tree, node.front, centre, radius) || circleWalk(tree, node.back, centre, radius)
}

@(private)
visitNode :: proc(tree: ^Bsp2($S, $N), ref: i32, viewpoint: Vec2, user: rawptr, visit: BspWallProc, back_to_front: bool) {
    if ref < 0 { return }
    node: ^Node = &tree.nodes[ref]
    in_front: bool = planeDistance(tree, node, viewpoint) >= 0
    near: i32 = node.front if in_front else node.back
    far: i32 = node.back if in_front else node.front
    if back_to_front { near, far = far, near }
    visitNode(tree, near, viewpoint, user, visit, back_to_front)
    for i in node.first ..< node.first + node.count { visit(user, tree.walls[i]) }
    visitNode(tree, far, viewpoint, user, visit, back_to_front)
}
