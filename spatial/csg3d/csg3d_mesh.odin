package csg3d

import bsp "../bsp3d"
import gm "../geometry3d"

// How two closed meshes combine: everything in either, only what is in both, or the first without the second
MeshOp :: enum {UNION, INTERSECT, DIFFERENCE}

@(private)
Collect :: struct {
    out:      []gm.Triangle,
    count:    int,
    full:     bool,
    keep:     bit_set[bsp.Region],
    flip:     bool,
}

@(private)
collect :: proc(user: rawptr, piece: gm.Triangle, region: bsp.Region) {
    c: ^Collect = cast(^Collect)user
    if region not_in c.keep { return }
    if c.count >= len(c.out) { c.full = true; return }
    c.out[c.count] = {piece.a, piece.c, piece.b} if c.flip else piece
    c.count += 1
}

// The surface of two solids combined, written to `out` as triangles with outward fronts. `a` and `b` are `bsp3d` trees built from closed meshes with outward normals (each a solid, a
// mesh may be several separate closed pieces that do not overlap); the result is a closed mesh again, so `bsp3d.BspBuild` can make a tree of it for the next operation. Returns the number
// of triangles, and false (the buffer is full, `out` holds the first ones) when it is too small. The size is at most a few times the pieces of both meshes: give `3 * (pieces of a + b)`
// to be sure for plain shapes.
//
// Each triangle piece of one mesh is cut by the other mesh's tree and kept by where it lies: outside it, inside it, or on its surface facing the same or the other way (those that
// coincide are taken from one mesh only). Pieces are the triangles the trees store, already cut by their own planes.
CsgMesh :: proc(a: ^bsp.Bsp3($SA, $NA), b: ^bsp.Bsp3($SB, $NB), op: MeshOp, out: []gm.Triangle) -> (count: int, ok: bool) {
    from_a, from_b: Collect
    from_a.out, from_b.out = out, out
    switch op {
    case .UNION:
        from_a.keep = {.OUTSIDE, .SAME}
        from_b.keep = {.OUTSIDE}
    case .INTERSECT:
        from_a.keep = {.INSIDE, .SAME}
        from_b.keep = {.INSIDE}
    case .DIFFERENCE:
        from_a.keep = {.OUTSIDE, .OPPOSITE}
        from_b.keep = {.INSIDE}
        from_b.flip = true
    }
    for i in 0 ..< int(a.triangle_count) {
        bsp.BspClipTriangle(b, a.triangles[i], &from_a, collect)
    }
    from_b.count = from_a.count
    from_b.full = from_a.full
    for i in 0 ..< int(b.triangle_count) {
        bsp.BspClipTriangle(a, b.triangles[i], &from_b, collect)
    }
    return from_b.count, !from_b.full
}
