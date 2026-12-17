// Times the octree against a loop over all boxes: building, box queries, sphere queries, ray casts and nearest, for scenes of a few sizes. Every structure must report equal counts
// (a MISMATCH line is a bug). Run optimised, a debug build says nothing about speed: odin run tool/bench -o:speed
package main

import "core:fmt"
import "core:math/rand"
import "core:time"
import gm "../../../geometry3d"
import oc "../.."
import gc "../../../grid_collision3d"

BOXES_MAX :: 100_000
Tree :: oc.Octree(BOXES_MAX, 262_144)

// The same scenes in a uniform grid of cells 3 wide (the width of the query boxes): 32 cells a side cover the biggest scene
Grid :: gc.GridMap(32, 32, 32, 16, BOXES_MAX + 1)

Retained :: oc.OctreeRetained(BOXES_MAX + 1, 262_144)

boxes: [BOXES_MAX]gm.Box
tree: Tree
retained: ^Retained
handles: [BOXES_MAX]oc.Handle
grid: ^Grid

main :: proc() {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(1)
    grid = new(Grid)
    retained = new(Retained)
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
        retainedTimes(count, extent, build_ms)
        gridTimes(count, extent, queries[:], rays[:], tree_total, tree_hits)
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

// The grid on the same scene and the same queries; its counts must equal the octree's (colliders refused by a full cell are said)
gridTimes :: proc(count: int, extent: f32, queries: []gm.Box, rays: []gm.Ray, expect_boxes, expect_hits: int) {
    gc.GridMapInit(grid, {-extent, -extent, -extent}, {3, 3, 3})
    refused: int
    started: time.Tick = time.tick_now()
    for b in boxes[:count] {
        if _, ok := gc.GridMapAdd(grid, b); !ok { refused += 1 }
    }
    build_ms: f64 = time.duration_milliseconds(time.tick_since(started))
    out: []gc.Handle = make([]gc.Handle, BOXES_MAX)
    defer delete(out)
    total: int
    started = time.tick_now()
    for q in queries { total += gc.GridMapQuery(grid, q, out) }
    query_ms: f64 = time.duration_milliseconds(time.tick_since(started))
    hits: int
    started = time.tick_now()
    for ray in rays { if _, _, ok := gc.GridMapRaycast(grid, ray); ok { hits += 1 } }
    ray_ms: f64 = time.duration_milliseconds(time.tick_since(started))
    note: string = "" if refused == 0 else " (some refused, counts differ)"
    if refused == 0 && total != expect_boxes { fmt.printfln("MISMATCH grid box queries: grid %d, octree %d", total, expect_boxes) }
    if refused == 0 && hits != expect_hits { fmt.printfln("MISMATCH grid ray hits: grid %d, octree %d", hits, expect_hits) }
    fmt.printfln("%7d boxes: grid: build %6.2f ms | box queries %7.2f ms | rays (nearest) %7.2f ms | refused %d%s", count, build_ms, query_ms, ray_ms, refused, note)
}

// The retained tree against rebuilding the immediate one every frame, when only a share of the boxes moves (each by a step of up to 0.3 units): the cost of one frame's updates.
// `rebuild_ms` is the immediate tree's whole build, measured above.
retainedTimes :: proc(count: int, extent: f32, rebuild_ms: f64) {
    // the moves work on a copy: the grid and the queries use the scene as it was built
    moved: []gm.Box = make([]gm.Box, count)
    defer delete(moved)
    copy(moved, boxes[:count])
    oc.OctreeRetainedInit(retained, gm.BoxFromCentre({}, {extent, extent, extent}), 8)
    started: time.Tick = time.tick_now()
    for b, k in moved { handles[k], _ = oc.OctreeRetainedAdd(retained, b, k) }
    add_ms: f64 = time.duration_milliseconds(time.tick_since(started))
    fmt.printf("%7d boxes: retained: add all %6.2f ms | one frame of moves, share moving", count, add_ms)
    for share in ([]int{1, 10, 100}) {
        moving: int = count * share / 100
        started = time.tick_now()
        FRAMES :: 10
        for _ in 0 ..< FRAMES {
            for k in 0 ..< moving {
                step: gm.vec3 = {rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5} * 0.6
                moved[k] = {moved[k].min + step, moved[k].max + step}
                oc.OctreeRetainedMove(retained, handles[k], moved[k])
            }
        }
        fmt.printf(" %d%%: %.2f ms", share, time.duration_milliseconds(time.tick_since(started)) / FRAMES)
    }
    fmt.printfln(" | immediate rebuild %.2f ms", rebuild_ms)
}
