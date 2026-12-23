#+build js
package demo_common

import "base:runtime"

// A page has no files (a file dropped on it is not seen either)
readFile :: proc(path: string, allocator: runtime.Allocator) -> (bytes: []u8, ok: bool) {
    return nil, false
}

openRange :: proc(path: string) -> (handle: rawptr, ok: bool) {
    return nil, false
}

readRange :: proc(handle: rawptr, offset: u64, out: []u8) -> bool {
    return false
}

closeRange :: proc(handle: rawptr) {}
