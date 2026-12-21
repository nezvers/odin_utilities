package isosurface3d

import "core:math"

// The surface as an indexed mesh with smooth normals, for rendering: every vertex is stored once and the triangles are index triples (`IsoSurfaceIn` gives loose triangles, which
// is what collision wants). The positions and triangles are exactly those of IsoSurfaceIn (same order, same winding); a vertex's normal is the gradient of the field at its place,
// so shading is smooth and the normals at the border of two chunks agree (a vertex that two chunks both use is stored in each, with the same position and normal).
//
//   table: [IsoSurfaceMeshTable(edges)]i32                   // scratch, used during the call
//   vertices: [IsoSurfaceMeshVerticesMax(edges)]Vertex
//   indices: [IsoSurfaceTrianglesMax(edges) * 3]u32
//   vertex_count, index_count, ok := IsoSurfaceMesh(field[:], size, 0.5, edges, vertices[:], indices[:], table[:])

Vertex :: struct {
    position: Vec3,
    normal:   Vec3,         // unit length, out of the solid
    material: u8,           // the material of the strongest inside corner of the cell (0 without a materials array)
}

// The cells whose vertices the quads of the edges use: one cell before the range and the last one of it, on every axis
@(private)
meshCells :: proc(edges: Edges) -> Vec3i {
    return {max(edges.max.x - edges.min.x, 0) + 2, max(edges.max.y - edges.min.y, 0) + 2, max(edges.max.z - edges.min.z, 0) + 2}
}

// The size of the scratch table
IsoSurfaceMeshTable :: proc(edges: Edges) -> int {
    cells: Vec3i = meshCells(edges)
    return cells.x * cells.y * cells.z
}

// The most vertices a range can need (a vertex per cell it touches)
IsoSurfaceMeshVerticesMax :: proc(edges: Edges) -> int {
    return IsoSurfaceMeshTable(edges)
}

// Meshes the edges of a range (a chunk or the whole field). ok is false when a buffer was too small; the counts are then not complete.
IsoSurfaceMesh :: proc(
    field: []f32, size: Vec3i, iso: f32, edges: Edges, vertices: []Vertex, indices: []u32, table: []i32, materials: []u8 = nil,
) -> (vertex_count, index_count: int, ok: bool) {
    assert(size.x >= 3 && size.y >= 3 && size.z >= 3, "a field needs at least 3 samples a side")
    assert(len(field) >= size.x * size.y * size.z)
    range: Edges = {
        {clamp(edges.min.x, 0, size.x), clamp(edges.min.y, 0, size.y), clamp(edges.min.z, 0, size.z)},
        {clamp(edges.max.x, 0, size.x), clamp(edges.max.y, 0, size.y), clamp(edges.max.z, 0, size.z)},
    }
    cells: Vec3i = meshCells(range)
    if len(table) < cells.x * cells.y * cells.z { return 0, 0, false }
    for i in 0 ..< cells.x * cells.y * cells.z { table[i] = -1 }
    for z in range.min.z ..< range.max.z {
        for y in range.min.y ..< range.max.y {
            for x in range.min.x ..< range.max.x {
                here: Vec3i = {x, y, z}
                inside_here: bool = field[sampleIndex(size, x, y, z)] >= iso
                for axis in 0 ..< 3 {
                    b: int = (axis + 1) % 3
                    c: int = (axis + 2) % 3
                    if here[axis] > size[axis] - 2 { continue }
                    if here[b] < 1 || here[b] > size[b] - 2 || here[c] < 1 || here[c] > size[c] - 2 { continue }
                    other: Vec3i = here
                    other[axis] += 1
                    if inside_here == (field[sampleIndex(size, other.x, other.y, other.z)] >= iso) { continue }
                    offsets: [4][2]int = {{-1, -1}, {0, -1}, {0, 0}, {-1, 0}}
                    quad: [4]u32
                    for i in 0 ..< 4 {
                        j: int = i if inside_here else 3 - i
                        cell: Vec3i = here
                        cell[b] += offsets[j][0]
                        cell[c] += offsets[j][1]
                        slot: int = (cell.x - range.min.x + 1) + (cell.y - range.min.y + 1) * cells.x + (cell.z - range.min.z + 1) * cells.x * cells.y
                        if table[slot] < 0 {
                            if vertex_count >= len(vertices) { return vertex_count, index_count, false }
                            position: Vec3 = cellVertex(field, size, iso, cell.x, cell.y, cell.z)
                            vertices[vertex_count] = {position, IsoSurfaceNormal(field, size, position), cellMaterial(field, size, materials, cell)}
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
    return vertex_count, index_count, true
}

// The material of the inside corner with the highest field value (the one that most owns the cell's surface)
@(private)
cellMaterial :: proc(field: []f32, size: Vec3i, materials: []u8, cell: Vec3i) -> u8 {
    if materials == nil { return 0 }
    best: f32 = -math.F32_MAX
    material: u8
    for corner in CORNERS {
        index: int = sampleIndex(size, cell.x + corner.x, cell.y + corner.y, cell.z + corner.z)
        if field[index] > best {
            best = field[index]
            material = materials[index]
        }
    }
    return material
}
