#+build js
package gltf2

// A browser has no files: the uris that point to a file stay as they are.
read_relative_file :: proc(gltf_dir: string, name: string) -> (bytes: []byte, ok: bool) {
    return nil, false
}
