#+build !js
package render_gltf

import gltf2 "glTF2"

// Load .gltf or .glb file. External buffers are read relative to the file.
// The parser (glTF2 package) allocates its temporary data with context.allocator and frees it before returning,
// only the Model is allocated with `allocator`.
ModelLoadGltf :: proc(path: string, allocator := context.allocator) -> (model: Model, ok: bool) {
    data, err: = gltf2.load_from_file(path)
    if err != nil {
        return
    }
    defer gltf2.unload(data)
    return ModelFromGltf(data, allocator)
}
