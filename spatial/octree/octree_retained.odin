// The retained loose octree: boxes stay in the tree between frames and are added, moved and removed one by one, each with a stable Handle (core:container/handle_map). The same tree shape as
// the immediate Octree (see octree.odin) and the same queries (OctreeQueryBox, OctreeQueryFrustum, OctreeRayFirst, OctreeNearest ... take either tree).
// Use it when most boxes stand still and a few move; when everything moves every frame the immediate tree rebuilt each frame is cheaper (octree/tool/bench).
//
// Each node counts the elements of its whole subtree, so a branch that was emptied by removes and moves costs a query one comparison. Nodes are never merged back: a tree that has seen a lot of
// churn keeps its shape until OctreeRetainedClear. Memory is fixed arrays, adding fails instead of growing.
package octree

import hm "core:container/handle_map"
import gm "../geometry3d"

Handle :: hm.Handle64
HandleNone :: Handle{}

@(private)
RetainedElement :: struct {
    using base: Element,
    prev:       i32,        // the element before this one in the node's list, -1 for the first
    node:       i32,        // the node that holds it
    handle:     Handle,     // required by the handle map
}

@(private)
RetainedNode :: struct {
    using base: Node,
    parent:     i32,        // -1 for the root
    total:      i32,        // elements in this node and below it
}

// E = elements (the usable capacity is E - 1: the handle map keeps slot 0 as its sentinel), N = nodes (the root and groups of eight).
OctreeRetained :: struct($E: uint, $N: uint) {
    centre:    vec3,
    half:      f32,
    max_depth: i32,
    pool:      hm.Static_Handle_Map(E, RetainedElement, Handle),
    nodes:     [N]RetainedNode,
    node_used: i32,          // the nodes ever taken: the end of the used part of `nodes`
    free_head: i32,          // the first of the groups of eight that OctreeRetainedCompact gave back (linked through `parent`), -1 for none
    free_count: i32,         // how many groups wait in that list
}

// Set the area and remove everything (all handles become invalid)
OctreeRetainedInit :: proc(tree: ^OctreeRetained($E, $N), bounds: gm.Box, max_depth: int = 6) {
    size: vec3 = gm.BoxHalfSize(bounds)
    assert(size.x > 0 && size.y > 0 && size.z > 0)
    assert(max_depth >= 0 && max_depth <= OCTREE_MAX_DEPTH)
    tree.centre = gm.BoxCentre(bounds)
    tree.half = max(size.x, size.y, size.z)
    tree.max_depth = i32(max_depth)
    OctreeRetainedClear(tree)
}

// Remove everything, the nodes are given back too (the tree is one root again)
OctreeRetainedClear :: proc(tree: ^OctreeRetained($E, $N)) {
    hm.clear(&tree.pool)
    tree.nodes[0] = {base = {children = -1, first = -1}, parent = -1}
    tree.node_used = 1
    tree.free_head = -1
    tree.free_count = 0
}

OctreeRetainedLen :: proc(tree: ^OctreeRetained($E, $N)) -> int {
    return int(hm.len(tree.pool))
}

// Nodes in use, to size N (the groups given back by OctreeRetainedCompact are not counted)
OctreeRetainedUsage :: proc(tree: ^OctreeRetained($E, $N)) -> int {
    return int(tree.node_used - 8 * tree.free_count)
}

// Give back the nodes that hold nothing: a group of eight children whose subtree has no element is released and its parent is a leaf again, so a tree that has seen churn (a crowd that
// left an area) gets its nodes back for other areas. Released groups are reused by the next split before new ones are taken. Returns how many nodes were given back. It walks only the
// part of the tree that has elements, so it can run now and then (once a second, or when OctreeRetainedUsage nears N); it never moves an element and handles stay valid.
OctreeRetainedCompact :: proc(tree: ^OctreeRetained($E, $N)) -> int {
    return int(retainedCompact(tree, 0)) * 8
}

// Put a box into the tree. Fails (nothing is changed) only when the elements are full
OctreeRetainedAdd :: proc(tree: ^OctreeRetained($E, $N), box: gm.Box, item: Item) -> (handle: Handle, ok: bool) {
    handle = hm.add(&tree.pool, RetainedElement{base = {box = box, item = item, next = -1}, prev = -1}) or_return
    retainedLink(tree, i32(handle.idx), box)
    return handle, true
}

// Returns false when the handle is not valid
OctreeRetainedRemove :: proc(tree: ^OctreeRetained($E, $N), handle: Handle) -> bool {
    e: ^RetainedElement = hm.get(&tree.pool, handle) or_return
    retainedUnlink(tree, i32(handle.idx))
    _ = e
    return hm.remove(&tree.pool, handle)
}

// The box and the item of a handle
OctreeRetainedGet :: proc(tree: ^OctreeRetained($E, $N), handle: Handle) -> (box: gm.Box, item: Item, ok: bool) {
    e: ^RetainedElement = hm.get(&tree.pool, handle) or_return
    return e.box, e.item, true
}

// Change the box of an element. It never fails: when the new box belongs to the same node only the box is written (the common case of a small step), else the element is unlinked and linked
// again where it now belongs. Returns false when the handle is not valid.
OctreeRetainedMove :: proc(tree: ^OctreeRetained($E, $N), handle: Handle, box: gm.Box) -> bool {
    e: ^RetainedElement = hm.get(&tree.pool, handle) or_return
    node, deeper := retainedDescend(tree, box, false)
    if node == e.node && !deeper {
        e.box = box
        return true
    }
    index: i32 = i32(handle.idx)
    retainedUnlink(tree, index)
    retainedLink(tree, index, box)
    return true
}

// ------------------------------------------------------------------------------------------------------------------------

// The node a box belongs to (the same walk as OctreeInsert). With `create` false nothing is made: `deeper` says that the walk would have gone on into children that do not exist yet
@(private)
retainedDescend :: proc(tree: ^OctreeRetained($E, $N), box: gm.Box, create: bool) -> (node: i32, deeper: bool) {
    reach: vec3 = gm.BoxHalfSize(box)
    size: f32 = max(reach.x, reach.y, reach.z)
    middle: vec3 = gm.BoxCentre(box)
    centre: vec3 = tree.centre
    half: f32 = tree.half
    away: vec3 = middle - centre
    // outside of the root cell, or too big for it: it stays in the root
    if !(size <= half && abs(away.x) <= half && abs(away.y) <= half && abs(away.z) <= half) { return 0, false }
    depth: i32
    for depth < tree.max_depth && size <= half * 0.5 {
        if tree.nodes[node].children < 0 {
            if !create { return node, true }
            group: i32 = retainedGroupTake(tree, node)
            if group < 0 { break }
            tree.nodes[node].children = group
        }
        octant: int = (1 if middle.x >= centre.x else 0) + (2 if middle.y >= centre.y else 0) + (4 if middle.z >= centre.z else 0)
        node = tree.nodes[node].children + i32(octant)
        centre = childCentre(centre, half, octant)
        half *= 0.5
        depth += 1
    }
    return node, false
}

// A group of eight empty leaves under `parent`, -1 when the nodes are used up
@(private)
retainedGroupTake :: proc(tree: ^OctreeRetained($E, $N), parent: i32) -> i32 {
    group: i32
    if tree.free_head >= 0 {
        group = tree.free_head
        tree.free_head = tree.nodes[group].parent
        tree.free_count -= 1
    } else {
        if tree.node_used + 8 > i32(N) { return -1 }
        group = tree.node_used
        tree.node_used += 8
    }
    for i: i32 = 0; i < 8; i += 1 { tree.nodes[group + i] = {base = {children = -1, first = -1}, parent = parent} }
    return group
}

@(private)
retainedLink :: proc(tree: ^OctreeRetained($E, $N), index: i32, box: gm.Box) {
    node, _ := retainedDescend(tree, box, true)
    e: ^RetainedElement = &tree.pool.items[index]
    e.box = box
    e.node = node
    e.prev = -1
    e.next = tree.nodes[node].first
    if e.next != -1 { tree.pool.items[e.next].prev = index }
    tree.nodes[node].first = index
    tree.nodes[node].count += 1
    for n := node; n != -1; n = tree.nodes[n].parent { tree.nodes[n].total += 1 }
}

@(private)
retainedUnlink :: proc(tree: ^OctreeRetained($E, $N), index: i32) {
    e: ^RetainedElement = &tree.pool.items[index]
    if e.prev != -1 { tree.pool.items[e.prev].next = e.next } else { tree.nodes[e.node].first = e.next }
    if e.next != -1 { tree.pool.items[e.next].prev = e.prev }
    tree.nodes[e.node].count -= 1
    for n := e.node; n != -1; n = tree.nodes[n].parent { tree.nodes[n].total -= 1 }
}

// Post order: the children are cleaned first, then a group whose eight nodes are all empty leaves goes back. A node with nothing below it (total 0) gives back its whole subtree at once.
// Returns the groups released.
@(private)
retainedCompact :: proc(tree: ^OctreeRetained($E, $N), node: i32) -> i32 {
    children: i32 = tree.nodes[node].children
    if children < 0 { return 0 }
    if tree.nodes[node].total == 0 { return retainedRelease(tree, node) }
    released: i32
    empty: bool = true
    for i: i32 = 0; i < 8; i += 1 {
        released += retainedCompact(tree, children + i)
        child: ^RetainedNode = &tree.nodes[children + i]
        if child.children >= 0 || child.total != 0 { empty = false }
    }
    if empty { released += retainedRelease(tree, node) }
    return released
}

// Free the group under `node` and every group below it (all of them are empty)
@(private)
retainedRelease :: proc(tree: ^OctreeRetained($E, $N), node: i32) -> i32 {
    group: i32 = tree.nodes[node].children
    released: i32 = 1
    for i: i32 = 0; i < 8; i += 1 {
        if tree.nodes[group + i].children >= 0 { released += retainedRelease(tree, group + i) }
    }
    tree.nodes[node].children = -1
    tree.nodes[group].parent = tree.free_head
    tree.free_head = group
    tree.free_count += 1
    return released
}
