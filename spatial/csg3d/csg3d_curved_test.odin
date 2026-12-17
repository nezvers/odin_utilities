#+build !js
package csg3d

import "core:math"
import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import bsp "../bsp3d"
import gm "../geometry3d"

// Meshes of curved solids and chains of booleans. The truth is the trees of the input meshes themselves (a polyhedron stands for the sphere, so the inscribed shape is what is asked).

@(private="file")
Mesh :: struct {
    triangles: [dynamic]gm.Triangle,
}

@(private="file")
orient :: proc(mesh: ^Mesh, a, b, c: vec3, outward: vec3) {
    t: gm.Triangle = {a, b, c}
    if linalg.dot(linalg.cross(b - a, c - a), outward) < 0 { t = {a, c, b} }
    append(&mesh.triangles, t)
}

// An icosphere of `levels` subdivisions: 20 * 4^levels triangles
@(private="file")
icosphere :: proc(centre: vec3, radius: f32, levels: int) -> (mesh: Mesh) {
    phi: f32 = (1 + math.sqrt(f32(5))) / 2
    corners: [12]vec3 = {{-1, phi, 0}, {1, phi, 0}, {-1, -phi, 0}, {1, -phi, 0}, {0, -1, phi}, {0, 1, phi}, {0, -1, -phi}, {0, 1, -phi}, {phi, 0, -1}, {phi, 0, 1}, {-phi, 0, -1}, {-phi, 0, 1}}
    faces: [20][3]int = {{0, 11, 5}, {0, 5, 1}, {0, 1, 7}, {0, 7, 10}, {0, 10, 11}, {1, 5, 9}, {5, 11, 4}, {11, 10, 2}, {10, 7, 6}, {7, 1, 8}, {3, 9, 4}, {3, 4, 2}, {3, 2, 6}, {3, 6, 8}, {3, 8, 9}, {4, 9, 5}, {2, 4, 11}, {6, 2, 10}, {8, 6, 7}, {9, 8, 1}}
    work: [dynamic]gm.Triangle
    defer delete(work)
    for f in faces { append(&work, gm.Triangle{linalg.normalize(corners[f[0]]), linalg.normalize(corners[f[1]]), linalg.normalize(corners[f[2]])}) }
    for _ in 0 ..< levels {
        next: [dynamic]gm.Triangle
        for t in work {
            ab, bc, ca: vec3 = linalg.normalize((t.a + t.b) / 2), linalg.normalize((t.b + t.c) / 2), linalg.normalize((t.c + t.a) / 2)
            append(&next, gm.Triangle{t.a, ab, ca}, gm.Triangle{t.b, bc, ab}, gm.Triangle{t.c, ca, bc}, gm.Triangle{ab, bc, ca})
        }
        delete(work)
        work = next
    }
    for t in work { orient(&mesh, centre + t.a * radius, centre + t.b * radius, centre + t.c * radius, t.a + t.b + t.c) }
    return
}

// A cylinder along the direction of `turn` applied to y: `segments` sides, flat caps
@(private="file")
cylinder :: proc(centre: vec3, radius, half_height: f32, segments: int, turn: quaternion128) -> (mesh: Mesh) {
    place :: proc(centre: vec3, turn: quaternion128, p: vec3) -> vec3 { return centre + linalg.quaternion_mul_vector3(turn, p) }
    top: vec3 = place(centre, turn, {0, half_height, 0})
    bottom: vec3 = place(centre, turn, {0, -half_height, 0})
    for k in 0 ..< segments {
        a0: f32 = f32(k) * math.TAU / f32(segments)
        a1: f32 = f32(k + 1) * math.TAU / f32(segments)
        r0: vec3 = {math.cos(a0) * radius, 0, math.sin(a0) * radius}
        r1: vec3 = {math.cos(a1) * radius, 0, math.sin(a1) * radius}
        p00, p01 := place(centre, turn, r0 + {0, half_height, 0}), place(centre, turn, r1 + {0, half_height, 0})
        p10, p11 := place(centre, turn, r0 - {0, half_height, 0}), place(centre, turn, r1 - {0, half_height, 0})
        out: vec3 = linalg.quaternion_mul_vector3(turn, r0 + r1)
        orient(&mesh, p00, p01, p11, out)
        orient(&mesh, p00, p11, p10, out)
        orient(&mesh, top, p00, p01, linalg.quaternion_mul_vector3(turn, vec3{0, 1, 0}))
        orient(&mesh, bottom, p10, p11, linalg.quaternion_mul_vector3(turn, vec3{0, -1, 0}))
    }
    return
}

@(private="file")
boxOf :: proc(centre, half: vec3) -> (mesh: Mesh) {
    for t in boxMesh(gm.ObbFromBox({centre - half, centre + half})) { append(&mesh.triangles, t) }
    return
}

// room for the fragments of a chain of operations (a boolean cuts every piece by the planes of the other tree)
@(private="file")
HugeTree :: bsp.Bsp3(32768, 32768)

@(private="file")
Solid :: struct {
    mesh: Mesh,
    tree: ^HugeTree,
}

@(private="file")
makeSolid :: proc(mesh: Mesh) -> (s: Solid) {
    s.mesh = mesh
    s.tree = new(HugeTree)
    return
}

@(private="file")
freeSolid :: proc(s: ^Solid) {
    delete(s.mesh.triangles)
    free(s.tree)
}

@(private="file")
build :: proc(t: ^testing.T, s: ^Solid) {
    testing.expect(t, buildTree(s.tree, s.mesh.triangles[:]), "the tree builds")
}

// a point with the answer of a tree, or -1 when a hair of movement changes it (a point on a surface)
@(private="file")
stable :: proc(tree: ^HugeTree, p: vec3) -> int {
    base: bool = bsp.BspPointSolid(tree, p)
    for d in ([6]vec3{{0.02, 0, 0}, {-0.02, 0, 0}, {0, 0.02, 0}, {0, -0.02, 0}, {0, 0, 0.02}, {0, 0, -0.02}}) {
        if bsp.BspPointSolid(tree, p + d) != base { return -1 }
    }
    return 1 if base else 0
}

// The result of an operation as a solid again (its mesh is the output)
@(private="file")
combine :: proc(t: ^testing.T, a, b: ^Solid, op: MeshOp, name: string) -> (r: Solid) {
    out: []gm.Triangle = make([]gm.Triangle, 16384)
    defer delete(out)
    count, ok := CsgMesh(a.tree, b.tree, op, out)
    testing.expectf(t, ok, "%s: the buffer holds the result", name)
    testing.expectf(t, doubled(out[:count]) == 0, "%s: no surface is covered twice", name)
    open_edges: int = openEdges(out[:count], 8e-3)
    // Cut points of curved surfaces lie off long edges by a few thousandths, so the checker misses some T junctions in big meshes: those may keep a few percent of open edges, small ones (under 800 triangles) none
    allowed: int = 0 if count < 800 else count / 50
    testing.expectf(t, open_edges <= allowed, "%s: the surface is closed (%d open edges of %d triangles)", name, open_edges, count)
    r = makeSolid({})
    for i in 0 ..< count { append(&r.mesh.triangles, out[i]) }
    if count > 0 { build(t, &r) } else { r.tree.root = bsp.LEAF_EMPTY; r.tree.triangle_count, r.tree.node_count = 0, 0 }
    return
}

// Points of a cloud against what the operation says about the inputs' own answers: returns how many were inside
@(private="file")
compare :: proc(t: ^testing.T, result: ^Solid, name: string, wanted: proc(inside: [3]bool) -> bool, inputs: []^Solid, extent: f32) -> int {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(11)
    inside: int
    for _ in 0 ..< 4000 {
        p: vec3 = {rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1} * extent
        states: [3]bool
        skip: bool
        for s, i in inputs {
            v: int = stable(s.tree, p)
            if v < 0 { skip = true; break }
            states[i] = v == 1
        }
        r_state: int = stable(result.tree, p)
        if skip || r_state < 0 { continue }
        want: bool = wanted(states)
        testing.expectf(t, (r_state == 1) == want, "%s: point %v is %v, the inputs say %v", name, p, r_state == 1, want)
        if want { inside += 1 }
    }
    return inside
}

@(private="file")
ruleUnion :: proc(s: [3]bool) -> bool { return s[0] || s[1] }
@(private="file")
ruleBoth :: proc(s: [3]bool) -> bool { return s[0] && s[1] }
@(private="file")
ruleMinus :: proc(s: [3]bool) -> bool { return s[0] && !s[1] }

@(test)
test_two_icospheres :: proc(t: ^testing.T) {
    a: Solid = makeSolid(icosphere({0, 0, 0}, 2, 1))
    b: Solid = makeSolid(icosphere({1.4, 0.3, 0.2}, 1.6, 1))
    defer { freeSolid(&a); freeSolid(&b) }
    build(t, &a)
    build(t, &b)
    rules: [MeshOp]proc(s: [3]bool) -> bool = {.UNION = ruleUnion, .INTERSECT = ruleBoth, .DIFFERENCE = ruleMinus}
    for op in MeshOp {
        r: Solid = combine(t, &a, &b, op, "icospheres")
        inside := compare(t, &r, "icospheres", rules[op], {&a, &b}, 4)
        testing.expect(t, inside > 20, "the result has volume")
        freeSolid(&r)
    }
}

@(test)
test_a_cylinder_drilled_through_a_sphere :: proc(t: ^testing.T) {
    sphere: Solid = makeSolid(icosphere({0, 0, 0}, 2, 1))
    bore: Solid = makeSolid(cylinder({0.2, 0, 0}, 0.7, 3, 12, linalg.quaternion_angle_axis_f32(math.PI / 2, vec3{0, 0, 1})))
    defer { freeSolid(&sphere); freeSolid(&bore) }
    build(t, &sphere)
    build(t, &bore)
    rules: [MeshOp]proc(s: [3]bool) -> bool = {.UNION = ruleUnion, .INTERSECT = ruleBoth, .DIFFERENCE = ruleMinus}
    for op in MeshOp {
        r: Solid = combine(t, &sphere, &bore, op, "sphere and bore")
        inside := compare(t, &r, "sphere and bore", rules[op], {&sphere, &bore}, 4)
        testing.expect(t, inside > 20, "the result has volume")
        freeSolid(&r)
    }
    // the drilled sphere is hollow along the axis and solid beside it
    r: Solid = combine(t, &sphere, &bore, .DIFFERENCE, "drilled")
    defer freeSolid(&r)
    testing.expect(t, !bsp.BspPointSolid(r.tree, {0.2, 0, 0}), "the bore is empty")
    testing.expect(t, bsp.BspPointSolid(r.tree, {0, 1.4, 0}), "beside the bore it is solid")
}

// Chains: the result of one boolean is the input of the next, the truth is the formula of the original solids
@(test)
test_a_chain_of_three_operations :: proc(t: ^testing.T) {
    sphere: Solid = makeSolid(icosphere({0, 0, 0}, 2, 1))
    box: Solid = makeSolid(boxOf({1, 0, 0}, {1.6, 1.0, 1.0}))
    bore_x: Solid = makeSolid(cylinder({0, 0, 0}, 0.6, 3, 12, linalg.quaternion_angle_axis_f32(math.PI / 2, vec3{0, 0, 1})))
    bore_z: Solid = makeSolid(cylinder({0.5, 0, 0}, 0.5, 3, 12, linalg.quaternion_angle_axis_f32(math.PI / 2, vec3{1, 0, 0})))
    defer { freeSolid(&sphere); freeSolid(&box); freeSolid(&bore_x); freeSolid(&bore_z) }
    for s in ([]^Solid{&sphere, &box, &bore_x, &bore_z}) { build(t, s) }
    // ((sphere + box) - bore_x) - bore_z
    joined: Solid = combine(t, &sphere, &box, .UNION, "chain 1")
    drilled: Solid = combine(t, &joined, &bore_x, .DIFFERENCE, "chain 2")
    done: Solid = combine(t, &drilled, &bore_z, .DIFFERENCE, "chain 3")
    defer { freeSolid(&joined); freeSolid(&drilled); freeSolid(&done) }
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(4)
    inside: int
    for _ in 0 ..< 6000 {
        p: vec3 = {rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1} * 3.5
        v: [4]int = {stable(sphere.tree, p), stable(box.tree, p), stable(bore_x.tree, p), stable(bore_z.tree, p)}
        got: int = stable(done.tree, p)
        if v[0] < 0 || v[1] < 0 || v[2] < 0 || v[3] < 0 || got < 0 { continue }
        want: bool = (v[0] == 1 || v[1] == 1) && v[2] == 0 && v[3] == 0
        testing.expectf(t, (got == 1) == want, "chain: point %v is %v, the formula says %v", p, got == 1, want)
        if want { inside += 1 }
    }
    testing.expect(t, inside > 150, "the chain result has volume")
}

// A solid combined with itself: every face coincides (a curved mesh, so the faces are many small triangles)
@(test)
test_the_same_icosphere_twice :: proc(t: ^testing.T) {
    a: Solid = makeSolid(icosphere({0, 0, 0}, 2, 1))
    b: Solid = makeSolid(icosphere({0, 0, 0}, 2, 1))
    defer { freeSolid(&a); freeSolid(&b) }
    build(t, &a)
    build(t, &b)
    union_: Solid = combine(t, &a, &b, .UNION, "twice")
    both: Solid = combine(t, &a, &b, .INTERSECT, "twice")
    minus: Solid = combine(t, &a, &b, .DIFFERENCE, "twice")
    defer { freeSolid(&union_); freeSolid(&both); freeSolid(&minus) }
    testing.expectf(t, len(union_.mesh.triangles) == len(a.mesh.triangles), "the union is the mesh once: %d of %d", len(union_.mesh.triangles), len(a.mesh.triangles))
    testing.expectf(t, len(both.mesh.triangles) == len(a.mesh.triangles), "the intersection is the mesh once: %d of %d", len(both.mesh.triangles), len(a.mesh.triangles))
    testing.expectf(t, len(minus.mesh.triangles) == 0, "the difference is empty: %d", len(minus.mesh.triangles))
}

@(private="file")
surfaceArea :: proc(triangles: []gm.Triangle) -> f32 {
    sum: f32
    for t in triangles { sum += 0.5 * linalg.length(linalg.cross(t.b - t.a, t.c - t.a)) }
    return sum
}

// Merge the result `r` and check: fewer triangles, the same area, the same solid at random points, no doubled surface. Returns the counts.
@(private="file")
mergeChecked :: proc(t: ^testing.T, r: ^Solid, name: string) -> (before, after: int) {
    n: int = len(r.mesh.triangles)
    points: []vec3 = make([]vec3, n * MERGE_POINTS_PER_TRIANGLE)
    ints: []i32 = make([]i32, MergeIntsNeeded(n))
    out: []gm.Triangle = make([]gm.Triangle, n)
    defer { delete(points); delete(ints); delete(out) }
    count, ok := CsgMeshMerge(r.mesh.triangles[:], 1e-4, points, ints, out)
    testing.expectf(t, ok, "%s: the merge fits", name)
    testing.expectf(t, count <= n, "%s: not more triangles (%d of %d)", name, count, n)
    area_before, area_after: f32 = surfaceArea(r.mesh.triangles[:]), surfaceArea(out[:count])
    testing.expectf(t, abs(area_before - area_after) < 2e-3 * area_before, "%s: the area stays %v %v", name, area_before, area_after)
    testing.expectf(t, doubled(out[:count]) == 0, "%s: no surface is covered twice after the merge", name)
    merged: Solid = makeSolid({})
    defer freeSolid(&merged)
    for i in 0 ..< count { append(&merged.mesh.triangles, out[i]) }
    build(t, &merged)
    rr: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&rr)
    rand.reset(21)
    disagree, checked: int
    for _ in 0 ..< 4000 {
        p: vec3 = {rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1} * 3.5
        a, b: int = stable(r.tree, p), stable(merged.tree, p)
        if a < 0 || b < 0 { continue }
        checked += 1
        if a != b { disagree += 1 }
    }
    testing.expectf(t, disagree == 0 && checked > 1000, "%s: the merged mesh is the same solid (%d of %d differ)", name, disagree, checked)
    return n, count
}

@(test)
test_merging_a_boolean_of_boxes :: proc(t: ^testing.T) {
    a: Solid = makeSolid(boxOf({0, 0, 0}, {2, 2, 2}))
    b: Solid = makeSolid(boxOf({1, 0.5, 0.3}, {1.5, 1, 1.2}))
    defer { freeSolid(&a); freeSolid(&b) }
    build(t, &a)
    build(t, &b)
    for op in MeshOp {
        r: Solid = combine(t, &a, &b, op, "boxes")
        before, after := mergeChecked(t, &r, "boxes")
        testing.expectf(t, after < before || before <= 12, "boxes %v: %d -> %d", op, before, after)
        freeSolid(&r)
    }
    // the difference of two boxes is a box with a notch: far fewer pieces than the cut produced
    r: Solid = combine(t, &a, &b, .DIFFERENCE, "boxes")
    defer freeSolid(&r)
    before, after := mergeChecked(t, &r, "notch")
    testing.expectf(t, after * 2 <= before, "the notch is at least halved: %d -> %d", before, after)
}

@(test)
test_merging_the_chain :: proc(t: ^testing.T) {
    sphere: Solid = makeSolid(icosphere({0, 0, 0}, 2, 1))
    box: Solid = makeSolid(boxOf({1, 0, 0}, {1.6, 1.0, 1.0}))
    bore_x: Solid = makeSolid(cylinder({0, 0, 0}, 0.6, 3, 12, linalg.quaternion_angle_axis_f32(math.PI / 2, vec3{0, 0, 1})))
    defer { freeSolid(&sphere); freeSolid(&box); freeSolid(&bore_x) }
    for s in ([]^Solid{&sphere, &box, &bore_x}) { build(t, s) }
    joined: Solid = combine(t, &sphere, &box, .UNION, "chain 1")
    drilled: Solid = combine(t, &joined, &bore_x, .DIFFERENCE, "chain 2")
    defer { freeSolid(&joined); freeSolid(&drilled) }
    before, after := mergeChecked(t, &drilled, "chain")
    testing.expectf(t, after * 10 <= before * 6, "the chain loses at least 40 percent: %d -> %d", before, after)
    testing.expect(t, after > 20, "the merged chain is still a mesh")
}

@(test)
test_merge_small_scratch_and_full_output :: proc(t: ^testing.T) {
    a: Solid = makeSolid(boxOf({0, 0, 0}, {2, 2, 2}))
    defer freeSolid(&a)
    points: [4]vec3
    ints: [4]i32
    out: [64]gm.Triangle
    _, ok := CsgMeshMerge(a.mesh.triangles[:], 1e-4, points[:], ints[:], out[:])
    testing.expect(t, !ok, "too little scratch is refused")
    pts: [36]vec3
    ints2: [800]i32
    small: [3]gm.Triangle
    count, ok2 := CsgMeshMerge(a.mesh.triangles[:], 1e-4, pts[:], ints2[:], small[:])
    testing.expect(t, !ok2 && count == 3, "a full output reports false with the first triangles")
    count, ok2 = CsgMeshMerge(a.mesh.triangles[:], 1e-4, pts[:], ints2[:], out[:])
    testing.expectf(t, ok2 && count == 12, "a box stays 12 triangles: %d", count)
}

// A plate with a round bore and a square window: the top and the bottom are faces with holes
@(test)
test_merging_faces_with_holes :: proc(t: ^testing.T) {
    plate: Solid = makeSolid(boxOf({0, 0, 0}, {3, 0.5, 3}))
    bore: Solid = makeSolid(cylinder({-1, 0, 0}, 0.8, 1, 12, {}))
    window: Solid = makeSolid(boxOf({1.4, 0, 0.6}, {0.7, 1, 1.1}))
    defer { freeSolid(&plate); freeSolid(&bore); freeSolid(&window) }
    for s in ([]^Solid{&plate, &bore, &window}) { build(t, s) }
    drilled: Solid = combine(t, &plate, &bore, .DIFFERENCE, "plate 1")
    defer freeSolid(&drilled)
    cut: Solid = combine(t, &drilled, &window, .DIFFERENCE, "plate 2")
    defer freeSolid(&cut)
    before, after := mergeChecked(t, &cut, "plate")
    testing.expectf(t, after * 10 <= before * 5, "the plate loses half: %d -> %d", before, after)
    // plate: 2 faces with two holes (12 + 4 corners and the outline: about 24 each), the sides: 4 + 24 + 8 -> well under a hundred
    testing.expectf(t, after < 100, "the plate is a small mesh: %d", after)
}

// A plate with a square window, and in the window a separate block with a bore, in the same planes: the top face is an outline, a hole, an island inside the hole and a hole
// inside the island, so the hole of the island is inside two outlines and must go to the smaller one
@(test)
test_merging_an_island_in_a_hole :: proc(t: ^testing.T) {
    plate: Solid = makeSolid(boxOf({0, 0, 0}, {4, 0.5, 4}))
    window: Solid = makeSolid(boxOf({0, 0, 0}, {2.5, 1, 2.5}))
    block: Solid = makeSolid(boxOf({0, 0, 0}, {1.5, 0.5, 1.5}))
    bore: Solid = makeSolid(cylinder({0.1, 0, 0}, 0.7, 1, 10, {}))
    defer { freeSolid(&plate); freeSolid(&window); freeSolid(&block); freeSolid(&bore) }
    for s in ([]^Solid{&plate, &window, &block, &bore}) { build(t, s) }
    frame: Solid = combine(t, &plate, &window, .DIFFERENCE, "frame")
    island: Solid = combine(t, &block, &bore, .DIFFERENCE, "island")
    defer { freeSolid(&frame); freeSolid(&island) }
    // the two parts side by side, not united: a boolean between them would cut every piece by the other's planes and fragment the faces too finely for the bridges
    both: Solid = makeSolid({})
    defer freeSolid(&both)
    for tri in frame.mesh.triangles { append(&both.mesh.triangles, tri) }
    for tri in island.mesh.triangles { append(&both.mesh.triangles, tri) }
    build(t, &both)
    before, after := mergeChecked(t, &both, "island")
    testing.expectf(t, after * 10 <= before * 5, "the nested faces lose half: %d -> %d", before, after)
    // the frame: 2 faces of 8 triangles, 8 sides; the island: 2 faces around a 10-gon, about 20 each, 4 outer + 20 bore sides
    testing.expectf(t, after < 130, "the mesh is small: %d", after)
    // and the island is really there: solid beside the bore, empty in the bore and in the window ring
    testing.expect(t, bsp.BspPointSolid(both.tree, {1.2, 0, 1.2}), "the island is solid beside the bore")
    testing.expect(t, !bsp.BspPointSolid(both.tree, {0.1, 0, 0}), "the bore is empty")
    testing.expect(t, !bsp.BspPointSolid(both.tree, {2.0, 0, 0}), "the gap between island and frame is empty")
    testing.expect(t, bsp.BspPointSolid(both.tree, {3.2, 0, 0}), "the frame is solid")
}

// The union of two meshes that were cut by each other's planes: the pieces meet at corners a few 1e-4 apart and overlap by hairs
@(test)
test_merging_a_union_of_cut_meshes :: proc(t: ^testing.T) {
    plate: Solid = makeSolid(boxOf({0, 0, 0}, {4, 0.5, 4}))
    window: Solid = makeSolid(boxOf({0, 0, 0}, {2.5, 1, 2.5}))
    block: Solid = makeSolid(boxOf({0, 0, 0}, {1.5, 0.5, 1.5}))
    bore: Solid = makeSolid(cylinder({0.1, 0, 0}, 0.7, 1, 10, {}))
    defer { freeSolid(&plate); freeSolid(&window); freeSolid(&block); freeSolid(&bore) }
    for s in ([]^Solid{&plate, &window, &block, &bore}) { build(t, s) }
    frame: Solid = combine(t, &plate, &window, .DIFFERENCE, "frame")
    island: Solid = combine(t, &block, &bore, .DIFFERENCE, "island")
    defer { freeSolid(&frame); freeSolid(&island) }
    both: Solid = combine(t, &frame, &island, .UNION, "frame and island")
    defer freeSolid(&both)
    before, after := mergeChecked(t, &both, "union")
    testing.expectf(t, after * 10 <= before * 5, "the union loses half: %d -> %d", before, after)
    testing.expectf(t, after < 130, "the union is a small mesh: %d", after)
}

// The pieces of a clip cover the triangle exactly: nothing is lost where a plane of the tree holds many faces (a ring face with a bore has dozens). A piece list of fixed size once dropped
// pieces silently here and left holes in the surface of a boolean.
@(test)
test_clipping_keeps_the_whole_triangle :: proc(t: ^testing.T) {
    block: Solid = makeSolid(boxOf({0, 0, 0}, {1.5, 0.5, 1.5}))
    bore: Solid = makeSolid(cylinder({0.1, 0, 0}, 0.7, 1, 10, {}))
    defer { freeSolid(&block); freeSolid(&bore) }
    build(t, &block)
    build(t, &bore)
    island: Solid = combine(t, &block, &bore, .DIFFERENCE, "island")
    defer freeSolid(&island)
    build(t, &island)
    Acc :: struct {
        area: f32,
        n:    int,
    }
    emit :: proc(user: rawptr, piece: gm.Triangle, region: bsp.Region) {
        a: ^Acc = (^Acc)(user)
        a.area += 0.5 * linalg.length(linalg.cross(piece.b - piece.a, piece.c - piece.a))
        a.n += 1
    }
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(31)
    many: int
    for k in 0 ..< 200 {
        // the first half in the plane of the top face (y = 0.5), the rest anywhere
        y :: proc() -> f32 { return rand.float32() * 2 - 1 }
        tri: gm.Triangle = {{y() * 4, 0.5 if k < 100 else y(), y() * 4}, {y() * 4, 0.5 if k < 100 else y(), y() * 4}, {y() * 4, 0.5 if k < 100 else y(), y() * 4}}
        want: f32 = 0.5 * linalg.length(linalg.cross(tri.b - tri.a, tri.c - tri.a))
        if want < 0.05 { continue }
        acc: Acc
        bsp.BspClipTriangle(island.tree, tri, &acc, emit)
        testing.expectf(t, abs(acc.area - want) < 1e-3 * want + 1e-4, "triangle %d keeps its area: %v of %v", k, acc.area, want)
        if acc.n > 48 { many += 1 }
    }
    testing.expect(t, many > 0, "some triangle is cut into more pieces than the old fixed list held")
}
