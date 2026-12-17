#+build !js
package octree

import "core:math"
import "core:math/rand"
import "core:slice"
import "core:testing"
import gm "../geometry3d"

// The library builds for the web, `core:testing` does not: the tests live here. Every query is compared with a brute force over the same boxes.

WORLD :: gm.Box{{-50, -50, -50}, {50, 50, 50}}

Tree :: Octree(2000, 4096)

randomBox :: proc(spread: f32, size: f32) -> gm.Box {
    centre: vec3 = {rand.float32() * 2 * spread - spread, rand.float32() * 2 * spread - spread, rand.float32() * 2 * spread - spread}
    half: vec3 = {rand.float32() * size + 0.05, rand.float32() * size + 0.05, rand.float32() * size + 0.05}
    return gm.BoxFromCentre(centre, half)
}

fill :: proc(tree: ^Tree, boxes: []gm.Box) {
    OctreeClear(tree)
    for box, i in boxes { assert(OctreeInsert(tree, box, i)) }
}

sorted :: proc(items: []Item) -> []Item {
    slice.sort(items)
    return items
}

@(test)
test_box_queries_match_brute_force :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(5)
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    boxes: [1500]gm.Box
    for &b in boxes { b = randomBox(60, 3) }          // some of them centre outside of the world
    boxes[0] = {{-80, -80, -80}, {80, 80, 80}}         // bigger than the world: stays in the root
    fill(tree, boxes[:])
    out: [1500]Item
    expected: [dynamic]Item
    defer delete(expected)
    for _ in 0 ..< 200 {
        query: gm.Box = randomBox(55, 12)
        clear(&expected)
        for b, i in boxes { if gm.OverlapsBoxBox(query, b) { append(&expected, i) } }
        found: int = OctreeQueryBox(tree, query, out[:])
        testing.expect(t, found == len(expected), "same number of boxes")
        testing.expect(t, slice.equal(sorted(out[:found]), sorted(expected[:])), "same boxes")
    }
}

@(test)
test_point_and_sphere_queries_match_brute_force :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(6)
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    boxes: [1200]gm.Box
    for &b in boxes { b = randomBox(50, 4) }
    fill(tree, boxes[:])
    out: [1200]Item
    expected: [dynamic]Item
    defer delete(expected)
    for _ in 0 ..< 200 {
        point: vec3 = {rand.float32() * 100 - 50, rand.float32() * 100 - 50, rand.float32() * 100 - 50}
        clear(&expected)
        for b, i in boxes { if gm.ContainsBoxPoint(b, point) { append(&expected, i) } }
        found: int = OctreeQueryPoint(tree, point, out[:])
        testing.expect(t, slice.equal(sorted(out[:found]), sorted(expected[:])), "point: same boxes")
        sphere: gm.Sphere = {point, rand.float32() * 9 + 0.5}
        clear(&expected)
        for b, i in boxes { if gm.OverlapsSphereBox(sphere, b) { append(&expected, i) } }
        found = OctreeQuerySphere(tree, sphere, out[:])
        testing.expect(t, slice.equal(sorted(out[:found]), sorted(expected[:])), "sphere: same boxes")
    }
}

@(test)
test_the_first_ray_hit_is_the_nearest_box :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(8)
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    boxes: [800]gm.Box
    for &b in boxes { b = randomBox(45, 3) }
    fill(tree, boxes[:])
    for _ in 0 ..< 300 {
        origin: vec3 = {rand.float32() * 120 - 60, rand.float32() * 120 - 60, rand.float32() * 120 - 60}
        ray: gm.Ray = gm.RayMake(origin, {rand.float32() * 100 - 50, rand.float32() * 100 - 50, rand.float32() * 100 - 50})
        best_t: f32 = math.F32_MAX
        best: Item = ITEM_NONE
        for b, i in boxes {
            if h, ok := gm.RaycastBox(ray, b); ok && h.t < best_t { best_t, best = h.t, i }
        }
        item, hit, ok := OctreeRayFirst(tree, ray)
        testing.expect(t, ok == (best != ITEM_NONE), "hit or miss agrees")
        if ok && best != ITEM_NONE { testing.expect(t, math.abs(hit.t - best_t) < 1e-4, "the same distance (ties may name another box)") }
        _ = item
        if ok {
            testing.expect(t, ok && gm.ContainsBoxPoint(gm.BoxGrow(boxes[item], 1e-3), hit.point), "the point is on the named box")
        }
        // a limited ray stops short
        if best != ITEM_NONE {
            _, _, limited := OctreeRayFirst(tree, ray, best_t * 0.5)
            testing.expect(t, best_t <= 0 || !limited, "a ray limited to half the distance stops short")
        }
    }
}

@(test)
test_nearest_matches_brute_force :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(9)
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    boxes: [900]gm.Box
    for &b in boxes { b = randomBox(50, 2) }
    fill(tree, boxes[:])
    for _ in 0 ..< 200 {
        point: vec3 = {rand.float32() * 120 - 60, rand.float32() * 120 - 60, rand.float32() * 120 - 60}
        all: [900]f32
        for b, i in boxes { all[i] = math.sqrt(gm.DistanceBoxPoint2(b, point)) }
        slice.sort(all[:])
        items: [5]Item
        distances: [5]f32
        found: int = OctreeNearest(tree, point, items[:], distances[:])
        testing.expect(t, found == 5, "five found")
        for i in 0 ..< found {
            testing.expect(t, math.abs(distances[i] - all[i]) < 1e-3, "the k-th distance matches")
            testing.expect(t, math.abs(math.sqrt(gm.DistanceBoxPoint2(boxes[items[i]], point)) - distances[i]) < 1e-3, "the item has that distance")
        }
        omitted: [1]Item
        omitted_distance: [1]f32
        OctreeNearest(tree, point, omitted[:], omitted_distance[:], items[0])
        testing.expect(t, omitted[0] != items[0], "omit")
        far: [1]Item
        far_distance: [1]f32
        testing.expect(t, OctreeNearest(tree, point, far[:], far_distance[:], ITEM_NONE, all[0] * 0.5 if all[0] > 0 else -1) == 0 || all[0] == 0, "max distance")
    }
}

@(test)
test_full_tree_fails_cleanly_and_runs_out_of_nodes_gracefully :: proc(t: ^testing.T) {
    small: Octree(4, 9)
    OctreeInit(&small, WORLD, 4)
    for i in 0 ..< 4 { testing.expect(t, OctreeInsert(&small, gm.BoxFromCentre({f32(i) * 10 - 20, 1, 1}, {0.5, 0.5, 0.5}), i), "room") }
    testing.expect(t, !OctreeInsert(&small, gm.BoxFromCentre({0, 0, 0}, {0.5, 0.5, 0.5}), 9), "elements full")
    testing.expect(t, OctreeLen(&small) == 4, "unchanged")
    out: [4]Item
    testing.expect(t, OctreeQueryBox(&small, WORLD, out[:]) == 4, "all four found with one group of nodes")
    testing.expect(t, OctreeUsage(&small) <= 9, "nodes in range")
    OctreeClear(&small)
    testing.expect(t, OctreeLen(&small) == 0 && OctreeUsage(&small) == 1, "clear")
    // a result buffer that is too small is filled, not overrun
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    for i in 0 ..< 100 { OctreeInsert(tree, gm.BoxFromCentre({0, 0, 0}, {1, 1, 1}), i) }
    few: [7]Item
    testing.expect(t, OctreeQueryBox(tree, WORLD, few[:]) == 7, "limited by out")
}

@(test)
test_small_boxes_go_deep_and_big_ones_stay_high :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD, 6)
    OctreeInsert(tree, gm.BoxFromCentre({10, 10, 10}, {0.2, 0.2, 0.2}), 0)
    OctreeInsert(tree, gm.BoxFromCentre({10, 10, 10}, {40, 40, 40}), 1)
    OctreeInsert(tree, gm.BoxFromCentre({0, 0, 0}, {80, 80, 80}), 2)
    Depths :: struct { deepest, root: int }
    depths: Depths
    OctreeVisit(tree, &depths, proc(user: rawptr, cell: gm.Box, depth: int, leaf: bool, count: int) {
        d: ^Depths = (^Depths)(user)
        if count > 0 { d.deepest = max(d.deepest, depth) }
        if depth == 0 { d.root = count }
    })
    testing.expect(t, depths.deepest >= 5, "the small box sits deep")
    testing.expect(t, depths.root == 2, "the box larger than half the world and the one larger than the world stay in the root")
}

@(test)
test_a_query_is_repeatable_it_writes_nothing :: proc(t: ^testing.T) {
    // queries never write: the answers of the same tree do not change
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(12)
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    boxes: [500]gm.Box
    for &b in boxes { b = randomBox(45, 3) }
    fill(tree, boxes[:])
    out: [500]Item
    first: int = OctreeQuerySphere(tree, {{0, 0, 0}, 30}, out[:])
    again: [500]Item
    second: int = OctreeQuerySphere(tree, {{0, 0, 0}, 30}, again[:])
    testing.expect(t, first == second && slice.equal(sorted(out[:first]), sorted(again[:second])), "repeatable")
}

@(test)
test_frustum_query_matches_brute_force :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(15)
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    boxes: [1500]gm.Box
    for &b in boxes { b = randomBox(60, 3) }
    boxes[0] = {{-80, -80, -80}, {80, 80, 80}}
    fill(tree, boxes[:])
    out: [1500]Item
    expected: [dynamic]Item
    defer delete(expected)
    for k in 0 ..< 60 {
        eye: vec3 = {rand.float32() * 60 - 30, rand.float32() * 60 - 30, rand.float32() * 60 - 30}
        toward: vec3 = {rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5}
        frustum: gm.Frustum = gm.FrustumFromCamera(eye, toward, {0, 1, 0.1}, 0.4 + rand.float32(), 0.6 + rand.float32(), 0.5, 20 + rand.float32() * 60)
        clear(&expected)
        for b, i in boxes { if gm.OverlapsFrustumBox(frustum, b) { append(&expected, i) } }
        found: int = OctreeQueryFrustum(tree, frustum, out[:])
        testing.expect(t, found == len(expected), "same number of boxes")
        testing.expect(t, slice.equal(sorted(out[:found]), sorted(expected[:])), "same boxes")
        _ = k
    }
}

@(test)
test_segment_and_capsule_queries_match_brute_force :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(61)
    tree: ^Tree = new(Tree)
    defer free(tree)
    OctreeInit(tree, WORLD)
    boxes: [1500]gm.Box
    for &b in boxes { b = randomBox(60, 3) }
    boxes[0] = {{-80, -80, -80}, {80, 80, 80}}
    fill(tree, boxes[:])
    out: [1500]Item
    expected: [dynamic]Item
    defer delete(expected)
    for _ in 0 ..< 200 {
        a: vec3 = randomBox(55, 0).min
        b: vec3 = a + randomBox(20, 0).min
        clear(&expected)
        for box, i in boxes { if gm.OverlapsLineBox({a, b}, box) { append(&expected, i) } }
        found: int = OctreeQuerySegment(tree, a, b, out[:])
        testing.expect(t, found == len(expected) && slice.equal(sorted(out[:found]), sorted(expected[:])), "segment")
        capsule: gm.Capsule = {a, b, rand.float32() * 3}
        clear(&expected)
        for box, i in boxes { if gm.OverlapsCapsuleBox(capsule, box) { append(&expected, i) } }
        found = OctreeQueryCapsule(tree, capsule, out[:])
        testing.expect(t, found == len(expected) && slice.equal(sorted(out[:found]), sorted(expected[:])), "capsule")
    }
}
