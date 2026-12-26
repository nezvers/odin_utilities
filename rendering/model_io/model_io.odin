package render_model_io

// Reading and writing the triangle meshes the viewer and the command line tool work on: Wavefront OBJ, glTF 2 (.gltf with embedded buffers, .glb), and writing OBJ and GLB.
// Works on bytes, so it builds for the web too (the files of the OS are in `mesh_io_file.odin`). Results are allocated with the allocator given.

import "base:runtime"
import "core:math/linalg"
import "core:slice"
import "core:strconv"
import "core:strings"
import rmesh "../mesh"
import models3d "../../gltf_models"

Format :: enum {
    Unknown,
    Obj,
    Gltf,
    Glb,
}

// An image of a model as the file holds it (PNG or JPEG bytes): it is carried through the optimization and written again, never decoded
Image :: struct {
    mime_type: string,
    data:      []u8,
}

// Everything a model file gives: the mesh, its materials as parts and the images the parts point to
Model :: struct {
    vertices: []rmesh.Vertex,
    indices:  []u32,
    parts:    []rmesh.Part,
    images:   []Image,
}

// Frees what MeshLoadModel allocated (with the allocator it was given)
ModelDestroy :: proc(model: ^Model, allocator: runtime.Allocator) {
    delete(model.vertices, allocator)
    delete(model.indices, allocator)
    delete(model.parts, allocator)
    for image in model.images {
        delete(image.mime_type, allocator)
        delete(image.data, allocator)
    }
    delete(model.images, allocator)
    model^ = {}
}

// The slot (1 + index in `images`) of an image of the model, copied into `images` the first time it is asked for; 0 when there is no image with data
@(private)
takeImage :: proc(model: models3d.Model, image: int, slots: []int, images: ^[dynamic]Image, allocator: runtime.Allocator) -> int {
    if image == models3d.NONE || image >= len(model.images) || len(model.images[image].data) == 0 { return 0 }
    if slots[image] == 0 {
        mime: string = model.images[image].mime_type
        if len(mime) == 0 { mime = imageMime(model.images[image].data) }
        append(images, Image{mime_type = strings.clone(mime, allocator), data = slice.clone(model.images[image].data, allocator)})
        slots[image] = len(images)
    }
    return slots[image]
}

// PNG or JPEG by the first bytes (an image that came from a file has no type in the glTF)
imageMime :: proc(data: []u8) -> string {
    if len(data) > 2 && data[0] == 0xFF && data[1] == 0xD8 { return "image/jpeg" }
    return "image/png"
}

// What the extension of a file name says
FormatOf :: proc(name: string) -> Format {
    lower: [8]u8
    dot: int = strings.last_index_byte(name, '.')
    if dot < 0 || len(name) - dot > len(lower) { return .Unknown }
    for i in dot ..< len(name) {
        c: u8 = name[i]
        lower[i - dot] = c + 32 if c >= 'A' && c <= 'Z' else c
    }
    switch string(lower[:len(name) - dot]) {
    case ".obj": return .Obj
    case ".gltf": return .Gltf
    case ".glb": return .Glb
    }
    return .Unknown
}

// Load a mesh from the bytes of a file of `format`. All meshes and primitives of a glTF file are merged with the transforms of their nodes (skins and animation are ignored).
// Normals a file lacks are computed from the faces. `scratch` holds the parser data and is freed again.
MeshLoad :: proc(bytes: []u8, format: Format, allocator: runtime.Allocator, scratch: runtime.Allocator = context.temp_allocator) -> (vertices: []rmesh.Vertex, indices: []u32, ok: bool) {
    parts: []rmesh.Part
    vertices, indices, parts, ok = MeshLoadParts(bytes, format, allocator, scratch)
    delete(parts, allocator)
    return
}

// MeshLoad that also says which ranges of the indices belong to which material: one part per glTF primitive, with the base color factor of its material (white without
// one). An OBJ file has no parts (nil: one material for everything). The parts can go through a mesh tool (`meshopt.MeshOptimizeParts`) and `MeshSaveGlbParts`.
MeshLoadParts :: proc(bytes: []u8, format: Format, allocator: runtime.Allocator, scratch: runtime.Allocator = context.temp_allocator) -> (vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, ok: bool) {
    model: Model
    model, ok = MeshLoadModel(bytes, format, allocator, scratch)
    // the parts refer to images that are left out here: no texture
    for &part in model.parts { part.image = 0; part.maps = {} }
    for image in model.images { delete(image.mime_type, allocator); delete(image.data, allocator) }
    delete(model.images, allocator)
    return model.vertices, model.indices, model.parts, ok
}

// MeshLoadParts that also returns the base color images of the materials. `directory` is where the files a .gltf points to (`.bin` buffers, images) are read from (the folder of
// the file whose bytes these are); empty: only embedded data, as in a .glb. An image file that is missing is left out, a missing buffer fails the load. `ModelDestroy` frees it.
MeshLoadModel :: proc(bytes: []u8, format: Format, allocator: runtime.Allocator, scratch: runtime.Allocator = context.temp_allocator, directory: string = "") -> (model: Model, ok: bool) {
    switch format {
    case .Obj:
        model.vertices, model.indices, ok = objLoad(bytes, allocator, scratch)
        return
    case .Gltf, .Glb: return gltfLoad(bytes, allocator, directory)
    case .Unknown: return
    }
    return
}

// The vertices of a glTF model in its current pose (after `models3d.ModelAnimate` or `ModelUpdateNodes`), in the order `MeshLoadModel` gives
// them for the same file: node after node, primitive after primitive. A skinned node is placed by its joints, any other by its world matrix.
// Feed them to `ModelPose` of a glue to draw the pose with the shared lighting. Answers the count written (0 when `out` is too short).
GltfPose :: proc(model: ^models3d.Model, out: []rmesh.Vertex) -> int {
    total: int
    for node in model.nodes {
        if node.mesh == models3d.NONE { continue }
        for primitive in model.meshes[node.mesh].primitives { total += len(primitive.vertices) }
    }
    if len(out) < total { return 0 }
    joints: [models3d.MAX_JOINTS]matrix[4, 4]f32
    at: int
    for &node in model.nodes {
        if node.mesh == models3d.NONE { continue }
        joint_count: int
        if node.skin != models3d.NONE { joint_count = models3d.ModelSkinMatrices(model, node.skin, joints[:]) }
        world: matrix[4, 4]f32 = node.world
        upper: matrix[3, 3]f32 = matrix[3, 3]f32{
            world[0, 0], world[0, 1], world[0, 2],
            world[1, 0], world[1, 1], world[1, 2],
            world[2, 0], world[2, 1], world[2, 2],
        }
        normal_matrix: matrix[3, 3]f32 = linalg.transpose(linalg.inverse(upper))
        for &primitive in model.meshes[node.mesh].primitives {
            for &v, i in primitive.vertices {
                p, n: [3]f32
                if joint_count > 0 {
                    // skinned vertices are placed by the joint matrices only, the node's own transform is ignored (glTF)
                    p = models3d.VertexSkinPosition(&v, joints[:joint_count])
                    n = models3d.VertexSkinNormal(&v, joints[:joint_count])
                } else {
                    p = (world * [4]f32{v.position.x, v.position.y, v.position.z, 1}).xyz
                    n = normal_matrix * v.normal
                }
                if n != {} { n = linalg.normalize(n) }
                out[at + i] = {position = p, normal = n, uv = v.uv}
            }
            at += len(primitive.vertices)
        }
    }
    return total
}

@(private)
gltfLoad :: proc(bytes: []u8, allocator: runtime.Allocator, directory: string) -> (result: Model, ok: bool) {
    model, loaded := models3d.ModelLoadGltfBytesIn(bytes, directory, context.temp_allocator)
    if !loaded { return }
    models3d.ModelUpdateNodes(&model)
    return MeshFromGltf(&model, allocator)
}

// A glTF model that `gltf_models` loaded, as one mesh with a part per primitive (the node matrices of its current pose applied, skins
// ignored) and the image files of its materials; what `MeshLoadModel` gives for the file. `GltfPose` later gives the vertices of a new pose
// in the same order. Results in `allocator`, a little scratch in the temporary allocator.
MeshFromGltf :: proc(model: ^models3d.Model, allocator: runtime.Allocator) -> (result: Model, ok: bool) {
    vertex_total, index_total, primitive_total: int
    for node in model.nodes {
        if node.mesh == models3d.NONE { continue }
        for primitive in model.meshes[node.mesh].primitives {
            vertex_total += len(primitive.vertices)
            index_total += len(primitive.indices)
            primitive_total += 1
        }
    }
    if vertex_total == 0 || index_total == 0 { return }
    out_vertices, _ := make([]rmesh.Vertex, vertex_total, allocator)
    out_indices, _ := make([]u32, index_total, allocator)
    out_parts, _ := make([]rmesh.Part, primitive_total, allocator)
    // the images of the materials, once each: the slot of a model image in the result, 0 for not taken yet
    slots, _ := make([]int, len(model.images), context.temp_allocator)
    images: [dynamic]Image = make([dynamic]Image, 0, 4, allocator)
    vertex_at, index_at, part_at: int
    has_normals: bool
    for node in model.nodes {
        if node.mesh == models3d.NONE { continue }
        world: matrix[4, 4]f32 = node.world
        // normals follow the inverse transpose of the upper 3x3 so that a scaled node keeps them perpendicular
        upper: matrix[3, 3]f32 = matrix[3, 3]f32{
            world[0, 0], world[0, 1], world[0, 2],
            world[1, 0], world[1, 1], world[1, 2],
            world[2, 0], world[2, 1], world[2, 2],
        }
        normal_matrix: matrix[3, 3]f32 = linalg.transpose(linalg.inverse(upper))
        for primitive in model.meshes[node.mesh].primitives {
            for v, i in primitive.vertices {
                p: [4]f32 = world * [4]f32{v.position.x, v.position.y, v.position.z, 1}
                n: [3]f32 = normal_matrix * v.normal
                if n != {} { has_normals = true; n = linalg.normalize(n) }
                out_vertices[vertex_at + i] = {position = p.xyz, normal = n, uv = v.uv}
            }
            for index, i in primitive.indices { out_indices[index_at + i] = index + u32(vertex_at) }
            color: [4]f32 = {1, 1, 1, 1}
            slot: int
            maps: [rmesh.PartMap]int
            if primitive.material != models3d.NONE {
                material: models3d.Material = model.materials[primitive.material]
                color = material.base_color
                slot = takeImage(model^, material.base_color_image, slots, &images, allocator)
                maps[.Normal] = takeImage(model^, material.normal_image, slots, &images, allocator)
                maps[.MetallicRoughness] = takeImage(model^, material.metallic_roughness_image, slots, &images, allocator)
                maps[.Emissive] = takeImage(model^, material.emissive_image, slots, &images, allocator)
                maps[.Occlusion] = takeImage(model^, material.occlusion_image, slots, &images, allocator)
            }
            out_parts[part_at] = {index_offset = index_at, index_count = len(primitive.indices), color = color, image = slot, metallic = 1, roughness = 1, alpha_cutoff = 0.5}
            out_parts[part_at].maps = maps
            if primitive.material != models3d.NONE {
                material: models3d.Material = model.materials[primitive.material]
                out_parts[part_at].normal_scale, out_parts[part_at].occlusion_strength = material.normal_scale, material.occlusion_strength
                out_parts[part_at].metallic, out_parts[part_at].roughness = material.metallic, material.roughness
                out_parts[part_at].emissive = material.emissive
                out_parts[part_at].alpha_cutoff = material.alpha_cutoff
                out_parts[part_at].double_sided = material.double_sided
                switch material.alpha_mode {
                case .OPAQUE: out_parts[part_at].alpha_mode = .Opaque
                case .MASK: out_parts[part_at].alpha_mode = .Mask
                case .BLEND: out_parts[part_at].alpha_mode = .Blend
                }
            }
            part_at += 1
            vertex_at += len(primitive.vertices)
            index_at += len(primitive.indices)
        }
    }
    if !has_normals { rmesh.MeshComputeNormals(out_vertices, out_indices) }
    return {vertices = out_vertices, indices = out_indices, parts = out_parts, images = images[:]}, true
}

// OBJ: v, vt, vn and f lines (polygons are cut into fans, negative indices count from the end). Every distinct v/vt/vn triple becomes one vertex.
@(private)
objLoad :: proc(bytes: []u8, allocator: runtime.Allocator, scratch: runtime.Allocator) -> (vertices: []rmesh.Vertex, indices: []u32, ok: bool) {
    positions: [dynamic][3]f32 = make([dynamic][3]f32, 0, 1024, scratch)
    uvs: [dynamic][2]f32 = make([dynamic][2]f32, 0, 1024, scratch)
    normals: [dynamic][3]f32 = make([dynamic][3]f32, 0, 1024, scratch)
    out_vertices: [dynamic]rmesh.Vertex = make([dynamic]rmesh.Vertex, 0, 1024, scratch)
    out_indices: [dynamic]u32 = make([dynamic]u32, 0, 4096, scratch)
    lookup: map[[3]int]u32 = make(map[[3]int]u32, 1024, scratch)
    has_normals: bool

    text: string = string(bytes)
    for line in strings.split_lines_iterator(&text) {
        fields: []string = strings.fields(line, scratch)
        if len(fields) < 2 { continue }
        switch fields[0] {
        case "v":
            if len(fields) >= 4 { append(&positions, [3]f32{f32(strconv.parse_f64(fields[1]) or_else 0), f32(strconv.parse_f64(fields[2]) or_else 0), f32(strconv.parse_f64(fields[3]) or_else 0)}) }
        case "vt":
            append(&uvs, [2]f32{f32(strconv.parse_f64(fields[1]) or_else 0), 1 - f32(strconv.parse_f64(fields[2]) or_else 0) if len(fields) > 2 else 0})
        case "vn":
            if len(fields) >= 4 { append(&normals, [3]f32{f32(strconv.parse_f64(fields[1]) or_else 0), f32(strconv.parse_f64(fields[2]) or_else 0), f32(strconv.parse_f64(fields[3]) or_else 0)}) }
        case "f":
            corners: [dynamic]u32 = make([dynamic]u32, 0, 8, scratch)
            for field in fields[1:] {
                key: [3]int = {-1, -1, -1}
                parts: []string = strings.split(field, "/", scratch)
                counts: [3]int = {len(positions), len(uvs), len(normals)}
                for part, i in parts {
                    if i > 2 || len(part) == 0 { continue }
                    value: int = strconv.parse_int(part) or_else 0
                    key[i] = value - 1 if value > 0 else counts[i] + value
                    if key[i] < 0 || key[i] >= counts[i] { return }
                }
                if key[0] < 0 { return }
                index, found := lookup[key]
                if !found {
                    vertex: rmesh.Vertex = {position = positions[key[0]]}
                    if key[1] >= 0 { vertex.uv = uvs[key[1]] }
                    if key[2] >= 0 { vertex.normal = normals[key[2]]; has_normals = true }
                    index = u32(len(out_vertices))
                    append(&out_vertices, vertex)
                    lookup[key] = index
                }
                append(&corners, index)
            }
            for i in 1 ..< len(corners) - 1 { append(&out_indices, corners[0], corners[i], corners[i + 1]) }
        }
    }
    if len(out_vertices) == 0 || len(out_indices) == 0 { return }
    vertices, _ = make([]rmesh.Vertex, len(out_vertices), allocator)
    indices, _ = make([]u32, len(out_indices), allocator)
    copy(vertices, out_vertices[:])
    copy(indices, out_indices[:])
    if !has_normals { rmesh.MeshComputeNormals(vertices, indices) }
    return vertices, indices, true
}

// A float as text without the plus sign that strconv writes (JSON does not take it)
@(private)
floatText :: proc(buffer: []u8, value: f32) -> string {
    text: string = strconv.write_float(buffer, f64(value), 'f', 6, 32)
    return text[1:] if len(text) > 0 && text[0] == '+' else text
}

// OBJ text of a mesh
MeshSaveObj :: proc(vertices: []rmesh.Vertex, indices: []u32, allocator: runtime.Allocator) -> []u8 {
    builder: strings.Builder
    strings.builder_init(&builder, allocator)
    buffer: [64]u8
    number :: proc(builder: ^strings.Builder, buffer: []u8, value: f32) {
        strings.write_string(builder, floatText(buffer, value))
    }
    for v in vertices {
        strings.write_string(&builder, "v")
        for c in v.position { strings.write_byte(&builder, ' '); number(&builder, buffer[:], c) }
        strings.write_byte(&builder, '\n')
    }
    for v in vertices {
        strings.write_string(&builder, "vt ")
        number(&builder, buffer[:], v.uv.x)
        strings.write_byte(&builder, ' ')
        number(&builder, buffer[:], 1 - v.uv.y)
        strings.write_byte(&builder, '\n')
    }
    for v in vertices {
        strings.write_string(&builder, "vn")
        for c in v.normal { strings.write_byte(&builder, ' '); number(&builder, buffer[:], c) }
        strings.write_byte(&builder, '\n')
    }
    for i := 0; i + 2 < len(indices); i += 3 {
        strings.write_string(&builder, "f")
        for k in 0 ..< 3 {
            n: string = strconv.write_int(buffer[:], i64(indices[i + k]) + 1, 10)
            strings.write_byte(&builder, ' ')
            strings.write_string(&builder, n)
            strings.write_byte(&builder, '/')
            strings.write_string(&builder, n)
            strings.write_byte(&builder, '/')
            strings.write_string(&builder, n)
        }
        strings.write_byte(&builder, '\n')
    }
    return builder.buf[:]
}

// A binary glTF (.glb) with one mesh: positions, normals, uvs and the indices
MeshSaveGlb :: proc(vertices: []rmesh.Vertex, indices: []u32, allocator: runtime.Allocator) -> []u8 {
    return MeshSaveGlbParts(vertices, indices, nil, allocator)
}

// MeshSaveGlb with materials: one primitive and one material (base color factor) for every part. `parts` empty: one primitive without a material.
MeshSaveGlbParts :: proc(vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, allocator: runtime.Allocator) -> []u8 {
    return MeshSaveGlbModel(vertices, indices, parts, nil, allocator)
}

// MeshSaveGlbParts with the images that the parts point to (`Part.image`): they are copied into the file as they are and become the base color textures of the materials.
MeshSaveGlbModel :: proc(vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []Image, allocator: runtime.Allocator) -> []u8 {
    lo, hi := rmesh.MeshBounds(vertices)
    vertex_bytes: int = len(vertices) * size_of(rmesh.Vertex)
    index_bytes: int = len(indices) * 4
    // the images follow the mesh, each starting on a multiple of 4 bytes
    mesh_bytes: int = vertex_bytes + index_bytes
    image_bytes: int
    for image in images { image_bytes += (len(image.data) + 3) / 4 * 4 }
    buffer: [dynamic]u8 = make([dynamic]u8, 0, 256 + mesh_bytes + image_bytes, allocator)
    json: strings.Builder
    strings.builder_init(&json, context.temp_allocator)
    scratch: [32]u8
    num :: proc(buffer: []u8, value: int) -> string { return strconv.write_int(buffer, i64(value), 10) }
    flt :: proc(buffer: []u8, value: f32) -> string { return floatText(buffer, value) }
    w :: strings.write_string
    w(&json, `{"asset":{"version":"2.0","generator":"meshoptimizer viewer"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],`)
    primitive_count: int = max(len(parts), 1)
    w(&json, `"meshes":[{"primitives":[`)
    for p in 0 ..< primitive_count {
        if p > 0 { w(&json, ",") }
        w(&json, `{"attributes":{"POSITION":0,"NORMAL":1,"TEXCOORD_0":2},"indices":`); w(&json, num(scratch[:], 3 + p))
        if len(parts) > 0 { w(&json, `,"material":`); w(&json, num(scratch[:], p)) }
        w(&json, "}")
    }
    w(&json, `]}],`)
    if len(parts) > 0 {
        w(&json, `"materials":[`)
        for part, p in parts {
            if p > 0 { w(&json, ",") }
            w(&json, `{"pbrMetallicRoughness":{"baseColorFactor":[`)
            for k in 0 ..< 4 { if k > 0 { w(&json, ",") }; w(&json, flt(scratch[:], part.color[k])) }
            w(&json, `]`)
            if part.image > 0 && part.image <= len(images) { w(&json, `,"baseColorTexture":{"index":`); w(&json, num(scratch[:], part.image - 1)); w(&json, `}`) }
            if slot := part.maps[.MetallicRoughness]; slot > 0 && slot <= len(images) { w(&json, `,"metallicRoughnessTexture":{"index":`); w(&json, num(scratch[:], slot - 1)); w(&json, `}`) }
            w(&json, `,"metallicFactor":`); w(&json, flt(scratch[:], part.metallic))
            w(&json, `,"roughnessFactor":`); w(&json, flt(scratch[:], part.roughness)); w(&json, `}`)
            if slot := part.maps[.Normal]; slot > 0 && slot <= len(images) {
                w(&json, `,"normalTexture":{"index":`); w(&json, num(scratch[:], slot - 1))
                if part.normal_scale > 0 { w(&json, `,"scale":`); w(&json, flt(scratch[:], part.normal_scale)) }
                w(&json, `}`)
            }
            if slot := part.maps[.Occlusion]; slot > 0 && slot <= len(images) {
                w(&json, `,"occlusionTexture":{"index":`); w(&json, num(scratch[:], slot - 1))
                if part.occlusion_strength > 0 { w(&json, `,"strength":`); w(&json, flt(scratch[:], part.occlusion_strength)) }
                w(&json, `}`)
            }
            if slot := part.maps[.Emissive]; slot > 0 && slot <= len(images) { w(&json, `,"emissiveTexture":{"index":`); w(&json, num(scratch[:], slot - 1)); w(&json, `}`) }
            if part.emissive != {} {
                w(&json, `,"emissiveFactor":[`)
                for k in 0 ..< 3 { if k > 0 { w(&json, ",") }; w(&json, flt(scratch[:], part.emissive[k])) }
                w(&json, `]`)
            }
            switch part.alpha_mode {
            case .Opaque:
            case .Mask: w(&json, `,"alphaMode":"MASK","alphaCutoff":`); w(&json, flt(scratch[:], part.alpha_cutoff))
            case .Blend: w(&json, `,"alphaMode":"BLEND"`)
            }
            if part.double_sided { w(&json, `,"doubleSided":true`) }
            w(&json, `}`)
        }
        w(&json, `],`)
        if len(images) > 0 {
            w(&json, `"textures":[`)
            for _, k in images { if k > 0 { w(&json, ",") }; w(&json, `{"source":`); w(&json, num(scratch[:], k)); w(&json, `}`) }
            w(&json, `],"images":[`)
            for image, k in images {
                if k > 0 { w(&json, ",") }
                w(&json, `{"bufferView":`); w(&json, num(scratch[:], 2 + k)); w(&json, `,"mimeType":"`); w(&json, image.mime_type); w(&json, `"}`)
            }
            w(&json, `],`)
        }
    }
    w(&json, `"buffers":[{"byteLength":`); w(&json, num(scratch[:], mesh_bytes + image_bytes)); w(&json, `}],`)
    w(&json, `"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":`); w(&json, num(scratch[:], vertex_bytes)); w(&json, `,"byteStride":`); w(&json, num(scratch[:], size_of(rmesh.Vertex))); w(&json, `,"target":34962},`)
    w(&json, `{"buffer":0,"byteOffset":`); w(&json, num(scratch[:], vertex_bytes)); w(&json, `,"byteLength":`); w(&json, num(scratch[:], index_bytes)); w(&json, `,"target":34963}`)
    image_at: int = mesh_bytes
    for image in images {
        w(&json, `,{"buffer":0,"byteOffset":`); w(&json, num(scratch[:], image_at)); w(&json, `,"byteLength":`); w(&json, num(scratch[:], len(image.data))); w(&json, `}`)
        image_at += (len(image.data) + 3) / 4 * 4
    }
    w(&json, `],`)
    count_buffer: [32]u8
    count: string = num(count_buffer[:], len(vertices))
    w(&json, `"accessors":[{"bufferView":0,"byteOffset":0,"componentType":5126,"count":`); w(&json, count); w(&json, `,"type":"VEC3","min":[`)
    for i in 0 ..< 3 { if i > 0 { w(&json, ",") }; w(&json, flt(scratch[:], lo[i])) }
    w(&json, `],"max":[`)
    for i in 0 ..< 3 { if i > 0 { w(&json, ",") }; w(&json, flt(scratch[:], hi[i])) }
    w(&json, `]},{"bufferView":0,"byteOffset":12,"componentType":5126,"count":`); w(&json, count); w(&json, `,"type":"VEC3"},`)
    w(&json, `{"bufferView":0,"byteOffset":24,"componentType":5126,"count":`); w(&json, count); w(&json, `,"type":"VEC2"}`)
    for p in 0 ..< primitive_count {
        offset, length: int = 0, len(indices)
        if len(parts) > 0 { offset, length = parts[p].index_offset, parts[p].index_count }
        w(&json, ",")
        w(&json, `{"bufferView":1,"byteOffset":`); w(&json, num(scratch[:], offset * 4)); w(&json, `,"componentType":5125,"count":`); w(&json, num(scratch[:], length)); w(&json, `,"type":"SCALAR"}`)
    }
    w(&json, `]}`)
    for len(json.buf) % 4 != 0 { strings.write_byte(&json, ' ') }

    total: int = 12 + 8 + len(json.buf) + 8 + mesh_bytes + image_bytes
    put :: proc(buffer: ^[dynamic]u8, value: u32) {
        value: u32 = value
        append(buffer, ..(cast([^]u8)&value)[:4])
    }
    put(&buffer, 0x46546C67) // "glTF"
    put(&buffer, 2)
    put(&buffer, u32(total))
    put(&buffer, u32(len(json.buf)))
    put(&buffer, 0x4E4F534A) // "JSON"
    append(&buffer, ..json.buf[:])
    put(&buffer, u32(mesh_bytes + image_bytes))
    put(&buffer, 0x004E4942) // "BIN"
    if len(vertices) > 0 { append(&buffer, ..(cast([^]u8)raw_data(vertices))[:vertex_bytes]) }
    if len(indices) > 0 { append(&buffer, ..(cast([^]u8)raw_data(indices))[:index_bytes]) }
    for image in images {
        append(&buffer, ..image.data)
        for len(buffer) % 4 != 0 { append(&buffer, 0) }
    }
    return buffer[:]
}
