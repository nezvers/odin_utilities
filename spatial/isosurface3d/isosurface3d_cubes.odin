package isosurface3d

// The third mesher: marching cubes, with a table that is BUILT when the program starts instead of typed in (a hand typed 256 entry table is where such code goes wrong). Per case the
// crossed edges of the cube are joined by what happens on each of its six faces: a face with two crossed edges joins them, a face with four (a saddle: two inside corners on a
// diagonal) joins the edges around each inside corner, so the inside corners stay apart. That decision depends only on the four corners of the face, so the two cells that share a face
// agree on it and the mesh is closed without any ambiguity tables. The joined edges form loops; every loop is oriented once (its normal against the inside to outside direction of its
// edges) and cut into a fan of triangles. Vertices lie on grid edges, computed from the two samples of the edge (same bits from every cell), so chunks meet exactly like the other
// meshers.
//
// About a third of the triangles of marching tetrahedra (`IsoSurfaceTetra`) and the same sharpness on box corners; the fans of the bigger loops are less even than the hand made
// triangulations of the classic table, which only matters for the look of a shaded mesh. The call is the same as the others:
//
//   triangles: [IsoSurfaceCubesTrianglesMax(edges)]Triangle
//   count, ok := IsoSurfaceCubes(field[:], size, 0.5, edges, triangles[:])
//
// `IsoSurfaceCubesMesh` is the indexed mesh (vertex per grid edge crossing, smooth normal, material), with the scratch table sizes of `IsoSurfaceTetraTable` / `IsoSurfaceTetraVerticesMax`.

// The edges of a cube as pairs of corners (indices into CORNERS), low corner first: x edges, y edges, z edges
@(private)
CUBE_EDGES: [12][2]int = {{0, 1}, {2, 3}, {4, 5}, {6, 7}, {0, 2}, {1, 3}, {4, 6}, {5, 7}, {0, 4}, {1, 5}, {2, 6}, {3, 7}}

// The loops of one case: edge numbers in walking order (outward fronts)
@(private)
CubeCase :: struct {
    loops: u8,
    sizes: [4]u8,
    edge:  [4][12]u8,
}

@(private)
CUBE_CASES: [256]CubeCase

@(init)
buildCubeCases :: proc "contextless" () {
    for index in 0 ..< 256 {
        inside :: proc "contextless" (index, corner: int) -> bool { return index >> uint(corner) & 1 == 1 }
        crossed: [12]bool
        for pair, e in CUBE_EDGES { crossed[e] = inside(index, pair[0]) != inside(index, pair[1]) }
        // links[e]: the two edges that edge e is joined to, one through each of its two faces
        links: [12][2]int
        counts: [12]int
        join :: proc "contextless" (links: ^[12][2]int, counts: ^[12]int, a, b: int) {
            links[a][counts[a]] = b
            links[b][counts[b]] = a
            counts[a] += 1
            counts[b] += 1
        }
        for axis in 0 ..< 3 {
            for side in 0 ..< 2 {
                face: [4]int
                n: int
                for e in 0 ..< 12 {
                    pair := CUBE_EDGES[e]
                    if (pair[0] >> uint(axis)) & 1 == side && (pair[1] >> uint(axis)) & 1 == side {
                        face[n] = e
                        n += 1
                    }
                }
                hits: [4]int
                m: int
                for e in face { if crossed[e] { hits[m] = e; m += 1 } }
                if m == 2 {
                    join(&links, &counts, hits[0], hits[1])
                } else if m == 4 {
                    // a saddle: around every inside corner of the face the two crossed edges that meet there are joined
                    for corner in 0 ..< 8 {
                        if (corner >> uint(axis)) & 1 != side || !inside(index, corner) { continue }
                        a, b: int = -1, -1
                        for e in face {
                            pair := CUBE_EDGES[e]
                            if pair[0] == corner || pair[1] == corner { if a < 0 { a = e } else { b = e } }
                        }
                        join(&links, &counts, a, b)
                    }
                }
            }
        }
        done: [12]bool
        entry: CubeCase
        for start in 0 ..< 12 {
            if !crossed[start] || done[start] { continue }
            loop: [12]int
            length: int
            previous: int = -1
            current: int = start
            for {
                loop[length] = current
                length += 1
                done[current] = true
                next: int = links[current][0]
                if previous >= 0 && next == previous { next = links[current][1] }
                previous, current = current, next
                if current == start || length >= 12 { break }
            }
            // orientation: the Newell normal of the edge midpoints against the way from inside corners to outside corners
            mid :: proc "contextless" (e: int) -> [3]f32 {
                a := CORNERS[CUBE_EDGES[e][0]]
                c := CORNERS[CUBE_EDGES[e][1]]
                return {f32(a.x + c.x) * 0.5, f32(a.y + c.y) * 0.5, f32(a.z + c.z) * 0.5}
            }
            normal: [3]f32
            reference: [3]f32
            for i in 0 ..< length {
                p: [3]f32 = mid(loop[i])
                q: [3]f32 = mid(loop[(i + 1) % length])
                normal += {(p.y - q.y) * (p.z + q.z), (p.z - q.z) * (p.x + q.x), (p.x - q.x) * (p.y + q.y)}
                pair := CUBE_EDGES[loop[i]]
                low, high := CORNERS[pair[0]], CORNERS[pair[1]]
                direction: [3]f32 = {f32(high.x - low.x), f32(high.y - low.y), f32(high.z - low.z)}
                if inside(index, pair[1]) { direction = -direction }
                reference += direction
            }
            if normal.x * reference.x + normal.y * reference.y + normal.z * reference.z < 0 {
                for i in 0 ..< length / 2 { loop[i], loop[length - 1 - i] = loop[length - 1 - i], loop[i] }
            }
            entry.sizes[entry.loops] = u8(length)
            for i in 0 ..< length { entry.edge[entry.loops][i] = u8(loop[i]) }
            entry.loops += 1
        }
        CUBE_CASES[index] = entry
    }
}

// A loop of n edges is cut into n - 2 triangles; the cases have at most 10 in all
IsoSurfaceCubesTrianglesMax :: proc(edges: Edges) -> int {
    return 10 * max(edges.max.x - edges.min.x, 0) * max(edges.max.y - edges.min.y, 0) * max(edges.max.z - edges.min.z, 0)
}

// The surface pieces of the cells in a range (a chunk). `out` may be too small: count says how many there were, ok is false, and `out` holds the first len(out).
IsoSurfaceCubes :: proc(field: []f32, size: Vec3i, iso: f32, edges: Edges, out: []Triangle) -> (count: int, ok: bool) {
    return cubesCore(field, size, iso, edges, out, nil, 1, nil)
}

// The same surface as an indexed mesh, like `IsoSurfaceTetraMesh` (same scratch table and vertex bound).
IsoSurfaceCubesMesh :: proc(
    field: []f32, size: Vec3i, iso: f32, edges: Edges, vertices: []Vertex, indices: []u32, table: []i32, materials: []u8 = nil,
) -> (vertex_count, index_count: int, ok: bool) {
    origin: Vec3i = {clamp(edges.min.x, 0, size.x - 1), clamp(edges.min.y, 0, size.y - 1), clamp(edges.min.z, 0, size.z - 1)}
    last: Vec3i = {clamp(edges.max.x, 0, size.x - 1), clamp(edges.max.y, 0, size.y - 1), clamp(edges.max.z, 0, size.z - 1)}
    dims: Vec3i = last - origin + 1
    if len(table) < 7 * dims.x * dims.y * dims.z { return 0, 0, false }
    for i in 0 ..< 7 * dims.x * dims.y * dims.z { table[i] = -1 }
    sink: MeshSink = {field = field, size = size, iso = iso, materials = materials, origin = origin, dims = dims, table = table, vertices = vertices, indices = indices}
    _, _ = cubesCore(field, size, iso, edges, nil, &sink, 1, nil)
    return sink.vertex_count, sink.index_count, !sink.failed
}

@(private)
cubesCore :: proc(field: []f32, size: Vec3i, iso: f32, edges: Edges, out: []Triangle, sink: ^MeshSink, stride: int, lod: ^LodContext) -> (count: int, ok: bool) {
    assert(size.x >= 2 && size.y >= 2 && size.z >= 2)
    assert(len(field) >= size.x * size.y * size.z)
    range: Edges = {
        {clamp(edges.min.x, 0, size.x - 1), clamp(edges.min.y, 0, size.y - 1), clamp(edges.min.z, 0, size.z - 1)},
        {clamp(edges.max.x, 0, size.x - 1), clamp(edges.max.y, 0, size.y - 1), clamp(edges.max.z, 0, size.z - 1)},
    }
    for z := range.min.z; z + stride <= range.max.z; z += stride {
        for y := range.min.y; y + stride <= range.max.y; y += stride {
            for x := range.min.x; x + stride <= range.max.x; x += stride {
                values: [8]f32
                indices: [8]int
                positions: [8]Vec3
                index: int
                for i in 0 ..< 8 {
                    p: Vec3i = {x, y, z} + CORNERS[i] * stride
                    indices[i] = sampleIndex(size, p.x, p.y, p.z)
                    values[i] = field[indices[i]] if lod == nil else lodValue(lod, p)
                    positions[i] = {f32(p.x), f32(p.y), f32(p.z)}
                    if values[i] >= iso { index |= 1 << uint(i) }
                }
                if index == 0 || index == 255 { continue }
                entry: ^CubeCase = &CUBE_CASES[index]
                cell: Vec3i = {x, y, z}
                for l in 0 ..< int(entry.loops) {
                    n: int = int(entry.sizes[l])
                    points: [12]Vec3
                    ends: [12][2]int
                    for i in 0 ..< n {
                        pair := CUBE_EDGES[entry.edge[l][i]]
                        position, from, to := lodCrossing(lod, cell, stride, &positions, &values, &indices, iso, pair[0], pair[1])
                        points[i] = position
                        ends[i] = {from, to}
                    }
                    for i in 1 ..< n - 1 {
                        if sink != nil {
                            if sink.index_count + 3 > len(sink.indices) {
                                sink.failed = true
                            } else {
                                sink.indices[sink.index_count] = sinkVertex(sink, cell, ends[0][0], ends[0][1], points[0])
                                sink.indices[sink.index_count + 1] = sinkVertex(sink, cell, ends[i][0], ends[i][1], points[i])
                                sink.indices[sink.index_count + 2] = sinkVertex(sink, cell, ends[i + 1][0], ends[i + 1][1], points[i + 1])
                                sink.index_count += 3
                            }
                        } else if count < len(out) {
                            out[count] = {points[0], points[i], points[i + 1]}
                        }
                        count += 1
                    }
                }
            }
        }
    }
    return count, count <= len(out)
}
