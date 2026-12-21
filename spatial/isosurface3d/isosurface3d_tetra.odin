package isosurface3d

// The second mesher: marching tetrahedra. Every cell is cut into six tetrahedra around its diagonal from corner 0 to corner 7 (the same cut in every cell, so the faces and edges that
// neighbouring cells share are cut the same way) and each tetrahedron gives zero, one or two triangles from the sign pattern of its four corners. A vertex lies ON a grid edge (or a
// face diagonal) at the place where the field crosses the level, as in marching cubes, so features keep their shape better than the cell averages of surface nets (`IsoSurface`),
// which rounds a corner to about a cell. It has the properties of marching cubes without its 256 entry table and its ambiguous cases: the mesh is closed wherever the field is, the
// fronts face out of the solid, a vertex is computed from the two samples of its edge (the same bits from every cell that uses it), so chunks meet exactly.
//
// The price: about twice the triangles of marching cubes and three times those of surface nets, thin ones included. The call is the same as `IsoSurfaceIn`: it takes the same `Edges`
// range (here the cells whose lower corner is in the range), the same chunks, the same `IsoSurfaceMarkDirty`.
//
//   triangles: [IsoSurfaceTetraTrianglesMax(edges)]Triangle
//   count, ok := IsoSurfaceTetra(field[:], size, 0.5, edges, triangles[:])        // loose triangles, outward fronts

// Corners of the six tetrahedra (indices into CORNERS)
@(private)
TETRAHEDRA: [6][4]int = {{0, 1, 3, 7}, {0, 3, 2, 7}, {0, 2, 6, 7}, {0, 6, 4, 7}, {0, 4, 5, 7}, {0, 5, 1, 7}}

// A tetrahedron gives at most two triangles
IsoSurfaceTetraTrianglesMax :: proc(edges: Edges) -> int {
    return 12 * max(edges.max.x - edges.min.x, 0) * max(edges.max.y - edges.min.y, 0) * max(edges.max.z - edges.min.z, 0)
}

// Where the field crosses the level between two corners of a cell. The two ends are put in a fixed order (by sample index) so every cell that has this edge computes the same bits.
@(private)
crossing :: proc(positions: ^[8]Vec3, values: ^[8]f32, indices: ^[8]int, iso: f32, a, b: int) -> Vec3 {
    from, to := a, b
    if indices[from] > indices[to] { from, to = to, from }
    t: f32 = (iso - values[from]) / (values[to] - values[from])
    return positions[from] + (positions[to] - positions[from]) * t
}

// The surface pieces of the cells in a range (a chunk). `out` may be too small: count says how many there were, ok is false, and `out` holds the first len(out).
IsoSurfaceTetra :: proc(field: []f32, size: Vec3i, iso: f32, edges: Edges, out: []Triangle) -> (count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2 && size.z >= 2)
    assert(len(field) >= size.x * size.y * size.z)
    range: Edges = {
        {clamp(edges.min.x, 0, size.x - 1), clamp(edges.min.y, 0, size.y - 1), clamp(edges.min.z, 0, size.z - 1)},
        {clamp(edges.max.x, 0, size.x - 1), clamp(edges.max.y, 0, size.y - 1), clamp(edges.max.z, 0, size.z - 1)},
    }
    emit :: proc(out: []Triangle, count: ^int, a, b, c: Vec3, inside, outside: Vec3) {
        // the front faces away from the solid: the normal points from the inside corners to the outside ones
        t: Triangle = {a, b, c}
        normal: Vec3 = cross3(b - a, c - a)
        if dot3(normal, outside - inside) < 0 { t = {a, c, b} }
        if count^ < len(out) { out[count^] = t }
        count^ += 1
    }
    for z in range.min.z ..< range.max.z {
        for y in range.min.y ..< range.max.y {
            for x in range.min.x ..< range.max.x {
                values: [8]f32
                indices: [8]int
                positions: [8]Vec3
                below: int
                for i in 0 ..< 8 {
                    indices[i] = sampleIndex(size, x + CORNERS[i].x, y + CORNERS[i].y, z + CORNERS[i].z)
                    values[i] = field[indices[i]]
                    positions[i] = {f32(x + CORNERS[i].x), f32(y + CORNERS[i].y), f32(z + CORNERS[i].z)}
                    if values[i] < iso { below += 1 }
                }
                if below == 0 || below == 8 { continue }
                for tetra in TETRAHEDRA {
                    ins: [4]int
                    outs: [4]int
                    n_in, n_out: int
                    for corner in tetra {
                        if values[corner] >= iso {
                            ins[n_in] = corner
                            n_in += 1
                        } else {
                            outs[n_out] = corner
                            n_out += 1
                        }
                    }
                    if n_in == 0 || n_out == 0 { continue }
                    switch n_in {
                    case 1, 3:
                        // one lone corner against three: a triangle on its three edges
                        lone: int = ins[0] if n_in == 1 else outs[0]
                        others: [3]int = {outs[0], outs[1], outs[2]} if n_in == 1 else {ins[0], ins[1], ins[2]}
                        p0: Vec3 = crossing(&positions, &values, &indices, iso, lone, others[0])
                        p1: Vec3 = crossing(&positions, &values, &indices, iso, lone, others[1])
                        p2: Vec3 = crossing(&positions, &values, &indices, iso, lone, others[2])
                        inside_point, outside_point: Vec3
                        if n_in == 1 {
                            inside_point = positions[lone]
                            outside_point = (positions[others[0]] + positions[others[1]] + positions[others[2]]) / 3
                        } else {
                            outside_point = positions[lone]
                            inside_point = (positions[others[0]] + positions[others[1]] + positions[others[2]]) / 3
                        }
                        emit(out, &count, p0, p1, p2, inside_point, outside_point)
                    case 2:
                        // two against two: a quad on the four edges between the pairs
                        q0: Vec3 = crossing(&positions, &values, &indices, iso, ins[0], outs[0])
                        q1: Vec3 = crossing(&positions, &values, &indices, iso, ins[0], outs[1])
                        q2: Vec3 = crossing(&positions, &values, &indices, iso, ins[1], outs[1])
                        q3: Vec3 = crossing(&positions, &values, &indices, iso, ins[1], outs[0])
                        inside_point: Vec3 = (positions[ins[0]] + positions[ins[1]]) * 0.5
                        outside_point: Vec3 = (positions[outs[0]] + positions[outs[1]]) * 0.5
                        emit(out, &count, q0, q1, q2, inside_point, outside_point)
                        emit(out, &count, q0, q2, q3, inside_point, outside_point)
                    }
                }
            }
        }
    }
    return count, count <= len(out)
}

@(private)
cross3 :: proc(a, b: Vec3) -> Vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

@(private)
dot3 :: proc(a, b: Vec3) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}
