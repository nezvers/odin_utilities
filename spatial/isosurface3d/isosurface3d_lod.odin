package isosurface3d

import "core:math"

// Level of detail for chunks, for rendering (collision and edits use the full field). Every chunk has a stride (1, 2, 4 ...: it is meshed from every stride-th sample, a quarter of
// the triangles at 2), kept in a `Lod` map, and the seams between chunks of different strides are EXACT for the two meshers that put their vertices on grid edges:
//
//   `IsoSurfaceTetraLodMesh`  the field on the shared face is replaced, at the fine samples that touch a coarser chunk, by the piecewise linear interpolant of the coarse samples
//                             (the same two triangles per face the coarse chunk cuts), so the fine surface on the face is the coarse contour, point for point.
//   `IsoSurfaceCubesLodMesh`  the same for marching cubes, whose coarse contour on a face is straight between the edge crossings: the fine face samples get a signed distance to
//                             that line and the crossings of fine edges in the face are intersections with it.
//   `IsoSurfaceMeshLod`       surface nets: its vertices sit inside cells, there is no seam to make exact; a skirt hangs from the boundary edges instead (hidden, not exact).
//
// The fine side adapts, so the coarse chunk is meshed exactly as it would be alone. The adaptation is a function of the sample and the stride map only, so two fine chunks that
// meet at the coarse one compute the same values on their common border. That needs: strides that are powers of two, a chunk size that every stride divides, and no two chunks that
// share a sample (corners and edges count) more than one level apart (`IsoSurfaceLodSmooth` makes a map so). Use it with a stride map that follows the camera.
//
//   lod: Lod = {strides = strides[:], chunks = IsoSurfaceChunks(size, CHUNK), chunk_cells = CHUNK}
//   ... set lod.strides[i] by distance, then IsoSurfaceLodSmooth(lod)
//   edges := IsoSurfaceChunkEdges(size, CHUNK, chunk)
//   vertices: [IsoSurfaceTetraVerticesMax(edges)]Vertex, indices: [IsoSurfaceCubesTrianglesMax(edges) * 3]u32, table: [IsoSurfaceTetraTable(edges)]i32
//   v, i, ok := IsoSurfaceCubesLodMesh(field[:], size, 0.5, chunk, lod, vertices[:], indices[:], table[:], materials)

Lod :: struct {
    strides:     []int,      // one per chunk, x + y * chunks.x + z * chunks.x * chunks.y
    chunks:      Vec3i,
    chunk_cells: int,
}

IsoSurfaceLodStride :: proc(lod: Lod, chunk: Vec3i) -> int {
    return lod.strides[chunk.x + chunk.y * lod.chunks.x + chunk.z * lod.chunks.x * lod.chunks.y]
}

// Lowers strides until no two chunks that share a sample differ by more than a factor of two (a chunk becomes finer, never coarser). Returns how many it changed.
IsoSurfaceLodSmooth :: proc(lod: Lod) -> (changed: int) {
    for {
        again: bool
        for cz in 0 ..< lod.chunks.z {
            for cy in 0 ..< lod.chunks.y {
                for cx in 0 ..< lod.chunks.x {
                    here: int = IsoSurfaceLodStride(lod, {cx, cy, cz})
                    limit: int = here
                    for dz in -1 ..= 1 {
                        for dy in -1 ..= 1 {
                            for dx in -1 ..= 1 {
                                n: Vec3i = {cx + dx, cy + dy, cz + dz}
                                if n.x < 0 || n.y < 0 || n.z < 0 || n.x >= lod.chunks.x || n.y >= lod.chunks.y || n.z >= lod.chunks.z { continue }
                                limit = min(limit, 2 * IsoSurfaceLodStride(lod, n))
                            }
                        }
                    }
                    if limit < here {
                        lod.strides[cx + cy * lod.chunks.x + cz * lod.chunks.x * lod.chunks.y] = limit
                        changed += 1
                        again = true
                    }
                }
            }
        }
        if !again { break }
    }
    return
}

// True when every stride is a power of two that divides the chunk size and neighbours are at most one level apart.
IsoSurfaceLodValid :: proc(lod: Lod) -> bool {
    for s in lod.strides {
        if s < 1 || s & (s - 1) != 0 || lod.chunk_cells % s != 0 { return false }
    }
    for cz in 0 ..< lod.chunks.z {
        for cy in 0 ..< lod.chunks.y {
            for cx in 0 ..< lod.chunks.x {
                here: int = IsoSurfaceLodStride(lod, {cx, cy, cz})
                for dz in -1 ..= 1 {
                    for dy in -1 ..= 1 {
                        for dx in -1 ..= 1 {
                            n: Vec3i = {cx + dx, cy + dy, cz + dz}
                            if n.x < 0 || n.y < 0 || n.z < 0 || n.x >= lod.chunks.x || n.y >= lod.chunks.y || n.z >= lod.chunks.z { continue }
                            if here > 2 * IsoSurfaceLodStride(lod, n) { return false }
                        }
                    }
                }
            }
        }
    }
    return true
}

// ---------------------------------------------------------------------------------------------------------------------- the adapted field

@(private)
LodContext :: struct {
    field: []f32,
    size:  Vec3i,
    iso:   f32,
    lod:   Lod,
    own:   int,
    cubes: bool,             // the straight contour of marching cubes instead of the piecewise linear one of the tetrahedra
}

// The largest stride among the chunks that contain a sample (a sample on a chunk border belongs to the chunks on both sides, on an edge or a corner to up to eight).
@(private)
lodTouching :: proc(ctx: ^LodContext, p: Vec3i) -> int {
    C: int = ctx.lod.chunk_cells
    lo, hi: Vec3i
    for a in 0 ..< 3 {
        c: int = p[a] / C
        lo[a] = c
        hi[a] = c
        if p[a] % C == 0 && p[a] > 0 { lo[a] = c - 1 }
        lo[a] = clamp(lo[a], 0, ctx.lod.chunks[a] - 1)
        hi[a] = clamp(hi[a], 0, ctx.lod.chunks[a] - 1)
    }
    best: int = 1
    for z in lo.z ..= hi.z {
        for y in lo.y ..= hi.y {
            for x in lo.x ..= hi.x { best = max(best, IsoSurfaceLodStride(ctx.lod, {x, y, z})) }
        }
    }
    return best
}

// A sample is on a plane between chunks when a coordinate is a multiple of the chunk size and inside the field.
@(private)
lodOnPlane :: proc(ctx: ^LodContext, p: Vec3i, axis: int) -> bool {
    return p[axis] % ctx.lod.chunk_cells == 0 && p[axis] > 0 && p[axis] < ctx.size[axis] - 1
}

@(private)
raw :: proc(ctx: ^LodContext, p: Vec3i) -> f32 {
    return ctx.field[sampleIndex(ctx.size, p.x, p.y, p.z)]
}

// The value of a sample as the chunk of stride `ctx.own` sees it.
@(private)
lodValue :: proc(ctx: ^LodContext, p: Vec3i) -> f32 {
    value: f32 = raw(ctx, p)
    planes: [3]bool
    any_plane: bool
    for a in 0 ..< 3 {
        planes[a] = lodOnPlane(ctx, p, a)
        any_plane ||= planes[a]
    }
    if !any_plane { return value }
    S: int = lodTouching(ctx, p)
    if S <= ctx.own { return value }
    free: [2]int
    n: int
    for a in 0 ..< 3 {
        if planes[a] { continue }
        if n < 2 { free[n] = a }
        n += 1
    }
    if n == 0 { return value }                          // a corner of the chunk grid is a sample of every level
    // the free coordinates that are off the coarse lattice; past the last whole coarse cell the coarse chunk has no surface: leave the sample
    off: [3]bool
    count_off: int
    for i in 0 ..< n {
        a: int = free[i]
        if p[a] % S != 0 {
            off[a] = true
            count_off += 1
            if (p[a] / S) * S + S > ctx.size[a] - 1 { return value }
        }
    }
    if count_off == 0 { return value }                  // a sample of the coarse lattice itself
    if count_off == 1 {
        // on a coarse edge: linear between its two samples (every face and chunk edge that meets there agrees)
        a: int
        for i in 0 ..< n { if off[free[i]] { a = free[i] } }
        low: Vec3i = p
        low[a] = (p[a] / S) * S
        high: Vec3i = low
        high[a] += S
        f: f32 = f32(p[a] - low[a]) / f32(S)
        v0: f32 = raw(ctx, low)
        v1: f32 = raw(ctx, high)
        return v0 + (v1 - v0) * f
    }
    // inside a coarse face: the plane axis is the one that is not free
    u: int = free[0]
    v: int = free[1]
    plane_axis: int = 3 - u - v
    u0: int = (p[u] / S) * S
    v0: int = (p[v] / S) * S
    fu: f32 = f32(p[u] - u0) / f32(S)
    fv: f32 = f32(p[v] - v0) / f32(S)
    at :: proc(ctx: ^LodContext, plane_axis, plane, u, v, cu, cv: int) -> f32 {
        q: Vec3i
        q[plane_axis] = plane
        q[u] = cu
        q[v] = cv
        return raw(ctx, q)
    }
    plane: int = p[plane_axis]
    if !ctx.cubes {
        a: f32 = at(ctx, plane_axis, plane, u, v, u0, v0)
        b: f32 = at(ctx, plane_axis, plane, u, v, u0 + S, v0)
        c: f32 = at(ctx, plane_axis, plane, u, v, u0, v0 + S)
        d: f32 = at(ctx, plane_axis, plane, u, v, u0 + S, v0 + S)
        // two triangles around the diagonal from (u0, v0) to (u0 + S, v0 + S), the cut of the tetrahedra on every face
        if fu >= fv { return a + (b - a) * fu + (d - b) * fv }
        return a + (c - a) * fv + (d - c) * fu
    }
    face: FaceLines = lodFace(ctx, plane_axis, plane, u, v, u0, v0, S)
    return lodFaceValue(face, ctx.iso, {f32(p[u]), f32(p[v])})
}

// The contour of a coarse face of marching cubes: none (all four corners on one side) or the straight lines between the crossings, around each inside corner when two are
// diagonal (the face rule of the cubes table).
@(private)
FaceLines :: struct {
    count:   int,
    from:    [2][2]f32,
    to:      [2][2]f32,
    sign:    [2]f32,           // the side of the line that is inside
    uniform: f32,              // with no line: a value on the side of the whole face
    scale:   f32,              // value per unit of distance, so the adapted samples have the size of the real ones
}

@(private)
lodFace :: proc(ctx: ^LodContext, plane_axis, plane, u, v, u0, v0, S: int) -> FaceLines {
    cu: [4]int = {u0, u0 + S, u0 + S, u0}
    cv: [4]int = {v0, v0, v0 + S, v0 + S}
    vals: [4]f32
    idx: [4]int
    inside: [4]bool
    pos: [4][2]f32
    n_inside: int
    largest: f32
    for i in 0 ..< 4 {
        q: Vec3i
        q[plane_axis] = plane
        q[u] = cu[i]
        q[v] = cv[i]
        idx[i] = sampleIndex(ctx.size, q.x, q.y, q.z)
        vals[i] = ctx.field[idx[i]]
        inside[i] = vals[i] >= ctx.iso
        pos[i] = {f32(cu[i]), f32(cv[i])}
        if inside[i] { n_inside += 1 }
        largest = max(largest, abs(vals[i] - ctx.iso))
    }
    face: FaceLines
    face.scale = largest / f32(S) if largest > 0 else 1
    // where the face edge from corner i to corner i + 1 is crossed: ends in the order of their sample index, as `crossing` does, so the bits are the coarse mesh's own
    crossing_of :: proc(i: int, idx: ^[4]int, vals: ^[4]f32, pos: ^[4][2]f32, iso: f32) -> [2]f32 {
        from, to: int = i, (i + 1) % 4
        if idx[from] > idx[to] { from, to = to, from }
        t: f32 = (iso - vals[from]) / (vals[to] - vals[from])
        return {pos[from].x + (pos[to].x - pos[from].x) * t, pos[from].y + (pos[to].y - pos[from].y) * t}
    }
    crossed: [4]bool
    count: int
    for i in 0 ..< 4 {
        crossed[i] = inside[i] != inside[(i + 1) % 4]
        if crossed[i] { count += 1 }
    }
    if count == 0 {
        // all on one side: a value of that side from the corners
        face.uniform = vals[0]
        for i in 1 ..< 4 { face.uniform = min(face.uniform, vals[i]) if n_inside == 4 else max(face.uniform, vals[i]) }
        return face
    }
    add :: proc(face: ^FaceLines, a, b: [2]f32, inside_corners, outside_corners: []int, pos: ^[4][2]f32) {
        face.from[face.count] = a
        face.to[face.count] = b
        dir: [2]f32 = b - a
        normal: [2]f32 = {-dir.y, dir.x}
        total: f32
        for c in inside_corners { total += normal.x * (pos[c].x - a.x) + normal.y * (pos[c].y - a.y) }
        for c in outside_corners { total -= normal.x * (pos[c].x - a.x) + normal.y * (pos[c].y - a.y) }
        face.sign[face.count] = 1 if total >= 0 else -1
        face.count += 1
    }
    if count == 2 {
        ends: [2][2]f32
        k: int
        for i in 0 ..< 4 { if crossed[i] { ends[k] = crossing_of(i, &idx, &vals, &pos, ctx.iso); k += 1 } }
        ins, outs: [4]int
        ni, no: int
        for i in 0 ..< 4 {
            if inside[i] { ins[ni] = i; ni += 1 } else { outs[no] = i; no += 1 }
        }
        add(&face, ends[0], ends[1], ins[:ni], outs[:no], &pos)
    } else {
        for corner in 0 ..< 4 {
            if !inside[corner] { continue }
            before: int = (corner + 3) % 4
            a: [2]f32 = crossing_of(before, &idx, &vals, &pos, ctx.iso)
            b: [2]f32 = crossing_of(corner, &idx, &vals, &pos, ctx.iso)
            others: [1]int = {corner}
            add(&face, a, b, others[:], nil, &pos)
        }
    }
    return face
}

// The signed distance to the contour of a face (positive inside) at a point of its plane, and the sample value that stands for it.
@(private)
lodFaceDistance :: proc(face: FaceLines, p: [2]f32) -> f32 {
    best: f32 = -max(f32)
    for k in 0 ..< face.count {
        dir: [2]f32 = face.to[k] - face.from[k]
        length: f32 = math.sqrt(dir.x * dir.x + dir.y * dir.y)
        normal: [2]f32 = {-dir.y, dir.x} / length
        d: f32 = face.sign[k] * (normal.x * (p.x - face.from[k].x) + normal.y * (p.y - face.from[k].y))
        best = max(best, d)
    }
    return best
}

@(private)
lodFaceValue :: proc(face: FaceLines, iso: f32, p: [2]f32) -> f32 {
    if face.count == 0 { return face.uniform }
    return iso + lodFaceDistance(face, p) * face.scale
}

// ---------------------------------------------------------------------------------------------------------------------- crossings

// The crossing of a cell edge for marching cubes. An edge that lies in the face between two chunks of different level, off the coarse lattice, is cut where the coarse contour of that
// face is (the intersection with its line), not by interpolating the adapted samples, so the fine vertices lie on the coarse mesh's own edges. Everything else is `crossing`.
@(private)
lodCrossing :: proc(
    ctx: ^LodContext, cell: Vec3i, stride: int, positions: ^[8]Vec3, values: ^[8]f32, indices: ^[8]int, iso: f32, a, b: int,
) -> (position: Vec3, from, to: int) {
    position, from, to = crossing(positions, values, indices, iso, a, b)
    if ctx == nil || !ctx.cubes { return }
    pa: Vec3i = cell + CORNERS[a] * stride
    pb: Vec3i = cell + CORNERS[b] * stride
    e: int = -1
    for axis in 0 ..< 3 { if pa[axis] != pb[axis] { e = axis } }
    for plane in 0 ..< 3 {
        if plane == e || pa[plane] != pb[plane] || !lodOnPlane(ctx, pa, plane) { continue }
        S: int = min(lodTouching(ctx, pa), lodTouching(ctx, pb))
        if S <= ctx.own { continue }
        w: int = 3 - e - plane
        if pa[w] % S == 0 { continue }                                  // along a coarse edge: interpolation gives its crossing
        low_e: int = min(pa[e], pb[e])
        if (pa[w] / S) * S + S > ctx.size[w] - 1 || (low_e / S) * S + S > ctx.size[e] - 1 { continue }
        u: int = min(e, w)
        v: int = max(e, w)
        face: FaceLines = lodFace(ctx, plane, pa[plane], u, v, (min(pa[u], pb[u]) / S) * S, (min(pa[v], pb[v]) / S) * S, S)
        if face.count == 0 { continue }
        // along the edge from `from` to `to` (as the sample order has it), where does a line of the face change sign
        pf: Vec3i = pa if indices[a] < indices[b] else pb
        pt: Vec3i = pb if indices[a] < indices[b] else pa
        for k in 0 ..< face.count {
            dir: [2]f32 = face.to[k] - face.from[k]
            length: f32 = math.sqrt(dir.x * dir.x + dir.y * dir.y)
            normal: [2]f32 = {-dir.y, dir.x} / length
            df: f32 = face.sign[k] * (normal.x * (f32(pf[u]) - face.from[k].x) + normal.y * (f32(pf[v]) - face.from[k].y))
            dt: f32 = face.sign[k] * (normal.x * (f32(pt[u]) - face.from[k].x) + normal.y * (f32(pt[v]) - face.from[k].y))
            if (df > 0) == (dt > 0) { continue }
            t: f32 = df / (df - dt)
            point: [2]f32 = {f32(pf[u]) + f32(pt[u] - pf[u]) * t, f32(pf[v]) + f32(pt[v] - pf[v]) * t}
            if abs(lodFaceDistance(face, point)) > 0.001 * f32(S) { continue }      // another line of a saddle face owns this crossing
            from_position: Vec3 = {f32(pf.x), f32(pf.y), f32(pf.z)}
            to_position: Vec3 = {f32(pt.x), f32(pt.y), f32(pt.z)}
            return from_position + (to_position - from_position) * t, from, to
        }
    }
    return
}

// ---------------------------------------------------------------------------------------------------------------------- the meshes

@(private)
lodSink :: proc(field: []f32, size: Vec3i, edges: Edges, stride: int, vertices: []Vertex, indices: []u32, table: []i32, materials: []u8, iso: f32) -> (sink: MeshSink, ok: bool) {
    origin: Vec3i = {clamp(edges.min.x, 0, size.x - 1), clamp(edges.min.y, 0, size.y - 1), clamp(edges.min.z, 0, size.z - 1)}
    last: Vec3i = {clamp(edges.max.x, 0, size.x - 1), clamp(edges.max.y, 0, size.y - 1), clamp(edges.max.z, 0, size.z - 1)}
    dims: Vec3i = (last - origin) / stride + 1
    if len(table) < 7 * dims.x * dims.y * dims.z { return {}, false }
    for i in 0 ..< 7 * dims.x * dims.y * dims.z { table[i] = -1 }
    return {field = field, size = size, iso = iso, materials = materials, origin = origin, dims = dims, stride = stride, table = table, vertices = vertices, indices = indices}, true
}

// A chunk of marching tetrahedra at its level of detail, its border to finer or coarser chunks exact (see the top of this file). Buffers as for IsoSurfaceTetraMesh.
IsoSurfaceTetraLodMesh :: proc(
    field: []f32, size: Vec3i, iso: f32, chunk: Vec3i, lod: Lod, vertices: []Vertex, indices: []u32, table: []i32, materials: []u8 = nil,
) -> (vertex_count, index_count: int, ok: bool) {
    stride: int = IsoSurfaceLodStride(lod, chunk)
    edges: Edges = IsoSurfaceChunkEdges(size, lod.chunk_cells, chunk)
    sink, fits := lodSink(field, size, edges, stride, vertices, indices, table, materials, iso)
    if !fits { return 0, 0, false }
    ctx: LodContext = {field = field, size = size, iso = iso, lod = lod, own = stride}
    _, _ = tetraCore(field, size, iso, edges, nil, &sink, stride, &ctx)
    return sink.vertex_count, sink.index_count, !sink.failed
}

// A chunk of marching cubes at its level of detail, its border exact too.
IsoSurfaceCubesLodMesh :: proc(
    field: []f32, size: Vec3i, iso: f32, chunk: Vec3i, lod: Lod, vertices: []Vertex, indices: []u32, table: []i32, materials: []u8 = nil,
) -> (vertex_count, index_count: int, ok: bool) {
    stride: int = IsoSurfaceLodStride(lod, chunk)
    edges: Edges = IsoSurfaceChunkEdges(size, lod.chunk_cells, chunk)
    sink, fits := lodSink(field, size, edges, stride, vertices, indices, table, materials, iso)
    if !fits { return 0, 0, false }
    ctx: LodContext = {field = field, size = size, iso = iso, lod = lod, own = stride, cubes = true}
    _, _ = cubesCore(field, size, iso, edges, nil, &sink, stride, &ctx)
    return sink.vertex_count, sink.index_count, !sink.failed
}

// ---------------------------------------------------------------------------------------------------------------------- surface nets

@(private)
cellVertexStride :: proc(field: []f32, size: Vec3i, iso: f32, x, y, z, stride: int) -> Vec3 {
    values: [8]f32
    for i in 0 ..< 8 { values[i] = field[sampleIndex(size, x + CORNERS[i].x * stride, y + CORNERS[i].y * stride, z + CORNERS[i].z * stride)] }
    sum: Vec3
    count: f32
    for pair in CELL_EDGES {
        a: f32 = values[pair[0]]
        b: f32 = values[pair[1]]
        if (a >= iso) == (b >= iso) { continue }
        t: f32 = (iso - a) / (b - a)
        from: Vec3 = {f32(CORNERS[pair[0]].x), f32(CORNERS[pair[0]].y), f32(CORNERS[pair[0]].z)}
        to: Vec3 = {f32(CORNERS[pair[1]].x), f32(CORNERS[pair[1]].y), f32(CORNERS[pair[1]].z)}
        sum += from + (to - from) * t
        count += 1
    }
    base: Vec3 = {f32(x), f32(y), f32(z)}
    s: f32 = f32(stride)
    if count == 0 { return base + 0.5 * s }
    return base + sum / count * s
}

// The room of a chunk of surface nets at a level of detail with a skirt: vertices and indices (a boundary edge of the patch hangs a strip of two vertices and four triangles).
IsoSurfaceMeshLodMax :: proc(edges: Edges) -> (vertices, indices: int) {
    cx: int = max(edges.max.x - edges.min.x, 0) + 1
    cy: int = max(edges.max.y - edges.min.y, 0) + 1
    cz: int = max(edges.max.z - edges.min.z, 0) + 1
    side: int = 2 * (cx * cy + cy * cz + cx * cz)
    return IsoSurfaceMeshVerticesMax(edges) + 8 * side, 6 * cx * cy * cz + 24 * side
}

// The scratch of the skirt: a table of the edges of the patch.
IsoSurfaceSkirtScratch :: proc(max_indices: int) -> int {
    size: int = 8
    for size < max_indices * 2 { size *= 2 }
    return 3 * size
}

// A chunk of surface nets at its level of detail. Cells and edges step by the chunk's stride; chunks of the same stride meet exactly, as with `IsoSurfaceMesh`. Between levels there is
// no exact seam (a vertex lies inside its cell, so a coarse patch and a fine one overlap and leave slivers): a skirt hangs from every boundary edge of the patch by the vector
// `skirt` (down, `{0, -stride, 0}`), seen from both sides, to hide the slivers; zero for none. `scratch` is IsoSurfaceSkirtScratch(len(indices)) when a skirt is wanted.
IsoSurfaceMeshLod :: proc(
    field: []f32, size: Vec3i, iso: f32, chunk: Vec3i, lod: Lod, skirt: Vec3, vertices: []Vertex, indices: []u32, table: []i32, scratch: []i32, materials: []u8 = nil,
) -> (vertex_count, index_count: int, ok: bool) {
    assert(size.x >= 3 && size.y >= 3 && size.z >= 3)
    stride: int = IsoSurfaceLodStride(lod, chunk)
    edges: Edges = IsoSurfaceChunkEdges(size, lod.chunk_cells, chunk)
    range: Edges = {
        {clamp(edges.min.x, 0, size.x), clamp(edges.min.y, 0, size.y), clamp(edges.min.z, 0, size.z)},
        {clamp(edges.max.x, 0, size.x), clamp(edges.max.y, 0, size.y), clamp(edges.max.z, 0, size.z)},
    }
    dims: Vec3i = (range.max - range.min) / stride + 2
    if len(table) < dims.x * dims.y * dims.z { return 0, 0, false }
    for i in 0 ..< dims.x * dims.y * dims.z { table[i] = -1 }
    for z := range.min.z; z < range.max.z; z += stride {
        for y := range.min.y; y < range.max.y; y += stride {
            for x := range.min.x; x < range.max.x; x += stride {
                here: Vec3i = {x, y, z}
                inside_here: bool = field[sampleIndex(size, x, y, z)] >= iso
                for axis in 0 ..< 3 {
                    b: int = (axis + 1) % 3
                    c: int = (axis + 2) % 3
                    if here[axis] > size[axis] - 1 - stride { continue }
                    if here[b] < stride || here[b] > size[b] - 1 - stride || here[c] < stride || here[c] > size[c] - 1 - stride { continue }
                    other: Vec3i = here
                    other[axis] += stride
                    if inside_here == (field[sampleIndex(size, other.x, other.y, other.z)] >= iso) { continue }
                    offsets: [4][2]int = {{-1, -1}, {0, -1}, {0, 0}, {-1, 0}}
                    quad: [4]u32
                    for i in 0 ..< 4 {
                        j: int = i if inside_here else 3 - i
                        cell: Vec3i = here
                        cell[b] += offsets[j][0] * stride
                        cell[c] += offsets[j][1] * stride
                        rel: Vec3i = (cell - range.min) / stride + 1
                        slot: int = rel.x + rel.y * dims.x + rel.z * dims.x * dims.y
                        if table[slot] < 0 {
                            if vertex_count >= len(vertices) { return vertex_count, index_count, false }
                            position: Vec3 = cellVertexStride(field, size, iso, cell.x, cell.y, cell.z, stride)
                            material: u8
                            if materials != nil && stride == 1 {
                                material = cellMaterial(field, size, materials, cell)
                            } else if materials != nil {
                                // the strongest fine sample inside the cell that is nearest the vertex
                                best: f32 = -math.F32_MAX
                                nearest: Vec3i = {int(position.x + 0.5), int(position.y + 0.5), int(position.z + 0.5)}
                                for dz in -1 ..= 1 {
                                    for dy in -1 ..= 1 {
                                        for dx in -1 ..= 1 {
                                            q: Vec3i = nearest + {dx, dy, dz}
                                            if q.x < cell.x || q.y < cell.y || q.z < cell.z || q.x > cell.x + stride || q.y > cell.y + stride || q.z > cell.z + stride { continue }
                                            sample: int = sampleIndex(size, q.x, q.y, q.z)
                                            if field[sample] > best {
                                                best = field[sample]
                                                material = materials[sample]
                                            }
                                        }
                                    }
                                }
                            }
                            vertices[vertex_count] = {position, IsoSurfaceNormal(field, size, position), material}
                            table[slot] = i32(vertex_count)
                            vertex_count += 1
                        }
                        quad[i] = u32(table[slot])
                    }
                    if index_count + 6 > len(indices) { return vertex_count, index_count, false }
                    p: [4]Vec3 = {vertices[quad[0]].position, vertices[quad[1]].position, vertices[quad[2]].position, vertices[quad[3]].position}
                    six: [6]u32
                    if distanceSquared(p[0], p[2]) <= distanceSquared(p[1], p[3]) {
                        six = {quad[0], quad[1], quad[2], quad[0], quad[2], quad[3]}
                    } else {
                        six = {quad[1], quad[2], quad[3], quad[1], quad[3], quad[0]}
                    }
                    copy(indices[index_count:], six[:])
                    index_count += 6
                }
            }
        }
    }
    if skirt != {} { vertex_count, index_count, ok = hangSkirts(vertices, indices, vertex_count, index_count, skirt, scratch); return }
    return vertex_count, index_count, true
}

// Hangs a strip from every edge of the triangles that only one triangle uses.
@(private)
hangSkirts :: proc(vertices: []Vertex, indices: []u32, vertex_count, index_count: int, skirt: Vec3, scratch: []i32) -> (int, int, bool) {
    size: int = 8
    for size < len(indices) * 2 { size *= 2 }
    assert(len(scratch) >= 3 * size, "scratch is too small: IsoSurfaceSkirtScratch")
    for i in 0 ..< 3 * size { scratch[i] = -1 }
    mask: int = size - 1
    // a table of the edges: (low vertex, high vertex, number of triangles)
    slot_of :: proc(scratch: []i32, mask: int, a, b: u32, insert: bool) -> int {
        low: u32 = min(a, b)
        high: u32 = max(a, b)
        h: u64 = (u64(low) << 32 | u64(high)) * 0x9E3779B97F4A7C15
        position: int = int(h ~ (h >> 31)) & mask
        for scratch[position * 3] >= 0 {
            if u32(scratch[position * 3]) == low && u32(scratch[position * 3 + 1]) == high { return position }
            position = (position + 1) & mask
        }
        if insert {
            scratch[position * 3] = i32(low)
            scratch[position * 3 + 1] = i32(high)
            scratch[position * 3 + 2] = 0
        }
        return position
    }
    for t in 0 ..< index_count / 3 {
        for e in 0 ..< 3 {
            slot: int = slot_of(scratch, mask, indices[t * 3 + e], indices[t * 3 + (e + 1) % 3], true)
            scratch[slot * 3 + 2] += 1
        }
    }
    vc: int = vertex_count
    ic: int = index_count
    for t in 0 ..< index_count / 3 {
        for e in 0 ..< 3 {
            a: u32 = indices[t * 3 + e]
            b: u32 = indices[t * 3 + (e + 1) % 3]
            slot: int = slot_of(scratch, mask, a, b, false)
            if scratch[slot * 3 + 2] != 1 { continue }
            if vc + 2 > len(vertices) || ic + 12 > len(indices) { return vc, ic, false }
            ca: u32 = u32(vc)
            vertices[vc] = vertices[a]
            vertices[vc].position += skirt
            vertices[vc + 1] = vertices[b]
            vertices[vc + 1].position += skirt
            vc += 2
            quad: [12]u32 = {a, b, ca + 1, a, ca + 1, ca, a, ca + 1, b, a, ca, ca + 1}
            for v in quad {
                indices[ic] = v
                ic += 1
            }
        }
    }
    return vc, ic, true
}
