#+build !js
package csg3d

import "core:math/linalg"
import "core:math/rand"
import "core:testing"
import bsp "../bsp3d"
import gm "../geometry3d"

Tree :: bsp.Bsp3(512, 512)
BigTree :: bsp.Bsp3(4096, 4096)

// 12 triangles of a box with outward fronts, turned and moved as the Obb says
boxMesh :: proc(o: gm.Obb) -> (out: [12]gm.Triangle) {
    n: int
    for axis in 0 ..< 3 {
        u: int = (axis + 1) % 3
        w: int = (axis + 2) % 3
        for sign in 0 ..< 2 {
            corners: [4]vec3
            for k in 0 ..< 4 {
                c: vec3
                c[axis] = o.half[axis] if sign == 1 else -o.half[axis]
                c[u] = o.half[u] if (k == 1 || k == 2) else -o.half[u]
                c[w] = o.half[w] if (k == 2 || k == 3) else -o.half[w]
                corners[k] = gm.ObbToWorld(o, c)
            }
            outward: vec3
            outward[axis] = 1 if sign == 1 else -1
            outward = gm.ObbDirectionToWorld(o, outward)
            for tri in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
                t: gm.Triangle = {corners[tri[0]], corners[tri[1]], corners[tri[2]]}
                if linalg.dot(linalg.cross(t.b - t.a, t.c - t.a), outward) < 0 { t.b, t.c = t.c, t.b }
                out[n] = t
                n += 1
            }
        }
    }
    return
}

buildTree :: proc(tree: ^$T, triangles: []gm.Triangle) -> bool {
    scratch: []gm.Triangle = make([]gm.Triangle, bsp.BspScratchSize(len(triangles)))
    defer delete(scratch)
    return bsp.BspBuild(tree, triangles, scratch)
}

// inside the box, or clearly outside: -1 when the point is within a hair of its surface
solidIn :: proc(o: gm.Obb, p: vec3) -> int {
    shrunk: gm.Obb = o
    shrunk.half -= 0.02
    grown: gm.Obb = o
    grown.half += 0.02
    inner: bool = gm.ContainsObbPoint(shrunk, p)
    outer: bool = gm.ContainsObbPoint(grown, p)
    if inner != outer { return -1 }
    return 1 if inner else 0
}

// Surface that is covered twice (a face of one mesh left on top of the same or the opposite face of the other): a centroid of one triangle inside another one on the same plane
doubled :: proc(triangles: []gm.Triangle) -> int {
    found: int
    for i in 0 ..< len(triangles) {
        ni: vec3 = gm.TriangleNormal(triangles[i])
        if linalg.length(linalg.cross(triangles[i].b - triangles[i].a, triangles[i].c - triangles[i].a)) < 0.04 { continue }       // slivers of a cut lie against their neighbours by rounding
        centre: vec3 = (triangles[i].a + triangles[i].b + triangles[i].c) / 3
        for j in 0 ..< len(triangles) {
            if i == j { continue }
            nj: vec3 = gm.TriangleNormal(triangles[j])
            if linalg.length(linalg.cross(triangles[j].b - triangles[j].a, triangles[j].c - triangles[j].a)) < 0.04 { continue }
            if abs(linalg.dot(ni, nj)) < 0.999 || abs(linalg.dot(ni, centre - triangles[j].a)) > 1e-3 { continue }
            if gm.ContainsTrianglePoint(triangles[j], centre, 1e-5) { found += 1 }
        }
    }
    return found
}

// The boolean of two boxes against the rule at random points: the result's tree must say the same as the two boxes do
checkBoxes :: proc(t: ^testing.T, a, b: gm.Obb, op: MeshOp, name: string, points: int = 3000) -> int {
    tree_a, tree_b: ^Tree = new(Tree), new(Tree)
    result: ^BigTree = new(BigTree)
    defer { free(tree_a); free(tree_b); free(result) }
    mesh_a: [12]gm.Triangle = boxMesh(a)
    mesh_b: [12]gm.Triangle = boxMesh(b)
    testing.expect(t, buildTree(tree_a, mesh_a[:]) && buildTree(tree_b, mesh_b[:]), "the trees build")
    out: [1024]gm.Triangle
    count, ok := CsgMesh(tree_a, tree_b, op, out[:])
    testing.expectf(t, ok, "%s: the buffer holds the result", name)
    testing.expectf(t, doubled(out[:count]) == 0, "%s: no surface is covered twice", name)
    built: bool = count == 0 || buildTree(result, out[:count])
    testing.expectf(t, built, "%s: the result builds a tree", name)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(77)
    inside: int
    for _ in 0 ..< points {
        p: vec3 = {rand.float32() * 8 - 4, rand.float32() * 8 - 4, rand.float32() * 8 - 4}
        ia, ib: int = solidIn(a, p), solidIn(b, p)
        if ia < 0 || ib < 0 { continue }
        want: bool
        switch op {
        case .UNION: want = ia == 1 || ib == 1
        case .INTERSECT: want = ia == 1 && ib == 1
        case .DIFFERENCE: want = ia == 1 && ib == 0
        }
        got: bool = count > 0 && bsp.BspPointSolid(result, p)
        testing.expectf(t, got == want, "%s: point %v is %v, the rule says %v", name, p, got, want)
        if want { inside += 1 }
    }
    return inside
}

@(test)
test_booleans_of_overlapping_boxes :: proc(t: ^testing.T) {
    a: gm.Obb = gm.ObbFromBox({{-2, -2, -2}, {2, 2, 2}})
    b: gm.Obb = gm.ObbFromBox({{0, 0, 0}, {3, 3, 3}})
    for op in MeshOp {
        inside := checkBoxes(t, a, b, op, "overlapping boxes")
        testing.expect(t, inside > 20, "the result has volume")
    }
}

@(test)
test_booleans_with_turned_boxes :: proc(t: ^testing.T) {
    a: gm.Obb = gm.ObbFromQuaternion({0, 0, 0}, {2, 1.5, 2}, linalg.quaternion_angle_axis_f32(0.4, linalg.normalize(vec3{1, 1, 0})))
    b: gm.Obb = gm.ObbFromQuaternion({1.2, 0.5, 0.3}, {1.5, 1.5, 1.5}, linalg.quaternion_angle_axis_f32(0.9, linalg.normalize(vec3{0, 1, 1})))
    for op in MeshOp { checkBoxes(t, a, b, op, "turned boxes") }
}

@(test)
test_booleans_of_a_box_inside_another :: proc(t: ^testing.T) {
    big: gm.Obb = gm.ObbFromBox({{-3, -3, -3}, {3, 3, 3}})
    small: gm.Obb = gm.ObbFromBox({{-1, -1, -1}, {1, 1, 1}})
    for op in MeshOp {
        checkBoxes(t, big, small, op, "small in big")
        checkBoxes(t, small, big, op, "big around small")
    }
}

@(test)
test_booleans_of_disjoint_boxes :: proc(t: ^testing.T) {
    a: gm.Obb = gm.ObbFromBox({{-3, -1, -1}, {-1, 1, 1}})
    b: gm.Obb = gm.ObbFromBox({{1, -1, -1}, {3, 1, 1}})
    for op in MeshOp { checkBoxes(t, a, b, op, "disjoint") }
}

// Surfaces that coincide: a box on top of another (touching, opposite faces), sharing a side (same faces), the same box twice
@(test)
test_booleans_with_coincident_faces :: proc(t: ^testing.T) {
    base: gm.Obb = gm.ObbFromBox({{-2, -2, -2}, {2, 0, 2}})
    stacked: gm.Obb = gm.ObbFromBox({{-1, 0, -1}, {1, 2, 1}})              // sits on the top face, inside its footprint
    flush: gm.Obb = gm.ObbFromBox({{0, -2, -2}, {3, 0, 2}})                // shares the bottom and the sides, overlaps half
    beside: gm.Obb = gm.ObbFromBox({{2, -2, -2}, {4, 0, 2}})               // touches along a whole face
    for op in MeshOp {
        checkBoxes(t, base, stacked, op, "stacked")
        checkBoxes(t, base, flush, op, "flush")
        checkBoxes(t, base, beside, op, "beside")
        checkBoxes(t, base, base, op, "the same box")
    }
}

@(test)
test_random_box_pairs :: proc(t: ^testing.T) {
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(21)
    random_box :: proc() -> gm.Obb {
        centre: vec3 = {rand.float32() * 2 - 1, rand.float32() * 2 - 1, rand.float32() * 2 - 1}
        half: vec3 = {0.6 + rand.float32() * 1.4, 0.6 + rand.float32() * 1.4, 0.6 + rand.float32() * 1.4}
        axis: vec3 = linalg.normalize(vec3{rand.float32() - 0.5, rand.float32() - 0.5, rand.float32() - 0.5} + {0, 0.01, 0})
        return gm.ObbFromQuaternion(centre, half, linalg.quaternion_angle_axis_f32(rand.float32() * 3, axis))
    }
    for k in 0 ..< 12 {
        a, b: gm.Obb = random_box(), random_box()
        for op in MeshOp { checkBoxes(t, a, b, op, "random pair", 1500) }
        _ = k
    }
}

@(test)
test_a_small_buffer_reports_it :: proc(t: ^testing.T) {
    tree_a, tree_b: ^Tree = new(Tree), new(Tree)
    defer { free(tree_a); free(tree_b) }
    mesh_a: [12]gm.Triangle = boxMesh(gm.ObbFromBox({{-2, -2, -2}, {2, 2, 2}}))
    mesh_b: [12]gm.Triangle = boxMesh(gm.ObbFromBox({{0, 0, 0}, {3, 3, 3}}))
    testing.expect(t, buildTree(tree_a, mesh_a[:]) && buildTree(tree_b, mesh_b[:]), "build")
    out: [6]gm.Triangle
    count, ok := CsgMesh(tree_a, tree_b, .UNION, out[:])
    testing.expect(t, !ok && count == 6, "full: the first ones are kept and the call says so")
}
