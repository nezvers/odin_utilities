#+build !js
package heightmap

import "core:math/rand"
import "core:testing"
import geo "../geometry3d"

// A flat ground at height 10, 20 x 20 samples of 2 (0 .. 38), with a hole over x and z 14 .. 22 (cells 7 .. 10: 16 cells) and a cave floor under it
@(private = "file")
Fixture :: struct {
    store: [20 * 20]f32,
    holes: [19 * 19]u8,
    map_:  Heightmap,
}

@(private = "file")
setup :: proc(f: ^Fixture) {
    HeightmapInit(&f.map_, f.store[:], 20, 20, 2)
    for &h in f.map_.heights { h = 10 }
    HeightmapRefresh(&f.map_)
    HeightmapSetHoles(&f.map_, f.holes[:])
    HeightmapCutHole(&f.map_, {14, 14}, {22, 22})
}

@(test)
test_a_cut_hole_marks_the_cells_whose_centre_is_inside :: proc(t: ^testing.T) {
    f: Fixture
    setup(&f)
    count: int
    for flag in f.holes { if flag != 0 { count += 1 } }
    testing.expectf(t, count == 16, "%v cells", count)
    testing.expect(t, HeightmapHole(&f.map_, 18, 18) && HeightmapHole(&f.map_, 14.1, 21.9))
    testing.expect(t, !HeightmapHole(&f.map_, 13.9, 18) && !HeightmapHole(&f.map_, 10, 10) && !HeightmapHole(&f.map_, 22.1, 18))
    testing.expect(t, !HeightmapHole(&f.map_, -5, 18) && !HeightmapHole(&f.map_, 18, 90), "outside the map is no hole")
    // cutting the same again changes nothing, filling returns the ground
    testing.expect(t, HeightmapCutHole(&f.map_, {14, 14}, {22, 22}) == 0)
    testing.expect(t, HeightmapCutHole(&f.map_, {14, 14}, {22, 22}, false) == 16)
    testing.expect(t, !HeightmapHole(&f.map_, 18, 18))
    // a map without holes has none
    plain: Heightmap
    HeightmapInit(&plain, f.store[:], 20, 20, 2)
    testing.expect(t, !HeightmapHole(&plain, 18, 18))
}

@(test)
test_rays_pass_through_a_hole :: proc(t: ^testing.T) {
    f: Fixture
    setup(&f)
    _, hit := HeightmapRaycast(&f.map_, {{18, 20, 18}, {0, -1, 0}})
    testing.expect(t, !hit, "a ray down the hole meets nothing")
    h, ground := HeightmapRaycast(&f.map_, {{10, 20, 10}, {0, -1, 0}})
    testing.expect(t, ground && abs(h.point.y - 10) < 1e-4, "beside the hole the ground is there")
    // a slanting ray that would meet the ground at x = 15, inside the hole, goes on under the surface and meets nothing; with the hole filled it hits at 15
    ray: geo.Ray = {{10, 12, 18}, {1, -0.4, 0}}
    _, through := HeightmapRaycast(&f.map_, ray)
    testing.expect(t, !through)
    HeightmapCutHole(&f.map_, {14, 14}, {22, 22}, false)
    h, ground = HeightmapRaycast(&f.map_, ray)
    testing.expect(t, ground && abs(h.point.x - 15) < 1e-3, "filled, the ground is hit at 15")
    // the same through the coarse blocks
    blocks: [2 * 3 * 3]f32
    HeightmapSetBlocks(&f.map_, blocks[:], 8)
    HeightmapCutHole(&f.map_, {14, 14}, {22, 22})
    _, through = HeightmapRaycast(&f.map_, ray)
    testing.expect(t, !through)
}

@(test)
test_shapes_fall_through_a_hole_and_stand_on_the_ground_beside_it :: proc(t: ^testing.T) {
    f: Fixture
    setup(&f)
    // the whole shape is over the hole: nothing is hit going down
    _, hit := HeightmapSphereSweep(&f.map_, {18, 14, 18}, 0.5, {0, -20, 0})
    testing.expect(t, !hit)
    _, hit = HeightmapCapsuleSweep(&f.map_, {18, 12, 18}, {18, 13.8, 18}, 0.4, {0, -20, 0})
    testing.expect(t, !hit)
    _, hit = HeightmapBoxSweep(&f.map_, {{18, 13, 18}, {0.5, 0.5, 0.5}, {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}}, {0, -20, 0})
    testing.expect(t, !hit)
    // beside it they stop
    h, stopped := HeightmapCapsuleSweep(&f.map_, {10, 12, 10}, {10, 13.8, 10}, 0.4, {0, -20, 0})
    testing.expect(t, stopped && abs(h.t * 20 - 1.6) < 1e-3, "the capsule stops on the ground at 10.4")
    // nothing is inside the ground over the hole, whatever the height
    testing.expect(t, !HeightmapSphereBlocked(&f.map_, {18, 5, 18}, 0.5) && !HeightmapCapsuleBlocked(&f.map_, {18, 5, 18}, {18, 6.8, 18}, 0.4))
    testing.expect(t, HeightmapSphereBlocked(&f.map_, {10, 5, 10}, 0.5), "beside the hole the same depth is ground")
    // sliding over the edge: a capsule walking toward the hole at ground level drops into it
    a, b: [3]f32 = {12, 10.41, 18}, {12, 12.2, 18}
    for _ in 0 ..< 12 {
        moved, _ := HeightmapCapsuleSlide(&f.map_, a, b, 0.4, {0.5, -0.3, 0})
        a, b = a + moved, b + moved
    }
    testing.expect(t, a.x > 16 && a.y < 9, "walking into the hole it falls")
}

@(test)
test_a_cave_under_the_map_needs_a_thin_ground_and_works_with_one :: proc(t: ^testing.T) {
    f: Fixture
    setup(&f)
    // the cave: a floor slab with its top at 0 and a room around it; inside it a capsule is 9.6 under the surface
    floor: geo.Box = {{8, -5, 8}, {30, 0, 30}}
    a, b: [3]f32 = {18, 12, 18}, {18, 13.8, 18}
    inside_before: bool = HeightmapCapsuleBlocked(&f.map_, {18, 0.4, 28}, {18, 2.2, 28}, 0.4)
    testing.expect(t, inside_before, "with a ground that goes all the way down, a cave counts as inside it")
    HeightmapSetThickness(&f.map_, 3)
    testing.expect(t, !HeightmapCapsuleBlocked(&f.map_, {18, 0.4, 28}, {18, 2.2, 28}, 0.4), "with a thin ground the cave is free")
    testing.expect(t, HeightmapSphereBlocked(&f.map_, {10, 9, 10}, 0.5), "just under the surface is still ground")
    // falls through the hole and lands on the cave floor
    for _ in 0 ..< 3 {
        delta: [3]f32 = {0, -20, 0}
        best, ok := HeightmapCapsuleSweep(&f.map_, a, b, 0.4, delta)
        if h, got := geo.SweepCapsuleBox({a, b, 0.4}, delta, floor); got && (!ok || h.t < best.t) { best, ok = h, true }
        if !ok { break }
        a, b = a + delta * best.t, b + delta * best.t
        break
    }
    testing.expectf(t, abs(a.y - 0.4) < 1e-3, "it lands on the floor of the cave: %v", a)
    testing.expect(t, !HeightmapCapsuleBlocked(&f.map_, a, b, 0.4))
    // from the cave, up under the hole there is the open air; up beside it the ground stops it from underneath
    hole_hit, up_hole := HeightmapCapsuleSweep(&f.map_, {18, 0.4, 18}, {18, 2.2, 18}, 0.4, {0, 20, 0})
    _ = hole_hit
    testing.expect(t, !up_hole, "up the hole")
    roof, up_roof := HeightmapCapsuleSweep(&f.map_, {28, 0.4, 18}, {28, 2.2, 18}, 0.4, {0, 20, 0})
    testing.expect(t, up_roof && abs(roof.point.y - 10) < 1e-3, "up beside the hole the surface stops it from underneath")
}

@(test)
test_tiles_carry_holes :: proc(t: ^testing.T) {
    storage: [2]Heightmap
    world: HeightmapTiles
    HeightmapTilesInit(&world, storage[:], 2, 1, 4, 2)
    heights: [2][25]f32
    holes: [2][16]u8
    for tile in 0 ..< 2 { for &h in heights[tile] { h = 10 } }
    // the hole is in the second tile only (x 8 .. 16)
    holes[1] = {0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 0}
    HeightmapTilesAttach(&world, 0, 0, heights[0][:], nil, holes[0][:])
    HeightmapTilesAttach(&world, 1, 0, heights[1][:], nil, holes[1][:])
    _, hit := HeightmapTilesSphereSweep(&world, {12, 14, 4}, 0.4, {0, -20, 0})
    testing.expect(t, !hit, "down the hole of the second tile")
    h, hit_ground := HeightmapTilesSphereSweep(&world, {4, 14, 4}, 0.4, {0, -20, 0})
    testing.expect(t, hit_ground && abs(h.t * 20 - 3.6) < 1e-3, "the first tile has no hole")
}

@(test)
test_a_rim_gives_the_hole_walls :: proc(t: ^testing.T) {
    f: Fixture
    setup(&f)
    // without a rim a sphere inside the hole moves sideways under the ground as if it were not there
    _, open := HeightmapSphereSweep(&f.map_, {18, 8, 18}, 0.5, {-10, 0, 0})
    testing.expect(t, !open)
    testing.expect(t, !HeightmapSphereBlocked(&f.map_, {14.2, 8, 18}, 0.5))
    _, open = HeightmapRaycast(&f.map_, {{18, 8, 18}, {-1, 0, 0}})
    testing.expect(t, !open)
    // with a rim of 6 (walls from 10 down to 4) it stops at the wall of the west side (x = 14), facing the sphere
    HeightmapSetRim(&f.map_, 6)
    h, wall := HeightmapSphereSweep(&f.map_, {18, 8, 18}, 0.5, {-10, 0, 0})
    testing.expectf(t, wall && abs(18 - 10 * h.t - 14.5) < 1e-3 && h.normal.x > 0.99, "the wall: %v %v", wall, h)
    testing.expect(t, HeightmapSphereBlocked(&f.map_, {14.2, 8, 18}, 0.5), "a sphere in the wall is blocked")
    ray, hit := HeightmapRaycast(&f.map_, {{18, 8, 18}, {-1, 0, 0}})
    testing.expect(t, hit && abs(ray.point.x - 14) < 1e-3 && ray.normal.x > 0.99, "a ray from inside meets the wall, the normal facing it")
    // under the wall (it ends at 4) and over the hole's middle there is nothing
    _, under := HeightmapSphereSweep(&f.map_, {18, 2, 18}, 0.5, {-10, 0, 0})
    testing.expect(t, !under, "below the wall it is open")
    _, middle := HeightmapSphereSweep(&f.map_, {18, 8, 18}, 0.5, {0, -20, 0})
    testing.expect(t, !middle, "down the middle of the shaft")
    // the four sides all have a wall, and the capsule and the box see it too
    for side in ([][3]f32{{20, 0, 0}, {0, 0, 20}, {0, 0, -20}}) {
        _, got := HeightmapSphereSweep(&f.map_, {18, 8, 18}, 0.5, side)
        testing.expectf(t, got, "no wall toward %v", side)
    }
    _, got := HeightmapCapsuleSweep(&f.map_, {18, 7, 18}, {18, 8.8, 18}, 0.4, {-10, 0, 0})
    testing.expect(t, got, "the capsule meets the wall")
    _, got = HeightmapBoxSweep(&f.map_, {{18, 8, 18}, {0.5, 0.5, 0.5}, {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}}, {-10, 0, 0})
    testing.expect(t, got, "the box meets the wall")
    // a ray from outside, under the surface, toward the hole's wall from the ground side meets nothing of the hole (the ground itself is there, not the wall: the wall is only seen from inside)
    // and the ground beside the hole is the same as before
    ground, ok := HeightmapRaycast(&f.map_, {{10, 20, 10}, {0, -1, 0}})
    testing.expect(t, ok && abs(ground.point.y - 10) < 1e-4)
    // through the coarse blocks, too
    blocks: [2 * 3 * 3]f32
    HeightmapSetBlocks(&f.map_, blocks[:], 8)
    ray, hit = HeightmapRaycast(&f.map_, {{18, 8, 18}, {-1, 0, 0}})
    testing.expect(t, hit && abs(ray.point.x - 14) < 1e-3)
    // the manifold and the contact see it
    c, touching := HeightmapSphereContact(&f.map_, {14.2, 8, 18}, 0.5)
    testing.expect(t, touching && c.normal.x > 0.9 && abs(c.depth - 0.3) < 0.02, "the contact pushes the sphere into the hole")
}

@(test)
test_the_rim_hangs_from_the_surface_and_stops_at_the_border :: proc(t: ^testing.T) {
    // a hole on the map's border has no wall there; the map falls toward x = 0 so the wall's top is the surface at its edge
    f: Fixture
    HeightmapInit(&f.map_, f.store[:], 20, 20, 2)
    for iz in 0 ..< 20 { for ix in 0 ..< 20 { f.map_.heights[iz * 20 + ix] = 10 + f32(ix) } }
    HeightmapRefresh(&f.map_)
    HeightmapSetHoles(&f.map_, f.holes[:])
    HeightmapSetRim(&f.map_, 5)
    HeightmapCutHole(&f.map_, {0, 14}, {6, 22})
    // x = 6 is the east edge of the hole: the surface there is 10 + 3 = 13, the wall from 13 down to 8
    h, wall := HeightmapSphereSweep(&f.map_, {2, 10, 18}, 0.3, {10, 0, 0})
    testing.expectf(t, wall && abs(2 + 10 * h.t - 5.7) < 1e-3, "the east wall: %v", h)
    _, over := HeightmapSphereSweep(&f.map_, {2, 14, 18}, 0.3, {3.6, 0, 0})
    testing.expect(t, !over, "above the wall's top the way is clear")
    // the border side of the hole: nothing there
    _, west := HeightmapSphereSweep(&f.map_, {2, 10, 18}, 0.3, {-10, 0, 0})
    testing.expect(t, !west)
}

@(test)
test_a_hole_with_a_floor_is_a_pit :: proc(t: ^testing.T) {
    f: Fixture
    setup(&f)
    HeightmapSetFloor(&f.map_, 4)
    testing.expect(t, f.map_.rim_depth == 4, "the floor raises the rim: a pit needs its walls")
    HeightmapSetRim(&f.map_, 1)
    testing.expect(t, f.map_.rim_depth == 4, "and the rim never goes under the floor")
    // the height to stand on: the surface, the floor in the hole
    h, ok := HeightmapFloorHeight(&f.map_, 10, 10)
    testing.expect(t, ok && h == 10)
    h, ok = HeightmapFloorHeight(&f.map_, 18, 18)
    testing.expect(t, ok && h == 6, "the floor is 4 under the surface")
    _, ok = HeightmapFloorHeight(&f.map_, -5, 18)
    testing.expect(t, !ok)
    // a ray down the pit hits the floor, facing up; a sweep lands on it
    ray, hit := HeightmapRaycast(&f.map_, {{18, 20, 18}, {0, -1, 0}})
    testing.expect(t, hit && abs(ray.point.y - 6) < 1e-4 && ray.normal.y > 0.99, "the ray ends on the floor")
    sphere, landed := HeightmapSphereSweep(&f.map_, {18, 14, 18}, 0.5, {0, -20, 0})
    testing.expectf(t, landed && abs(14 - 20 * sphere.t - 6.5) < 1e-3, "the sphere lands on the floor: %v", sphere)
    capsule, stands := HeightmapCapsuleSweep(&f.map_, {18, 12, 18}, {18, 13.8, 18}, 0.4, {0, -20, 0})
    testing.expect(t, stands && abs(12 - 20 * capsule.t - 6.4) < 1e-3)
    // it cannot leave through the walls, and a slide along the floor stays on it
    _, walled := HeightmapSphereSweep(&f.map_, {18, 8, 18}, 0.5, {-10, 0, 0})
    testing.expect(t, walled, "the wall holds it")
    position, _ := HeightmapSphereSlide(&f.map_, {16, 6.5, 18}, 0.5, {1.5, -1, 0})
    testing.expect(t, abs(position.y - 6.5) < 1e-3 && position.x > 17, "sliding along the floor")
    // under the floor is inside the ground, with or without a thickness; at the surface level outside the pit too
    testing.expect(t, HeightmapSphereBlocked(&f.map_, {18, 5, 18}, 0.5), "a centre under the floor is blocked")
    testing.expect(t, !HeightmapSphereBlocked(&f.map_, {18, 8, 18}, 0.5), "a centre in the pit is free")
    // the coarse blocks and the contacts see the floor
    blocks: [2 * 3 * 3]f32
    HeightmapSetBlocks(&f.map_, blocks[:], 8)
    ray, hit = HeightmapRaycast(&f.map_, {{18, 20, 18}, {0, -1, 0}})
    testing.expect(t, hit && abs(ray.point.y - 6) < 1e-4)
    c, touching := HeightmapSphereContact(&f.map_, {18, 6.3, 18}, 0.5)
    testing.expect(t, touching && c.normal.y > 0.99 && abs(c.depth - 0.2) < 0.02)
    // take the floor away: open again (the rim stays)
    HeightmapSetFloor(&f.map_, 0)
    _, ok = HeightmapFloorHeight(&f.map_, 18, 18)
    testing.expect(t, !ok)
    _, landed = HeightmapSphereSweep(&f.map_, {18, 14, 18}, 0.5, {0, -20, 0})
    testing.expect(t, !landed)
}

@(private = "file")
FineFixture :: struct {
    store:   [20 * 20]f32,
    partial: [19 * 19]u16,
    whole:   [19 * 19]u8,
    map_:    Heightmap,
}

@(test)
test_fine_holes_cut_a_part_of_a_cell :: proc(t: ^testing.T) {
    f: FineFixture
    HeightmapInit(&f.map_, f.store[:], 20, 20, 2)
    for &h in f.map_.heights { h = 10 }
    HeightmapRefresh(&f.map_)
    HeightmapSetFineHoles(&f.map_, f.partial[:])
    // 2 x 2 m over the corner where four cells meet: 4 x 4 parts of half a metre
    changed := HeightmapCutHoleFine(&f.map_, {15, 15}, {17, 17})
    testing.expectf(t, changed == 16, "%v parts", changed)
    testing.expect(t, HeightmapHole(&f.map_, 15.5, 15.5) && HeightmapHole(&f.map_, 16.9, 16.9) && HeightmapHole(&f.map_, 15.1, 16.9))
    testing.expect(t, !HeightmapHole(&f.map_, 14.9, 15.5) && !HeightmapHole(&f.map_, 15.5, 17.1) && !HeightmapHole(&f.map_, 10, 10))
    testing.expect(t, HeightmapCutHoleFine(&f.map_, {15, 15}, {17, 17}) == 0, "again changes nothing")
    // a ray down the opening passes, beside it (even in the same cell) it lands
    _, hit := HeightmapRaycast(&f.map_, {{16, 20, 16}, {0, -1, 0}})
    testing.expect(t, !hit)
    h, ground := HeightmapRaycast(&f.map_, {{14.5, 20, 14.5}, {0, -1, 0}})
    testing.expect(t, ground && abs(h.point.y - 10) < 1e-4, "the rest of the same cell is ground")
    // a sphere that fits falls through, one that does not stops on the edge
    _, small := HeightmapSphereSweep(&f.map_, {16, 14, 16}, 0.4, {0, -20, 0})
    testing.expect(t, !small, "a sphere of 0.4 passes a hole of 2 m")
    big, wide := HeightmapSphereSweep(&f.map_, {16, 14, 16}, 1.5, {0, -20, 0})
    testing.expect(t, wide && big.t * 20 < 14, "a sphere of 1.5 does not")
    // nothing is solid over the opening; beside it the ground is
    testing.expect(t, !HeightmapSphereBlocked(&f.map_, {16, 5, 16}, 0.4) && HeightmapSphereBlocked(&f.map_, {14.3, 5, 14.3}, 0.4))
    _, ok := HeightmapFloorHeight(&f.map_, 16, 16)
    testing.expect(t, !ok, "no floor over a part of a cell")
    // filled again, it is ground
    testing.expect(t, HeightmapCutHoleFine(&f.map_, {15, 15}, {17, 17}, false) == 16)
    _, hit = HeightmapRaycast(&f.map_, {{16, 20, 16}, {0, -1, 0}})
    testing.expect(t, hit)
}

@(test)
test_the_pieces_of_a_cut_cell_lie_on_the_surface :: proc(t: ^testing.T) {
    // a bumpy surface, random masks, random vertical rays: a ray lands exactly where the surface is when the point is not cut, and passes where it is
    W, D :: 20, 20
    store: [W * D]f32
    partial: [19 * 19]u16
    map_: Heightmap
    roughMap(&map_, store[:], W, D, 61)
    HeightmapSetFineHoles(&map_, partial[:])
    state: rand.Default_Random_State = rand.create(62)
    gen: rand.Generator = rand.default_random_generator(&state)
    for &mask in partial { mask = u16(rand.uint32(gen)) if rand.int_max(3, gen) == 0 else 0 }
    for _ in 0 ..< 4000 {
        x: f32 = map_.origin.x + rand.float32_range(0.01, f32(W - 1) * map_.cell - 0.01, gen)
        z: f32 = map_.origin.y + rand.float32_range(0.01, f32(D - 1) * map_.cell - 0.01, gen)
        hit, ok := HeightmapRaycast(&map_, {{x, 40, z}, {0, -1, 0}})
        height, _ := HeightmapHeight(&map_, x, z)
        cut: bool = HeightmapHole(&map_, x, z)
        testing.expectf(t, ok == !cut || (!ok && cut), "at %v %v: cut %v, hit %v", x, z, cut, ok)
        if ok { testing.expectf(t, abs(hit.point.y - height) < 1e-3, "the piece at %v %v is at %v, the surface at %v", x, z, hit.point.y, height) }
    }
}

@(test)
test_a_cell_cut_in_every_part_is_a_hole_cell_with_a_rim :: proc(t: ^testing.T) {
    f: FineFixture
    HeightmapInit(&f.map_, f.store[:], 20, 20, 2)
    for &h in f.map_.heights { h = 10 }
    HeightmapRefresh(&f.map_)
    HeightmapSetFineHoles(&f.map_, f.partial[:])
    HeightmapCutHoleFine(&f.map_, {14, 14}, {16, 16})
    testing.expect(t, f.partial[7 * 19 + 7] == 0xFFFF)
    HeightmapSetRim(&f.map_, 5)
    _, wall := HeightmapSphereSweep(&f.map_, {15, 8, 15}, 0.3, {-5, 0, 0})
    testing.expect(t, wall, "the whole cell has its rim")
}

@(test)
test_fine_holes_have_a_rim_and_a_floor :: proc(t: ^testing.T) {
    f: FineFixture
    HeightmapInit(&f.map_, f.store[:], 20, 20, 2)
    for &h in f.map_.heights { h = 10 }
    HeightmapRefresh(&f.map_)
    HeightmapSetFineHoles(&f.map_, f.partial[:])
    // a well 2 x 2 m over the corner of four cells
    HeightmapCutHoleFine(&f.map_, {15, 15}, {17, 17})
    HeightmapSetFloor(&f.map_, 4)
    HeightmapSetRim(&f.map_, 4)
    h, ok := HeightmapFloorHeight(&f.map_, 16, 16)
    testing.expect(t, ok && h == 6, "the well has a floor")
    ray, hit := HeightmapRaycast(&f.map_, {{16, 20, 16}, {0, -1, 0}})
    testing.expect(t, hit && abs(ray.point.y - 6) < 1e-4 && ray.normal.y > 0.99, "a ray down the well ends on its floor")
    ball, landed := HeightmapSphereSweep(&f.map_, {16, 14, 16}, 0.4, {0, -20, 0})
    testing.expect(t, landed && abs(14 - 20 * ball.t - 6.4) < 1e-3, "a sphere lands on it")
    // the wall holds a sphere in the well, from every side, and the ground beside it is not walled
    for direction in ([]geo.vec3{{-10, 0, 0}, {10, 0, 0}, {0, 0, -10}, {0, 0, 10}}) {
        _, held := HeightmapSphereSweep(&f.map_, {16, 8, 16}, 0.4, direction)
        testing.expectf(t, held, "the wall of the well holds a sphere going %v", direction)
    }
    wall, _ := HeightmapRaycast(&f.map_, {{16, 8, 16}, {-1, 0, 0}})
    testing.expect(t, wall.normal.x > 0.99, "the wall faces into the well")
    _, free := HeightmapSphereSweep(&f.map_, {12, 14, 12}, 0.4, {0, -20, 0})
    testing.expect(t, free, "ground beside the well is ground")
    testing.expect(t, !HeightmapSphereBlocked(&f.map_, {16, 8, 16}, 0.4) && HeightmapSphereBlocked(&f.map_, {16, 5, 16}, 0.4))
    // against a hole cell: a whole cell next to the well gets a wall only where the part next to it is ground
    HeightmapSetHoles(&f.map_, f.whole[:])
    HeightmapCutHole(&f.map_, {12, 14}, {14, 16})
    _, held := HeightmapSphereSweep(&f.map_, {13, 8, 15}, 0.4, {10, 0, 0})
    testing.expect(t, held, "a hole cell is walled from the ground part beside it")
}
