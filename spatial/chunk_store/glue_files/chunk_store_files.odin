#+build !js
package chunk_store_files

// One file per chunk for a `chunk_store`: the `generate` hook reads the chunk's file when there is one (else it asks the generator you give, a noise function for a new world),
// the `evict` hook writes a chunk that was edited. Nothing is allocated: names are built in a fixed buffer and the values are read and written straight from and to the store's
// slot memory.
//
//   files: Files
//   ChunkFilesOpen(&files, "world", generator, generator_user)            // makes the folder
//   ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], &files, ChunkFilesGenerate, ChunkFilesEvict)
//   ... play ... ChunkStoreFlush(&store)                                     // writes every edited chunk still in a slot
//
// File: "chunk_<x>_<y>_<z>.chk" in the folder. 16 byte header (the letters CHNK, version 1, samples, 1 when materials follow), then the f32 values, then the u8 materials
// (little endian, which every target of this repository is). A file whose header does not match the store (another chunk size) or that is cut is not used: the chunk is generated
// instead and `failed` counts it. A chunk is written to a temporary file and renamed, so a crash leaves the old chunk, not half of a new one.
//
// Limits: the folder path and the file name together must fit 512 bytes; one file per chunk means many small files for a big world (a pack file would be the next step).

import "core:fmt"
import "core:os"
import "core:slice"
import dirs "../../../make_directories"
import cs ".."

Files :: struct {
    folder:        string,
    generator:     cs.GenerateProc,         // makes a chunk that has no file (nil: zeroes)
    generator_user: rawptr,
    loaded:        int,                     // counters for tests and tuning
    saved:         int,
    failed:        int,                     // files that were unusable or could not be written
}

MAGIC :: u32(0x4B4E4843)                    // "CHNK" as little endian bytes
VERSION :: u32(1)
HEADER_BYTES :: 16

// Makes the folder (when it is not there) and remembers it. `folder` must outlive the store.
ChunkFilesOpen :: proc(files: ^Files, folder: string, generator: cs.GenerateProc = nil, generator_user: rawptr = nil) -> bool {
    files^ = {folder = folder, generator = generator, generator_user = generator_user}
    if os.exists(folder) { return true }
    return dirs.DirsMake(folder) == nil
}

// The path of a chunk's file, built in `buffer` (512 bytes are enough for a folder of ordinary length).
ChunkFilePath :: proc(buffer: []u8, folder: string, key: cs.Key, suffix: string = "") -> string {
    return fmt.bprintf(buffer, "%s/chunk_%d_%d_%d.chk%s", folder, key.x, key.y, key.z, suffix)
}

@(private)
header :: proc(samples: int, materials: bool) -> [HEADER_BYTES]u8 {
    words: [4]u32 = {MAGIC, VERSION, u32(samples), 1 if materials else 0}
    out: [HEADER_BYTES]u8
    for word, i in words {
        for byte in 0 ..< 4 { out[i * 4 + byte] = u8(word >> u32(byte * 8)) }
    }
    return out
}

@(private)
readAll :: proc(file: ^os.File, into: []u8) -> bool {
    done: int
    for done < len(into) {
        got, error := os.read(file, into[done:])
        if error != nil || got <= 0 { return false }
        done += got
    }
    return true
}

// The generate hook: the chunk's file, else the generator.
ChunkFilesGenerate :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    files: ^Files = cast(^Files)user
    buffer: [512]u8
    path: string = ChunkFilePath(buffer[:], files.folder, key)
    if os.exists(path) {
        file, error := os.open(path)
        if error == nil {
            defer os.close(file)
            head: [HEADER_BYTES]u8
            ok: bool = readAll(file, head[:])
            // the header must be the one this store would write, and the data must be all there
            ok = ok && head == header(len(values), materials != nil)
            ok = ok && readAll(file, slice.to_bytes(values))
            ok = ok && (materials == nil || readAll(file, materials))
            if ok {
                files.loaded += 1
                return
            }
        }
        files.failed += 1
    }
    for &v in values { v = 0 }
    for &m in materials { m = 0 }
    if files.generator != nil { files.generator(files.generator_user, key, values, materials) }
}

// The evict hook: an edited chunk is written (to a temporary file that then replaces the old one); a chunk that was only read is dropped.
ChunkFilesEvict :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8, edited: bool) {
    if !edited { return }
    files: ^Files = cast(^Files)user
    path_buffer: [512]u8
    temp_buffer: [512]u8
    path: string = ChunkFilePath(path_buffer[:], files.folder, key)
    temp: string = ChunkFilePath(temp_buffer[:], files.folder, key, ".tmp")
    file, error := os.open(temp, {.Write, .Create, .Trunc})
    if error != nil {
        files.failed += 1
        return
    }
    head: [HEADER_BYTES]u8 = header(len(values), materials != nil)
    _, e1 := os.write(file, head[:])
    _, e2 := os.write(file, slice.to_bytes(values))
    e3: os.Error
    if materials != nil { _, e3 = os.write(file, materials) }
    os.close(file)
    if e1 != nil || e2 != nil || e3 != nil {
        os.remove(temp)
        files.failed += 1
        return
    }
    if os.rename(temp, path) != nil {
        // some systems do not replace an existing file by renaming
        os.remove(path)
        if os.rename(temp, path) != nil {
            os.remove(temp)
            files.failed += 1
            return
        }
    }
    files.saved += 1
}
