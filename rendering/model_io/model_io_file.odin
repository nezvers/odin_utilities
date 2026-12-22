#+build !js
package render_model_io

import "base:runtime"
import "core:os"
import "core:path/filepath"
import rmesh "../mesh"

// Load a mesh file of the operating system; the format is the one of the extension
MeshLoadFile :: proc(path: string, allocator: runtime.Allocator) -> (vertices: []rmesh.Vertex, indices: []u32, ok: bool) {
    parts: []rmesh.Part
    vertices, indices, parts, ok = MeshLoadFileParts(path, allocator)
    delete(parts, allocator)
    return
}

// MeshLoadFile with the parts (see MeshLoadParts)
MeshLoadFileParts :: proc(path: string, allocator: runtime.Allocator) -> (vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, ok: bool) {
    model: Model
    model, ok = MeshLoadFileModel(path, allocator)
    for &part in model.parts { part.image = 0; part.maps = {} }
    for image in model.images { delete(image.mime_type, allocator); delete(image.data, allocator) }
    delete(model.images, allocator)
    return model.vertices, model.indices, model.parts, ok
}

// MeshLoadFile with the parts and the images (see MeshLoadModel)
MeshLoadFileModel :: proc(path: string, allocator: runtime.Allocator) -> (model: Model, ok: bool) {
    format: Format = FormatOf(path)
    if format == .Unknown { return }
    bytes, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil { return }
    return MeshLoadModel(bytes, format, allocator, directory = filepath.dir(path))
}

// Write a mesh to a file; the format is the one of the extension (.obj, .glb)
MeshSaveFile :: proc(path: string, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part = nil, images: []Image = nil) -> bool {
    bytes: []u8
    switch FormatOf(path) {
    case .Obj: bytes = MeshSaveObj(vertices, indices, context.temp_allocator)
    case .Glb: bytes = MeshSaveGlbModel(vertices, indices, parts, images, context.temp_allocator)
    case .Gltf, .Unknown: return false
    }
    return os.write_entire_file(path, bytes) == nil
}
