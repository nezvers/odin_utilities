#+build !js
package impostor_gltf

import "core:os"
import "core:strings"

// The bytes of an image file that the model names by uri, relative to `directory`; empty when there is none or it cannot be read
@(private)
readImageFile :: proc(directory, uri: string, allocator := context.allocator) -> []byte {
    if len(uri) == 0 { return nil }
    path: string = uri if len(directory) == 0 else strings.concatenate({directory, "/", uri}, context.temp_allocator)
    data, err := os.read_entire_file(path, allocator)
    return data if err == nil else nil
}
