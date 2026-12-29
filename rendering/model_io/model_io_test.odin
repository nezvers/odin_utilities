#+build !js
package render_model_io

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:math/linalg"
import "core:testing"
import rmesh "../mesh"
import models3d "../../gltf_models"
import dirs "../../make_directories"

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
    vertices: [4]rmesh.Vertex = {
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
GltfPoseFollowsTheAnimationTest :: proc(t: ^testing.T) {
    path: string = #directory + "../../assets/gltf/Adventurer.glb"
    vertices, indices, ok := MeshLoadFile(path, context.allocator)
    defer { delete(vertices); delete(indices) }
    if !testing.expect(t, ok) { return }
    model, loaded := models3d.ModelLoadGltf(path)
    defer models3d.ModelDestroy(&model)
    if !testing.expect(t, loaded) || !testing.expect(t, len(model.animations) > 0) { return }
    first: []rmesh.Vertex = make([]rmesh.Vertex, len(vertices))
    later: []rmesh.Vertex = make([]rmesh.Vertex, len(vertices))
    defer { delete(first); delete(later) }
    testing.expect_value(t, GltfPose(&model, first[:len(first) - 1]), 0)
    models3d.ModelAnimate(&model, 0, 0)
    testing.expect_value(t, GltfPose(&model, first), len(vertices))
    models3d.ModelAnimate(&model, 0, 0.4)
    GltfPose(&model, later)
    moved: int
    for v, i in first {
        // the uv stays and the normals stay unit length, the places move with the animation
        testing.expect_value(t, later[i].uv, vertices[i].uv)
        length: f32 = linalg.length(later[i].normal)
        if length > 0 { testing.expect(t, abs(length - 1) < 1e-3) }
        if linalg.length(later[i].position - v.position) > 1e-3 { moved += 1 }
    }
    testing.expect(t, moved > len(vertices) / 10, "a walk moves a good share of the vertices")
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

    // save with the materials and read the file again: the colors survive
    out_vertices, out_indices, out_parts := vertices, indices, parts
    glb := MeshSaveGlbParts(out_vertices, out_indices, out_parts, context.allocator)
    defer delete(glb)
    again, again_indices, again_parts, again_ok := MeshLoadParts(glb, .Glb, context.allocator)
    defer { delete(again); delete(again_indices); delete(again_parts) }
    testing.expect(t, again_ok)
    testing.expect_value(t, len(again_indices), len(out_indices))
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
    vertices: [4]rmesh.Vertex = {
        {position = {0, 0, 0}, normal = {0, 0, 1}, uv = {0, 0}}, {position = {1, 0, 0}, normal = {0, 0, 1}, uv = {1, 0}},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 1}}, {position = {0, 1, 0}, normal = {0, 0, 1}, uv = {0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    parts: [2]rmesh.Part = {{index_offset = 0, index_count = 3, color = {1, 1, 1, 1}}, {index_offset = 3, index_count = 3, color = {0.5, 0.5, 0.5, 1}, image = 1}}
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
    out_vertices, out_indices, out_parts := model.vertices, model.indices, model.parts
    glb := MeshSaveGlbModel(out_vertices, out_indices, out_parts, model.images, context.allocator)
    defer delete(glb)
    again, again_ok := MeshLoadModel(glb, .Glb, context.allocator)
    defer ModelDestroy(&again, context.allocator)
    testing.expect(t, again_ok)
    testing.expect_value(t, len(again.images), 1)
    if len(again.images) == 1 && len(model.images) == 1 { testing.expect(t, string(again.images[0].data) == string(model.images[0].data), "the palette is the same file") }
    testing.expect_value(t, again.parts[0].image, 1)
}

@(test)
ExternalFilesTest :: proc(t: ^testing.T) {
    // a .gltf whose buffer and image are files next to it
    png, png_err := base64.decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", allocator = context.allocator)
    testing.expect(t, png_err == nil)
    defer delete(png)
    positions: [4][3]f32 = {{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}}
    uvs: [4][2]f32 = {{0, 0}, {1, 0}, {1, 1}, {0, 1}}
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    bin: [dynamic]u8
    defer delete(bin)
    append(&bin, ..(cast([^]u8)&positions)[:size_of(positions)])
    append(&bin, ..(cast([^]u8)&uvs)[:size_of(uvs)])
    append(&bin, ..(cast([^]u8)&indices)[:size_of(indices)])
    gltf :: `{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],
"meshes":[{"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1},"indices":2,"material":0}]}],
"materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0}}}],"textures":[{"source":0}],"images":[{"uri":"tex.png"}],
"buffers":[{"uri":"mesh.bin","byteLength":104}],
"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48},{"buffer":0,"byteOffset":48,"byteLength":32},{"buffer":0,"byteOffset":80,"byteLength":24}],
"accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[0,0,0],"max":[1,1,0]},{"bufferView":1,"componentType":5126,"count":4,"type":"VEC2"},{"bufferView":2,"componentType":5125,"count":6,"type":"SCALAR"}]}`

    folder, folder_err := os.join_path({os.temp_dir(context.temp_allocator) or_else ".", "meshopt_external_files_test"}, context.temp_allocator)
    testing.expect(t, folder_err == nil)
    if !os.exists(folder) { testing.expect(t, dirs.DirsMake(folder) == nil || os.exists(folder)) }
    model_path, _ := os.join_path({folder, "quad.gltf"}, context.temp_allocator)
    bin_path, _ := os.join_path({folder, "mesh.bin"}, context.temp_allocator)
    png_path, _ := os.join_path({folder, "tex.png"}, context.temp_allocator)
    defer { os.remove(model_path); os.remove(bin_path); os.remove(png_path); os.remove(folder) }
    testing.expect(t, os.write_entire_file(model_path, transmute([]u8)string(gltf)) == nil)
    testing.expect(t, os.write_entire_file(bin_path, bin[:]) == nil)
    testing.expect(t, os.write_entire_file(png_path, png) == nil)

    model, ok := MeshLoadFileModel(model_path, context.allocator)
    defer ModelDestroy(&model, context.allocator)
    testing.expect(t, ok, "the buffer is read from the folder of the file")
    testing.expect_value(t, len(model.indices), 6)
    testing.expect_value(t, len(model.images), 1)
    if len(model.images) == 1 {
        testing.expect_value(t, model.images[0].mime_type, "image/png")
        testing.expect(t, string(model.images[0].data) == string(png), "the image is read from the folder of the file")
    }
    if len(model.parts) == 1 { testing.expect_value(t, model.parts[0].image, 1) }

    // the same bytes without a folder: the buffer cannot be found, so the file does not load
    bytes, read_err := os.read_entire_file(model_path, context.temp_allocator)
    testing.expect(t, read_err == nil)
    _, alone_ok := MeshLoadModel(bytes, .Gltf, context.allocator)
    testing.expect(t, !alone_ok, "without a folder the files are not read")

    // an image that is missing only costs the texture
    os.remove(png_path)
    no_image, no_image_ok := MeshLoadFileModel(model_path, context.allocator)
    defer ModelDestroy(&no_image, context.allocator)
    testing.expect(t, no_image_ok)
    testing.expect_value(t, len(no_image.images), 0)
}

@(test)
ImageMimeTest :: proc(t: ^testing.T) {
    testing.expect_value(t, imageMime({0xFF, 0xD8, 0xFF, 0xE0}), "image/jpeg")
    testing.expect_value(t, imageMime({0x89, 'P', 'N', 'G'}), "image/png")
}

// The sample models of assets/gltf (a .gltf with a .bin and an image next to it) are downloaded by the user, not part of the repository
@(test)
LocalExternalModelTest :: proc(t: ^testing.T) {
    path :: #directory + "../../assets/gltf/BoxTextured.gltf"
    if !os.exists(path) {
        fmt.println("SKIPPED: assets/gltf/BoxTextured.gltf is not there")
        return
    }
    model, ok := MeshLoadFileModel(path, context.allocator)
    defer ModelDestroy(&model, context.allocator)
    testing.expect(t, ok)
    testing.expect_value(t, len(model.images), 1)
    testing.expect_value(t, len(model.indices), 36)
}

@(test)
MaterialFieldsSurviveTest :: proc(t: ^testing.T) {
    vertices: [4]rmesh.Vertex = {
        {position = {0, 0, 0}, normal = {0, 0, 1}}, {position = {1, 0, 0}, normal = {0, 0, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}}, {position = {0, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    parts: [2]rmesh.Part = {
        {index_offset = 0, index_count = 3, color = {0.2, 0.4, 0.6, 1}, metallic = 0.3, roughness = 0.7, emissive = {0.1, 0.2, 0.3}, alpha_mode = .Mask, alpha_cutoff = 0.4, double_sided = true},
        {index_offset = 3, index_count = 3, color = {1, 1, 1, 0.5}, metallic = 1, roughness = 0.25, alpha_mode = .Blend},
    }
    glb := MeshSaveGlbParts(vertices[:], indices[:], parts[:], context.allocator)
    defer delete(glb)
    model, ok := MeshLoadModel(glb, .Glb, context.allocator)
    defer ModelDestroy(&model, context.allocator)
    testing.expect(t, ok)
    testing.expect_value(t, len(model.parts), 2)
    if len(model.parts) == 2 {
        a, b := model.parts[0], model.parts[1]
        testing.expect(t, abs(a.metallic - 0.3) < 1e-4 && abs(a.roughness - 0.7) < 1e-4)
        testing.expect(t, abs(a.emissive.g - 0.2) < 1e-4)
        testing.expect_value(t, a.alpha_mode, rmesh.PartAlpha.Mask)
        testing.expect(t, abs(a.alpha_cutoff - 0.4) < 1e-4)
        testing.expect(t, a.double_sided)
        testing.expect_value(t, b.alpha_mode, rmesh.PartAlpha.Blend)
        testing.expect(t, !b.double_sided)
        testing.expect(t, abs(b.color.a - 0.5) < 1e-4 && abs(b.roughness - 0.25) < 1e-4)
        testing.expect_value(t, b.emissive, [3]f32{})
    }
}
@(test)
OtherTexturesSurviveTest :: proc(t: ^testing.T) {
    // two images: the first is the base color and the emissive map, the second the normal and the metallic roughness map
    first: [5]u8 = {0x89, 'P', 'N', 'G', 1}
    second: [7]u8 = {0x89, 'P', 'N', 'G', 2, 3, 4}
    images: [2]Image = {{mime_type = "image/png", data = first[:]}, {mime_type = "image/png", data = second[:]}}
    vertices: [4]rmesh.Vertex = {
        {position = {0, 0, 0}, normal = {0, 0, 1}}, {position = {1, 0, 0}, normal = {0, 0, 1}},
        {position = {1, 1, 0}, normal = {0, 0, 1}}, {position = {0, 1, 0}, normal = {0, 0, 1}},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    parts: [1]rmesh.Part = {{index_offset = 0, index_count = 6, color = {1, 1, 1, 1}, image = 1, normal_scale = 0.5, occlusion_strength = 0.8}}
    parts[0].maps[.Emissive] = 1
    parts[0].maps[.Normal] = 2
    parts[0].maps[.MetallicRoughness] = 2
    parts[0].maps[.Occlusion] = 1
    glb := MeshSaveGlbModel(vertices[:], indices[:], parts[:], images[:], context.allocator)
    defer delete(glb)
    model, ok := MeshLoadModel(glb, .Glb, context.allocator)
    defer ModelDestroy(&model, context.allocator)
    testing.expect(t, ok)
    testing.expect_value(t, len(model.images), 2)
    testing.expect_value(t, len(model.parts), 1)
    if len(model.parts) == 1 && len(model.images) == 2 {
        part := model.parts[0]
        // the loader numbers images in the order the parts ask for them: base color, normal, metallic roughness, emissive, occlusion
        testing.expect_value(t, string(model.images[part.image - 1].data), string(first[:]))
        testing.expect_value(t, string(model.images[part.maps[.Emissive] - 1].data), string(first[:]))
        testing.expect_value(t, string(model.images[part.maps[.Occlusion] - 1].data), string(first[:]))
        testing.expect_value(t, string(model.images[part.maps[.Normal] - 1].data), string(second[:]))
        testing.expect_value(t, string(model.images[part.maps[.MetallicRoughness] - 1].data), string(second[:]))
        testing.expect(t, abs(part.normal_scale - 0.5) < 1e-4 && abs(part.occlusion_strength - 0.8) < 1e-4)
    }
}