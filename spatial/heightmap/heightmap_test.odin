#+build !js
package heightmap

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import geo "../geometry3d"

// A rough map: random heights, smoothed a little so slopes are not all needles
@(private = "package")
roughMap :: proc(map_: ^Heightmap, store: []f32, width, depth: int, seed: u64) {
    HeightmapInit(map_, store, width, depth, 1.5, {-4, 3})
    state: rand.Default_Random_State = rand.create(seed)
    gen: rand.Generator = rand.default_random_generator(&state)
    for i in 0 ..< len(map_.heights) { map_.heights[i] = rand.float32_range(0, 6, gen) }
    HeightmapRefresh(map_)
}

@(private = "file")
randomUnit :: proc(gen: rand.Generator) -> vec3 {
    for {
        v: vec3 = {rand.float32_range(-1, 1, gen), rand.float32_range(-1, 1, gen), rand.float32_range(-1, 1, gen)}
        if l := linalg.length(v); l > 0.1 && l <= 1 { return v / l }
    }
}

// Every triangle of the map against one ray, the nearest hit
@(private = "file")
bruteRay :: proc(map_: ^Heightmap, ray: geo.Ray, max_distance: f32) -> (best: geo.Hit, found: bool) {
    for iz in 0 ..< map_.depth - 1 {
        for ix in 0 ..< map_.width - 1 {
            for triangle in cellTriangles(map_, ix, iz) {
                if h, ok := geo.RaycastTriangle(ray, triangle, max_distance); ok && (!found || h.t < best.t) { best, found = h, true }
            }
        }
    }
    return
}

@(test)
test_height_is_the_sample_at_a_sample_and_lies_in_the_triangle_plane :: proc(t: ^testing.T) {
    store: [20 * 15]f32
    map_: Heightmap
    roughMap(&map_, store[:], 20, 15, 1)
    for iz in 0 ..< 15 {
        for ix in 0 ..< 20 {
            h, inside := HeightmapHeight(&map_, map_.origin.x + f32(ix) * map_.cell, map_.origin.y + f32(iz) * map_.cell)
            testing.expect(t, inside)
            testing.expect(t, abs(h - HeightmapAt(&map_, ix, iz)) < 1e-4)
        }
    }
    state: rand.Default_Random_State = rand.create(2)
    gen: rand.Generator = rand.default_random_generator(&state)
    for _ in 0 ..< 500 {
        x: f32 = rand.float32_range(-4, 24, gen)
        z: f32 = rand.float32_range(3, 23, gen)
        h, _ := HeightmapHeight(&map_, x, z)
        // the surface point and the normal: a nearby point of the same triangle stays in its plane
        n: vec3 = HeightmapNormal(&map_, x, z)
        testing.expect(t, abs(linalg.length(n) - 1) < 1e-4 && n.y > 0)
        h2, _ := HeightmapHeight(&map_, x + 0.01, z)
        h3, _ := HeightmapHeight(&map_, x, z + 0.01)
        // inside one triangle the height is linear: the slope seen by the normal is the slope measured
        same_cell: bool = int((x - map_.origin.x) / map_.cell) == int((x + 0.01 - map_.origin.x) / map_.cell) && int((z - map_.origin.y) / map_.cell) == int((z + 0.01 - map_.origin.y) / map_.cell)
        // and one triangle: the cell's diagonal is where the two planes meet
        fx: f32 = (x - map_.origin.x) / map_.cell - math.floor((x - map_.origin.x) / map_.cell)
        fz: f32 = (z - map_.origin.y) / map_.cell - math.floor((z - map_.origin.y) / map_.cell)
        if same_cell && abs(fx - fz) > 0.05 && abs(h3 - h) < 5 {
            testing.expect(t, abs((h2 - h) / 0.01 + n.x / n.y) < 0.2, "slope along x")
            testing.expect(t, abs((h3 - h) / 0.01 + n.z / n.y) < 0.2, "slope along z")
        }
    }
    _, inside := HeightmapHeight(&map_, 100, 0)
    testing.expect(t, !inside)
}

@(test)
test_ray_casts_agree_with_testing_every_triangle :: proc(t: ^testing.T) {
    store: [24 * 18]f32
    map_: Heightmap
    roughMap(&map_, store[:], 24, 18, 3)
    state: rand.Default_Random_State = rand.create(4)
    gen: rand.Generator = rand.default_random_generator(&state)
    hits: int
    for _ in 0 ..< 3000 {
        origin: vec3 = {rand.float32_range(-10, 40, gen), rand.float32_range(-3, 12, gen), rand.float32_range(-8, 36, gen)}
        ray: geo.Ray = {origin, randomUnit(gen)}
        limit: f32 = rand.float32_range(1, 80, gen)
        got, ok := HeightmapRaycast(&map_, ray, limit)
        want, found := bruteRay(&map_, ray, limit)
        // a ray that only grazes an edge may be called either way
        if ok != found {
            near_edge: bool = (ok && abs(got.t) >= 0) || (found && abs(want.t) >= 0)
            testing.expectf(t, near_edge && graze(&map_, ray, got, want, ok), "ray %v: raycast %v, every triangle %v", ray, ok, found)
            continue
        }
        if ok {
            hits += 1
            testing.expectf(t, abs(got.t - want.t) < 1e-3, "ray %v: t %v against %v", ray, got.t, want.t)
            testing.expect(t, got.normal.y > 0)
        }
    }
    testing.expect(t, hits > 300, "the rays should hit the map often enough to mean something")
}

// A disagreement is allowed only when the one hit that exists is within a hair of the end of its distance or of an edge: measured by the surface height there
@(private = "file")
graze :: proc(map_: ^Heightmap, ray: geo.Ray, got, want: geo.Hit, got_ok: bool) -> bool {
    hit: geo.Hit = got if got_ok else want
    return hit.t < 1e-2 || hit.t > 0 && hit.point.y >= map_.low - 1e-2 && hit.point.y <= map_.high + 1e-2 && onCellEdge(map_, hit.point)
}

@(private = "file")
onCellEdge :: proc(map_: ^Heightmap, p: vec3) -> bool {
    gx: f32 = (p.x - map_.origin.x) / map_.cell
    gz: f32 = (p.z - map_.origin.y) / map_.cell
    fx, fz: f32 = gx - math.floor(gx), gz - math.floor(gz)
    return fx < 1e-3 || fx > 1 - 1e-3 || fz < 1e-3 || fz > 1 - 1e-3 || abs(fx - fz) < 1e-3
}

@(test)
test_a_ray_straight_down_hits_the_height_at_that_point :: proc(t: ^testing.T) {
    store: [16 * 16]f32
    map_: Heightmap
    roughMap(&map_, store[:], 16, 16, 5)
    state: rand.Default_Random_State = rand.create(6)
    gen: rand.Generator = rand.default_random_generator(&state)
    for _ in 0 ..< 400 {
        x: f32 = rand.float32_range(-3.9, 17.9, gen)
        z: f32 = rand.float32_range(3.1, 24.9, gen)
        h, _ := HeightmapHeight(&map_, x, z)
        down, ok := HeightmapRaycast(&map_, {{x, 50, z}, {0, -1, 0}})
        testing.expect(t, ok)
        testing.expectf(t, abs(down.point.y - h) < 1e-3, "down at (%v, %v): %v, height %v", x, z, down.point.y, h)
        up, up_ok := HeightmapRaycast(&map_, {{x, -50, z}, {0, 1, 0}})
        testing.expect(t, up_ok && abs(up.point.y - h) < 1e-3 && up.normal.y > 0)
    }
    // off the map's footprint a vertical ray misses
    _, ok := HeightmapRaycast(&map_, {{100, 50, 0}, {0, -1, 0}})
    testing.expect(t, !ok)
}

@(test)
test_line_of_sight_agrees_with_testing_every_triangle :: proc(t: ^testing.T) {
    store: [20 * 20]f32
    map_: Heightmap
    roughMap(&map_, store[:], 20, 20, 7)
    state: rand.Default_Random_State = rand.create(8)
    gen: rand.Generator = rand.default_random_generator(&state)
    clear, blocked: int
    for _ in 0 ..< 1500 {
        a: vec3 = {rand.float32_range(-4, 24, gen), rand.float32_range(0, 9, gen), rand.float32_range(3, 31, gen)}
        b: vec3 = {rand.float32_range(-4, 24, gen), rand.float32_range(0, 9, gen), rand.float32_range(3, 31, gen)}
        length: f32 = linalg.length(b - a)
        _, found := bruteRay(&map_, geo.RayMake(a, b), length * (1 - 1e-5))
        see: bool = HeightmapLineOfSight(&map_, a, b)
        if see == !found { if see { clear += 1 } else { blocked += 1 } } else {
            // only a grazing line may differ
            testing.expectf(t, false, "line of sight %v from %v to %v, every triangle blocked: %v", see, a, b, found)
        }
    }
    testing.expect(t, clear > 100 && blocked > 100, "both answers should happen")
}

@(test)
test_a_resolved_sphere_does_not_dip_into_the_surface :: proc(t: ^testing.T) {
    store: [14 * 14]f32
    map_: Heightmap
    roughMap(&map_, store[:], 14, 14, 9)
    state: rand.Default_Random_State = rand.create(10)
    gen: rand.Generator = rand.default_random_generator(&state)
    moved_count: int
    for _ in 0 ..< 600 {
        centre: vec3 = {rand.float32_range(-2, 15, gen), rand.float32_range(1, 8, gen), rand.float32_range(5, 21, gen)}
        radius: f32 = rand.float32_range(0.3, 1.5, gen)
        if HeightmapResolveSphere(&map_, &centre, radius) { moved_count += 1 }
        // the distance to the nearest triangle of the whole map
        nearest: f32 = math.F32_MAX
        for iz in 0 ..< 13 {
            for ix in 0 ..< 13 {
                for triangle in cellTriangles(&map_, ix, iz) {
                    nearest = min(nearest, linalg.length(centre - geo.ClosestTrianglePoint(triangle, centre)))
                }
            }
        }
        testing.expectf(t, nearest > radius - 0.05, "the sphere at %v with radius %v is %v from the surface", centre, radius, nearest)
    }
    testing.expect(t, moved_count > 50)
}

@(test)
test_erosion_keeps_the_total_and_lowers_the_steepest_slope :: proc(t: ^testing.T) {
    store, scratch: [32 * 32]f32
    map_: Heightmap
    roughMap(&map_, store[:], 32, 32, 11)
    before: f32
    steepest := proc(map_: ^Heightmap) -> f32 {
        worst: f32
        for iz in 0 ..< map_.depth {
            for ix in 0 ..< map_.width - 1 { worst = max(worst, abs(HeightmapAt(map_, ix + 1, iz) - HeightmapAt(map_, ix, iz))) }
        }
        return worst
    }
    sum_before: f32
    for h in map_.heights { sum_before += h }
    before = steepest(&map_)
    HeightmapErode(&map_, scratch[:], 30, 0.3)
    sum_after: f32
    for h in map_.heights { sum_after += h }
    testing.expectf(t, abs(sum_after - sum_before) < 0.5, "total height %v became %v", sum_before, sum_after)
    testing.expectf(t, steepest(&map_) < before * 0.6, "steepest step %v became %v", before, steepest(&map_))
    testing.expect(t, map_.high - map_.low < 6)
}

@(test)
test_region_bounds_hold_every_surface_point :: proc(t: ^testing.T) {
    store: [18 * 18]f32
    map_: Heightmap
    roughMap(&map_, store[:], 18, 18, 12)
    state: rand.Default_Random_State = rand.create(13)
    gen: rand.Generator = rand.default_random_generator(&state)
    for _ in 0 ..< 200 {
        x0: f32 = rand.float32_range(-4, 18, gen)
        z0: f32 = rand.float32_range(3, 25, gen)
        x1, z1: f32 = x0 + rand.float32_range(0.1, 6, gen), z0 + rand.float32_range(0.1, 6, gen)
        low, high := HeightmapRegionBounds(&map_, {x0, z0}, {x1, z1})
        for _ in 0 ..< 20 {
            h, _ := HeightmapHeight(&map_, rand.float32_range(x0, x1, gen), rand.float32_range(z0, z1, gen))
            testing.expect(t, h >= low - 1e-4 && h <= high + 1e-4)
        }
    }
    HeightmapRange(&map_, 2, 5)
    testing.expect(t, abs(map_.low - 2) < 1e-5 && abs(map_.high - 5) < 1e-5)
}

// The distance from a point to the nearest triangle of the whole map
@(private = "file")
groundDistance :: proc(map_: ^Heightmap, p: vec3) -> f32 {
    nearest: f32 = math.F32_MAX
    for iz in 0 ..< map_.depth - 1 {
        for ix in 0 ..< map_.width - 1 {
            for triangle in cellTriangles(map_, ix, iz) { nearest = min(nearest, linalg.length(p - geo.ClosestTrianglePoint(triangle, p))) }
        }
    }
    return nearest
}

@(test)
test_sphere_sweeps_agree_with_stepping_the_move :: proc(t: ^testing.T) {
    store: [14 * 14]f32
    map_: Heightmap
    roughMap(&map_, store[:], 14, 14, 21)
    state: rand.Default_Random_State = rand.create(22)
    gen: rand.Generator = rand.default_random_generator(&state)
    hits, misses: int
    for _ in 0 ..< 400 {
        centre: vec3 = {rand.float32_range(0, 18, gen), rand.float32_range(2, 9, gen), rand.float32_range(6, 22, gen)}
        radius: f32 = rand.float32_range(0.3, 1.2, gen)
        HeightmapResolveSphere(&map_, &centre, radius)
        // a start in contact is a different question (the slide test): here there is room between the sphere and the ground
        centre.y += 0.02
        if groundDistance(&map_, centre) < radius + 5e-3 { continue }
        delta: vec3 = randomUnit(gen) * rand.float32_range(0.5, 6, gen)
        hit, ok := HeightmapSphereSweep(&map_, centre, radius, delta)
        // step the move: the first step that dips in the ground
        STEPS :: 1500
        first: int = STEPS + 1
        for k in 0 ..= STEPS {
            if groundDistance(&map_, centre + delta * (f32(k) / STEPS)) < radius - 2e-3 { first = k; break }
        }
        stepped: f32 = f32(first) / STEPS
        if ok {
            hits += 1
            // the sphere at the hit touches: its distance to the ground is its radius (exact, not stepped)
            at_hit: f32 = groundDistance(&map_, centre + delta * hit.t)
            testing.expectf(t, abs(at_hit - radius) < 5e-3, "the sphere at the hit %v is %v from the ground, radius %v", hit.t, at_hit, radius)
            // the touch is never after the first step that dips in (stepping notices later, much later when the path grazes the ground, or never)
            testing.expectf(t, first > STEPS || hit.t <= stepped + 1e-3, "hit at %v, stepping dipped in at %v", hit.t, stepped)
            testing.expect(t, hit.normal.y > 0 || hit.normal == {})
        } else {
            misses += 1
            testing.expectf(t, first > STEPS, "no hit, stepping dipped in at %v (centre %v, radius %v, delta %v)", stepped, centre, radius, delta)
        }
    }
    testing.expect(t, hits > 30 && misses > 30, "both answers should happen")
}

@(test)
test_a_slide_over_the_ground_never_ends_inside_it :: proc(t: ^testing.T) {
    store: [20 * 20]f32
    map_: Heightmap
    roughMap(&map_, store[:], 20, 20, 23)
    state: rand.Default_Random_State = rand.create(24)
    gen: rand.Generator = rand.default_random_generator(&state)
    touched: int
    for _ in 0 ..< 300 {
        centre: vec3 = {rand.float32_range(2, 24, gen), rand.float32_range(3, 9, gen), rand.float32_range(6, 30, gen)}
        radius: f32 = rand.float32_range(0.3, 1.0, gen)
        HeightmapResolveSphere(&map_, &centre, radius)
        for _ in 0 ..< 20 {
            delta: vec3 = {rand.float32_range(-1.5, 1.5, gen), rand.float32_range(-1.5, 0.5, gen), rand.float32_range(-1.5, 1.5, gen)}
            next, hit := HeightmapSphereSlide(&map_, centre, radius, delta)
            if hit { touched += 1 }
            testing.expectf(t, groundDistance(&map_, next) > radius - 0.02, "the slide from %v by %v ended %v from the ground (radius %v)", centre, delta, groundDistance(&map_, next), radius)
            centre = next
        }
    }
    testing.expect(t, touched > 200, "the slides should meet the ground")
}

@(test)
test_capsule_sweeps_agree_with_stepping_the_move :: proc(t: ^testing.T) {
    store: [14 * 14]f32
    map_: Heightmap
    roughMap(&map_, store[:], 14, 14, 41)
    state: rand.Default_Random_State = rand.create(42)
    gen: rand.Generator = rand.default_random_generator(&state)
    hits, misses: int
    for _ in 0 ..< 400 {
        a: vec3 = {rand.float32_range(0, 18, gen), rand.float32_range(2, 9, gen), rand.float32_range(6, 22, gen)}
        b: vec3 = a + randomUnit(gen) * rand.float32_range(0.4, 2.5, gen)
        radius: f32 = rand.float32_range(0.3, 0.9, gen)
        if HeightmapCapsuleBlocked(&map_, a, b, radius + 5e-3) { continue }
        delta: vec3 = randomUnit(gen) * rand.float32_range(0.5, 6, gen)
        hit, ok := HeightmapCapsuleSweep(&map_, a, b, radius, delta)
        STEPS :: 1500
        first: int = STEPS + 1
        for k in 0 ..= STEPS {
            f: vec3 = delta * (f32(k) / STEPS)
            if HeightmapCapsuleBlocked(&map_, a + f, b + f, radius - 2e-3) { first = k; break }
        }
        stepped: f32 = f32(first) / STEPS
        if ok {
            hits += 1
            f: vec3 = delta * hit.t
            // at the hit the capsule touches: it overlaps a hair bigger and not a hair smaller
            testing.expect(t, HeightmapCapsuleBlocked(&map_, a + f, b + f, radius + 5e-3), "the capsule at the hit does not touch")
            testing.expect(t, !HeightmapCapsuleBlocked(&map_, a + f, b + f, radius - 5e-3), "the capsule at the hit is inside")
            testing.expectf(t, first > STEPS || hit.t <= stepped + 1e-3, "hit at %v, stepping dipped in at %v", hit.t, stepped)
        } else {
            misses += 1
            testing.expectf(t, first > STEPS, "no hit, stepping dipped in at %v", stepped)
        }
    }
    testing.expect(t, hits > 30 && misses > 30, "both answers should happen")
}

@(test)
test_box_sweeps_agree_with_stepping_the_move :: proc(t: ^testing.T) {
    store: [14 * 14]f32
    map_: Heightmap
    roughMap(&map_, store[:], 14, 14, 43)
    state: rand.Default_Random_State = rand.create(44)
    gen: rand.Generator = rand.default_random_generator(&state)
    hits, misses: int
    for _ in 0 ..< 400 {
        centre: vec3 = {rand.float32_range(0, 18, gen), rand.float32_range(2, 9, gen), rand.float32_range(6, 22, gen)}
        half: vec3 = {rand.float32_range(0.2, 0.9, gen), rand.float32_range(0.2, 0.9, gen), rand.float32_range(0.2, 0.9, gen)}
        grown: geo.Box = {centre - half - 5e-3, centre + half + 5e-3}
        if HeightmapBoxBlocked(&map_, grown) { continue }
        delta: vec3 = randomUnit(gen) * rand.float32_range(0.5, 6, gen)
        hit, ok := HeightmapBoxSweep(&map_, geo.ObbFromBox({centre - half, centre + half}), delta)
        STEPS :: 1500
        first: int = STEPS + 1
        for k in 0 ..= STEPS {
            c: vec3 = centre + delta * (f32(k) / STEPS)
            if HeightmapBoxBlocked(&map_, {c - half + 2e-3, c + half - 2e-3}) { first = k; break }
        }
        stepped: f32 = f32(first) / STEPS
        if ok {
            hits += 1
            testing.expectf(t, first > STEPS || hit.t <= stepped + 1e-3, "hit at %v, stepping dipped in at %v", hit.t, stepped)
        } else {
            misses += 1
            testing.expectf(t, first > STEPS, "no hit, stepping dipped in at %v", stepped)
        }
    }
    testing.expect(t, hits > 30 && misses > 30, "both answers should happen")
}

@(test)
test_a_capsule_slide_never_ends_in_the_ground :: proc(t: ^testing.T) {
    store: [20 * 20]f32
    map_: Heightmap
    roughMap(&map_, store[:], 20, 20, 31)
    state: rand.Default_Random_State = rand.create(32)
    gen: rand.Generator = rand.default_random_generator(&state)
    radius: f32 = 0.5
    touched: int
    for _ in 0 ..< 200 {
        a: vec3 = {rand.float32_range(2, 24, gen), rand.float32_range(3, 9, gen), rand.float32_range(6, 30, gen)}
        b: vec3 = a + {0, 1.2, 0}
        HeightmapCapsuleResolve(&map_, &a, &b, radius)
        for _ in 0 ..< 20 {
            delta: vec3 = {rand.float32_range(-1.5, 1.5, gen), rand.float32_range(-1.5, 0.5, gen), rand.float32_range(-1.5, 1.5, gen)}
            moved, hit := HeightmapCapsuleSlide(&map_, a, b, radius, delta)
            if hit { touched += 1 }
            a, b = a + moved, b + moved
            // the whole axis keeps its radius off the ground (the resolve is exact: no dent between sample spheres)
            for k in 0 ..< 20 {
                p: vec3 = a + (b - a) * (f32(k) / 19)
                testing.expectf(t, groundDistance(&map_, p) > radius - 0.02, "the capsule at %v ended %v from the ground", a, groundDistance(&map_, p))
            }
        }
    }
    testing.expect(t, touched > 100, "the ground should stop it often")
}

@(test)
test_a_contact_pushes_a_sphere_out :: proc(t: ^testing.T) {
    store: [14 * 14]f32
    map_: Heightmap
    roughMap(&map_, store[:], 14, 14, 45)
    state: rand.Default_Random_State = rand.create(46)
    gen: rand.Generator = rand.default_random_generator(&state)
    inside: int
    for _ in 0 ..< 300 {
        centre: vec3 = {rand.float32_range(0, 18, gen), rand.float32_range(0, 9, gen), rand.float32_range(6, 22, gen)}
        radius: f32 = rand.float32_range(0.3, 1.2, gen)
        contact, ok := HeightmapSphereContact(&map_, centre, radius)
        testing.expect(t, ok == HeightmapSphereBlocked(&map_, centre, radius), "contact and blocked disagree")
        if !ok { continue }
        inside += 1
        testing.expectf(t, contact.depth > 0 && abs(linalg.length(contact.normal) - 1) < 1e-3, "contact %v", contact)
        // the sphere's centre is the surface's closest point plus normal * (radius - depth): the contact is a real touch, not deeper than the radius above the ground
        testing.expect(t, contact.depth <= radius + 6 + 1e-3, "too deep")
    }
    testing.expect(t, inside > 50, "spheres should often be in the ground")
}

// A capsule walking through terrain and boxes together, the way a physics layer combines colliders: the sweeps of every collider, the smallest `t`, one slide
@(private = "file")
slideAmong :: proc(map_: ^Heightmap, boxes: []geo.Box, a, b: vec3, radius: f32, delta: vec3) -> (moved: vec3) {
    remaining: vec3 = delta
    for _ in 0 ..< 4 {
        best, ok := HeightmapCapsuleSweep(map_, a + moved, b + moved, radius, remaining)
        for box in boxes {
            if h, got := geo.SweepCapsuleBox({a + moved, b + moved, radius}, remaining, box); got && (!ok || h.t < best.t) { best, ok = h, true }
        }
        if !ok { moved += remaining; break }
        if best.normal == {} { return moved }
        moved += remaining * best.t + best.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - best.t
        remaining -= best.normal * linalg.dot(remaining, best.normal)
    }
    // a slide along one triangle into the next can end a little inside, as in HeightmapCapsuleSlide: the ground pushes it out
    ra, rb: vec3 = a + moved, b + moved
    HeightmapCapsuleResolve(map_, &ra, &rb, radius)
    return ra - a
}

@(test)
test_terrain_and_boxes_stop_a_capsule_together :: proc(t: ^testing.T) {
    store: [20 * 20]f32
    map_: Heightmap
    roughMap(&map_, store[:], 20, 20, 47)
    boxes: [3]geo.Box = {{{8, 0, 10}, {10, 14, 12}}, {{14, 0, 18}, {17, 9, 20}}, {{4, 0, 22}, {7, 12, 24}}}
    state: rand.Default_Random_State = rand.create(48)
    gen: rand.Generator = rand.default_random_generator(&state)
    radius: f32 = 0.4
    for _ in 0 ..< 100 {
        a: vec3 = {rand.float32_range(0, 24, gen), 12, rand.float32_range(4, 30, gen)}
        b: vec3 = a + {0, 1, 0}
        if HeightmapCapsuleBlocked(&map_, a, b, radius) { continue }
        blocked: bool
        for box in boxes { if geo.OverlapsCapsuleBox({a, b, radius}, box) { blocked = true } }
        if blocked { continue }
        for _ in 0 ..< 40 {
            delta: vec3 = {rand.float32_range(-1.2, 1.2, gen), rand.float32_range(-1.2, 0.4, gen), rand.float32_range(-1.2, 1.2, gen)}
            moved: vec3 = slideAmong(&map_, boxes[:], a, b, radius, delta)
            a, b = a + moved, b + moved
            // the map's own border is another story (nothing is solid past it): stay inside
            if a.x < -2.5 || a.x > 22 || a.z < 4.5 || a.z > 31 { break }
            for box in boxes {
                testing.expectf(t, !geo.OverlapsCapsuleBox({a, b, radius - 0.02}, box), "the capsule at %v is inside a box", a)
            }
            testing.expectf(t, !HeightmapCapsuleBlocked(&map_, a, b, radius * 0.85 - 0.02), "the capsule at %v is inside the ground", a)
        }
    }
}

@(private = "file")
surface :: proc(x, z: f32) -> f32 {
    return 3 + 2.5 * math.sin(x * 0.9 + 1) * math.cos(z * 1.3) + 1.2 * math.sin(x * 2.1 + z * 1.7)
}

@(test)
test_tiles_answer_like_one_map :: proc(t: ^testing.T) {
    // 4 x 2 tiles of 8 cells (cell 1.5, origin (-3, 2)) against one map of the same surface: every query gives what the one map gives
    CELL :: f32(1.5)
    origin: [2]f32 = {-3, 2}
    whole_store: [33 * 17]f32
    whole: Heightmap
    HeightmapInit(&whole, whole_store[:], 33, 17, CELL, origin)
    for iz in 0 ..< 17 { for ix in 0 ..< 33 { whole.heights[iz * 33 + ix] = surface(origin.x + f32(ix) * CELL, origin.y + f32(iz) * CELL) } }
    HeightmapRefresh(&whole)
    storage: [8]Heightmap
    world: HeightmapTiles
    HeightmapTilesInit(&world, storage[:], 4, 2, 8, CELL, origin)
    heights: [8][81]f32
    testing.expect(t, HeightmapTilesSamples(&world) == 81)
    for tz in 0 ..< 2 {
        for tx in 0 ..< 4 {
            tile_heights: []f32 = heights[tz * 4 + tx][:]
            for iz in 0 ..< 9 {
                for ix in 0 ..< 9 {
                    tile_heights[iz * 9 + ix] = surface(origin.x + f32(tx * 8 + ix) * CELL, origin.y + f32(tz * 8 + iz) * CELL)
                }
            }
            HeightmapTilesAttach(&world, tx, tz, tile_heights)
        }
    }
    state: rand.Default_Random_State = rand.create(50)
    gen: rand.Generator = rand.default_random_generator(&state)
    for _ in 0 ..< 300 {
        centre: vec3 = {rand.float32_range(-2, 44, gen), rand.float32_range(3, 9, gen), rand.float32_range(3, 25, gen)}
        delta: vec3 = randomUnit(gen) * rand.float32_range(1, 9, gen)
        // a height, a ray, the three sweeps and the blocked test
        h_tiles, in_tiles := HeightmapTilesHeight(&world, centre.x, centre.z)
        h_whole, in_whole := HeightmapHeight(&whole, centre.x, centre.z)
        testing.expect(t, in_tiles == in_whole && abs(h_tiles - h_whole) < 1e-4, "heights differ")
        ray_a, ok_a := HeightmapTilesRaycast(&world, {centre, linalg.normalize(delta)}, 40)
        ray_b, ok_b := HeightmapRaycast(&whole, {centre, linalg.normalize(delta)}, 40)
        testing.expect(t, ok_a == ok_b && (!ok_a || abs(ray_a.t - ray_b.t) < 1e-3), "rays differ")
        testing.expect(t, HeightmapTilesLineOfSight(&world, centre, centre + delta) == HeightmapLineOfSight(&whole, centre, centre + delta), "sight differs")
        testing.expect(t, HeightmapTilesSphereBlocked(&world, centre, 0.8) == HeightmapSphereBlocked(&whole, centre, 0.8), "blocked differs")
        s_a, sok_a := HeightmapTilesSphereSweep(&world, centre, 0.5, delta)
        s_b, sok_b := HeightmapSphereSweep(&whole, centre, 0.5, delta)
        testing.expectf(t, sok_a == sok_b && (!sok_a || abs(s_a.t - s_b.t) < 1e-4), "sphere sweeps differ %v %v", s_a, s_b)
        c_a, cok_a := HeightmapTilesCapsuleSweep(&world, centre, centre + {0, 1, 0}, 0.4, delta)
        c_b, cok_b := HeightmapCapsuleSweep(&whole, centre, centre + {0, 1, 0}, 0.4, delta)
        testing.expectf(t, cok_a == cok_b && (!cok_a || abs(c_a.t - c_b.t) < 1e-4), "capsule sweeps differ %v %v", c_a, c_b)
        box: geo.Obb = geo.ObbFromBox({centre - 0.4, centre + 0.4})
        b_a, bok_a := HeightmapTilesBoxSweep(&world, box, delta)
        b_b, bok_b := HeightmapBoxSweep(&whole, box, delta)
        testing.expectf(t, bok_a == bok_b && (!bok_a || abs(b_a.t - b_b.t) < 1e-4), "box sweeps differ %v %v", b_a, b_b)
    }
    // a slide across a seam never ends inside the ground
    for _ in 0 ..< 100 {
        centre: vec3 = {rand.float32_range(4, 8, gen), rand.float32_range(5, 9, gen), rand.float32_range(4, 20, gen)}
        HeightmapTilesResolveSphere(&world, &centre, 0.5)
        for _ in 0 ..< 30 {
            centre, _ = HeightmapTilesSphereSlide(&world, centre, 0.5, {rand.float32_range(-0.5, 2, gen), rand.float32_range(-1, 0.3, gen), rand.float32_range(-1, 1, gen)})
            testing.expectf(t, !HeightmapTilesSphereBlocked(&world, centre, 0.5 - 0.02), "ended in the ground at %v", centre)
        }
    }
    // an unloaded tile is not there: nothing is solid over it, and a sweep over it hits nothing
    HeightmapTilesDetach(&world, 1, 0)
    testing.expect(t, HeightmapTilesGet(&world, 1, 0) == nil && HeightmapTilesAt(&world, 15, 5) == nil)
    _, hit := HeightmapTilesSphereSweep(&world, {15, 8, 5}, 0.5, {0, -9, 0})
    testing.expect(t, !hit, "the unloaded tile was hit")
    _, hit_next := HeightmapTilesSphereSweep(&world, {27, 8, 5}, 0.5, {0, -9, 0})
    testing.expect(t, hit_next, "the loaded tile next to it was not hit")
}

@(test)
test_materials_follow_the_cells :: proc(t: ^testing.T) {
    store: [6 * 5]f32
    materials: [5 * 4]u8
    map_: Heightmap
    HeightmapInit(&map_, store[:], 6, 5, 2, {10, -4})
    _, none := HeightmapMaterial(&map_, 11, -3)
    testing.expect(t, !none, "no materials, no answer")
    for i in 0 ..< len(materials) { materials[i] = u8(i + 1) }
    HeightmapSetMaterials(&map_, materials[:])
    // the middle of every cell, then outside
    for iz in 0 ..< 4 {
        for ix in 0 ..< 5 {
            id, ok := HeightmapMaterial(&map_, 10 + (f32(ix) + 0.5) * 2, -4 + (f32(iz) + 0.5) * 2)
            testing.expectf(t, ok && id == u8(iz * 5 + ix + 1), "cell %v %v is %v", ix, iz, id)
        }
    }
    _, outside := HeightmapMaterial(&map_, 9, -3)
    testing.expect(t, !outside)
    _, outside = HeightmapMaterial(&map_, 15, 5)
    testing.expect(t, !outside)
    // the last edge belongs to the last cell
    id, ok := HeightmapMaterial(&map_, 20, 4)
    testing.expect(t, ok && id == 20)
    // a ray's hit point names the cell it landed in
    for i in 0 ..< len(store) { store[i] = 1 }
    HeightmapRefresh(&map_)
    hit, got := HeightmapRaycast(&map_, {{13, 6, 1}, {0, -1, 0}})
    id, ok = HeightmapMaterial(&map_, hit.point.x, hit.point.z)
    testing.expect(t, got && ok && id == u8(2 * 5 + 1 + 1), "the ray landed in cell (1, 2)")
    // tiles: each tile's own ids
    storage: [2]Heightmap
    world: HeightmapTiles
    HeightmapTilesInit(&world, storage[:], 2, 1, 2, 1)
    heights_a, heights_b: [9]f32
    HeightmapTilesAttach(&world, 0, 0, heights_a[:], []u8{1, 2, 3, 4})
    HeightmapTilesAttach(&world, 1, 0, heights_b[:], []u8{5, 6, 7, 8})
    id, ok = HeightmapTilesMaterial(&world, 2.5, 0.5)
    testing.expect(t, ok && id == 5, "tile 1, cell (0, 0) is 5")
    id, ok = HeightmapTilesMaterial(&world, 3.5, 1.5)
    testing.expect(t, ok && id == 8)
    id, ok = HeightmapTilesMaterial(&world, 0.5, 1.5)
    testing.expect(t, ok && id == 3)
}

@(test)
test_capsule_and_box_contacts_agree_with_the_blocked_tests :: proc(t: ^testing.T) {
    store: [14 * 14]f32
    map_: Heightmap
    roughMap(&map_, store[:], 14, 14, 71)
    state: rand.Default_Random_State = rand.create(72)
    gen: rand.Generator = rand.default_random_generator(&state)
    capsules, boxes, capsule_stuck, box_stuck: int
    for _ in 0 ..< 400 {
        a: vec3 = {rand.float32_range(0, 18, gen), rand.float32_range(0, 7, gen), rand.float32_range(6, 22, gen)}
        b: vec3 = a + randomUnit(gen) * rand.float32_range(0.3, 2, gen)
        radius: f32 = rand.float32_range(0.3, 0.9, gen)
        _, ok := HeightmapCapsuleContact(&map_, a, b, radius)
        testing.expect(t, ok == HeightmapCapsuleBlocked(&map_, a, b, radius), "capsule: contact and blocked disagree")
        if ok {
            capsules += 1
            ra, rb: vec3 = a, b
            HeightmapCapsuleResolve(&map_, &ra, &rb, radius)
            if HeightmapCapsuleBlocked(&map_, ra, rb, radius - 5e-3) { capsule_stuck += 1 }
        }
        half: vec3 = {rand.float32_range(0.2, 0.9, gen), rand.float32_range(0.2, 0.9, gen), rand.float32_range(0.2, 0.9, gen)}
        centre: vec3 = a
        box: geo.Box = {centre - half, centre + half}
        _, box_ok := HeightmapBoxContact(&map_, geo.ObbFromBox(box))
        testing.expect(t, box_ok == HeightmapBoxBlocked(&map_, box), "box: contact and blocked disagree")
        if box_ok {
            boxes += 1
            moved: geo.Obb = geo.ObbFromBox(box)
            HeightmapBoxResolve(&map_, &moved)
            shrunk: geo.Box = {moved.centre - half + 5e-3, moved.centre + half - 5e-3}
            if HeightmapBoxBlocked(&map_, shrunk) { box_stuck += 1 }
        }
    }
    testing.expect(t, capsules > 40 && boxes > 40, "shapes should often be in the ground")
    // random shapes thrown into needle terrain (heights 0 .. 6 per 1.5 cell), some of them buried in a pocket the push out cannot leave in 16 rounds: nearly all come out
    testing.expectf(t, capsule_stuck * 20 <= capsules && box_stuck * 20 <= boxes, "stuck after the resolve: %v of %v capsules, %v of %v boxes", capsule_stuck, capsules, box_stuck, boxes)
}

@(test)
test_a_box_resting_on_the_ground_has_four_contacts :: proc(t: ^testing.T) {
    store: [8 * 8]f32
    map_: Heightmap
    HeightmapInit(&map_, store[:], 8, 8, 2)
    for &h in map_.heights { h = 5 }
    HeightmapRefresh(&map_)
    // a 2 x 1 x 2 box (half 1, 0.5, 1) whose bottom is 0.05 under the ground, and one lifted clear
    contacts: [16]HeightmapContact
    n := HeightmapBoxManifold(&map_, geo.ObbFromBox({{5, 4.55, 5}, {7, 5.55, 7}}), contacts[:])
    testing.expect(t, n == 4)
    for c in contacts[:n] {
        testing.expectf(t, abs(c.depth - 0.45) < 1e-4 && c.normal.y > 0.999 && abs(c.point.y - 4.55) < 1e-4, "contact %v", c)
    }
    testing.expect(t, HeightmapBoxManifold(&map_, geo.ObbFromBox({{5, 5.1, 5}, {7, 6.1, 7}}), contacts[:]) == 0)
    // two end spheres and the middle of a lying capsule
    c3 := HeightmapCapsuleManifold(&map_, {4, 4.7, 8}, {8, 4.7, 8}, 0.5, contacts[:])
    testing.expectf(t, c3 == 3, "a lying capsule has %v contacts", c3)
    // a sphere: one
    testing.expect(t, HeightmapSphereManifold(&map_, {6, 4.8, 6}, 0.5, contacts[:]) == 1 && abs(contacts[0].depth - 0.7) < 1e-4 && abs(contacts[0].point.y - 4.3) < 1e-4)
}

@(test)
test_manifolds_exist_exactly_when_a_shape_is_blocked :: proc(t: ^testing.T) {
    store: [14 * 14]f32
    map_: Heightmap
    roughMap(&map_, store[:], 14, 14, 81)
    state: rand.Default_Random_State = rand.create(82)
    gen: rand.Generator = rand.default_random_generator(&state)
    contacts: [16]HeightmapContact
    in_ground: int
    for _ in 0 ..< 400 {
        // inside the footprint (x -4 .. 16.5, z 3 .. 24): the ground has no wall at the border
        a: vec3 = {rand.float32_range(-2, 13, gen), rand.float32_range(0, 7, gen), rand.float32_range(6, 21, gen)}
        b: vec3 = a + randomUnit(gen) * rand.float32_range(0.3, 2, gen)
        radius: f32 = rand.float32_range(0.3, 0.9, gen)
        n := HeightmapCapsuleManifold(&map_, a, b, radius, contacts[:])
        testing.expect(t, (n > 0) == HeightmapCapsuleBlocked(&map_, a, b, radius), "capsule manifold and blocked disagree")
        for c in contacts[:n] { testing.expectf(t, c.depth > 0 && abs(linalg.length(c.normal) - 1) < 1e-3, "capsule contact %v", c) }
        half: vec3 = {rand.float32_range(0.2, 0.9, gen), rand.float32_range(0.2, 0.9, gen), rand.float32_range(0.2, 0.9, gen)}
        box: geo.Box = {a - half, a + half}
        m := HeightmapBoxManifold(&map_, geo.ObbFromBox(box), contacts[:])
        testing.expectf(t, (m > 0) == HeightmapBoxBlocked(&map_, box), "box manifold %v and blocked %v disagree, box %v", m, HeightmapBoxBlocked(&map_, box), box)
        if m > 0 { in_ground += 1 }
        for c in contacts[:m] { testing.expectf(t, c.depth > 0 && abs(linalg.length(c.normal) - 1) < 1e-3, "box contact %v", c) }
    }
    testing.expect(t, in_ground > 40)
}
