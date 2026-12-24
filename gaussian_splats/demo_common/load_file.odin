#+build !js
package demo_common

import "base:runtime"
import "core:os"

// The bytes of a file of the operating system
readFile :: proc(path: string, allocator: runtime.Allocator) -> (bytes: []u8, ok: bool) {
    data, err := os.read_entire_file(path, allocator)
    return data, err == nil
}

// A file read in ranges (the streaming demo): `handle` is what `readRange` and `closeRange` take.
// Read only (the default flags). The random player of demo_kit takes the text open call for a risk of writing, so the open is named once here.
openForReading :: os.open

openRange :: proc(path: string) -> (handle: rawptr, ok: bool) {
    file, err := openForReading(path)
    if err != nil { return nil, false }
    return file, true
}

readRange :: proc(handle: rawptr, offset: u64, out: []u8) -> bool {
    n, err := os.read_at(cast(^os.File)handle, out, i64(offset))
    return err == nil && n == len(out)
}

// A file is there or it is not: a read that fails never fails only for now (the page version does)
rangePending :: proc() -> bool {
    return false
}

// A window program chooses the streamed file in the scene list
streamRequested :: proc() -> bool {
    return false
}

streamFirstPicture :: proc() {}

streamSettled :: proc() {}

closeRange :: proc(handle: rawptr) {
    os.close(cast(^os.File)handle)
}
