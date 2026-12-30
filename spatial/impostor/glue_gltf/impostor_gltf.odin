package impostor_gltf

// Turns a glTF model (`rendering/gltf`, package `render_gltf`) into the textured source of `impostor.BakeTextured`: its triangles in the pose of the nodes (the world matrices, so a model made of
// several nodes is one plant), its materials with their decoded base color texture, tint, alpha mode (a mask or blended material cuts holes, 0.5 for blended) and sidedness.
//
//   model, _ := models3d.ModelLoadGltf("tree.gltf", arena)
//   models3d.ModelUpdateNodes(&model)
//   triangles: []impostor.BakeTriangle = make([]impostor.BakeTriangle, impostor_gltf.TriangleCount(&model))
//   impostor_gltf.Triangles(&model, triangles)
//   materials: []impostor.BakeMaterial = make([]impostor.BakeMaterial, len(model.materials))
//   impostor_gltf.Materials(&model, "folder/of/the/model", materials, arena)
//   impostor.BakeTextured(params, triangles, materials, scratch, color_atlas, surface_atlas)
//
// Memory: the pixels of the textures are allocated with the allocator given to `Materials` (an arena that lives as long as the bake); nothing else allocates.
// Limits: the rest pose of an unskinned model (a skinned one is baked as its raw vertices); base color textures and factors only (no normal, emissive or occlusion textures, no vertex colors);
// the images are PNG or JPEG-free: PNG only (what `core:image` decodes in every build).

import "core:image/png"
import "core:math/linalg"
import im ".."
import models3d "../../../rendering/gltf"

// How many triangles `Triangles` writes for the model: every primitive of every node that has a mesh
TriangleCount :: proc(model: ^models3d.Model) -> int {
    count: int = 0
    for node in model.nodes {
        if node.mesh < 0 || node.mesh >= len(model.meshes) { continue }
        for primitive in model.meshes[node.mesh].primitives { count += len(primitive.indices) / 3 }
    }
    return count
}

// Writes the triangles of the model into `out` (at least `TriangleCount` long) with the world matrices of the nodes applied (call `models3d.ModelUpdateNodes` first), returns how many.
// A node whose matrix mirrors the model has its winding turned back so the front faces stay front.
Triangles :: proc(model: ^models3d.Model, out: []im.BakeTriangle) -> int {
    assert(len(out) >= TriangleCount(model), "impostor_gltf: output smaller than TriangleCount")
    count: int = 0
    for node in model.nodes {
        if node.mesh < 0 || node.mesh >= len(model.meshes) { continue }
        world: matrix[4, 4]f32 = node.world
        linear: matrix[3, 3]f32 = matrix[3, 3]f32{
            world[0, 0], world[0, 1], world[0, 2],
            world[1, 0], world[1, 1], world[1, 2],
            world[2, 0], world[2, 1], world[2, 2],
        }
        normal_matrix: matrix[3, 3]f32 = linalg.transpose(linalg.inverse(linear))
        mirrored: bool = linalg.determinant(linear) < 0
        for primitive in model.meshes[node.mesh].primitives {
            for i := 0; i + 2 < len(primitive.indices); i += 3 {
                corner: [3]int = {int(primitive.indices[i]), int(primitive.indices[i + 1]), int(primitive.indices[i + 2])}
                if mirrored { corner[1], corner[2] = corner[2], corner[1] }
                triangle: im.BakeTriangle = {material = primitive.material}
                points: [3][3]f32
                for k in 0 ..< 3 {
                    v: models3d.Vertex = primitive.vertices[corner[k]]
                    p: [4]f32 = world * [4]f32{v.position.x, v.position.y, v.position.z, 1}
                    points[k] = {p.x, p.y, p.z}
                    n: [3]f32 = normal_matrix * v.normal
                    triangle.normals[k] = linalg.normalize0(n)
                    triangle.uv[k] = v.uv
                }
                triangle.corners = {points[0], points[1], points[2]}
                out[count] = triangle
                count += 1
            }
        }
    }
    return count
}

// Fills `out` (one per material of the model) with the factor, the alpha mode and the decoded base color texture of each. `directory` is where the uris of the images are relative to (images
// embedded in the model need none). False when a texture cannot be decoded; the material then has no texture and keeps its tint.
Materials :: proc(model: ^models3d.Model, directory: string, out: []im.BakeMaterial, allocator := context.allocator) -> bool {
    assert(len(out) >= len(model.materials), "impostor_gltf: one BakeMaterial per material")
    all_ok: bool = true
    for material, i in model.materials {
        cutoff: f32 = 0
        switch material.alpha_mode {
        case .OPAQUE:
        case .MASK:  cutoff = material.alpha_cutoff if material.alpha_cutoff > 0 else 0.5
        case .BLEND: cutoff = 0.5
        }
        out[i] = im.BakeMaterialMake(nil, 0, 0, cutoff, material.double_sided)
        out[i].tint = material.base_color
        if material.base_color_image == models3d.NONE || material.base_color_image >= len(model.images) { continue }
        pixels, width, height, ok := decodeImage(model.images[material.base_color_image], directory, allocator)
        if !ok {
            all_ok = false
            continue
        }
        out[i].pixels, out[i].width, out[i].height = pixels, width, height
    }
    return all_ok
}

@(private)
decodeImage :: proc(source: models3d.Image, directory: string, allocator := context.allocator) -> (pixels: []u8, width, height: int, ok: bool) {
    bytes: []byte = source.data
    if len(bytes) == 0 {
        bytes = readImageFile(directory, source.uri, allocator)
        if len(bytes) == 0 { return }
    }
    // alpha is added when the file has none: the bake reads four channels
    img, err := png.load_from_bytes(bytes, {.alpha_add_if_missing}, allocator)
    if err != nil || img == nil || img.depth != 8 || img.channels != 4 { return }
    return img.pixels[:], img.width, img.height, true
}
