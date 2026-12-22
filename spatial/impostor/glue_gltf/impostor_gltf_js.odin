#+build js
package impostor_gltf

// No files in a browser build: an image that is not embedded in the model is not read
@(private)
readImageFile :: proc(directory, uri: string, allocator := context.allocator) -> []byte { return nil }
