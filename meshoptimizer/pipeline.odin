package meshopt

// The embeddable part of the library: one call that runs the usual optimization chain of meshoptimizer on an indexed triangle mesh
// (weld, simplify, vertex cache, overdraw, vertex fetch) and measures the result. Everything the bindings do stays available for a
// different chain; this is what the viewer demo and the command line tool run.
//
// Memory: the output buffers are the caller's (as big as the input: the chain never grows a mesh); the scratch memory of one call
// is taken from `allocator` and freed before the call returns, so a frame arena or the temp allocator fits.

import "base:runtime"
import "core:math"

// A vertex of the chain: the attributes a viewer needs. The simplifier keeps normals and uvs in its error metric.
Vertex :: struct {
    position: [3]f32,
    normal:   [3]f32,
    uv:       [2]f32,
}

// What to run, in this order. Every stage can be switched off.
Settings :: struct {
    weld:               bool,    // merge vertices that are binary equal (the remap of GenerateVertexRemap)
    simplify:           bool,
    simplify_ratio:     f32,     // share of the indices to keep, 0..1 (0.25 keeps a quarter of the triangles)
    simplify_error:     f32,     // largest error relative to the mesh size (0.01 is 1%) the simplifier may reach before it stops
    simplify_options:   SimplifyOptions,
    normal_weight:      f32,     // how much the simplifier protects normals (0 ignores them); uvs get half of it
    vertex_cache:       bool,    // reorder triangles for the transform cache
    overdraw:           bool,    // reorder clusters of triangles to cut pixel overdraw (needs vertex_cache)
    overdraw_threshold: f32,     // how much of the cache efficiency may be given up for it, 1.05 is the usual value
    vertex_fetch:       bool,    // reorder and compact vertices in the order they are first used
}

SETTINGS_DEFAULT :: Settings {
    weld = true,
    simplify = true,
    simplify_ratio = 0.5,
    simplify_error = 0.05,
    simplify_options = {.Permissive},   // flat shaded meshes have a seam on every edge: without it simplification stops at once
    normal_weight = 1,
    vertex_cache = true,
    overdraw = true,
    overdraw_threshold = 1.05,
    vertex_fetch = true,
}

// What the transform cache and the fetch of a mesh cost (lower is better), measured by the analyzers of the library
Statistics :: struct {
    vertices:  int,
    triangles: int,
    cache:     VertexCacheStatistics,
    fetch:     VertexFetchStatistics,
    overdraw:  OverdrawStatistics,
}

Result :: struct {
    vertex_count: int,
    index_count:  int,
    error:        f32,          // the error the simplifier reached, relative to the mesh size unless ErrorAbsolute is set
    before:       Statistics,
    after:        Statistics,
}

// The numbers of a mesh. `scratch` is not needed: the analyzers keep their memory inside the library.
MeshAnalyze :: proc(vertices: []Vertex, indices: []u32) -> Statistics {
    stats: Statistics = {
        vertices = len(vertices),
        triangles = len(indices) / 3,
    }
    if len(vertices) == 0 || len(indices) < 3 { return stats }
    stats.cache = AnalyzeVertexCache(&indices[0], uint(len(indices)), uint(len(vertices)), 16, 0, 0)
    stats.fetch = AnalyzeVertexFetch(&indices[0], uint(len(indices)), uint(len(vertices)), size_of(Vertex))
    stats.overdraw = AnalyzeOverdraw(&indices[0], uint(len(indices)), &vertices[0].position[0], uint(len(vertices)), size_of(Vertex))
    return stats
}

// Runs the chain of `settings` on `vertices` / `indices` and writes the result to `out_vertices` / `out_indices` (each at least as long as its input).
// The input is left as it is. Returns false when an output is too small or an index points outside the vertices.
MeshOptimize :: proc(vertices: []Vertex, indices: []u32, settings: Settings, out_vertices: []Vertex, out_indices: []u32, result: ^Result, allocator: runtime.Allocator = context.temp_allocator) -> bool {
    assert(result != nil)
    result^ = {}
    if len(indices) % 3 != 0 || len(out_vertices) < len(vertices) || len(out_indices) < len(indices) { return false }
    for index in indices {
        if int(index) >= len(vertices) { return false }
    }
    result.before = MeshAnalyze(vertices, indices)
    if len(indices) == 0 { return true }

    vertex_count: int = len(vertices)
    index_count: int = len(indices)
    // the working copy lives in the outputs: stages go from one to the other through scratch buffers
    work_vertices, _ := make([]Vertex, vertex_count, allocator)
    work_indices, _ := make([]u32, index_count, allocator)
    scratch_indices, _ := make([]u32, index_count, allocator)
    defer { delete(work_vertices, allocator); delete(work_indices, allocator); delete(scratch_indices, allocator) }
    copy(work_vertices, vertices)
    copy(work_indices, indices)

    if settings.weld {
        remap, _ := make([]u32, vertex_count, allocator)
        defer delete(remap, allocator)
        unique: int = int(GenerateVertexRemap(&remap[0], &work_indices[0], uint(index_count), &work_vertices[0], uint(vertex_count), size_of(Vertex)))
        RemapIndexBuffer(&scratch_indices[0], &work_indices[0], uint(index_count), &remap[0])
        copy(work_indices, scratch_indices)
        welded, _ := make([]Vertex, unique, allocator)
        defer delete(welded, allocator)
        RemapVertexBuffer(&welded[0], &work_vertices[0], uint(vertex_count), size_of(Vertex), &remap[0])
        copy(work_vertices, welded)
        vertex_count = unique
    }

    if settings.simplify {
        target: int = int(f32(index_count) * clamp(settings.simplify_ratio, 0, 1)) / 3 * 3
        target = max(target, 3)
        weights: [5]f32 = {settings.normal_weight, settings.normal_weight, settings.normal_weight, settings.normal_weight * 0.5, settings.normal_weight * 0.5}
        count: uint
        if settings.normal_weight > 0 {
            count = SimplifyWithAttributes(&scratch_indices[0], &work_indices[0], uint(index_count), &work_vertices[0].position[0], uint(vertex_count), size_of(Vertex),
                &work_vertices[0].normal[0], size_of(Vertex), &weights[0], 5, nil, uint(target), settings.simplify_error, settings.simplify_options, &result.error)
        } else {
            count = Simplify(&scratch_indices[0], &work_indices[0], uint(index_count), &work_vertices[0].position[0], uint(vertex_count), size_of(Vertex),
                uint(target), settings.simplify_error, settings.simplify_options, &result.error)
        }
        index_count = int(count)
        copy(work_indices[:index_count], scratch_indices[:index_count])
    }

    if settings.vertex_cache {
        OptimizeVertexCache(&scratch_indices[0], &work_indices[0], uint(index_count), uint(vertex_count))
        copy(work_indices[:index_count], scratch_indices[:index_count])
        if settings.overdraw {
            OptimizeOverdraw(&scratch_indices[0], &work_indices[0], uint(index_count), &work_vertices[0].position[0], uint(vertex_count), size_of(Vertex), settings.overdraw_threshold)
            copy(work_indices[:index_count], scratch_indices[:index_count])
        }
    }

    // the simplifier leaves vertices nobody uses; the fetch pass drops them and orders the rest by first use
    if settings.vertex_fetch && index_count > 0 {
        used, _ := make([]Vertex, vertex_count, allocator)
        defer delete(used, allocator)
        vertex_count = int(OptimizeVertexFetch(&used[0], &work_indices[0], uint(index_count), &work_vertices[0], uint(vertex_count), size_of(Vertex)))
        copy(work_vertices[:vertex_count], used[:vertex_count])
    }

    copy(out_vertices, work_vertices[:vertex_count])
    copy(out_indices, work_indices[:index_count])
    result.vertex_count = vertex_count
    result.index_count = index_count
    result.after = MeshAnalyze(out_vertices[:vertex_count], out_indices[:index_count])
    return true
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

// What the compression of the library makes of a mesh (the vertex and index codecs, the size a mesh takes in a file or in memory before the GPU)
Compression :: struct {
    raw_bytes:    int,     // vertices and 32 bit indices as they are
    vertex_bytes: int,     // encoded vertices
    index_bytes:  int,     // encoded indices
    round_trip:   bool,    // decoding gave the same vertices and the same triangles back
}

// Encodes the mesh, decodes it again and compares (the index codec may rotate the corners of a triangle, so triangles are compared as such).
// The scratch buffers come from `allocator` and are freed again.
MeshCompress :: proc(vertices: []Vertex, indices: []u32, allocator: runtime.Allocator = context.temp_allocator) -> (result: Compression) {
    result.raw_bytes = len(vertices) * size_of(Vertex) + len(indices) * size_of(u32)
    if len(vertices) == 0 || len(indices) < 3 { return }

    vertex_bound: uint = EncodeVertexBufferBound(uint(len(vertices)), size_of(Vertex))
    index_bound: uint = EncodeIndexBufferBound(uint(len(indices)), uint(len(vertices)))
    vertex_buffer, _ := make([]u8, vertex_bound, allocator)
    index_buffer, _ := make([]u8, index_bound, allocator)
    decoded_vertices, _ := make([]Vertex, len(vertices), allocator)
    decoded_indices, _ := make([]u32, len(indices), allocator)
    defer { delete(vertex_buffer, allocator); delete(index_buffer, allocator); delete(decoded_vertices, allocator); delete(decoded_indices, allocator) }

    vertex_size: uint = EncodeVertexBuffer(&vertex_buffer[0], vertex_bound, &vertices[0], uint(len(vertices)), size_of(Vertex))
    index_size: uint = EncodeIndexBuffer(&index_buffer[0], index_bound, &indices[0], uint(len(indices)))
    result.vertex_bytes, result.index_bytes = int(vertex_size), int(index_size)
    if vertex_size == 0 || index_size == 0 { return }

    if DecodeVertexBuffer(&decoded_vertices[0], uint(len(vertices)), size_of(Vertex), &vertex_buffer[0], vertex_size) != 0 { return }
    if DecodeIndexBuffer(&decoded_indices[0], uint(len(indices)), size_of(u32), &index_buffer[0], index_size) != 0 { return }
    for v, i in vertices {
        if decoded_vertices[i] != v { return }
    }
    for t := 0; t + 2 < len(indices); t += 3 {
        same: bool
        for r in 0 ..< 3 {
            if decoded_indices[t] == indices[t + r] && decoded_indices[t + 1] == indices[t + (r + 1) % 3] && decoded_indices[t + 2] == indices[t + (r + 2) % 3] { same = true }
        }
        if !same { return }
    }
    result.round_trip = true
    return
}

// How the mesh splits into meshlets (clusters for mesh shaders and cluster culling), with the usual limits of 64 vertices and 124 triangles
Meshlets :: struct {
    count:         int,
    triangles:     int,
    average_fill:  f32,     // average share of the triangle limit a meshlet uses
}

MESHLET_MAX_VERTICES :: 64
MESHLET_MAX_TRIANGLES :: 124

MeshMeshlets :: proc(vertices: []Vertex, indices: []u32, allocator: runtime.Allocator = context.temp_allocator) -> (result: Meshlets) {
    if len(vertices) == 0 || len(indices) < 3 { return }
    bound: uint = BuildMeshletsBound(uint(len(indices)), MESHLET_MAX_VERTICES, MESHLET_MAX_TRIANGLES)
    meshlets, _ := make([]Meshlet, bound, allocator)
    meshlet_vertices, _ := make([]u32, len(indices), allocator)
    meshlet_triangles, _ := make([]u8, len(indices), allocator)
    defer { delete(meshlets, allocator); delete(meshlet_vertices, allocator); delete(meshlet_triangles, allocator) }
    count: uint = BuildMeshlets(&meshlets[0], &meshlet_vertices[0], &meshlet_triangles[0], &indices[0], uint(len(indices)), &vertices[0].position[0], uint(len(vertices)), size_of(Vertex), MESHLET_MAX_VERTICES, MESHLET_MAX_TRIANGLES, 0)
    result.count = int(count)
    for m in meshlets[:count] { result.triangles += int(m.triangleCount) }
    if count > 0 { result.average_fill = f32(result.triangles) / f32(count) / MESHLET_MAX_TRIANGLES }
    return
}

// A range of the index buffer that is drawn with one material: a mesh made of several parts keeps its colors through the chain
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

// MeshOptimize for a mesh of parts: every part is optimized on its own (the vertex cache and overdraw passes reorder triangles, which would mix the parts), its vertices
// are compacted to what it uses, and the results are written one after the other. A vertex that two parts share is written once for each. `out_vertices` therefore may need
// more room than `vertices`: false when it is too small. `out_parts` needs as many entries as `parts`. In `result`, `error` is the biggest of the parts and the statistics
// are those of the whole mesh.
MeshOptimizeParts :: proc(vertices: []Vertex, indices: []u32, parts: []Part, settings: Settings, out_vertices: []Vertex, out_indices: []u32, out_parts: []Part, result: ^Result, allocator: runtime.Allocator = context.temp_allocator) -> bool {
    assert(result != nil)
    result^ = {}
    if len(out_parts) < len(parts) || len(out_indices) < len(indices) || len(indices) % 3 != 0 { return false }
    for index in indices {
        if int(index) >= len(vertices) { return false }
    }
    result.before = MeshAnalyze(vertices, indices)

    local, _ := make([]i32, len(vertices), allocator)
    sub_vertices, _ := make([]Vertex, len(vertices), allocator)
    sub_indices, _ := make([]u32, len(indices), allocator)
    part_vertices, _ := make([]Vertex, len(vertices), allocator)
    part_indices, _ := make([]u32, len(indices), allocator)
    defer { delete(local, allocator); delete(sub_vertices, allocator); delete(sub_indices, allocator); delete(part_vertices, allocator); delete(part_indices, allocator) }

    vertex_at, index_at: int
    for part, p in parts {
        if part.index_offset < 0 || part.index_count < 0 || part.index_offset + part.index_count > len(indices) || part.index_count % 3 != 0 { return false }
        out_parts[p] = part
        out_parts[p].index_offset, out_parts[p].index_count = index_at, 0
        if part.index_count == 0 { continue }
        for i in 0 ..< len(local) { local[i] = -1 }
        used: int
        for k in 0 ..< part.index_count {
            source: u32 = indices[part.index_offset + k]
            if local[source] < 0 {
                local[source] = i32(used)
                sub_vertices[used] = vertices[source]
                used += 1
            }
            sub_indices[k] = u32(local[source])
        }
        part_result: Result
        if !MeshOptimize(sub_vertices[:used], sub_indices[:part.index_count], settings, part_vertices, part_indices, &part_result, allocator) { return false }
        if vertex_at + part_result.vertex_count > len(out_vertices) || index_at + part_result.index_count > len(out_indices) { return false }
        copy(out_vertices[vertex_at:], part_vertices[:part_result.vertex_count])
        for k in 0 ..< part_result.index_count { out_indices[index_at + k] = part_indices[k] + u32(vertex_at) }
        out_parts[p].index_count = part_result.index_count
        vertex_at += part_result.vertex_count
        index_at += part_result.index_count
        result.error = max(result.error, part_result.error)
    }
    result.vertex_count = vertex_at
    result.index_count = index_at
    result.after = MeshAnalyze(out_vertices[:vertex_at], out_indices[:index_at])
    return true
}
