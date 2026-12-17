// Times the octree against a loop over all boxes: building, box queries, sphere queries, ray casts and nearest, for scenes of a few sizes. Every structure must report equal counts
// (a MISMATCH line is a bug). Run optimised, a debug build says nothing about speed: odin run tool/bench -o:speed
package main

import "core:fmt"
import "core:math/rand"
import "core:time"
import gm "../../../geometry3d"
import oc "../.."

BOXES_MAX :: 100_000
Tree :: oc.Octree(BOXES_MAX, 262_144)

boxes: [BOXES_MAX]gm.Box
tree: Tree

main :: proc() {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(1)
    sizes: []int = {1_000, 10_000, 100_000}
    for count in sizes {
        // the density stays the same: the world grows with the cube root of the count
        extent: f32 = 10 * cubeRoot(f32(count) / 1000)
        for &b in boxes[:count] {
            centre: gm.vec3 = {(rand.float32() - 0.5) * 2 * extent, (rand.float32() - 0.5) * 2 * extent, (rand.float32() - 0.5) * 2 * extent}
            b = gm.BoxFromCentre(centre, {rand.float32() * 0.4 + 0.05, rand.float32() * 0.4 + 0.05, rand.float32() * 0.4 + 0.05})
        }
        oc.OctreeInit(&tree, gm.BoxFromCentre({}, {extent, extent, extent}), 8)
        build: time.Tick = time.tick_now()
        for _ in 0 ..< 10 {
            oc.OctreeClear(&tree)
            for b, k in boxes[:count] { oc.OctreeInsert(&tree, b, k) }
        }
        build_ms: f64 = time.duration_milliseconds(time.tick_since(build)) / 10

        QUERIES :: 2000
        out: []oc.Item = make([]oc.Item, BOXES_MAX)
        queries: [QUERIES]gm.Box
        for &q in queries { q = gm.BoxFromCentre({(rand.float32() - 0.5) * 2 * extent, (rand.float32() - 0.5) * 2 * extent, (rand.float32() - 0.5) * 2 * extent}, {1.5, 1.5, 1.5}) }
        tree_total, loop_total: int
        started: time.Tick = time.tick_now()
        for q in queries { tree_total += oc.OctreeQueryBox(&tree, q, out[:]) }
        tree_ms: f64 = time.duration_milliseconds(time.tick_since(started))
        started = time.tick_now()
        for q in queries { for b in boxes[:count] { if gm.OverlapsBoxBox(q, b) { loop_total += 1 } } }
        loop_ms: f64 = time.duration_milliseconds(time.tick_since(started))
        if tree_total != loop_total { fmt.printfln("MISMATCH box queries: tree %d, loop %d", tree_total, loop_total) }

        rays: [QUERIES]gm.Ray
        for &ray in rays { ray = gm.RayMake({(rand.float32() - 0.5) * 2 * extent, (rand.float32() - 0.5) * 2 * extent, (rand.float32() - 0.5) * 2 * extent}, {rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5}) }
        started = time.tick_now()
        tree_hits: int
        for ray in rays { if _, _, ok := oc.OctreeRayFirst(&tree, ray); ok { tree_hits += 1 } }
        ray_tree_ms: f64 = time.duration_milliseconds(time.tick_since(started))
        started = time.tick_now()
        loop_hits: int
        for ray in rays {
            for b in boxes[:count] { if _, ok := gm.RaycastBox(ray, b); ok { loop_hits += 1; break } }
        }
        ray_loop_ms: f64 = time.duration_milliseconds(time.tick_since(started))
        if tree_hits != loop_hits { fmt.printfln("MISMATCH ray hits: tree %d, loop %d", tree_hits, loop_hits) }
        fmt.printfln("%7d boxes: build %6.2f ms | %d box queries: tree %7.2f ms, loop %8.2f ms | %d rays: tree %7.2f ms, loop (stops at any hit) %8.2f ms", count, build_ms, QUERIES, tree_ms, loop_ms, QUERIES, ray_tree_ms, ray_loop_ms)
    }
}

cubeRoot :: proc(v: f32) -> f32 {
    // the cube root by a few Newton steps: no import needed for a number printed once
    x: f32 = max(v, 1e-6)
    guess: f32 = x
    for _ in 0 ..< 30 { guess = (2 * guess + x / (guess * guess)) / 3 }
    return guess
}
