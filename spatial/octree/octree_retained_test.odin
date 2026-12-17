#+build !js
package octree

import "core:math"
import "core:math/rand"
import "core:slice"
import "core:testing"
import gm "../geometry3d"

// The retained tree is checked against a plain array of boxes that is changed the same way. Helpers (WORLD, randomBox, sorted) are in octree_test.odin.

Retained :: OctreeRetained(2001, 4096)

Mirror :: struct {
    boxes:   [2000]gm.Box,
    handles: [2000]Handle,
    alive:   [2000]bool,
}

@(test)
test_add_get_remove_and_stale_handles :: proc(t: ^testing.T) {
    tree: ^Retained = new(Retained)
    defer free(tree)
    OctreeRetainedInit(tree, WORLD)
    box: gm.Box = {{1, 1, 1}, {2, 2, 2}}
    h, ok := OctreeRetainedAdd(tree, box, 7)
    testing.expect(t, ok && OctreeRetainedLen(tree) == 1, "added")
    got, item, found := OctreeRetainedGet(tree, h)
    testing.expect(t, found && got == box && item == 7, "get")
    out: [4]Item
    testing.expect(t, OctreeQueryBox(tree, {{0, 0, 0}, {3, 3, 3}}, out[:]) == 1 && out[0] == 7, "found by a query")
    testing.expect(t, OctreeRetainedRemove(tree, h) && OctreeRetainedLen(tree) == 0, "removed")
    testing.expect(t, !OctreeRetainedRemove(tree, h) && !OctreeRetainedMove(tree, h, box), "a stale handle is refused")
    testing.expect(t, OctreeQueryBox(tree, {{0, 0, 0}, {3, 3, 3}}, out[:]) == 0, "gone from queries")
    h2, _ := OctreeRetainedAdd(tree, box, 8)
    testing.expect(t, h2 != h, "the slot is reused with a new generation")
}

@(test)
test_a_full_tree_refuses :: proc(t: ^testing.T) {
    small: ^OctreeRetained(5, 64) = new(OctreeRetained(5, 64))
    defer free(small)
    OctreeRetainedInit(small, WORLD)
    count: int
    for i in 0 ..< 10 {
        if _, ok := OctreeRetainedAdd(small, {{0, 0, 0}, {1, 1, 1}}, i); ok { count += 1 }
    }
    testing.expect(t, count == 4 && OctreeRetainedLen(small) == 4, "capacity is one less than the slots")
}

// Random adds, moves (small steps and jumps) and removes; after each round every query kind equals the brute force over the mirror
@(test)
test_queries_match_brute_force_after_churn :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(33)
    tree: ^Retained = new(Retained)
    defer free(tree)
    mirror: ^Mirror = new(Mirror)
    defer free(mirror)
    OctreeRetainedInit(tree, WORLD)
    for round in 0 ..< 12 {
        for _ in 0 ..< 700 {
            i: int = rand.int_max(2000)
            switch rand.int_max(5) {
            case 0, 1:
                if !mirror.alive[i] {
                    mirror.boxes[i] = randomBox(60, 3)
                    h, ok := OctreeRetainedAdd(tree, mirror.boxes[i], i)
                    testing.expect(t, ok, "added")
                    mirror.handles[i], mirror.alive[i] = h, ok
                }
            case 2:
                if mirror.alive[i] {
                    testing.expect(t, OctreeRetainedRemove(tree, mirror.handles[i]), "removed")
                    mirror.alive[i] = false
                }
            case 3:
                // a small step
                if mirror.alive[i] {
                    step: vec3 = {rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5}
                    mirror.boxes[i] = {mirror.boxes[i].min + step, mirror.boxes[i].max + step}
                    testing.expect(t, OctreeRetainedMove(tree, mirror.handles[i], mirror.boxes[i]), "moved")
                }
            case 4:
                // a jump, sometimes to another size
                if mirror.alive[i] {
                    mirror.boxes[i] = randomBox(60, 3)
                    testing.expect(t, OctreeRetainedMove(tree, mirror.handles[i], mirror.boxes[i]), "jumped")
                }
            }
        }
        // the tree's counts agree with the mirror
        alive: int
        for a in mirror.alive { if a { alive += 1 } }
        testing.expect(t, OctreeRetainedLen(tree) == alive, "same count")
        out: [2000]Item
        expected: [dynamic]Item
        defer delete(expected)
        for _ in 0 ..< 30 {
            query: gm.Box = randomBox(55, 12)
            clear(&expected)
            for b, i in mirror.boxes { if mirror.alive[i] && gm.OverlapsBoxBox(query, b) { append(&expected, i) } }
            found: int = OctreeQueryBox(tree, query, out[:])
            testing.expect(t, found == len(expected) && slice.equal(sorted(out[:found]), sorted(expected[:])), "box query")
            sphere: gm.Sphere = {query.min, 8}
            clear(&expected)
            for b, i in mirror.boxes { if mirror.alive[i] && gm.OverlapsSphereBox(sphere, b) { append(&expected, i) } }
            found = OctreeQuerySphere(tree, sphere, out[:])
            testing.expect(t, found == len(expected) && slice.equal(sorted(out[:found]), sorted(expected[:])), "sphere query")
            frustum: gm.Frustum = gm.FrustumFromCamera(query.min, {1, 0.3, -0.5}, {0, 1, 0}, 1.0, 1.5, 0.5, 70)
            clear(&expected)
            for b, i in mirror.boxes { if mirror.alive[i] && gm.OverlapsFrustumBox(frustum, b) { append(&expected, i) } }
            found = OctreeQueryFrustum(tree, frustum, out[:])
            testing.expect(t, found == len(expected) && slice.equal(sorted(out[:found]), sorted(expected[:])), "frustum query")
            // the nearest box and the first ray hit
            near_items: [1]Item
            near_d: [1]f32
            best: f32 = math.F32_MAX
            for b, i in mirror.boxes { if mirror.alive[i] { best = min(best, gm.DistanceBoxPoint2(b, query.min)) } }
            if OctreeNearest(tree, query.min, near_items[:], near_d[:]) == 1 {
                testing.expect(t, math.abs(near_d[0] - math.sqrt(best)) < 1e-3, "nearest distance")
            }
            ray: gm.Ray = gm.RayMake(query.min, query.max)
            best_t: f32 = math.F32_MAX
            for b, i in mirror.boxes { if mirror.alive[i] { if h, ok := gm.RaycastBox(ray, b); ok { best_t = min(best_t, h.t) } } }
            _, hit, ok := OctreeRayFirst(tree, ray)
            testing.expect(t, ok == (best_t < math.F32_MAX) && (!ok || math.abs(hit.t - best_t) < 1e-3), "first ray hit")
        }
        _ = round
    }
}

@(test)
test_emptied_subtrees_are_skipped_and_clear_resets :: proc(t: ^testing.T) {
    tree: ^Retained = new(Retained)
    defer free(tree)
    OctreeRetainedInit(tree, WORLD)
    handles: [100]Handle
    for &h, i in handles { h, _ = OctreeRetainedAdd(tree, gm.BoxFromCentre({f32(i) - 50, 3, -4}, {0.2, 0.2, 0.2}), i) }
    used: int = OctreeRetainedUsage(tree)
    testing.expect(t, used > 1, "the tree split")
    for h in handles { OctreeRetainedRemove(tree, h) }
    testing.expect(t, OctreeRetainedLen(tree) == 0 && tree.nodes[0].total == 0, "empty again")
    out: [8]Item
    testing.expect(t, OctreeQueryBox(tree, WORLD, out[:]) == 0, "nothing found")
    testing.expect(t, OctreeRetainedUsage(tree) == used, "nodes are not merged back")
    OctreeRetainedClear(tree)
    testing.expect(t, OctreeRetainedUsage(tree) == 1, "clear gives the nodes back")
}

@(test)
test_a_small_step_in_the_same_node_keeps_the_node :: proc(t: ^testing.T) {
    tree: ^Retained = new(Retained)
    defer free(tree)
    OctreeRetainedInit(tree, WORLD)
    h, _ := OctreeRetainedAdd(tree, gm.BoxFromCentre({10, 10, 10}, {0.3, 0.3, 0.3}), 1)
    node: i32 = tree.pool.items[h.idx].node
    OctreeRetainedMove(tree, h, gm.BoxFromCentre({10.05, 10, 10}, {0.3, 0.3, 0.3}))
    testing.expect(t, tree.pool.items[h.idx].node == node, "same node")
    OctreeRetainedMove(tree, h, gm.BoxFromCentre({-40, -40, -40}, {0.3, 0.3, 0.3}))
    testing.expect(t, tree.pool.items[h.idx].node != node, "another node after a jump")
    out: [4]Item
    testing.expect(t, OctreeQueryPoint(tree, {-40, -40, -40}, out[:]) == 1, "found at the new place")
    testing.expect(t, OctreeQueryPoint(tree, {10, 10, 10}, out[:]) == 0, "not at the old one")
}

@(test)
test_compaction_gives_back_empty_nodes_and_keeps_every_answer :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(71)
    tree: ^Retained = new(Retained)
    defer free(tree)
    OctreeRetainedInit(tree, WORLD)
    handles: [1500]Handle
    boxes: [1500]gm.Box
    for i in 0 ..< len(handles) {
        boxes[i] = randomBox(45, 1)
        h, ok := OctreeRetainedAdd(tree, boxes[i], i)
        testing.expect(t, ok, "added")
        handles[i] = h
    }
    grown: int = OctreeRetainedUsage(tree)
    testing.expect(t, grown > 100, "the tree grew")
    // most boxes leave: what is left sits in a few places
    for i in 0 ..< 1400 { testing.expect(t, OctreeRetainedRemove(tree, handles[i]), "removed") }
    testing.expect(t, OctreeRetainedUsage(tree) == grown, "removing does not give nodes back")
    given: int = OctreeRetainedCompact(tree)
    testing.expect(t, given > 0 && OctreeRetainedUsage(tree) == grown - given && given % 8 == 0, "nodes came back")
    testing.expect(t, OctreeRetainedUsage(tree) < grown / 2, "most of the tree went")
    out: [1500]Item
    expected: [dynamic]Item
    defer delete(expected)
    for _ in 0 ..< 100 {
        q: gm.Box = randomBox(50, 15)
        clear(&expected)
        for i in 1400 ..< 1500 { if gm.OverlapsBoxBox(q, boxes[i]) { append(&expected, i) } }
        found: int = OctreeQueryBox(tree, q, out[:])
        testing.expect(t, found == len(expected) && slice.equal(sorted(out[:found]), sorted(expected[:])), "queries after compaction")
    }
    // the handles of what stayed still work, and refilling reuses the given back groups: the nodes ever taken do not grow past the first peak
    for i in 1400 ..< 1500 { _, _, ok := OctreeRetainedGet(tree, handles[i]); testing.expect(t, ok, "handle valid") }
    for i in 0 ..< 1400 {
        boxes[i] = randomBox(45, 1)
        h, ok := OctreeRetainedAdd(tree, boxes[i], i)
        testing.expect(t, ok, "added again")
        handles[i] = h
    }
    testing.expect(t, int(tree.node_used) <= int(grown) + 64, "given back groups are reused")
    for _ in 0 ..< 100 {
        q: gm.Box = randomBox(50, 15)
        clear(&expected)
        for b, i in boxes { if gm.OverlapsBoxBox(q, b) { append(&expected, i) } }
        found: int = OctreeQueryBox(tree, q, out[:])
        testing.expect(t, found == len(expected), "queries after refilling")
    }
    // everything gone: one root again
    for i in 0 ..< 1500 { OctreeRetainedRemove(tree, handles[i]) }
    OctreeRetainedCompact(tree)
    testing.expect(t, OctreeRetainedUsage(tree) == 1, "an empty tree is the root only")
}
