#+build !js
package gltf2

// Reading files: a program in a browser has no file system, so only the bytes of a file that the caller read can be parsed there.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

@(require_results)
load_from_file :: proc(file_name: string, allocator := context.allocator) -> (data: ^Data, err: Error) {
    if !os.exists(file_name) {
        return nil, GLTF_Error{type = .No_File, proc_name = #procedure, param = {name = file_name}}
    }

    file_content, read_err := os.read_entire_file_from_path(file_name, allocator)
    if read_err != nil {
        return nil, GLTF_Error{type = .Cant_Read_File, proc_name = #procedure, param = {name = file_name}}
    }

    // filepath.dir returns a slice of file_name in current Odin versions, there is nothing to free
    gltf_dir := filepath.dir(file_name)

    options := Options {
        delete_content = true,
        gltf_dir       = gltf_dir,
    }
    switch strings.to_lower(filepath.ext(file_name), context.temp_allocator) {
    case ".gltf":
        return parse(file_content, options, allocator)
    case ".glb":
        options.is_glb = true
        return parse(file_content, options, allocator)
    case:
        return nil, GLTF_Error{type = .Unknown_File_Type, proc_name = #procedure, param = {name = file_name}}
    }
}

read_relative_file :: proc(gltf_dir: string, name: string) -> (bytes: []byte, ok: bool) {
    data, read_err := os.read_entire_file_from_path(fmt.tprintf("%s/%s", gltf_dir, name), context.allocator)
    return data, read_err == nil
}
