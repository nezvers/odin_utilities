package bsp3d

import "core:math/linalg"
import gm "../geometry3d"

// Where a piece of a triangle lies against the solid of a tree. SAME and OPPOSITE are the pieces that lie on a stored triangle of the tree (the two surfaces coincide), facing the same way
// as it or the other way.
Region :: enum {OUTSIDE, INSIDE, SAME, OPPOSITE}

BspClipProc :: proc(user: rawptr, piece: Triangle, region: Region)

// Cut a triangle by the tree and give every piece with its region (the pieces cover the triangle; a piece never crosses a surface of the tree). The building block of a boolean of two
// meshes (`csg3d.CsgMesh`): the pieces of one mesh that are outside, inside or on the other one.
BspClipTriangle :: proc(tree: ^Bsp3($S, $N), triangle: Triangle, user: rawptr, emit: BspClipProc) {
    clipNode(tree, tree.root, triangle, user, emit)
}

// Pieces of a coplanar triangle that the stored faces of a node cover or leave open: enough for a node with a few faces, extra pieces stay with the open ones
@(private)
CLIP_PIECES :: 48

@(private)
POLY_MAX :: 12

@(private)
Polygon :: struct {
    v: [POLY_MAX]vec3,
    n: int,
}

// The two sides of a polygon cut by a plane; a vertex on the plane belongs to both
@(private)
cutPolygon :: proc(p: Polygon, normal: vec3, distance: f32) -> (front: Polygon, back: Polygon) {
    for i in 0 ..< p.n {
        j: int = (i + 1) % p.n
        di: f32 = linalg.dot(normal, p.v[i]) - distance
        dj: f32 = linalg.dot(normal, p.v[j]) - distance
        si, sj: int = side(di), side(dj)
        if si >= 0 && front.n < POLY_MAX { front.v[front.n] = p.v[i]; front.n += 1 }
        if si <= 0 && back.n < POLY_MAX { back.v[back.n] = p.v[i]; back.n += 1 }
        if si * sj < 0 {
            m: vec3 = p.v[i] + (p.v[j] - p.v[i]) * (di / (di - dj))
            if front.n < POLY_MAX { front.v[front.n] = m; front.n += 1 }
            if back.n < POLY_MAX { back.v[back.n] = m; back.n += 1 }
        }
    }
    return
}

@(private)
Pieces :: struct {
    list:  [CLIP_PIECES]Triangle,
    count: int,
}

// A polygon as triangles of a fan, without the slivers
@(private)
fan :: proc(into: ^Pieces, p: Polygon) {
    for i in 1 ..< p.n - 1 {
        t: Triangle = {p.v[0], p.v[i], p.v[i + 1]}
        if linalg.length(linalg.cross(t.b - t.a, t.c - t.a)) < 1e-6 || into.count >= CLIP_PIECES { continue }
        into.list[into.count] = t
        into.count += 1
    }
}

// (a plain proc so that the geometry import is used outside the generic procs)
@(private)
normalOf :: proc(t: Triangle) -> vec3 {
    return gm.TriangleNormal(t)
}

@(private)
polygonOf :: proc(t: Triangle) -> Polygon {
    return {v = {0 = t.a, 1 = t.b, 2 = t.c}, n = 3}
}

// A coplanar triangle against the faces stored at a node: what they cover and what is left over
@(private)
coverage :: proc(tree: ^Bsp3($S, $N), node: ^Node, t: Triangle) -> (covered: Pieces, open: Pieces) {
    open.list[0], open.count = t, 1
    for f in node.first ..< node.first + node.count {
        face: Triangle = tree.triangles[f]
        fn: vec3 = normalOf(face)
        edges: [3][2]vec3 = {{face.a, face.b}, {face.b, face.c}, {face.c, face.a}}
        next: Pieces
        for r in 0 ..< open.count {
            inside: Polygon = polygonOf(open.list[r])
            for e in edges {
                inward: vec3 = linalg.normalize0(linalg.cross(fn, e[1] - e[0]))
                front, back := cutPolygon(inside, inward, linalg.dot(inward, e[0]))
                fan(&next, back)
                inside = front
                if inside.n < 3 { break }
            }
            if inside.n >= 3 { fan(&covered, inside) }
        }
        open = next
        if open.count == 0 { break }
    }
    return
}

// In a proc of its own: the piece lists are big, and a deep tree must not carry them in every frame of its recursion
@(private)
clipCoplanar :: proc(tree: ^Bsp3($S, $N), node: ^Node, t: Triangle, user: rawptr, emit: BspClipProc) {
    covered, open := coverage(tree, node, t)
    region: Region = .SAME if linalg.dot(normalOf(t), node.normal) > 0 else .OPPOSITE
    for k in 0 ..< covered.count { emit(user, covered.list[k], region) }
    for k in 0 ..< open.count { clipNode(tree, node.front, open.list[k], user, emit) }
}

@(private)
clipNode :: proc(tree: ^Bsp3($S, $N), ref: i32, t: Triangle, user: rawptr, emit: BspClipProc) {
    if ref == LEAF_EMPTY { emit(user, t, .OUTSIDE); return }
    if ref == LEAF_SOLID { emit(user, t, .INSIDE); return }
    node: ^Node = &tree.nodes[ref]
    s0: int = side(planeDistance(node, t.a))
    s1: int = side(planeDistance(node, t.b))
    s2: int = side(planeDistance(node, t.c))
    if s0 == 0 && s1 == 0 && s2 == 0 {
        // on the node's plane: what the stored faces cover coincides with the surface, the rest is open space that the tree decides by the side in front (nothing is between the sides there)
        clipCoplanar(tree, node, t, user, emit)
        return
    }
    kind, fronts, nf, backs, nb := classify(t, node.normal, node.distance)
    switch kind {
    case .FRONT, .ON: clipNode(tree, node.front, t, user, emit)
    case .BACK: clipNode(tree, node.back, t, user, emit)
    case .SPAN:
        for k in 0 ..< nf { clipNode(tree, node.front, fronts[k], user, emit) }
        for k in 0 ..< nb { clipNode(tree, node.back, backs[k], user, emit) }
    }
}
