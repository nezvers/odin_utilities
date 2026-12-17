#+build !js
package bsp3d

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import gm "../geometry3d"

// The library builds for the web, `core:testing` does not: the tests live here.

Tree :: Bsp3(4096, 4096)

// The 12 triangles of a box with the fronts pointing outward
boxTriangles :: proc(out: []Triangle, at: int, lo, hi: vec3) {
    n: int = at
    for axis in 0 ..< 3 {
        u: int = (axis + 1) % 3
        w: int = (axis + 2) % 3
        for sign in 0 ..< 2 {
            at_axis: f32 = hi[axis] if sign == 1 else lo[axis]
            corners: [4]vec3
            for k in 0 ..< 4 {
                c: vec3
                c[axis] = at_axis
                c[u] = hi[u] if (k == 1 || k == 2) else lo[u]
                c[w] = hi[w] if (k == 2 || k == 3) else lo[w]
                corners[k] = c
            }
            outward: vec3
            outward[axis] = 1 if sign == 1 else -1
            for tri in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
                t: Triangle = {corners[tri[0]], corners[tri[1]], corners[tri[2]]}
                if linalg.dot(linalg.cross(t.b - t.a, t.c - t.a), outward) < 0 { t.b, t.c = t.c, t.b }
                out[n] = t
                n += 1
            }
        }
    }
}

insideBox :: proc(b: [6]f32, p: vec3) -> bool {
    return p.x > b[0] && p.x < b[3] && p.y > b[1] && p.y < b[4] && p.z > b[2] && p.z < b[5]
}

// Ray against a box by the slab method: the distance of the entry, or false
rayBox :: proc(o, d: vec3, b: [6]f32, max_t: f32) -> (t: f32, ok: bool) {
    lo, hi: f32 = 0, max_t
    for axis in 0 ..< 3 {
        if abs(d[axis]) < 1e-9 {
            if o[axis] <= b[axis] || o[axis] >= b[axis + 3] { return 0, false }
            continue
        }
        a: f32 = (b[axis] - o[axis]) / d[axis]
        c: f32 = (b[axis + 3] - o[axis]) / d[axis]
        lo = max(lo, min(a, c))
        hi = min(hi, max(a, c))
    }
    return lo, lo <= hi
}

// Boxes that do not overlap: at most one per cell of a 4 x 3 x 4 field
Scene :: struct {
    boxes:     [48][6]f32,
    count:     int,
    triangles: [48 * 12]Triangle,
}

makeScene :: proc(seed: u64) -> Scene {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(seed)
    scene: Scene
    for cz in 0 ..< 4 {
        for cy in 0 ..< 3 {
            for cx in 0 ..< 4 {
                if rand.float32() < 0.35 { continue }
                lo: vec3 = {f32(cx) * 10 + 0.5 + rand.float32() * 2, f32(cy) * 10 + 0.5 + rand.float32() * 2, f32(cz) * 10 + 0.5 + rand.float32() * 2}
                hi: vec3 = lo + {2 + rand.float32() * 5, 2 + rand.float32() * 5, 2 + rand.float32() * 5}
                scene.boxes[scene.count] = {lo.x, lo.y, lo.z, hi.x, hi.y, hi.z}
                boxTriangles(scene.triangles[:], scene.count * 12, lo, hi)
                scene.count += 1
            }
        }
    }
    return scene
}

@(test)
test_empty_and_one_box :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [128]Triangle
    testing.expect(t, BspBuild(tree, nil, scratch[:]), "empty builds")
    testing.expect(t, !BspPointSolid(tree, {1, 1, 1}), "nothing is solid")
    _, hit := BspRaycast(tree, {0, 0, 0}, {1, 0, 0})
    testing.expect(t, !hit, "nothing to hit")
    tris: [12]Triangle
    boxTriangles(tris[:], 0, {2, 2, 2}, {4, 4, 4})
    scratch2: [12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    testing.expect(t, BspBuild(tree, tris[:], scratch2[:]), "one box")
    testing.expect(t, BspPointSolid(tree, {3, 3, 3}) && !BspPointSolid(tree, {1, 3, 3}) && !BspPointSolid(tree, {3, 5, 3}) && !BspPointSolid(tree, {3, 3, 1}), "inside only")
    h, got := BspRaycast(tree, {0, 3, 3}, {1, 0, 0})
    testing.expect(t, got && math.abs(h.t - 2) < 1e-4 && h.normal == vec3{-1, 0, 0} && math.abs(h.point.x - 2) < 1e-4, "ray hits the left face with its normal")
    h, got = BspRaycast(tree, {3, 3, 3}, {1, 0, 0})
    testing.expect(t, got && h.t == 0, "a ray from inside hits at 0")
    _, got = BspRaycast(tree, {0, 3, 3}, {1, 0, 0}, 1)
    testing.expect(t, !got, "too short")
    testing.expect(t, BspLineOfSight(tree, {0, 0, 0}, {6, 0, 0}) && !BspLineOfSight(tree, {0, 3, 3}, {6, 3, 3}), "line of sight")
    testing.expect(t, BspSphereBlocked(tree, {1.5, 3, 3}, 0.6) && !BspSphereBlocked(tree, {1, 3, 3}, 0.5) && BspSphereBlocked(tree, {3, 3, 3}, 0.1), "sphere")
}

@(test)
test_points_and_rays_match_brute_force :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [48 * 12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    for seed in 1 ..= 4 {
        scene: Scene = makeScene(u64(seed))
        testing.expect(t, BspBuild(tree, scene.triangles[:scene.count * 12], scratch[:]), "builds")
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(u64(seed) + 100)
        for _ in 0 ..< 600 {
            p: vec3 = {rand.float32() * 50 - 5, rand.float32() * 40 - 5, rand.float32() * 50 - 5}
            inside: bool
            for b in scene.boxes[:scene.count] {
                if insideBox(b, p) { inside = true }
            }
            testing.expect(t, BspPointSolid(tree, p) == inside, "point")
            d: vec3 = linalg.normalize0(vec3{rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5})
            if d == {} { continue }
            best: f32 = 1e6
            found: bool
            for b in scene.boxes[:scene.count] {
                if tt, ok := rayBox(p, d, b, 1e6); ok && tt < best { best, found = tt, true }
            }
            h, got := BspRaycast(tree, p, d)
            testing.expect(t, got == found, "ray hit or miss")
            if got && found { testing.expect(t, math.abs(h.t - best) < 1e-2, "ray distance") }
            visible: bool = !(found && best < 12)
            if !inside { testing.expect(t, BspLineOfSight(tree, p, p + d * 12) == visible, "line of sight") }
        }
    }
}

@(test)
test_a_slanted_plane_cuts_triangles :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [24 * SCRATCH_PER_TRIANGLE + 64]Triangle
    // a wedge (a tetrahedron) next to a box: the slanted faces' planes run through the box's faces
    tris: [16]Triangle
    boxTriangles(tris[:], 0, {0, 0, 0}, {4, 4, 4})
    a, b, c, d: vec3 = {-6, -1, 1}, {-6, 6, 1}, {-6, 2, 8}, {-1, 2, 3}
    mesh: [4]Triangle = {{a, c, b}, {a, b, d}, {b, c, d}, {c, a, d}}
    for m, i in mesh {
        // outward: away from the centroid
        centre: vec3 = (a + b + c + d) / 4
        tri: Triangle = m
        if linalg.dot(linalg.cross(tri.b - tri.a, tri.c - tri.a), tri.a - centre) < 0 { tri.b, tri.c = tri.c, tri.b }
        tris[12 + i] = tri
    }
    testing.expect(t, BspBuild(tree, tris[:], scratch[:]), "builds")
    testing.expect(t, BspPointSolid(tree, {2, 2, 2}) && BspPointSolid(tree, {-4, 2, 2}), "both solid")
    testing.expect(t, !BspPointSolid(tree, {-0.5, 2, 6}) && !BspPointSolid(tree, {2, 2, 5}), "outside")
    h, got := BspRaycast(tree, {-12, 2, 2}, {1, 0, 0})
    testing.expect(t, got && h.t > 5.9 && h.t < 6.5, "the wedge is hit first")
}

@(test)
test_running_out_of_room_fails_cleanly :: proc(t: ^testing.T) {
    small: Bsp3(8, 8)
    scratch: [48 * 12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    scene: Scene = makeScene(3)
    testing.expect(t, !BspBuild(&small, scene.triangles[:scene.count * 12], scratch[:]), "too many triangles for the tree")
    testing.expect(t, BspTriangleCount(&small) == 0 && !BspPointSolid(&small, {5, 5, 5}), "left empty")
    tree: ^Tree = new(Tree)
    defer free(tree)
    tiny: [10]Triangle
    testing.expect(t, !BspBuild(tree, scene.triangles[:scene.count * 12], tiny[:]), "scratch too small")
}

Visited :: struct {
    list: [128]Triangle,
    n:    int,
}

collect :: proc(user: rawptr, triangle: Triangle) {
    v: ^Visited = cast(^Visited)user
    v.list[v.n] = triangle
    v.n += 1
}

@(test)
test_visit_goes_near_to_far :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [36 * SCRATCH_PER_TRIANGLE + 64]Triangle
    tris: [36]Triangle
    boxTriangles(tris[:], 0, {0, 0, 0}, {2, 2, 2})
    boxTriangles(tris[:], 12, {10, 0, 0}, {12, 2, 2})
    boxTriangles(tris[:], 24, {20, 0, 0}, {22, 2, 2})
    testing.expect(t, BspBuild(tree, tris[:], scratch[:]), "builds")
    v: ^Visited = new(Visited)
    defer free(v)
    BspVisit(tree, {-5, 1, 1}, v, collect)
    testing.expect(t, v.n == BspTriangleCount(tree), "every piece once")
    first_far, last_near: int = -1, -1
    for i in 0 ..< v.n {
        x: f32 = (v.list[i].a.x + v.list[i].b.x + v.list[i].c.x) / 3
        if x < 3 { last_near = i }
        if x > 19 && first_far < 0 { first_far = i }
    }
    testing.expect(t, last_near < first_far, "near box first")
    back: ^Visited = new(Visited)
    defer free(back)
    BspVisit(tree, {-5, 1, 1}, back, collect, true)
    testing.expect(t, back.n == v.n && back.list[0].a.x > 9, "back to front starts at the far side")
}

@(test)
test_a_sphere_sweep_meets_a_face_an_edge_and_a_corner :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    tris: [12]Triangle
    boxTriangles(tris[:], 0, {4, -2, -2}, {6, 2, 2})
    testing.expect(t, BspBuild(tree, tris[:], scratch[:]), "builds")
    h, ok := BspSphereSweep(tree, {0, 0, 0}, 1, {10, 0, 0})
    testing.expect(t, ok && math.abs(h.t - 0.3) < 1e-4 && h.normal == vec3{-1, 0, 0} && math.abs(h.point.x - 4) < 1e-4, "the face: the centre stops one radius before it")
    _, ok = BspSphereSweep(tree, {0, 0, 0}, 1, {2, 0, 0})
    testing.expect(t, !ok, "too short to reach")
    _, ok = BspSphereSweep(tree, {0, 4, 0}, 1, {10, 0, 0})
    testing.expect(t, !ok, "passes above, 2 clear of the top")
    // the top edge at (4, 2): a sphere flying along x at height 2.5 with radius 1 skims it; at 3.2 it clears it
    _, ok = BspSphereSweep(tree, {0, 2.5, 0}, 1, {10, 0, 0})
    testing.expect(t, ok, "the edge is touched")
    _, ok = BspSphereSweep(tree, {0, 3.2, 0}, 1, {10, 0, 0})
    testing.expect(t, !ok, "the edge is cleared")
    // the corner (4, 2, 2): the contact lies on it, the normal points from it to the centre
    start: vec3 = {0, 3, 3}
    h, ok = BspSphereSweep(tree, start, 1.5, {10, 0, 0})
    centre_at: vec3 = start + vec3{10, 0, 0} * h.t
    testing.expect(t, ok && near(h.point, {4, 2, 2}) && math.abs(linalg.length(centre_at - h.point) - 1.5) < 1e-3, "the corner: the centre is one radius from it")
    // inside a solid and overlapping
    h, ok = BspSphereSweep(tree, {5, 0, 0}, 0.5, {10, 0, 0})
    testing.expect(t, ok && h.t == 0 && h.normal == vec3{}, "inside a solid")
    h, ok = BspSphereSweep(tree, {3.5, 0, 0}, 1, {5, 0, 0})
    testing.expect(t, ok && h.t == 0 && h.normal == vec3{-1, 0, 0}, "touching and moving in")
    _, ok = BspSphereSweep(tree, {3.5, 0, 0}, 1, {-5, 0, 0})
    testing.expect(t, !ok, "touching and moving away")
}

near :: proc(a, b: vec3, tolerance: f32 = 1e-3) -> bool {
    return linalg.length(a - b) <= tolerance
}

// The first contact found by walking the path in small steps and testing the sphere against the boxes: the sweep must agree to within a step
@(test)
test_sphere_sweeps_match_stepping :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [48 * 12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    STEPS :: 1000
    for seed in 1 ..= 3 {
        scene: Scene = makeScene(u64(seed))
        testing.expect(t, BspBuild(tree, scene.triangles[:scene.count * 12], scratch[:]), "builds")
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(u64(seed) + 500)
        for _ in 0 ..< 300 {
            centre: vec3 = {rand.float32() * 50 - 5, rand.float32() * 40 - 5, rand.float32() * 50 - 5}
            radius: f32 = 0.3 + rand.float32() * 1.2
            delta: vec3 = {rand.float32() * 24 - 12, rand.float32() * 24 - 12, rand.float32() * 24 - 12}
            overlaps :: proc(scene: ^Scene, c: vec3, r: f32) -> bool {
                for b in scene.boxes[:scene.count] {
                    if gm.OverlapsSphereBox({c, r}, {{b[0], b[1], b[2]}, {b[3], b[4], b[5]}}) { return true }
                }
                return false
            }
            if overlaps(&scene, centre, radius) { continue }
            first: int = -1
            for k in 1 ..= STEPS {
                if overlaps(&scene, centre + delta * (f32(k) / STEPS), radius) { first = k; break }
            }
            h, ok := BspSphereSweep(tree, centre, radius, delta)
            if first < 0 {
                // a graze between two steps may be found by the sweep: it must then be a hair of a touch
                testing.expect(t, !ok || h.t > 0, "no hit by stepping")
            } else {
                testing.expect(t, ok, "hit by stepping")
                // the sweep is the exact time, stepping the first step that overlaps: the exact time lies in the step before it
                if ok { testing.expectf(t, h.t <= f32(first) / STEPS + 1e-4 && h.t >= f32(first - 1) / STEPS - 3e-3, "time %v, stepping %v", h.t, f32(first) / STEPS) }
            }
        }
    }
}

@(test)
test_a_slide_follows_a_wall_and_a_corner_and_never_enters :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    tris: [12]Triangle
    boxTriangles(tris[:], 0, {4, -20, -20}, {6, 20, 20})                // a wall across x
    testing.expect(t, BspBuild(tree, tris[:], scratch[:]), "builds")
    position, hit := BspSphereSlide(tree, {0, 0, 0}, 1, {10, 0, 5})
    testing.expect(t, hit && math.abs(position.x - 3) < 0.01 && math.abs(position.z - 5) < 0.01, "stops at the wall and keeps the part along it")
    // a long walk against the wall does not get through
    boxTriangles(tris[:], 0, {4, -300, -300}, {6, 300, 300})
    testing.expect(t, BspBuild(tree, tris[:], scratch[:]), "builds again")
    position = {0, 0, 0}
    for _ in 0 ..< 200 {
        position, _ = BspSphereSlide(tree, position, 1, {0.7, 0.1, 0.4})
        testing.expectf(t, position.x < 3.01 && !BspSphereBlocked(tree, position, 0.99), "never inside: %v", position)
    }
}

@(test)
test_capsule_sweeps_match_stepping :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [48 * 12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    STEPS :: 1000
    hits: int
    for seed in 1 ..= 3 {
        scene: Scene = makeScene(u64(seed))
        testing.expect(t, BspBuild(tree, scene.triangles[:scene.count * 12], scratch[:]), "builds")
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(u64(seed) + 900)
        for _ in 0 ..< 250 {
            a: vec3 = {rand.float32() * 50 - 5, rand.float32() * 40 - 5, rand.float32() * 50 - 5}
            b: vec3 = a + linalg.normalize0(vec3{rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5}) * (0.5 + rand.float32() * 2)
            radius: f32 = 0.3 + rand.float32() * 0.9
            delta: vec3 = {rand.float32() * 24 - 12, rand.float32() * 24 - 12, rand.float32() * 24 - 12}
            overlaps :: proc(scene: ^Scene, a, b: vec3, r: f32) -> bool {
                for bx in scene.boxes[:scene.count] {
                    if gm.OverlapsCapsuleBox({a, b, r}, {{bx[0], bx[1], bx[2]}, {bx[3], bx[4], bx[5]}}) { return true }
                }
                return false
            }
            if overlaps(&scene, a, b, radius) { continue }
            first: int = -1
            for k in 1 ..= STEPS {
                f: f32 = f32(k) / STEPS
                if overlaps(&scene, a + delta * f, b + delta * f, radius) { first = k; break }
            }
            h, ok := BspCapsuleSweep(tree, a, b, radius, delta)
            if first < 0 {
                testing.expect(t, !ok || h.t > 0, "no hit by stepping")
            } else {
                testing.expect(t, ok, "hit by stepping")
                if ok {
                    hits += 1
                    testing.expectf(t, h.t <= f32(first) / STEPS + 1e-4 && h.t >= f32(first - 1) / STEPS - 3e-3, "time %v, stepping %v", h.t, f32(first) / STEPS)
                }
            }
        }
    }
    testing.expect(t, hits > 60, "enough paths hit something")
}

@(test)
test_a_capsule_slides_along_a_wall_and_stays_out :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    tris: [12]Triangle
    boxTriangles(tris[:], 0, {4, -100, -100}, {6, 100, 100})
    testing.expect(t, BspBuild(tree, tris[:], scratch[:]), "builds")
    a: vec3 = {0, 0, 0}
    b: vec3 = {0, 1.5, 0}
    moved, hit := BspCapsuleSlide(tree, a, b, 0.5, {10, 0, 5})
    testing.expect(t, hit && math.abs(moved.x - 3.5) < 0.01 && math.abs(moved.z - 5) < 0.01, "stops at the wall and keeps the part along it")
    // (the wall is 200 wide: triangles a thousand times bigger than the capsule lose precision in f32) a tilted capsule leads with its high end, and a long walk never gets through
    a, b = {0, 0, 0}, {0.8, 1.2, 0}
    for _ in 0 ..< 200 {
        m, _ := BspCapsuleSlide(tree, a, b, 0.5, {0.7, 0.1, 0.4})
        a += m
        b += m
        testing.expectf(t, a.x < 5.5 && b.x < 3.51 + 0.8 && !BspSphereBlocked(tree, b, 0.49) && !BspSphereBlocked(tree, a, 0.49), "never inside: %v %v", a, b)
    }
}

@(test)
test_box_sweeps_match_stepping :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [48 * 12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    STEPS :: 1000
    hits: int
    for seed in 1 ..= 3 {
        scene: Scene = makeScene(u64(seed))
        testing.expect(t, BspBuild(tree, scene.triangles[:scene.count * 12], scratch[:]), "builds")
        r: rand.Default_Random_State
        context.random_generator = rand.default_random_generator(&r)
        rand.reset(u64(seed) + 1300)
        for _ in 0 ..< 250 {
            centre: vec3 = {rand.float32() * 50 - 5, rand.float32() * 40 - 5, rand.float32() * 50 - 5}
            half: vec3 = {0.3 + rand.float32() * 0.8, 0.3 + rand.float32() * 0.8, 0.3 + rand.float32() * 0.8}
            // half of the boxes are turned
            mover: gm.Obb = gm.ObbFromBox(gm.BoxFromCentre(centre, half))
            if rand.float32() < 0.5 {
                axis: vec3 = linalg.normalize0(vec3{rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5} + {0, 0.01, 0})
                mover = gm.ObbFromQuaternion(centre, half, linalg.quaternion_angle_axis_f32(rand.float32() * math.TAU, axis))
            }
            delta: vec3 = {rand.float32() * 24 - 12, rand.float32() * 24 - 12, rand.float32() * 24 - 12}
            overlaps :: proc(scene: ^Scene, o: gm.Obb) -> bool {
                for b in scene.boxes[:scene.count] {
                    if gm.OverlapsObbObb(o, gm.ObbFromBox({{b[0], b[1], b[2]}, {b[3], b[4], b[5]}})) { return true }
                }
                return false
            }
            if overlaps(&scene, mover) { continue }
            first: int = -1
            for k in 1 ..= STEPS {
                moved: gm.Obb = mover
                moved.centre += delta * (f32(k) / STEPS)
                if overlaps(&scene, moved) { first = k; break }
            }
            h, ok := BspBoxSweep(tree, mover, delta)
            if first < 0 {
                testing.expect(t, !ok || h.t > 0, "no hit by stepping")
            } else {
                testing.expect(t, ok, "hit by stepping")
                if ok {
                    hits += 1
                    testing.expectf(t, h.t <= f32(first) / STEPS + 1e-4 && h.t >= f32(first - 1) / STEPS - 3e-3, "time %v, stepping %v", h.t, f32(first) / STEPS)
                    testing.expect(t, linalg.dot(h.normal, delta) <= 1e-4, "the normal faces the motion")
                }
            }
        }
    }
    testing.expect(t, hits > 60, "enough boxes were hit")
}

@(test)
test_a_box_slides_along_a_wall_and_stays_out :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    scratch: [12 * SCRATCH_PER_TRIANGLE + 64]Triangle
    tris: [12]Triangle
    boxTriangles(tris[:], 0, {4, -100, -100}, {6, 100, 100})
    testing.expect(t, BspBuild(tree, tris[:], scratch[:]), "builds")
    box: gm.Obb = gm.ObbFromBox(gm.BoxFromCentre({0, 0, 0}, {1, 2, 0.5}))
    moved, hit := BspBoxSlide(tree, box, {10, 0, 5})
    testing.expect(t, hit && math.abs(moved.x - 3) < 0.01 && math.abs(moved.z - 5) < 0.01, "stops at the wall and keeps the part along it")
    // a turned box leads with its corner; a long walk never gets through
    box = gm.ObbFromQuaternion({0, 0, 0}, {1, 2, 0.5}, linalg.quaternion_angle_axis_f32(0.6, {0, 1, 0}))
    for _ in 0 ..< 200 {
        m, _ := BspBoxSlide(tree, box, {0.7, 0.1, 0.4})
        box.centre += m
        for corner in gm.ObbCorners(box) { testing.expectf(t, corner.x < 4.001, "never inside: %v", corner) }
    }
}

// A hair of a triangle as the splitter: a tetrahedron of 4e-3 edges far from the origin, every triangle of it small, so the splitter always is. Its plane is exact for the floats it was
// given, so the tree must still answer as the solid does.
@(test)
test_a_tiny_triangle_as_the_splitter :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    S :: f32(4e-3)
    o: vec3 = {1000, 1000, 1000}
    a, b, c, d: vec3 = o, o + {S, 0, 0}, o + {0, S, 0}, o + {0, 0, S}
    // outward normals: front of (b - a) x (c - a)
    tets: [4]Triangle = {{a, c, b}, {a, b, d}, {a, d, c}, {b, c, d}}
    scratch: [4 * SCRATCH_PER_TRIANGLE + 64]Triangle
    testing.expect(t, BspBuild(tree, tets[:], scratch[:]), "builds")
    centre: vec3 = (a + b + c + d) / 4
    testing.expect(t, BspPointSolid(tree, centre), "the centroid is inside")
    for p in ([]vec3{centre + {0.02, 0, 0}, centre - {0.02, 0, 0}, centre + {0, 0.02, 0}, centre - {0, 0.02, 0}, centre + {0, 0, 0.02}, centre - {0, 0, 0.02}}) {
        testing.expectf(t, !BspPointSolid(tree, p), "%v is outside", p)
    }
    // a ray from outside meets it
    h, ok := BspRaycast(tree, centre + {0.05, 0.001, 0.001}, {-1, 0, 0})
    testing.expect(t, ok && h.t > 0.04 && h.t < 0.06, "the ray hits the near face of the tetrahedron")
}

// Tiny tetrahedra (edges of 2e-3: above the build's smallest triangle `MIN_AREA2`, under the splitter preference `SPLITTER_MIN_AREA2`) among a large box and a smaller one: the build prefers the big planes but the tiny ones must stay right wherever
// the cuts put them, and the big ones must not suffer from the tiny ones' planes
@(test)
test_tiny_tetrahedra_among_large_boxes :: proc(t: ^testing.T) {
    tree: ^Tree = new(Tree)
    defer free(tree)
    S :: f32(2e-3)
    boxes: [6]f32 = {-2, -2, -2, 2, 2, 2}
    small: [6]f32 = {5, -1, -1, 7, 1, 1}
    spots: [3]vec3 = {{0, 4, 0.3}, {3.3, 0.2, -0.4}, {1.1, -3.7, 2.9}} // three tetrahedra in free space between and around the boxes
    triangles: [12 + 12 + 12]Triangle
    boxTriangles(triangles[:], 0, {boxes[0], boxes[1], boxes[2]}, {boxes[3], boxes[4], boxes[5]})
    boxTriangles(triangles[:], 12, {small[0], small[1], small[2]}, {small[3], small[4], small[5]})
    for o, i in spots {
        a, b, c, d: vec3 = o, o + {S, 0, 0}, o + {0, S, 0}, o + {0, 0, S}
        triangles[24 + i * 4 + 0], triangles[24 + i * 4 + 1], triangles[24 + i * 4 + 2], triangles[24 + i * 4 + 3] = {a, c, b}, {a, b, d}, {a, d, c}, {b, c, d}
    }
    scratch: [36 * SCRATCH_PER_TRIANGLE + 64]Triangle
    testing.expect(t, BspBuild(tree, triangles[:], scratch[:]), "builds")
    // the big boxes against the formula
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(31)
    for _ in 0 ..< 3000 {
        p: vec3 = {rand.float32() * 12 - 3, rand.float32() * 10 - 5, rand.float32() * 8 - 4}
        want: bool = insideBox(boxes, p) || insideBox(small, p)
        testing.expectf(t, BspPointSolid(tree, p) == want, "%v: the tree says %v", p, !want)
    }
    // each tetrahedron: its centroid is solid, points 0.02 away are not
    for o in spots {
        centre: vec3 = o + vec3{S, S, S} / 4
        testing.expectf(t, BspPointSolid(tree, centre), "the centroid at %v is solid", o)
        for dir in ([]vec3{{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}}) {
            testing.expectf(t, !BspPointSolid(tree, centre + dir * 0.02), "a point 0.02 from %v is outside", o)
        }
        // a ray along x at the centroid height from outside meets the tetrahedron (before or after the boxes, whatever is nearer)
        h, ok := BspRaycast(tree, centre + vec3{0.5, 0, 0}, {-1, 0, 0})
        testing.expectf(t, ok && h.t > 0.49 && h.t < 0.51, "a ray meets the tetrahedron at %v", o)
    }
}
