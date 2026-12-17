#+build !js
package grid_collision3d

import "core:math"
import "core:math/rand"
import "core:testing"
import gm "../geometry3d"

// The library builds for the web, `core:testing` does not: the tests live here.

Grid :: GridMap(10, 6, 10, 8, 200)

newGrid :: proc() -> ^Grid {
    grid: ^Grid = new(Grid)
    GridMapInit(grid, {0, 0, 0}, {2, 2, 2})
    return grid
}

@(test)
test_cell_range_follows_the_box_and_clamps :: proc(t: ^testing.T) {
    grid: ^Grid = newGrid()
    defer free(grid)
    low, high := GridMapCellRange(grid, {{0.5, 0.5, 0.5}, {1.5, 1.5, 1.5}})
    testing.expect(t, low == {0, 0, 0} && high == {0, 0, 0}, "inside one cell")
    low, high = GridMapCellRange(grid, {{1.5, 0.5, 3.5}, {4.5, 2.5, 5.5}})
    testing.expect(t, low == {0, 0, 1} && high == {2, 1, 2}, "spans several")
    low, high = GridMapCellRange(grid, {{0, 0, 0}, {2, 2, 2}})
    testing.expect(t, high == {0, 0, 0}, "touching the border does not cover the next cell")
    low, high = GridMapCellRange(grid, {{-30, -30, -30}, {-20, -20, -20}})
    testing.expect(t, low == {0, 0, 0} && high == {0, 0, 0}, "outside below clamps to the border cell")
    low, high = GridMapCellRange(grid, {{100, 100, 100}, {110, 110, 110}})
    testing.expect(t, low == {9, 5, 9} && high == {9, 5, 9}, "outside above clamps to the far corner")
}

@(test)
test_add_get_move_remove :: proc(t: ^testing.T) {
    grid: ^Grid = newGrid()
    defer free(grid)
    h, ok := GridMapAdd(grid, {{1, 1, 1}, {3, 3, 3}})
    testing.expect(t, ok && GridMapLen(grid) == 1, "added")
    c, got := GridMapGet(grid, h)
    testing.expect(t, got && c.box.max == vec3{3, 3, 3} && c.cell_max == {1, 1, 1}, "stored")
    testing.expect(t, GridMapMove(grid, h, {{11, 1, 1}, {13, 3, 3}}), "moved")
    c, _ = GridMapGet(grid, h)
    testing.expect(t, c.cell_min == {5, 0, 0}, "cells follow")
    out: [4]Handle
    testing.expect(t, GridMapQueryBroad(grid, {{0, 0, 0}, {4, 4, 4}}, out[:]) == 0, "nothing at the old place")
    testing.expect(t, GridMapQueryBroad(grid, {{10.5, 0.5, 0.5}, {11.5, 1.5, 1.5}}, out[:]) == 1, "found at the new place")
    testing.expect(t, GridMapRemove(grid, h) && GridMapLen(grid) == 0, "removed")
    testing.expect(t, !GridMapRemove(grid, h), "a stale handle is refused")
    testing.expect(t, GridMapQueryBroad(grid, {{10, 0, 0}, {14, 4, 4}}, out[:]) == 0, "cells emptied")
}

@(test)
test_a_full_cell_refuses_and_changes_nothing :: proc(t: ^testing.T) {
    grid: ^Grid = newGrid()
    defer free(grid)
    for _ in 0 ..< 8 {
        _, ok := GridMapAdd(grid, {{0.2, 0.2, 0.2}, {0.4, 0.4, 0.4}})
        testing.expect(t, ok, "room in the cell")
    }
    _, ok := GridMapAdd(grid, {{0.5, 0.5, 0.5}, {0.6, 0.6, 0.6}})
    testing.expect(t, !ok && GridMapLen(grid) == 8, "the ninth is refused")
    mover, _ := GridMapAdd(grid, {{5, 5, 5}, {6, 6, 6}})
    testing.expect(t, !GridMapMove(grid, mover, {{0.5, 0.5, 0.5}, {0.6, 0.6, 0.6}}), "a move into the full cell fails")
    c, _ := GridMapGet(grid, mover)
    testing.expect(t, c.box.min == vec3{5, 5, 5}, "the collider stayed")
}

@(test)
test_query_gives_unique_overlapping_colliders :: proc(t: ^testing.T) {
    grid: ^Grid = newGrid()
    defer free(grid)
    big, _ := GridMapAdd(grid, {{1, 1, 1}, {9, 9, 9}})            // many cells: still reported once
    near, _ := GridMapAdd(grid, {{4, 4, 4}, {5, 5, 5}})
    apart, _ := GridMapAdd(grid, {{14, 4, 4}, {15, 5, 5}})
    touching, _ := GridMapAdd(grid, {{9, 1, 1}, {10, 2, 2}})
    out: [8]Handle
    n: int = GridMapQuery(grid, {{3, 3, 3}, {6, 6, 6}}, out[:])
    testing.expect(t, n == 2 && handlesContain(out[:n], big) && handlesContain(out[:n], near), "the two overlapping ones")
    testing.expect(t, !handlesContain(out[:n], apart) && !handlesContain(out[:n], touching), "not the others")
    n = GridMapQuery(grid, {{3, 3, 3}, {6, 6, 6}}, out[:], big)
    testing.expect(t, n == 1 && out[0] == near, "ignore")
    n = GridMapQuery(grid, {{3, 3, 3}, {6, 6, 6}}, out[:1])
    testing.expect(t, n <= 1, "limited by out")
    // touching faces are not an overlap
    n = GridMapQuery(grid, {{10, 1, 1}, {11, 2, 2}}, out[:])
    testing.expect(t, n == 0, "touching only")
}

@(test)
test_move_and_slide_stops_at_a_wall_and_slides_along_it :: proc(t: ^testing.T) {
    grid: ^Grid = newGrid()
    defer free(grid)
    wall, _ := GridMapAdd(grid, {{10, 0, 0}, {11, 12, 20}})        // a wall across x
    me, _ := GridMapAdd(grid, {{2, 2, 2}, {3, 3, 3}})
    buffer: [16]Handle
    result, ok := GridMapMoveAndSlide(grid, me, {12, 0, 1}, buffer[:])
    testing.expect(t, ok && result.hit_x && !result.hit_y && !result.hit_z, "x blocked only")
    testing.expect(t, math.abs(result.box.max.x - 10) < 1e-4, "stops against the wall")
    testing.expect(t, math.abs(result.box.min.z - 3) < 1e-4, "keeps the movement along the wall")
    // a long move does not tunnel through a thin wall
    thin, _ := GridMapAdd(grid, {{15, 0, 0}, {15.05, 12, 20}})
    other, _ := GridMapAdd(grid, {{12, 2, 2}, {13, 3, 3}})
    result, ok = GridMapMoveAndSlide(grid, other, {40, 0, 0}, buffer[:])
    testing.expect(t, ok && result.hit_x && result.box.max.x <= 15.0001, "the thin wall stops a long move")
    _ = wall
    _ = thin
}

@(test)
test_move_and_slide_lands_on_a_floor_and_passes_over_a_low_wall :: proc(t: ^testing.T) {
    grid: ^Grid = newGrid()
    defer free(grid)
    GridMapAdd(grid, {{0, 0, 0}, {20, 1, 20}})                    // a floor
    GridMapAdd(grid, {{10, 1, 0}, {11, 3, 20}})                   // a low wall 2 high on it
    me, _ := GridMapAdd(grid, {{2, 5, 2}, {3, 6, 3}})
    buffer: [16]Handle
    result, _ := GridMapMoveAndSlide(grid, me, {0, -10, 0}, buffer[:])
    testing.expect(t, result.hit_y && math.abs(result.box.min.y - 1) < 1e-4, "lands on the floor")
    result, _ = GridMapMoveAndSlide(grid, me, {12, 0, 0}, buffer[:])
    testing.expect(t, result.hit_x && math.abs(result.box.max.x - 10) < 1e-4, "stops at the low wall on the floor")
    result, _ = GridMapMoveAndSlide(grid, me, {0, 3, 0}, buffer[:])      // jump above it
    result, _ = GridMapMoveAndSlide(grid, me, {12, 0, 0}, buffer[:])
    testing.expect(t, !result.hit_x && result.box.min.x > 11, "passes over the wall when high enough")
}

@(test)
test_raycast_matches_a_loop_over_all_colliders :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(21)
    grid: ^Grid = newGrid()
    defer free(grid)
    boxes: [120]gm.Box
    handles: [120]Handle
    count: int
    for _ in 0 ..< 120 {
        centre: vec3 = {1 + rand.float32() * 18, 1 + rand.float32() * 10, 1 + rand.float32() * 18}     // inside the grid: a ray from outside only sees what the grid box holds
        half: vec3 = {rand.float32() * 0.8 + 0.1, rand.float32() * 0.8 + 0.1, rand.float32() * 0.8 + 0.1}
        box: gm.Box = gm.BoxFromCentre(centre, half)
        if h, ok := GridMapAdd(grid, box); ok {
            boxes[count], handles[count] = box, h
            count += 1
        }
    }
    testing.expect(t, count > 100, "most boxes fit")
    for _ in 0 ..< 400 {
        // from inside the grid and from outside of it
        origin: vec3 = {rand.float32() * 40 - 10, rand.float32() * 24 - 6, rand.float32() * 40 - 10}
        ray: gm.Ray = gm.RayMake(origin, {rand.float32() * 20, rand.float32() * 12, rand.float32() * 20})
        best_t: f32 = math.F32_MAX
        best: int = -1
        for b, i in boxes[:count] {
            if h, ok := gm.RaycastBox(ray, b); ok && h.t < best_t { best_t, best = h.t, i }
        }
        handle, hit, ok := GridMapRaycast(grid, ray)
        testing.expect(t, ok == (best >= 0), "hit or miss agrees")
        if ok && best >= 0 {
            testing.expect(t, math.abs(hit.t - best_t) < 1e-3, "the same distance")
            testing.expect(t, handle == handles[best] || math.abs(hit.t - best_t) < 1e-3, "the same collider")
        }
        if ok && hit.t > 0.01 {
            _, _, again := GridMapRaycast(grid, ray, hit.t * 0.5)
            testing.expect(t, !again, "a ray limited to half the distance stops short")
        }
    }
    // a limit shorter than the hit finds nothing; ignoring the hit collider finds another or none
    wall, _ := GridMapAdd(grid, {{5, 0, 0}, {6, 12, 20}})
    ray: gm.Ray = {{1, 6, 10}, {1, 0, 0}}
    handle, hit, ok := GridMapRaycast(grid, ray)
    testing.expect(t, ok && handle != HandleNone && hit.t <= 4 + 1e-4, "something at or before the wall")
    _, _, short := GridMapRaycast(grid, ray, 0.5)
    testing.expect(t, !short, "limited ray stops short")
    _, _, skipped := GridMapRaycast(grid, {{4.5, 6, 10}, {1, 0, 0}}, 0.4, wall)
    testing.expect(t, !skipped, "the wall is ignored")
}

@(test)
test_push_out_takes_the_shortest_way :: proc(t: ^testing.T) {
    push, hit := BoxPushOut({{0, 0, 0}, {2, 2, 2}}, {{1.5, -5, -5}, {5, 5, 5}})
    testing.expect(t, hit && push == vec3{-0.5, 0, 0}, "out along -x")
    push, hit = BoxPushOut({{0, 0, 0}, {2, 2, 2}}, {{-5, 1.8, -5}, {5, 5, 5}})
    testing.expect(t, hit && math.abs(push.y + 0.2) < 1e-5 && push.x == 0 && push.z == 0, "out along -y")
    _, hit = BoxPushOut({{0, 0, 0}, {1, 1, 1}}, {{1, 0, 0}, {2, 1, 1}})
    testing.expect(t, !hit, "touching")
    testing.expect(t, BoxContainsPoint({{0, 0, 0}, {1, 1, 1}}, {0, 0, 0}) && !BoxContainsPoint({{0, 0, 0}, {1, 1, 1}}, {1, 0, 0}), "min inclusive, max exclusive")
}

@(test)
test_more_colliders_than_a_16_bit_index_holds :: proc(t: ^testing.T) {
    big: ^GridMap(40, 40, 40, 8, 70_000) = new(GridMap(40, 40, 40, 8, 70_000))
    defer free(big)
    GridMapInit(big, {0, 0, 0}, {2, 2, 2})
    last: Handle
    for i in 0 ..< 69_000 {
        // one small collider in each cell, about one in a cell: 64 000 cells, so the first cells get a second one
        c: vec3 = {f32(i % 40) * 2 + 1, f32((i / 40) % 40) * 2 + 1, f32(i / 1600 % 40) * 2 + 1}
        ok: bool
        last, ok = GridMapAdd(big, gm.BoxFromCentre(c, {0.2, 0.2, 0.2}))
        testing.expect(t, ok, "added")
        if !ok { return }
    }
    testing.expect(t, GridMapLen(big) == 69_000, "all there")
    out: [4]Handle
    testing.expect(t, GridMapQuery(big, gm.BoxFromCentre({1, 1, 1}, {0.1, 0.1, 0.1}), out[:]) >= 1, "found")
    testing.expect(t, GridMapRemove(big, last), "the last one is valid")
}
