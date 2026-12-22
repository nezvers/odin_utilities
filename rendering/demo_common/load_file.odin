#+build !js
package demo_common

import "base:runtime"
import "core:os"

// The bytes of a file of the operating system
readFile :: proc(path: string, allocator: runtime.Allocator) -> (bytes: []u8, ok: bool) {
    data, err := os.read_entire_file(path, allocator)
    return data, err == nil
}
