#+build !js
package meshopt_io

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:testing"
import mo ".."

@(test)
FormatOfTest :: proc(t: ^testing.T) {
    testing.expect_value(t, FormatOf("a/b.OBJ"), Format.Obj)
    testing.expect_value(t, FormatOf("x.glb"), Format.Glb)
    testing.expect_value(t, FormatOf("x.gltf"), Format.Gltf)
    testing.expect_value(t, FormatOf("x.png"), Format.Unknown)
    testing.expect_value(t, FormatOf("noext"), Format.Unknown)
}

@(test)
ObjRoundTripTest :: proc(t: ^testing.T) {
    // a quad with a negative index and a polygon cut into two triangles
    source: string = "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 1 1\nvt 0 1\nf 1/1 2/2 3/3 4/4\nf -4 -3 -2\n"
    vertices, indices, ok := MeshLoad(transmute([]u8)source, .Obj, context.allocator)
    defer { delete(vertices); delete(indices) }
    testing.expect(t, ok)
    testing.expect_value(t, len(indices), 9)
    testing.expect_value(t, len(vertices), 7)  // the last triangle has no uvs: three distinct triples
    testing.expect_value(t, vertices[0].normal, [3]f32{0, 0, 1})

    text := MeshSaveObj(vertices, indices, context.allocator)
    defer delete(text)
    again, again_indices, again_ok := MeshLoad(text, .Obj, context.allocator)
    defer { delete(again); delete(again_indices) }
    testing.expect(t, again_ok)
    testing.expect_value(t, len(again_indices), len(indices))
    testing.expect_value(t, len(again), len(vertices))
}

@(test)
GlbRoundTripTest :: proc(t: ^testing.T) {
    vertices: [4]mo.Vertex = {
        {position = {0, 0, 0}, normal = {0, 0, 1}, uv = {0, 0}},
        {position = {1, 0, 0}, normal = {0, 0, 1}, uv = {1, 0}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 1}},
        {position = {0, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    glb := MeshSaveGlb(vertices[:], indices[:], context.allocator)
    defer delete(glb)
    loaded, loaded_indices, ok := MeshLoad(glb, .Glb, context.allocator)
    defer { delete(loaded); delete(loaded_indices) }
    testing.expect(t, ok)
    testing.expect_value(t, len(loaded), 4)
    testing.expect_value(t, len(loaded_indices), 6)
    testing.expect_value(t, loaded[2].position, [3]f32{1, 1, 0})
    testing.expect_value(t, loaded[2].uv, [2]f32{1, 1})
}

@(test)
LoadAdventurerTest :: proc(t: ^testing.T) {
    vertices, indices, ok := MeshLoadFile(#directory + "../../assets/gltf/Adventurer.glb", context.allocator)
    defer { delete(vertices); delete(indices) }
    testing.expect(t, ok)
    testing.expect(t, len(indices) > 3000 && len(indices) % 3 == 0)
}

@(test)
PartsKeepMaterialsTest :: proc(t: ^testing.T) {
    vertices, indices, parts, ok := MeshLoadFileParts(#directory + "../../assets/gltf/Adventurer.glb", context.allocator)
    defer { delete(vertices); delete(indices); delete(parts) }
    testing.expect(t, ok)
    testing.expect(t, len(parts) > 1, "the Adventurer has several materials")
    total: int
    different: bool
    for part in parts {
        total += part.index_count
        if part.color != parts[0].color { different = true }
    }
    testing.expect_value(t, total, len(indices))
    testing.expect(t, different, "the parts have different colors")

    // optimize, save with the materials and read the file again: the colors survive
    out_vertices := make([]mo.Vertex, len(indices))
    out_indices := make([]u32, len(indices))
    out_parts := make([]mo.Part, len(parts))
    defer { delete(out_vertices); delete(out_indices); delete(out_parts) }
    result: mo.Result
    settings: mo.Settings = mo.SETTINGS_DEFAULT
    settings.simplify_ratio = 0.5
    testing.expect(t, mo.MeshOptimizeParts(vertices, indices, parts, settings, out_vertices, out_indices, out_parts, &result))
    testing.expect(t, result.index_count < len(indices))
    glb := MeshSaveGlbParts(out_vertices[:result.vertex_count], out_indices[:result.index_count], out_parts, context.allocator)
    defer delete(glb)
    again, again_indices, again_parts, again_ok := MeshLoadParts(glb, .Glb, context.allocator)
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

@(test)
ImagesSurviveTest :: proc(t: ^testing.T) {
    // a 1x1 PNG, carried as bytes (never decoded) as the texture of the second part
    png, err := base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", allocator = context.allocator)
    testing.expect(t, err == nil)
    defer delete(png)
    vertices: [4]mo.Vertex = {
        {position = {0, 0, 0}, normal = {0, 0, 1}, uv = {0, 0}}, {position = {1, 0, 0}, normal = {0, 0, 1}, uv = {1, 0}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 1}}, {position = {0, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    parts: [2]mo.Part = {{index_offset = 0, index_count = 3, color = {1, 1, 1, 1}}, {index_offset = 3, index_count = 3, color = {0.5, 0.5, 0.5, 1}, image = 1}}
    images: [1]Image = {{mime_type = "image/png", data = png}}
    glb := MeshSaveGlbModel(vertices[:], indices[:], parts[:], images[:], context.allocator)
    defer delete(glb)
    testing.expect_value(t, len(glb) % 4, 0)
    model, ok := MeshLoadModel(glb, .Glb, context.allocator)
    defer ModelDestroy(&model, context.allocator)
    testing.expect(t, ok)
    testing.expect_value(t, len(model.parts), 2)
    testing.expect_value(t, len(model.images), 1)
    if len(model.images) == 1 {
        testing.expect_value(t, model.images[0].mime_type, "image/png")
        testing.expect_value(t, len(model.images[0].data), len(png))
        testing.expect(t, string(model.images[0].data) == string(png), "the bytes are the same")
    }
    if len(model.parts) == 2 {
        testing.expect_value(t, model.parts[0].image, 0)
        testing.expect_value(t, model.parts[1].image, 1)
    }
}

// The textured models in assets/gltf are the user's own local files (git ignored): the test runs where they are
@(test)
LocalTexturedModelTest :: proc(t: ^testing.T) {
    path :: #directory + "../../assets/gltf/Brain_Hopper.glb"
    if !os.exists(path) {
        fmt.println("SKIPPED: assets/gltf/Brain_Hopper.glb is not there")
        return
    }
    model, ok := MeshLoadFileModel(path, context.allocator)
    defer ModelDestroy(&model, context.allocator)
    testing.expect(t, ok)
    testing.expect_value(t, len(model.images), 1)
    out_vertices := make([]mo.Vertex, len(model.indices))
    out_indices := make([]u32, len(model.indices))
    out_parts := make([]mo.Part, len(model.parts))
    defer { delete(out_vertices); delete(out_indices); delete(out_parts) }
    result: mo.Result
    testing.expect(t, mo.MeshOptimizeParts(model.vertices, model.indices, model.parts, mo.SETTINGS_DEFAULT, out_vertices, out_indices, out_parts, &result))
    glb := MeshSaveGlbModel(out_vertices[:result.vertex_count], out_indices[:result.index_count], out_parts, model.images, context.allocator)
    defer delete(glb)
    again, again_ok := MeshLoadModel(glb, .Glb, context.allocator)
    defer ModelDestroy(&again, context.allocator)
    testing.expect(t, again_ok)
    testing.expect_value(t, len(again.images), 1)
    if len(again.images) == 1 && len(model.images) == 1 { testing.expect(t, string(again.images[0].data) == string(model.images[0].data), "the palette is the same file") }
    testing.expect_value(t, again.parts[0].image, 1)
}
