#+build !js
package box3d_shared

import "core:os"

// Reads a file of the sample data (box3d_physics/data) with the allocator of the caller. The web build has no file system, see data_file_js.odin.
ReadDataFile :: proc(path: string, allocator := context.allocator) -> (data: []u8, ok: bool) {
    bytes, err := os.read_entire_file(path, allocator)
    if err != nil {
        return nil, false
    }
    return bytes, true
}
