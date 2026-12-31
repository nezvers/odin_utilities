package render_mesh

import "core:math"

// The mesh types that renderers and mesh tools share: a vertex, and a part (a range of the index buffer with one material). Nothing here allocates or depends on a framework.

// A vertex: the attributes a viewer needs (the simplifier of meshoptimizer keeps normals and uvs in its error metric).
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    uv:       [2]f32,
}

// A range of the index buffer that is drawn with one material: a mesh made of several parts keeps its materials through a tool chain
Part :: struct {
    index_offset: int,
    index_count:  int,
    color:        [4]f32,     // the base color factor (linear), what a viewer paints the part with
    image:        int,        // the base color texture: 1 + the index of an image the loader returned next to the parts, 0 for none (so a zero Part has no texture)
    // the rest of the glTF material that a viewer does not need but a saved file should keep (zero values: a dull black, opaque, one sided material)
    metallic:     f32,
    roughness:    f32,
    emissive:     [3]f32,
    alpha_mode:   PartAlpha,
    alpha_cutoff: f32,        // for .Mask
    depth_first:  bool,       // for .Blend: draw the part as one surface, depth first then colour with an equal test (only the nearest layer shows), instead of back faces then front faces; not stored in a file
    double_sided: bool,
    // the other textures of the material: 1 + an image index like `image`, 0 for none; the scales are 0 for "the glTF default of 1"
    maps:               [PartMap]int,
    normal_scale:       f32,
    occlusion_strength: f32,
}

PartMap :: enum {
    Normal,
    MetallicRoughness,
    Emissive,
    Occlusion,
}

PartAlpha :: enum {
    Opaque,
    Mask,
    Blend,
}

// The tangent and bitangent of a triangle from its uvs, not normalized (their length is the weight when frames are added up). glTF has u to the right and v down and the
// normal map has green up, so the bitangent points against v. False for a triangle whose uvs have no area.
TriangleFrame :: proc "contextless" (va, vb, vc: Vertex) -> (tangent: [3]f32, bitangent: [3]f32, ok: bool) {
    e1, e2: [3]f32 = vb.position - va.position, vc.position - va.position
    d1, d2: [2]f32 = vb.uv - va.uv, vc.uv - va.uv
    det: f32 = d1.x * d2.y - d2.x * d1.y
    if abs(det) < 1e-12 { return }
    r: f32 = 1 / det
    tangent = (e1 * d2.y - e2 * d1.y) * r
    bitangent = (e2 * d1.x - e1 * d2.x) * r * -1
    return tangent, bitangent, tangent.x * tangent.x + tangent.y * tangent.y + tangent.z * tangent.z > 1e-20
}

// The frames of the vertices (tangent, bitangent) added up from the triangles around them, so the lighting of a normal map is smooth across triangles.
// `frames` has an entry per vertex and is cleared first.
VertexFrames :: proc "contextless" (vertices: []Vertex, indices: []u32, frames: [][2][3]f32) {
    for i in 0 ..< len(vertices) { frames[i] = {} }
    for t := 0; t + 2 < len(indices); t += 3 {
        tangent, bitangent, valid := TriangleFrame(vertices[indices[t]], vertices[indices[t + 1]], vertices[indices[t + 2]])
        if !valid { continue }
        for k in 0 ..< 3 { frames[indices[t + k]][0] += tangent; frames[indices[t + k]][1] += bitangent }
    }
}

// Bounding box of the positions, for a camera to frame a mesh
MeshBounds :: proc(vertices: []Vertex) -> (lo: [3]f32, hi: [3]f32) {
    if len(vertices) == 0 { return }
    lo, hi = vertices[0].position, vertices[0].position
    for v in vertices[1:] {
        lo = {min(lo.x, v.position.x), min(lo.y, v.position.y), min(lo.z, v.position.z)}
        hi = {max(hi.x, v.position.x), max(hi.y, v.position.y), max(hi.z, v.position.z)}
    }
    return
}

// Face normals averaged per vertex, for a mesh that has none (an OBJ without `vn`). Writes into the normals of `vertices`.
MeshComputeNormals :: proc(vertices: []Vertex, indices: []u32) {
    for &v in vertices { v.normal = {} }
    for i := 0; i + 2 < len(indices); i += 3 {
        a, b, c := vertices[indices[i]].position, vertices[indices[i + 1]].position, vertices[indices[i + 2]].position
        e1, e2 := b - a, c - a
        n: [3]f32 = {e1.y * e2.z - e1.z * e2.y, e1.z * e2.x - e1.x * e2.z, e1.x * e2.y - e1.y * e2.x}
        vertices[indices[i]].normal += n
        vertices[indices[i + 1]].normal += n
        vertices[indices[i + 2]].normal += n
    }
    for &v in vertices {
        length: f32 = v.normal.x * v.normal.x + v.normal.y * v.normal.y + v.normal.z * v.normal.z
        if length > 0 { v.normal /= math.sqrt(length) } else { v.normal = {0, 1, 0} }
    }
}

// The most vertices of a chunk with a 16 bit index buffer
INDEX_CHUNK_VERTICES :: 65535

// The vertex of the mesh behind each local vertex of the chunk being made, kept per vertex of the mesh by `MeshIndexChunk`
IndexRemap :: struct {
    generation: u32,   // the chunk that last took the vertex (the caller's counter)
    local:      u32,   // its index in that chunk
}

// One chunk of a triangle list for a 16 bit index buffer: takes the triangles of `indices` in order while their distinct vertices fit in
// `max_vertices` (at most INDEX_CHUNK_VERTICES), so a mesh costs its vertices, not three per triangle. `remap` has one entry per vertex of the
// mesh, zeroed once by the caller; `generation` is new for each call (counted up from 1), which forgets the vertices of the chunk before.
// Writes the distinct vertices in the order of first use to `sources` (room for `max_vertices`) and the triangles as local indices to
// `local` (room for len(indices)); either may be nil to count only. Answers the triangles taken (at least one while any are left) and the
// vertices of the chunk.
MeshIndexChunk :: proc(indices: []u32, max_vertices: int, remap: []IndexRemap, generation: u32, sources: []u32, local: []u16) -> (triangles: int, vertex_count: int) {
    assert(max_vertices >= 3 && max_vertices <= INDEX_CHUNK_VERTICES)
    assert(generation > 0)
    for t := 0; t + 2 < len(indices); t += 3 {
        fresh: int
        for k in 0 ..< 3 {
            if remap[indices[t + k]].generation == generation { continue }
            // a vertex used twice in the same triangle is counted once
            repeated: bool = false
            for j in 0 ..< k { repeated ||= indices[t + j] == indices[t + k] }
            if !repeated { fresh += 1 }
        }
        if vertex_count + fresh > max_vertices { break }
        for k in 0 ..< 3 {
            entry: ^IndexRemap = &remap[indices[t + k]]
            if entry.generation != generation {
                entry^ = {generation, u32(vertex_count)}
                if sources != nil { sources[vertex_count] = indices[t + k] }
                vertex_count += 1
            }
            if local != nil { local[t + k] = u16(entry.local) }
        }
        triangles += 1
    }
    return triangles, vertex_count
}
