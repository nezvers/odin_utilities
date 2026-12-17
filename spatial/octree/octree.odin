// Immediate mode loose octree broad phase for 3D boxes, without allocations. The tree is rebuilt every frame: OctreeClear, OctreeInsert everything that moves or exists, then query.
// Like the quadtree next to it nothing is kept between frames (no remove, no move, no handle): the caller owns the objects, the tree holds a box and the caller's `Item` (usually an index into
// the caller's own array). All memory is fixed arrays, everything fails instead of growing.
//
// It is a LOOSE octree, which is not what the quadtree does: an element lives in exactly ONE node, the deepest one whose cell is at least as large as the element and that holds the
// element's centre. The node's boxes are twice as large as its cell (the "loose" box), so the element sticks out of its cell but never out of its loose box. That makes inserts cheap (one path, no
// duplicates, no links) and queries need no ownership test; the price is that a query looks at a node when it reaches the doubled box, a little more than the cell.
// Elements whose centre is outside of the bounds or that are larger than the bounds stay in the root and are tested by every query.
package octree

import "base:intrinsics"
import "core:math"
import gm "../geometry3d"

vec3 :: gm.vec3

// What the caller gets back from a query: any number that names the object, mostly an index into the caller's array
Item :: int
ITEM_NONE :: Item(-1)

OCTREE_MAX_DEPTH :: 12

@(private)
Element :: struct {
    box:  gm.Box,
    item: Item,
    next: i32,          // the next element of the same node, -1 for the last
}

// children: the first of the eight children (octant bits: 1 = +x, 2 = +y, 4 = +z), -1 for a leaf. first: the first element of this node, -1 for none.
@(private)
Node :: struct {
    children: i32,
    first:    i32,
    count:    i32,
}

// E = elements, N = nodes (the root and groups of eight). Put it in a global or in your own struct: it holds all of its memory.
// A node is only split while there is a group of eight free: when the nodes run out elements simply stay in the node where the descent stopped, so the tree gets slower, not wrong.
Octree :: struct($E: uint, $N: uint) {
    centre:        vec3,         // the root cell is a cube around this point
    half:          f32,
    max_depth:     i32,
    elements:      [E]Element,
    element_count: i32,
    nodes:         [N]Node,
    node_used:     i32,
}

// Set the area and empty the tree. The root cell is the cube around the box's centre that holds the whole box. `max_depth` is how often the space is divided at most
OctreeInit :: proc(tree: ^Octree($E, $N), bounds: gm.Box, max_depth: int = 6) {
    size: vec3 = gm.BoxHalfSize(bounds)
    assert(size.x > 0 && size.y > 0 && size.z > 0)
    assert(max_depth >= 0 && max_depth <= OCTREE_MAX_DEPTH)
    assert(E >= 1 && N >= 1)
    tree.centre = gm.BoxCentre(bounds)
    tree.half = max(size.x, size.y, size.z)
    tree.max_depth = i32(max_depth)
    OctreeClear(tree)
}

// Empty the tree: the first call of every frame. Costs nothing but resetting counters
OctreeClear :: proc(tree: ^Octree($E, $N)) {
    tree.element_count = 0
    tree.nodes[0] = {children = -1, first = -1}
    tree.node_used = 1
}

OctreeLen :: proc(tree: ^Octree($E, $N)) -> int {
    return int(tree.element_count)
}

// Nodes in use, to size N
OctreeUsage :: proc(tree: ^Octree($E, $N)) -> int {
    return int(tree.node_used)
}

// Put a box into the tree. Fails (nothing is changed) only when the elements are full
OctreeInsert :: proc(tree: ^Octree($E, $N), box: gm.Box, item: Item) -> bool {
    if tree.element_count >= i32(E) { return false }
    index: i32 = tree.element_count
    tree.element_count += 1
    reach: vec3 = gm.BoxHalfSize(box)
    size: f32 = max(reach.x, reach.y, reach.z)
    middle: vec3 = gm.BoxCentre(box)
    node: i32 = 0
    centre: vec3 = tree.centre
    half: f32 = tree.half
    away: vec3 = middle - centre
    // outside of the root cell, or too big for it: it stays in the root
    if size <= half && abs(away.x) <= half && abs(away.y) <= half && abs(away.z) <= half {
        depth: i32
        // the box fits a child's loose box while its size is at most the child's half size
        for depth < tree.max_depth && size <= half * 0.5 {
            if tree.nodes[node].children < 0 {
                group: i32 = groupTake(tree)
                if group < 0 { break }
                tree.nodes[node].children = group
            }
            octant: int = (1 if middle.x >= centre.x else 0) + (2 if middle.y >= centre.y else 0) + (4 if middle.z >= centre.z else 0)
            node = tree.nodes[node].children + i32(octant)
            centre = childCentre(centre, half, octant)
            half *= 0.5
            depth += 1
        }
    }
    tree.elements[index] = {box = box, item = item, next = tree.nodes[node].first}
    tree.nodes[node].first = index
    tree.nodes[node].count += 1
    return true
}

// Items of the elements whose box overlaps `box` (touching counts), each once, `omit` left out. Returns how many were written: results are limited by the size of `out`.
// No query writes into the tree, so any number of threads may query one tree that nobody changes.
OctreeQueryBox :: proc(tree: ^$T, box: gm.Box, out: []Item, omit: Item = ITEM_NONE) -> int {
    query: Query = {kind = .BOX, box = box, out = out, omit = omit}
    nodeQuery(tree, 0, tree.centre, tree.half, &query)
    return query.count
}

// Items of the elements whose box contains the point
OctreeQueryPoint :: proc(tree: ^$T, point: vec3, out: []Item, omit: Item = ITEM_NONE) -> int {
    query: Query = {kind = .POINT, box = {point, point}, out = out, omit = omit}
    nodeQuery(tree, 0, tree.centre, tree.half, &query)
    return query.count
}

// Items of the elements whose box overlaps the sphere (touching counts)
OctreeQuerySphere :: proc(tree: ^$T, sphere: gm.Sphere, out: []Item, omit: Item = ITEM_NONE) -> int {
    query: Query = {kind = .SPHERE, box = gm.SphereBounds(sphere), sphere = sphere, out = out, omit = omit}
    nodeQuery(tree, 0, tree.centre, tree.half, &query)
    return query.count
}

// Items of the elements whose box is inside or crosses the view volume (touching counts). Conservative at the corners of the volume: a box outside of it but in front of every plane may be
// reported (see geometry3d.OverlapsFrustumBox), which is what culling wants. The tree is pruned with the loose boxes of the nodes by the same test, so the result is exactly what a loop over
// all boxes with OverlapsFrustumBox gives.
OctreeQueryFrustum :: proc(tree: ^$T, frustum: gm.Frustum, out: []Item, omit: Item = ITEM_NONE) -> int {
    query: Query = {kind = .FRUSTUM, frustum = frustum, out = out, omit = omit}
    nodeQuery(tree, 0, tree.centre, tree.half, &query)
    return query.count
}

// Items of the elements whose box the segment `a` to `b` crosses or touches, in no particular order (the walk of OctreeRayFirst with every hit kept, not only the nearest): what a
// laser, a bullet path or a line of sight wants to test further. Same exact loop result, since a segment that meets a box meets the loose box of its node.
OctreeQuerySegment :: proc(tree: ^$T, a, b: vec3, out: []Item, omit: Item = ITEM_NONE) -> int {
    query: Query = {kind = .SEGMENT, line = {a, b}, out = out, omit = omit}
    nodeQuery(tree, 0, tree.centre, tree.half, &query)
    return query.count
}

// Items of the elements whose box is within the capsule's radius of its segment (touching counts): a fat ray, the broad phase of a swept sphere or of a character capsule
OctreeQueryCapsule :: proc(tree: ^$T, capsule: gm.Capsule, out: []Item, omit: Item = ITEM_NONE) -> int {
    query: Query = {kind = .CAPSULE, capsule = capsule, out = out, omit = omit}
    nodeQuery(tree, 0, tree.centre, tree.half, &query)
    return query.count
}

// The first element a ray hits within `max_distance`: its item and the hit (the distance, the point and the face normal, see geometry3d.RaycastBox). A ray that starts inside a box hits it at 0.
// Nodes are visited in the order the ray enters them and the walk stops at nodes behind the best hit. Reads the tree only, so it is thread safe.
OctreeRayFirst :: proc(tree: ^$T, ray: gm.Ray, max_distance: f32 = math.F32_MAX, omit: Item = ITEM_NONE) -> (item: Item, hit: gm.Hit, ok: bool) {
    best: Best = {limit = max_distance, item = ITEM_NONE, omit = omit}
    nodeRay(tree, 0, tree.centre, tree.half, ray, &best)
    if best.item == ITEM_NONE { return ITEM_NONE, {}, false }
    return best.item, best.hit, true
}

// The `k` (the shorter of `out` and `distances`) nearest elements to `point`, nearest first, with their distances (0 when the point is inside a box). `omit` is left out, elements farther than
// `max_distance` are not looked for. Returns how many were found. Reads the tree only, so it is thread safe.
OctreeNearest :: proc(tree: ^$T, point: vec3, out: []Item, distances: []f32, omit: Item = ITEM_NONE, max_distance: f32 = math.F32_MAX) -> int {
    k: int = min(len(out), len(distances))
    if k == 0 { return 0 }
    near: Near = {items = out[:k], squared = distances[:k], limit = max_distance * max_distance, omit = omit}
    nodeNearest(tree, 0, tree.centre, tree.half, point, &near)
    for i in 0 ..< near.count { near.squared[i] = math.sqrt(near.squared[i]) }
    return near.count
}

// Called for every node by OctreeVisit: its cell (the loose box is twice as large), how deep it is, how many elements it holds itself
OctreeNodeProc :: proc(user: rawptr, cell: gm.Box, depth: int, leaf: bool, count: int)

// Walk the nodes, branches before their children. For drawing the tree or counting
OctreeVisit :: proc(tree: ^$T, user: rawptr, visit: OctreeNodeProc) {
    nodeVisit(tree, 0, tree.centre, tree.half, 0, user, visit)
}

// ------------------------------------------------------------------------------------------------------------------------

@(private)
QueryKind :: enum {BOX, POINT, SPHERE, FRUSTUM, SEGMENT, CAPSULE}

@(private)
Query :: struct {
    kind:   QueryKind,
    box:    gm.Box,           // the box, the point as a box, the sphere's bounds
    sphere: gm.Sphere,
    frustum: gm.Frustum,
    line:   gm.Line,
    capsule: gm.Capsule,
    out:    []Item,
    omit:   Item,
    count:  int,
}

@(private)
Best :: struct {
    limit: f32,
    item:  Item,
    omit:  Item,
    hit:   gm.Hit,
}

@(private)
Near :: struct {
    items:   []Item,
    squared: []f32,
    count:   int,
    limit:   f32,
    omit:    Item,
}

// The walks serve the immediate tree and the retained one (octree_retained.odin): the element and the node come through these, the retained ones carry more fields around the same base
@(private)
elementOf :: #force_inline proc(tree: ^$T, index: i32) -> ^Element {
    when intrinsics.type_has_field(T, "elements") {
        return &tree.elements[index]
    } else {
        return &tree.pool.items[index].base
    }
}

@(private)
nodeOf :: #force_inline proc(tree: ^$T, index: i32) -> ^Node {
    when intrinsics.type_has_field(T, "pool") {
        return &tree.nodes[index].base
    } else {
        return &tree.nodes[index]
    }
}

// Nothing to find in this node or below it. The immediate tree knows only its own elements and whether it has children; the retained one counts the whole subtree
@(private)
nodeIdle :: #force_inline proc(tree: ^$T, index: i32) -> bool {
    when intrinsics.type_has_field(T, "pool") {
        return tree.nodes[index].total == 0
    } else {
        return tree.nodes[index].count == 0 && tree.nodes[index].children < 0
    }
}

@(private)
childCentre :: proc(centre: vec3, half: f32, octant: int) -> vec3 {
    quarter: f32 = half * 0.5
    return {
        centre.x + (quarter if octant & 1 != 0 else -quarter),
        centre.y + (quarter if octant & 2 != 0 else -quarter),
        centre.z + (quarter if octant & 4 != 0 else -quarter),
    }
}

// The loose box of a child: twice its cell, which is the half size of its parent around its centre
@(private)
looseBox :: proc(child_centre: vec3, parent_half: f32) -> gm.Box {
    return {child_centre - parent_half, child_centre + parent_half}
}

// A group of eight empty leaves, -1 when the nodes are used up
@(private)
groupTake :: proc(tree: ^Octree($E, $N)) -> i32 {
    if tree.node_used + 8 > i32(N) { return -1 }
    group: i32 = tree.node_used
    tree.node_used += 8
    for i: i32 = 0; i < 8; i += 1 { tree.nodes[group + i] = {children = -1, first = -1} }
    return group
}

@(private)
queryHits :: proc(query: ^Query, box: gm.Box) -> bool {
    switch query.kind {
    case .BOX: return gm.OverlapsBoxBox(query.box, box)
    case .POINT: return gm.ContainsBoxPoint(box, query.box.min)
    case .SPHERE: return gm.OverlapsSphereBox(query.sphere, box)
    case .FRUSTUM: return gm.OverlapsFrustumBox(query.frustum, box)
    case .SEGMENT: return gm.OverlapsLineBox(query.line, box)
    case .CAPSULE: return gm.OverlapsCapsuleBox(query.capsule, box)
    }
    return false
}

@(private)
nodeQuery :: proc(tree: ^$T, node: i32, centre: vec3, half: f32, query: ^Query) {
    for element := nodeOf(tree, node).first; element != -1; element = elementOf(tree, element).next {
        e: ^Element = elementOf(tree, element)
        if e.item == query.omit || !queryHits(query, e.box) { continue }
        if query.count < len(query.out) {
            query.out[query.count] = e.item
            query.count += 1
        }
    }
    children: i32 = nodeOf(tree, node).children
    if children < 0 { return }
    for octant in 0 ..< 8 {
        child: vec3 = childCentre(centre, half, octant)
        if nodeIdle(tree, children + i32(octant)) { continue }
        if !queryHits(query, looseBox(child, half)) { continue }
        nodeQuery(tree, children + i32(octant), child, half * 0.5, query)
    }
}

@(private)
nodeRay :: proc(tree: ^$T, node: i32, centre: vec3, half: f32, ray: gm.Ray, best: ^Best) {
    for element := nodeOf(tree, node).first; element != -1; element = elementOf(tree, element).next {
        e: ^Element = elementOf(tree, element)
        if e.item == best.omit { continue }
        if h, ok := gm.RaycastBox(ray, e.box, best.limit); ok && (best.item == ITEM_NONE || h.t < best.hit.t) {
            best.item, best.hit, best.limit = e.item, h, h.t
        }
    }
    children: i32 = nodeOf(tree, node).children
    if children < 0 { return }
    enters: [8]f32
    order: [8]int
    count: int
    for octant in 0 ..< 8 {
        if nodeIdle(tree, children + i32(octant)) { continue }
        h, ok := gm.RaycastBox(ray, looseBox(childCentre(centre, half, octant), half), best.limit)
        if !ok { continue }
        // insertion sort by the distance where the ray enters the box
        at: int = count
        for at > 0 && enters[order[at - 1]] > h.t {
            order[at] = order[at - 1]
            at -= 1
        }
        order[at] = octant
        enters[octant] = h.t
        count += 1
    }
    for i in 0 ..< count {
        octant: int = order[i]
        // the boxes come in the order along the ray: the first one that starts after the best hit ends the walk
        if best.item != ITEM_NONE && enters[octant] > best.limit { break }
        nodeRay(tree, children + i32(octant), childCentre(centre, half, octant), half * 0.5, ray, best)
    }
}

@(private)
nearWants :: proc(near: ^Near, squared: f32) -> bool {
    if squared > near.limit { return false }
    return near.count < len(near.items) || squared < near.squared[near.count - 1]
}

@(private)
nearAdd :: proc(near: ^Near, item: Item, squared: f32) {
    at: int = near.count if near.count < len(near.items) else near.count - 1
    for at > 0 && near.squared[at - 1] > squared {
        near.items[at], near.squared[at] = near.items[at - 1], near.squared[at - 1]
        at -= 1
    }
    near.items[at], near.squared[at] = item, squared
    if near.count < len(near.items) { near.count += 1 }
}

@(private)
nodeNearest :: proc(tree: ^$T, node: i32, centre: vec3, half: f32, point: vec3, near: ^Near) {
    for element := nodeOf(tree, node).first; element != -1; element = elementOf(tree, element).next {
        e: ^Element = elementOf(tree, element)
        squared: f32 = gm.DistanceBoxPoint2(e.box, point)
        if e.item != near.omit && nearWants(near, squared) { nearAdd(near, e.item, squared) }
    }
    children: i32 = nodeOf(tree, node).children
    if children < 0 { return }
    squared: [8]f32
    order: [8]int
    count: int
    for octant in 0 ..< 8 {
        if nodeIdle(tree, children + i32(octant)) { continue }
        // every element of the child lies inside its loose box: the distance to that box is a lower bound
        d: f32 = gm.DistanceBoxPoint2(looseBox(childCentre(centre, half, octant), half), point)
        at: int = count
        for at > 0 && squared[order[at - 1]] > d {
            order[at] = order[at - 1]
            at -= 1
        }
        order[at] = octant
        squared[octant] = d
        count += 1
    }
    for i in 0 ..< count {
        octant: int = order[i]
        if !nearWants(near, squared[octant]) { continue }
        nodeNearest(tree, children + i32(octant), childCentre(centre, half, octant), half * 0.5, point, near)
    }
}

@(private)
nodeVisit :: proc(tree: ^$T, node: i32, centre: vec3, half: f32, depth: int, user: rawptr, visit: OctreeNodeProc) {
    cell: gm.Box = {centre - half, centre + half}
    children: i32 = nodeOf(tree, node).children
    visit(user, cell, depth, children < 0, int(nodeOf(tree, node).count))
    if children < 0 { return }
    for octant in 0 ..< 8 {
        nodeVisit(tree, children + i32(octant), childCentre(centre, half, octant), half * 0.5, depth + 1, user, visit)
    }
}
