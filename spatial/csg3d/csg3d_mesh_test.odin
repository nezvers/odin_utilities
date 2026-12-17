#+build !js
package csg3d

import "core:math"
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

// The number of edges of a mesh that have no partner: corners within `tol` (1e-5: a coarser weld joined corners of neighbouring needles and made holes that are not there) are one vertex, a vertex within `on_edge` of the middle of an edge splits it (the pieces of a boolean meet in T junctions),
// then each undirected edge must be walked once each way. A closed surface gives 0; a lost piece leaves the edges around the hole. Vertices live in hash grids (cells of `tol` for the weld,
// COARSE for the edges), so a mesh of thousands of triangles takes a fraction of a second.
openEdges :: proc(triangles: []gm.Triangle, tol: f32 = 1e-5, on_edge: f32 = 3e-4) -> int {
    COARSE :: f32(0.1)
    points: [dynamic]vec3
    defer delete(points)
    ids: [dynamic][3]int
    defer delete(ids)
    fine: map[[3]int][dynamic]int
    defer { for _, list in fine { delete(list) }; delete(fine) }
    cellOf :: proc(p: vec3, size: f32) -> [3]int {
        return {int(math.floor(p.x / size)), int(math.floor(p.y / size)), int(math.floor(p.z / size))}
    }
    for tri in triangles {
        corner: [3]int
        for p, k in ([3]vec3{tri.a, tri.b, tri.c}) {
            found: int = -1
            c: [3]int = cellOf(p, tol)
            search: for dx in -1 ..= 1 {
                for dy in -1 ..= 1 {
                    for dz in -1 ..= 1 {
                        for index in fine[{c.x + dx, c.y + dy, c.z + dz}] {
                            if linalg.length(points[index] - p) < tol { found = index; break search }
                        }
                    }
                }
            }
            if found < 0 {
                append(&points, p)
                found = len(points) - 1
                list: [dynamic]int = fine[c]
                append(&list, found)
                fine[c] = list
            }
            corner[k] = found
        }
        append(&ids, corner)
    }
    coarse: map[[3]int][dynamic]int
    defer { for _, list in coarse { delete(list) }; delete(coarse) }
    for p, index in points {
        key: [3]int = cellOf(p, COARSE)
        list: [dynamic]int = coarse[key]
        append(&list, index)
        coarse[key] = list
    }
    net: map[[2]int]int
    defer delete(net)
    for corner in ids {
        if corner[0] == corner[1] || corner[1] == corner[2] || corner[0] == corner[2] { continue }
        for k in 0 ..< 3 {
            u, v: int = corner[k], corner[(k + 1) % 3]
            pu, pv: vec3 = points[u], points[v]
            seg: vec3 = pv - pu
            len2: f32 = linalg.dot(seg, seg)
            length: f32 = math.sqrt(len2)
            on: [dynamic]struct{s: f32, w: int}
            defer delete(on)
            seen: map[int]bool
            defer delete(seen)
            // walk the segment in half cells and look at the cells around each sample
            samples: int = int(length / (COARSE * 0.5)) + 1
            for q in 0 ..= samples {
                at: vec3 = pu + seg * (f32(q) / f32(samples))
                c: [3]int = cellOf(at, COARSE)
                for dx in -1 ..= 1 {
                    for dy in -1 ..= 1 {
                        for dz in -1 ..= 1 {
                            for w in coarse[{c.x + dx, c.y + dy, c.z + dz}] {
                                if w == u || w == v || w in seen { continue }
                                seen[w] = true
                                s: f32 = linalg.dot(points[w] - pu, seg) / len2
                                if s <= 0 || s >= 1 || linalg.length(points[w] - (pu + seg * s)) >= on_edge { continue }
                                append(&on, struct{s: f32, w: int}{s, w})
                            }
                        }
                    }
                }
            }
            for i in 1 ..< len(on) {
                j: int = i
                for j > 0 && on[j - 1].s > on[j].s { on[j - 1], on[j] = on[j], on[j - 1]; j -= 1 }
            }
            prev: int = u
            for item in on {
                step(&net, prev, item.w)
                prev = item.w
            }
            step(&net, prev, v)
        }
    }
    open: int
    for _, count in net { if count != 0 { open += 1 } }
    return open
}

@(private="file")
step :: proc(net: ^map[[2]int]int, a, b: int) {
    if a < b { net[{a, b}] += 1 } else { net[{b, a}] -= 1 }
}

// Is p inside the triangle by at least `margin` from every edge (p lies in its plane)?
@(private="file")
insideBy :: proc(t: gm.Triangle, p: vec3, margin: f32) -> bool {
    n: vec3 = linalg.normalize(linalg.cross(t.b - t.a, t.c - t.a))
    corners: [3]vec3 = {t.a, t.b, t.c}
    for k in 0 ..< 3 {
        a, b: vec3 = corners[k], corners[(k + 1) % 3]
        edge: vec3 = b - a
        if linalg.dot(linalg.cross(edge, p - a), n) / linalg.length(edge) < margin { return false }
    }
    return true
}

@(private="file")
altitude :: proc(t: gm.Triangle) -> f32 {
    longest: f32 = max(linalg.length(t.b - t.a), linalg.length(t.c - t.b), linalg.length(t.a - t.c))
    return linalg.length(linalg.cross(t.b - t.a, t.c - t.a)) / longest
}

// Count the triangles that lie on another one: the centroid and three points toward the corners of a triangle are inside a coplanar triangle by a margin. Needles (thinner than 1e-3)
// are left out as the covered ones: their points are never inside anything by the margin, and the cuts of a curved face leave needles a hair wide that rounding puts against
// their neighbours. Big triangles are all checked (an exemption by area once hid a boolean that lost pieces).
doubled :: proc(triangles: []gm.Triangle) -> int {
    found: int
    MARGIN :: f32(1e-4)
    for i in 0 ..< len(triangles) {
        ti: gm.Triangle = triangles[i]
        if altitude(ti) < 1e-3 { continue }
        ni: vec3 = gm.TriangleNormal(ti)
        centre: vec3 = (ti.a + ti.b + ti.c) / 3
        samples: [4]vec3 = {centre, centre * 0.6 + ti.a * 0.4, centre * 0.6 + ti.b * 0.4, centre * 0.6 + ti.c * 0.4}
        for j in 0 ..< len(triangles) {
            if i == j { continue }
            nj: vec3 = gm.TriangleNormal(triangles[j])
            if abs(linalg.dot(ni, nj)) < 0.999999 { continue }
            doubled_here: bool
            for p in samples {
                if abs(linalg.dot(ni, p - triangles[j].a)) <= 1e-3 && insideBy(triangles[j], p, MARGIN) { doubled_here = true; break }
            }
            if doubled_here { found += 1 }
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
    testing.expectf(t, openEdges(out[:count]) == 0, "%s: the surface is closed", name)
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
