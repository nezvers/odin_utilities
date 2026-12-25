#+build !js
package heightmap

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import "core:time"
import geo "../geometry3d"

@(private = "file")
hills :: proc(map_: ^Heightmap, store: []f32, width, depth: int) {
    HeightmapInit(map_, store, width, depth, 2, {-10, 7})
    for iz in 0 ..< depth {
        for ix in 0 ..< width {
            x, z: f32 = f32(ix), f32(iz)
            map_.heights[iz * width + ix] = 30 + 20 * math.sin(x * 0.07) * math.cos(z * 0.05) + 6 * math.sin(x * 0.31 + z * 0.23)
        }
    }
    HeightmapRefresh(map_)
}

@(private = "file")
sameHit :: proc(a, b: geo.Hit, a_ok, b_ok: bool) -> bool {
    if a_ok != b_ok { return false }
    return !a_ok || (a.t == b.t && a.point == b.point && a.normal == b.normal)
}

@(test)
test_blocks_change_the_cost_not_the_answer :: proc(t: ^testing.T) {
    // the same rays through the same heights with and without the coarse level (every block size, a size that does not divide the map): the hit, to the bit, is the same
    W, D :: 121, 83
    store: [W * D]f32
    plain, fast: Heightmap
    hills(&plain, store[:], W, D)
    blocks: [2 * 60 * 42]f32
    state: rand.Default_Random_State = rand.create(33)
    gen: rand.Generator = rand.default_random_generator(&state)
    for size in ([]int{2, 3, 8, 16, 50}) {
        fast = plain
        testing.expect(t, HeightmapBlocksSize(&fast, size) <= len(blocks))
        HeightmapSetBlocks(&fast, blocks[:], size)
        for _ in 0 ..< 3000 {
            origin: geo.vec3 = {rand.float32_range(-30, 250, gen), rand.float32_range(-10, 70, gen), rand.float32_range(-30, 180, gen)}
            direction: geo.vec3
            for {
                direction = {rand.float32_range(-1, 1, gen), rand.float32_range(-0.3, 0.3, gen), rand.float32_range(-1, 1, gen)}
                if l := linalg.length(direction); l > 0.1 { direction /= l; break }
            }
            distance: f32 = math.F32_MAX if rand.int_max(2, gen) == 0 else rand.float32_range(5, 200, gen)
            a, a_ok := HeightmapRaycast(&plain, {origin, direction}, distance)
            b, b_ok := HeightmapRaycast(&fast, {origin, direction}, distance)
            testing.expectf(t, sameHit(a, b, a_ok, b_ok), "block %v: ray %v %v: %v %v against %v %v", size, origin, direction, a_ok, a.t, b_ok, b.t)
        }
    }
}

@(test)
test_blocks_follow_the_heights :: proc(t: ^testing.T) {
    W, D :: 60, 60
    store: [W * D]f32
    blocks: [2 * 8 * 8]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], W, D, 1)
    HeightmapSetBlocks(&map_, blocks[:], 8)
    // a ray along the flat ground a little above it passes
    _, hit := HeightmapRaycast(&map_, {{-5, 1, 30}, {1, 0, 0}})
    testing.expect(t, !hit)
    // a peak written with HeightmapSet (no Refresh) is hit, also on a block's edge, from every side
    for spot in ([][2]int{{30, 30}, {32, 30}, {31, 16}, {16, 16}}) {
        HeightmapSet(&map_, spot.x, spot.y, 9)
        origin: geo.vec3 = {f32(spot.x) - 20, 5, f32(spot.y)}
        _, found := HeightmapRaycast(&map_, {origin, {1, 0, 0}})
        testing.expectf(t, found, "the peak at %v is missed", spot)
        origin = {f32(spot.x), 5, f32(spot.y) + 20}
        _, found = HeightmapRaycast(&map_, {origin, {0, 0, -1}})
        testing.expectf(t, found, "the peak at %v is missed from the south", spot)
    }
    // Refresh after writing the heights directly keeps the blocks true
    for &h in map_.heights { h = 0 }
    map_.heights[10 * W + 10] = 50
    HeightmapRefresh(&map_)
    _, found := HeightmapRaycast(&map_, {{10.1, 60, 10.05}, {0, -1, 0}})
    testing.expect(t, found)
    _, found = HeightmapRaycast(&map_, {{0, 20, 10.5}, {1, 0, 0}})
    testing.expect(t, found, "a ray at half the peak's height meets its slope")
    // taking the blocks away
    HeightmapSetBlocks(&map_, nil)
    testing.expect(t, map_.blocks == nil)
}

@(test)
test_blocks_make_long_rays_cheaper :: proc(t: ^testing.T) {
    W, D :: 513, 513
    store: []f32 = make([]f32, W * D)
    defer delete(store)
    blocks: []f32 = make([]f32, 2 * 70 * 70)
    defer delete(blocks)
    plain, fast: Heightmap
    hills(&plain, store, W, D)
    // the hills of the test are at 10 .. 56: a ray at 58 sinking slowly passes over most blocks
    fast = plain
    HeightmapSetBlocks(&fast, blocks, 8)
    state: rand.Default_Random_State = rand.create(5)
    gen: rand.Generator = rand.default_random_generator(&state)
    RAYS :: 4000
    start: time.Time = time.now()
    sink: f32
    for _ in 0 ..< RAYS {
        z: f32 = rand.float32_range(0, 1000, gen)
        h, ok := HeightmapRaycast(&plain, {{-10, 58, z}, {1, -0.015, 0}})
        sink += h.t if ok else 1
    }
    plain_time: time.Duration = time.since(start)
    state = rand.create(5)
    start = time.now()
    for _ in 0 ..< RAYS {
        z: f32 = rand.float32_range(0, 1000, gen)
        h, ok := HeightmapRaycast(&fast, {{-10, 58, z}, {1, -0.015, 0}})
        sink += h.t if ok else 1
    }
    fast_time: time.Duration = time.since(start)
    _ = sink
    // the speed is printed for the README, only a very wrong result fails (a machine under load may be slow)
    log.infof("%v rays over 1 km: %v without blocks, %v with", RAYS, plain_time, fast_time)
    testing.expect(t, fast_time < plain_time * 2, "the blocks must not cost more than the cells they save")
}

@(test)
test_long_sweeps_cost_the_cells_along_their_path :: proc(t: ^testing.T) {
    W, D :: 513, 513
    store: []f32 = make([]f32, W * D)
    defer delete(store)
    blocks: []f32 = make([]f32, 2 * 70 * 70)
    defer delete(blocks)
    plain, fast: Heightmap
    hills(&plain, store, W, D)
    fast = plain
    HeightmapSetBlocks(&fast, blocks, 8)
    state: rand.Default_Random_State = rand.create(9)
    gen: rand.Generator = rand.default_random_generator(&state)
    SWEEPS :: 300
    plain_time, fast_time: time.Duration
    for _ in 0 ..< SWEEPS {
        // a long diagonal flight above the hills that ends in the ground now and then
        start: geo.vec3 = {rand.float32_range(0, 300, gen), rand.float32_range(58, 70, gen), rand.float32_range(0, 300, gen)}
        delta: geo.vec3 = {rand.float32_range(300, 700, gen), rand.float32_range(-30, 10, gen), rand.float32_range(300, 700, gen)}
        begin: time.Time = time.now()
        a, a_ok := HeightmapSphereSweep(&plain, start, 1, delta)
        plain_time += time.since(begin)
        begin = time.now()
        b, b_ok := HeightmapSphereSweep(&fast, start, 1, delta)
        fast_time += time.since(begin)
        testing.expectf(t, a_ok == b_ok && (!a_ok || (a.t == b.t && a.point == b.point)), "the sweep differs: %v %v against %v %v", a_ok, a.t, b_ok, b.t)
        // the capsule and the box on the same flight (shorter, they cost more)
        short: geo.vec3 = delta * 0.4
        ca, ca_ok := HeightmapCapsuleSweep(&plain, start, start + {0, 2, 0}, 0.5, short)
        cb, cb_ok := HeightmapCapsuleSweep(&fast, start, start + {0, 2, 0}, 0.5, short)
        testing.expectf(t, ca_ok == cb_ok && (!ca_ok || (ca.t == cb.t && (ca.t == 0 || ca.point == cb.point))), "the capsule sweep differs: %v %v against %v %v", ca_ok, ca.t, cb_ok, cb.t)
        box: geo.Obb = {start, {1, 0.5, 1.5}, {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}}
        xa, xa_ok := HeightmapBoxSweep(&plain, box, short)
        xb, xb_ok := HeightmapBoxSweep(&fast, box, short)
        testing.expectf(t, xa_ok == xb_ok && (!xa_ok || (xa.t == xb.t && (xa.t == 0 || xa.point == xb.point))), "the box sweep differs: %v %v against %v %v", xa_ok, xa.t, xb_ok, xb.t)
    }
    log.infof("%v diagonal sweeps of 400 to 1000 m: %v without blocks, %v with (the cells along the path are the same work)", SWEEPS, plain_time, fast_time)
}

@(test)
test_blocks_do_not_change_sweeps_near_the_ground :: proc(t: ^testing.T) {
    // short moves that start close to the ground and hit it often, on hills and on needle terrain, a block size that does not divide the map
    W, D :: 71, 53
    store: [W * D]f32
    blocks: [2 * 24 * 18]f32
    state: rand.Default_Random_State = rand.create(77)
    gen: rand.Generator = rand.default_random_generator(&state)
    for kind in 0 ..< 2 {
        plain, fast: Heightmap
        if kind == 0 { hills(&plain, store[:], W, D) } else { roughMap(&plain, store[:], W, D, 12) }
        fast = plain
        HeightmapSetBlocks(&fast, blocks[:], 3)
        top: f32 = 45 if kind == 0 else 7
        for _ in 0 ..< 1500 {
            start: geo.vec3 = {rand.float32_range(-5, 140, gen), rand.float32_range(0, top, gen), rand.float32_range(-5, 105, gen)}
            delta: geo.vec3 = {rand.float32_range(-12, 12, gen), rand.float32_range(-6, 6, gen), rand.float32_range(-12, 12, gen)}
            sa, sa_ok := HeightmapSphereSweep(&plain, start, 0.7, delta)
            sb, sb_ok := HeightmapSphereSweep(&fast, start, 0.7, delta)
            testing.expectf(t, sa_ok == sb_ok && (!sa_ok || (sa.t == sb.t && (sa.t == 0 || sa.point == sb.point))), "sphere %v %v: %v %v against %v %v", start, delta, sa_ok, sa.t, sb_ok, sb.t)
            ca, ca_ok := HeightmapCapsuleSweep(&plain, start, start + {0, 1.5, 0}, 0.5, delta)
            cb, cb_ok := HeightmapCapsuleSweep(&fast, start, start + {0, 1.5, 0}, 0.5, delta)
            testing.expectf(t, ca_ok == cb_ok && (!ca_ok || (ca.t == cb.t && (ca.t == 0 || ca.point == cb.point))), "capsule %v %v: %v %v against %v %v", start, delta, ca_ok, ca.t, cb_ok, cb.t)
            box: geo.Obb = {start, {0.8, 0.5, 1.1}, {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}}
            xa, xa_ok := HeightmapBoxSweep(&plain, box, delta)
            xb, xb_ok := HeightmapBoxSweep(&fast, box, delta)
            testing.expectf(t, xa_ok == xb_ok && (!xa_ok || (xa.t == xb.t && (xa.t == 0 || xa.point == xb.point))), "box %v %v: %v %v against %v %v", start, delta, xa_ok, xa.t, xb_ok, xb.t)
        }
    }
}

@(test)
test_the_cells_along_the_path_are_all_the_sweeps_need :: proc(t: ^testing.T) {
    // the reference: every triangle under the box of the move, swept one by one (no block, no row span); the sweeps of the library must find the same first hit
    W, D :: 71, 53
    store: [W * D]f32
    blocks: [2 * 24 * 18]f32
    triangles: [8192]geo.Triangle
    state: rand.Default_Random_State = rand.create(404)
    gen: rand.Generator = rand.default_random_generator(&state)
    for kind in 0 ..< 2 {
        map_: Heightmap
        if kind == 0 { hills(&map_, store[:], W, D) } else { roughMap(&map_, store[:], W, D, 5) }
        if kind == 1 { HeightmapSetBlocks(&map_, blocks[:], 4) }
        top: f32 = 45 if kind == 0 else 7
        for _ in 0 ..< 1500 {
            start: geo.vec3 = {rand.float32_range(-5, 140, gen), rand.float32_range(0, top, gen), rand.float32_range(-5, 105, gen)}
            delta: geo.vec3 = {rand.float32_range(-30, 30, gen), rand.float32_range(-8, 8, gen), rand.float32_range(-30, 30, gen)}
            if HeightmapSphereBlocked(&map_, start, 0.7) { continue }
            // a sphere
            bounds: geo.Box = geo.BoxMerge(geo.SphereBounds({start, 0.7}), geo.SphereBounds({start + delta, 0.7}))
            count := HeightmapTriangles(&map_, bounds, triangles[:])
            best: f32 = 2
            for triangle in triangles[:count] {
                local: geo.Triangle = {triangle.a - start, triangle.b - start, triangle.c - start}
                if h, got := geo.SweepSphereTriangle({{}, 0.7}, delta, local); got { best = min(best, h.t) }
            }
            hit, ok := HeightmapSphereSweep(&map_, start, 0.7, delta)
            testing.expectf(t, ok == (best <= 1) && (!ok || hit.t == best), "sphere %v %v: reference %v, got %v %v", start, delta, best, ok, hit.t)
            // a capsule
            a, b: geo.vec3 = start, start + {0, 1.5, 0}
            if HeightmapCapsuleBlocked(&map_, a, b, 0.5) { continue }
            bounds = geo.BoxMerge(geo.CapsuleBounds({a, b, 0.5}), geo.CapsuleBounds({a + delta, b + delta, 0.5}))
            count = HeightmapTriangles(&map_, bounds, triangles[:])
            best = 2
            for triangle in triangles[:count] {
                local: geo.Triangle = {triangle.a - a, triangle.b - a, triangle.c - a}
                if h, got := geo.SweepCapsuleTriangle({{}, b - a, 0.5}, delta, local); got { best = min(best, h.t) }
            }
            chit, cok := HeightmapCapsuleSweep(&map_, a, b, 0.5, delta)
            testing.expectf(t, cok == (best <= 1) && (!cok || chit.t == best), "capsule %v %v: reference %v, got %v %v", start, delta, best, cok, chit.t)
            // a box that turns with the seed of the move
            axes: [3]geo.vec3 = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}
            if kind == 1 { axes = {{0.8, 0, 0.6}, {0, 1, 0}, {-0.6, 0, 0.8}} }
            box: geo.Obb = {start, {0.8, 0.5, 1.1}, axes}
            if _, touching := HeightmapBoxContact(&map_, box); touching { continue }
            bounds = geo.BoxMerge(geo.ObbBounds(box), geo.ObbBounds({box.centre + delta, box.half, box.axes}))
            count = HeightmapTriangles(&map_, bounds, triangles[:])
            best = 2
            local_box: geo.Obb = box
            local_box.centre = {}
            for triangle in triangles[:count] {
                local: geo.Triangle = {triangle.a - start, triangle.b - start, triangle.c - start}
                if h, got := geo.SweepObbTriangle(local_box, delta, local); got { best = min(best, h.t) }
            }
            xhit, xok := HeightmapBoxSweep(&map_, box, delta)
            testing.expectf(t, xok == (best <= 1) && (!xok || xhit.t == best), "box %v %v: reference %v, got %v %v", start, delta, best, xok, xhit.t)
        }
    }
}

@(test)
test_a_second_block_level_gives_the_same_answers :: proc(t: ^testing.T) {
    // the coarse level over blocks of blocks: every ray equals the plain one to the bit, also after HeightmapSet widened it and after a Refresh
    W, D :: 121, 83
    store: [W * D]f32
    plain, fast: Heightmap
    hills(&plain, store[:], W, D)
    blocks: [2 * 60 * 42 + 2 * 30 * 21]f32
    fast = plain
    testing.expect(t, HeightmapBlocksSize(&fast, 2, 2) <= len(blocks))
    state: rand.Default_Random_State = rand.create(77)
    gen: rand.Generator = rand.default_random_generator(&state)
    for config in ([][2]int{{2, 2}, {4, 3}, {8, 4}, {3, 5}}) {
        HeightmapSetBlocks(&fast, blocks[:], config.x, config.y)
        for round in 0 ..< 2 {
            if round == 1 {
                // a spike written with Set must be found through both levels
                HeightmapSet(&plain, 77, 41, 90)
                HeightmapSet(&fast, 77, 41, 90)
            }
            for _ in 0 ..< 2000 {
                origin: geo.vec3 = {rand.float32_range(-30, 250, gen), rand.float32_range(-10, 120, gen), rand.float32_range(-30, 180, gen)}
                direction: geo.vec3
                for {
                    direction = {rand.float32_range(-1, 1, gen), rand.float32_range(-0.3, 0.3, gen), rand.float32_range(-1, 1, gen)}
                    if l := linalg.length(direction); l > 0.1 { direction /= l; break }
                }
                a, a_ok := HeightmapRaycast(&plain, {origin, direction})
                b, b_ok := HeightmapRaycast(&fast, {origin, direction})
                testing.expectf(t, sameHit(a, b, a_ok, b_ok), "levels %v round %v: ray %v %v: %v %v against %v %v", config, round, origin, direction, a_ok, a.t, b_ok, b.t)
            }
        }
        // back to the start for the next configuration
        HeightmapSet(&plain, 77, 41, 30)
        HeightmapSet(&fast, 77, 41, 30)
        HeightmapRefresh(&plain)
        HeightmapRefresh(&fast)
    }
}

@(test)
test_the_second_level_costs_little_on_a_huge_map :: proc(t: ^testing.T) {
    W, D :: 2049, 2049
    store: []f32 = make([]f32, W * D)
    defer delete(store)
    one_level: []f32 = make([]f32, HEIGHTMAP_BIG_BLOCKS)
    defer delete(one_level)
    two_levels: []f32 = make([]f32, HEIGHTMAP_BIG_BLOCKS * 2)
    defer delete(two_levels)
    a, b: Heightmap
    hills(&a, store, W, D)
    // lower hills, so a ray at 37 sees the whole map from above: the cost is the walk over the blocks
    for &h in store { h = 30 + (h - 30) * 0.3 }
    HeightmapRefresh(&a)
    b = a
    HeightmapSetBlocks(&a, one_level, 8)
    HeightmapSetBlocks(&b, two_levels, 8, 8)
    RAYS :: 500
    sink: f32
    // The best of a few runs of each: one run on a loaded or slow computer can be several times its quiet time
    // and the test compares two such times.
    one, two: time.Duration = max(time.Duration), max(time.Duration)
    for _ in 0 ..< 3 {
        state: rand.Default_Random_State = rand.create(9)
        gen: rand.Generator = rand.default_random_generator(&state)
        start: time.Time = time.now()
        for _ in 0 ..< RAYS {
            h, ok := HeightmapRaycast(&a, {{-10, 37, rand.float32_range(0, 4000, gen)}, {1, 0, 0}})
            sink += h.t if ok else 1
        }
        one = min(one, time.since(start))
        state = rand.create(9)
        start = time.now()
        for _ in 0 ..< RAYS {
            h, ok := HeightmapRaycast(&b, {{-10, 37, rand.float32_range(0, 4000, gen)}, {1, 0, 0}})
            sink += h.t if ok else 1
        }
        two = min(two, time.since(start))
    }
    _ = sink
    log.infof("%v rays across 4 km (over most blocks): %v with one block level, %v with two", RAYS, one, two)
    testing.expect(t, two < one * 2)
}

@(private = "file")
HEIGHTMAP_BIG_BLOCKS :: 2 * 257 * 257 + 2 * 33 * 33
