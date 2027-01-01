#+build !js
package meshopt

import "core:testing"
import mio "../rendering/model_io"
import rsamples "../rendering/samples"

// A grid of (n+1)^2 vertices, 2 n^2 triangles in the z = 0 plane, every vertex repeated per triangle corner when `unindexed`
@(private = "file")
gridMake :: proc(n: int, positions: ^[dynamic][3]f32, indices: ^[dynamic]u32) {
    for y in 0 ..= n {
        for x in 0 ..= n { append(positions, [3]f32{f32(x), f32(y), 0.1 * f32((x * y) % 3)}) }
    }
    for y in 0 ..< n {
        for x in 0 ..< n {
            a: u32 = u32(y * (n + 1) + x)
            b: u32 = a + 1
            c: u32 = a + u32(n + 1)
            d: u32 = c + 1
            append(indices, a, b, c, b, d, c)
        }
    }
}

@(test)
test_device_abi_matches_the_c_structs :: proc(t: ^testing.T) {
    testing.expect_value(t, size_of(Stream), 24)
    testing.expect_value(t, size_of(Meshlet), 16)
    testing.expect_value(t, size_of(Bounds), 48)
    testing.expect_value(t, size_of(VertexCacheStatistics), 16)
    testing.expect_value(t, size_of(VertexFetchStatistics), 8)
    testing.expect_value(t, size_of(OverdrawStatistics), 12)
    testing.expect_value(t, size_of(CoverageStatistics), 16)
    testing.expect_value(t, size_of(SimplifyOptions), 4)
    testing.expect_value(t, size_of(SimplifyVertexFlags), 1)
    testing.expect_value(t, offset_of(Bounds, coneAxisS8), 44)
}

@(test)
QuantizeTest :: proc(t: ^testing.T) {
    testing.expect_value(t, QuantizeUnorm(0.5, 8), 128)
    testing.expect_value(t, QuantizeSnorm(-1, 8), -127)
    testing.expect_value(t, DequantizeHalf(QuantizeHalf(1.5)), 1.5)
    testing.expect_value(t, QuantizeFloat(1, 10), 1)
}

@(test)
RemapMergesDuplicatesTest :: proc(t: ^testing.T) {
    // two triangles with their shared corners written twice
    vertices: [6][3]f32 = {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}}
    remap: [6]u32
    unique: uint = GenerateVertexRemap(&remap[0], nil, 6, &vertices[0], 6, size_of([3]f32))
    testing.expect_value(t, unique, 4)
    indices: [6]u32
    RemapIndexBuffer(&indices[0], nil, 6, &remap[0])
    testing.expect_value(t, indices[1], indices[3])
}

@(test)
SimplifyReducesTest :: proc(t: ^testing.T) {
    positions: [dynamic][3]f32
    indices: [dynamic]u32
    defer delete(positions)
    defer delete(indices)
    gridMake(20, &positions, &indices)
    target: uint = uint(len(indices)) / 4 / 3 * 3
    result := make([]u32, len(indices))
    defer delete(result)
    error: f32
    count: uint = Simplify(&result[0], &indices[0], uint(len(indices)), &positions[0][0], uint(len(positions)), size_of([3]f32), target, 0.5, {}, &error)
    testing.expect(t, count > 0 && count <= target, "simplified to at most the target")
    testing.expect(t, count % 3 == 0, "whole triangles")
    for i in 0 ..< count { testing.expect(t, int(result[i]) < len(positions)) }
}

@(test)
CacheOptimizeImprovesTest :: proc(t: ^testing.T) {
    positions: [dynamic][3]f32
    indices: [dynamic]u32
    defer delete(positions)
    defer delete(indices)
    gridMake(32, &positions, &indices)
    // shuffle the triangles so the cache has something to fix
    triangles: int = len(indices) / 3
    for i in 0 ..< triangles {
        j: int = (i * 7919) % triangles
        for k in 0 ..< 3 { indices[i * 3 + k], indices[j * 3 + k] = indices[j * 3 + k], indices[i * 3 + k] }
    }
    before := AnalyzeVertexCache(&indices[0], uint(len(indices)), uint(len(positions)), 16, 0, 0)
    optimized := make([]u32, len(indices))
    defer delete(optimized)
    OptimizeVertexCache(&optimized[0], &indices[0], uint(len(indices)), uint(len(positions)))
    after := AnalyzeVertexCache(&optimized[0], uint(len(optimized)), uint(len(positions)), 16, 0, 0)
    testing.expect(t, after.acmr < before.acmr, "ACMR drops")
}

@(test)
test_device_codec_round_trips_with_the_native_decoder :: proc(t: ^testing.T) {
    positions: [dynamic][3]f32
    indices: [dynamic]u32
    defer delete(positions)
    defer delete(indices)
    gridMake(10, &positions, &indices)
    bound: uint = EncodeIndexBufferBound(uint(len(indices)), uint(len(positions)))
    buffer := make([]u8, bound)
    defer delete(buffer)
    size: uint = EncodeIndexBuffer(&buffer[0], bound, &indices[0], uint(len(indices)))
    testing.expect(t, size > 0 && size < uint(len(indices)) * 4)
    decoded := make([]u32, len(indices))
    defer delete(decoded)
    testing.expect_value(t, DecodeIndexBuffer(&decoded[0], uint(len(decoded)), 4, &buffer[0], size), 0)
    // the codec keeps the triangle order but may rotate the corners of a triangle
    for i in 0 ..< len(indices) / 3 {
        same: bool = false
        for r in 0 ..< 3 {
            if decoded[i * 3] == indices[i * 3 + r] && decoded[i * 3 + 1] == indices[i * 3 + (r + 1) % 3] && decoded[i * 3 + 2] == indices[i * 3 + (r + 2) % 3] { same = true }
        }
        testing.expect(t, same, "triangle restored")
    }

    vbound: uint = EncodeVertexBufferBound(uint(len(positions)), size_of([3]f32))
    vbuffer := make([]u8, vbound)
    defer delete(vbuffer)
    vsize: uint = EncodeVertexBuffer(&vbuffer[0], vbound, &positions[0], uint(len(positions)), size_of([3]f32))
    out := make([][3]f32, len(positions))
    defer delete(out)
    testing.expect_value(t, DecodeVertexBuffer(&out[0], uint(len(out)), size_of([3]f32), &vbuffer[0], vsize), 0)
    for i in 0 ..< len(positions) { testing.expect_value(t, out[i], positions[i]) }
}

@(test)
MeshletsTest :: proc(t: ^testing.T) {
    positions: [dynamic][3]f32
    indices: [dynamic]u32
    defer delete(positions)
    defer delete(indices)
    gridMake(16, &positions, &indices)
    bound: uint = BuildMeshletsBound(uint(len(indices)), 64, 124)
    meshlets := make([]Meshlet, bound)
    vertices := make([]u32, len(indices))
    triangles := make([]u8, len(indices))
    defer { delete(meshlets); delete(vertices); delete(triangles) }
    count: uint = BuildMeshlets(&meshlets[0], &vertices[0], &triangles[0], &indices[0], uint(len(indices)), &positions[0][0], uint(len(positions)), size_of([3]f32), 64, 124, 0)
    testing.expect(t, count > 1)
    total: u32
    for m in meshlets[:count] { total += m.triangleCount }
    testing.expect_value(t, int(total), len(indices) / 3)
}

@(test)
PipelineTest :: proc(t: ^testing.T) {
    positions: [dynamic][3]f32
    indices: [dynamic]u32
    defer delete(positions)
    defer delete(indices)
    gridMake(24, &positions, &indices)
    vertices := make([]Vertex, len(positions))
    defer delete(vertices)
    for p, i in positions { vertices[i] = {position = p, normal = {0, 0, 1}} }
    out_vertices := make([]Vertex, len(vertices))
    out_indices := make([]u32, len(indices))
    defer { delete(out_vertices); delete(out_indices) }
    settings: Settings = SETTINGS_DEFAULT
    settings.simplify_ratio = 0.25
    result: Result
    testing.expect(t, MeshOptimize(vertices, indices[:], settings, out_vertices, out_indices, &result))
    testing.expect(t, result.index_count > 0 && result.index_count <= len(indices) / 4 + 3, "a quarter of the indices")
    testing.expect(t, result.vertex_count < len(vertices))
    for i in 0 ..< result.index_count { testing.expect(t, int(out_indices[i]) < result.vertex_count) }
    testing.expect_value(t, result.after.triangles, result.index_count / 3)

    // a bad index is refused, a short output too
    indices[0] = u32(len(vertices))
    testing.expect(t, !MeshOptimize(vertices, indices[:], settings, out_vertices, out_indices, &result))
    indices[0] = 0
    testing.expect(t, !MeshOptimize(vertices, indices[:], settings, out_vertices[:3], out_indices, &result))
}

@(test)
CompressAndMeshletsTest :: proc(t: ^testing.T) {
    positions: [dynamic][3]f32
    indices: [dynamic]u32
    defer delete(positions)
    defer delete(indices)
    gridMake(30, &positions, &indices)
    vertices := make([]Vertex, len(positions))
    defer delete(vertices)
    for p, i in positions { vertices[i] = {position = p, normal = {0, 0, 1}} }
    compression := MeshCompress(vertices, indices[:])
    testing.expect(t, compression.round_trip, "decoding gives the mesh back")
    testing.expect(t, compression.vertex_bytes + compression.index_bytes < compression.raw_bytes / 2, "the codecs at least halve the size of a grid")
    meshlets := MeshMeshlets(vertices, indices[:])
    testing.expect(t, meshlets.count > 1)
    testing.expect_value(t, meshlets.triangles, len(indices) / 3)
    testing.expect(t, meshlets.average_fill > 0.3 && meshlets.average_fill <= 1)
    testing.expect_value(t, MeshCompress(nil, nil), Compression{})
}

@(test)
OptimizePartsTest :: proc(t: ^testing.T) {
    positions: [dynamic][3]f32
    indices: [dynamic]u32
    defer delete(positions)
    defer delete(indices)
    gridMake(20, &positions, &indices)
    vertices := make([]Vertex, len(positions))
    defer delete(vertices)
    for p, i in positions { vertices[i] = {position = p, normal = {0, 0, 1}} }
    // two parts: the first half of the triangles and the second
    half: int = len(indices) / 6 * 3
    parts: [2]Part = {{index_offset = 0, index_count = half, color = {1, 0, 0, 1}}, {index_offset = half, index_count = len(indices) - half, color = {0, 1, 0, 1}}}
    out_vertices := make([]Vertex, len(vertices) * 2)
    out_indices := make([]u32, len(indices))
    defer { delete(out_vertices); delete(out_indices) }
    out_parts: [2]Part
    result: Result
    settings: Settings = SETTINGS_DEFAULT
    settings.simplify_ratio = 0.5
    testing.expect(t, MeshOptimizeParts(vertices, indices[:], parts[:], settings, out_vertices, out_indices, out_parts[:], &result))
    testing.expect_value(t, out_parts[0].color, [4]f32{1, 0, 0, 1})
    testing.expect_value(t, out_parts[1].index_offset, out_parts[0].index_count)
    testing.expect_value(t, out_parts[0].index_count + out_parts[1].index_count, result.index_count)
    testing.expect(t, result.index_count > 0 && result.index_count < len(indices))
    for i in 0 ..< result.index_count { testing.expect(t, int(out_indices[i]) < result.vertex_count) }
    // a part keeps to its own vertices: the indices of the first part stay below the vertices written for it
    first_vertices: u32 = 0
    for i in 0 ..< out_parts[0].index_count { first_vertices = max(first_vertices, out_indices[i] + 1) }
    for i in out_parts[1].index_offset ..< result.index_count { testing.expect(t, out_indices[i] >= first_vertices, "the second part has its own vertices") }
    parts[1].index_count += 3
    testing.expect(t, !MeshOptimizeParts(vertices, indices[:], parts[:], settings, out_vertices, out_indices, out_parts[:], &result), "a part that leaves the buffer is refused")
}

// The materials of a model go through the chain: optimize the parts of a model file, save them with their materials and read the file again
@(test)
PartsSurviveTheChainTest :: proc(t: ^testing.T) {
    vertices, indices, parts, ok := mio.MeshLoadFileParts(#directory + "../assets/gltf/Adventurer.glb", context.allocator)
    defer { delete(vertices); delete(indices); delete(parts) }
    testing.expect(t, ok)
    out_vertices := make([]Vertex, len(indices))
    out_indices := make([]u32, len(indices))
    out_parts := make([]Part, len(parts))
    defer { delete(out_vertices); delete(out_indices); delete(out_parts) }
    result: Result
    settings: Settings = SETTINGS_DEFAULT
    settings.simplify_ratio = 0.5
    testing.expect(t, MeshOptimizeParts(vertices, indices, parts, settings, out_vertices, out_indices, out_parts, &result))
    testing.expect(t, result.index_count < len(indices))
    glb := mio.MeshSaveGlbParts(out_vertices[:result.vertex_count], out_indices[:result.index_count], out_parts, context.allocator)
    defer delete(glb)
    again, again_indices, again_parts, again_ok := mio.MeshLoadParts(glb, .Glb, context.allocator)
    defer { delete(again); delete(again_indices); delete(again_parts) }
    testing.expect(t, again_ok)
    testing.expect_value(t, len(again_indices), result.index_count)
    testing.expect_value(t, len(again_parts), len(out_parts))
    for part, i in again_parts {
        if i >= len(out_parts) { break }
        testing.expect_value(t, part.index_count, out_parts[i].index_count)
        for k in 0 ..< 3 { testing.expect(t, abs(part.color[k] - out_parts[i].color[k]) < 1e-4) }
    }
}

// A model with a texture through the chain: the image bytes come back the same and the part still points to it
@(test)
ImagesSurviveTheChainTest :: proc(t: ^testing.T) {
    sample: rsamples.Sample = rsamples.SampleMake(.Checker, context.allocator)
    defer rsamples.SampleDestroy(&sample)
    images: [1]mio.Image = {{mime_type = "image/png", data = sample.images[0]}}
    out_vertices := make([]Vertex, len(sample.indices))
    out_indices := make([]u32, len(sample.indices))
    out_parts := make([]Part, len(sample.parts))
    defer { delete(out_vertices); delete(out_indices); delete(out_parts) }
    result: Result
    testing.expect(t, MeshOptimizeParts(sample.vertices, sample.indices, sample.parts, SETTINGS_DEFAULT, out_vertices, out_indices, out_parts, &result))
    glb := mio.MeshSaveGlbModel(out_vertices[:result.vertex_count], out_indices[:result.index_count], out_parts, images[:], context.allocator)
    defer delete(glb)
    again, again_ok := mio.MeshLoadModel(glb, .Glb, context.allocator)
    defer mio.ModelDestroy(&again, context.allocator)
    testing.expect(t, again_ok)
    testing.expect_value(t, len(again.images), 1)
    if len(again.images) == 1 { testing.expect(t, string(again.images[0].data) == string(sample.images[0]), "the texture is the same file") }
    testing.expect_value(t, again.parts[0].image, 1)
}
