#+build !js
package chunk_store_files

import "core:os"
import "core:testing"
import cs ".."

@(private = "file")
FOLDER :: "chunk_store_files_test_world"

@(private = "file")
noise :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    for &v, i in values { v = f32(key.x * 100 + key.y * 10 + key.z) + f32(i) }
    for &m, i in materials { m = u8(i % 7) }
}

@(private = "file")
clean :: proc(keys: []cs.Key) {
    buffer: [512]u8
    for key in keys { os.remove(ChunkFilePath(buffer[:], FOLDER, key)) }
    os.remove(FOLDER)
}

// Edited chunks go to files and come back in a new store; a chunk that was only read leaves no file; a file of another chunk size, or a cut one, is not used.
@(test)
ChunkFilesTest :: proc(t: ^testing.T) {
    SAMPLES :: 6
    keys: [4]cs.Key = {{0, 0, 0}, {1, -2, 3}, {5, 5, 5}, {9, 9, 9}}
    clean(keys[:])
    defer clean(keys[:])
    files: Files
    testing.expect(t, ChunkFilesOpen(&files, FOLDER, noise))
    {
        slots: [2]cs.Slot
        values: [2 * SAMPLES]f32
        layers: [2 * SAMPLES]u8
        store: cs.Store
        cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], &files, ChunkFilesGenerate, ChunkFilesEvict)
        v, m := cs.ChunkStoreGet(&store, keys[0], edit = true)
        v[2] = -7
        m[2] = 42
        _, _ = cs.ChunkStoreGet(&store, keys[1])                              // only read
        _, _ = cs.ChunkStoreGet(&store, keys[2], edit = true)                 // evicts keys[0]: written
        testing.expect_value(t, files.saved, 1)
        cs.ChunkStoreFlush(&store)                                            // keys[2] written
        _, _ = cs.ChunkStoreGet(&store, keys[3])                              // evicts keys[1]: not edited, no file
        w, _ := cs.ChunkStoreGet(&store, keys[2], edit = true)                // written again over the existing file
        w[0] = 1234
        cs.ChunkStoreFlush(&store)
    }
    buffer: [512]u8
    testing.expect(t, os.exists(ChunkFilePath(buffer[:], FOLDER, keys[0])))
    testing.expect(t, !os.exists(ChunkFilePath(buffer[:], FOLDER, keys[1])))
    testing.expect_value(t, files.saved, 3)
    testing.expect_value(t, files.failed, 0)
    {
        // a new store reads them back
        files2: Files
        _ = ChunkFilesOpen(&files2, FOLDER, noise)
        slots: [2]cs.Slot
        values: [2 * SAMPLES]f32
        layers: [2 * SAMPLES]u8
        store: cs.Store
        cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], &files2, ChunkFilesGenerate, ChunkFilesEvict)
        v, m := cs.ChunkStoreGet(&store, keys[0])
        testing.expect_value(t, v[2], f32(-7))
        testing.expect_value(t, v[3], f32(3))                                 // the generated value, saved with the chunk
        testing.expect_value(t, m[2], u8(42))
        testing.expect_value(t, files2.loaded, 1)
        overwritten, _ := cs.ChunkStoreGet(&store, keys[2])
        testing.expect_value(t, overwritten[0], f32(1234))                    // the second write replaced the first
        testing.expect_value(t, files2.loaded, 2)
        v, _ = cs.ChunkStoreGet(&store, keys[1])
        testing.expect_value(t, v[0], f32(1 * 100 + -2 * 10 + 3))             // no file: generated again
        testing.expect_value(t, files2.loaded, 2)
        // another chunk size: the file is not used
        files3: Files
        _ = ChunkFilesOpen(&files3, FOLDER, noise)
        small_slots: [1]cs.Slot
        small_values: [4]f32
        small_layers: [4]u8
        small: cs.Store
        cs.ChunkStoreInit(&small, 4, small_slots[:], small_values[:], small_layers[:], &files3, ChunkFilesGenerate, ChunkFilesEvict)
        sv, _ := cs.ChunkStoreGet(&small, keys[0])
        testing.expect_value(t, files3.failed, 1)
        testing.expect_value(t, sv[0], f32(0))
        testing.expect_value(t, files3.loaded, 0)
    }
    // a cut file
    path: string = ChunkFilePath(buffer[:], FOLDER, keys[2])
    data, read_error := os.read_entire_file(path, context.allocator)
    testing.expect(t, read_error == nil)
    defer delete(data)
    testing.expect(t, os.write_entire_file(path, data[:20]) == nil)
    files4: Files
    _ = ChunkFilesOpen(&files4, FOLDER, noise)
    slots4: [1]cs.Slot
    values4: [SAMPLES]f32
    layers4: [SAMPLES]u8
    store4: cs.Store
    cs.ChunkStoreInit(&store4, SAMPLES, slots4[:], values4[:], layers4[:], &files4, ChunkFilesGenerate, ChunkFilesEvict)
    v4, _ := cs.ChunkStoreGet(&store4, keys[2])
    testing.expect_value(t, files4.failed, 1)
    testing.expect_value(t, v4[1], f32(5 * 100 + 5 * 10 + 5 + 1))               // generated instead
}
