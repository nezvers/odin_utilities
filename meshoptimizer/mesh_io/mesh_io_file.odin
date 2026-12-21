#+build !js
package meshopt_io

import "base:runtime"
import "core:os"
import mo ".."

// Load a mesh file of the operating system; the format is the one of the extension
MeshLoadFile :: proc(path: string, allocator: runtime.Allocator) -> (vertices: []mo.Vertex, indices: []u32, ok: bool) {
    parts: []mo.Part
    vertices, indices, parts, ok = MeshLoadFileParts(path, allocator)
    delete(parts, allocator)
    return
}

// MeshLoadFile with the parts (see MeshLoadParts)
MeshLoadFileParts :: proc(path: string, allocator: runtime.Allocator) -> (vertices: []mo.Vertex, indices: []u32, parts: []mo.Part, ok: bool) {
    format: Format = FormatOf(path)
    if format == .Unknown { return }
    bytes, err := os.read_entire_file(path, context.temp_allocator)
    if err != nil { return }
    return MeshLoadParts(bytes, format, allocator)
}

// Write a mesh to a file; the format is the one of the extension (.obj, .glb)
MeshSaveFile :: proc(path: string, vertices: []mo.Vertex, indices: []u32, parts: []mo.Part = nil) -> bool {
    bytes: []u8
    switch FormatOf(path) {
    case .Obj: bytes = MeshSaveObj(vertices, indices, context.temp_allocator)
    case .Glb: bytes = MeshSaveGlbParts(vertices, indices, parts, context.temp_allocator)
    case .Gltf, .Unknown: return false
    }
    return os.write_entire_file(path, bytes) == nil
}
