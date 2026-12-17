#+build !js
package bsp3d

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"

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
