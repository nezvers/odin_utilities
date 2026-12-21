#+build !js
package chunk_store_files

import "core:os"
import "core:testing"
import cs ".."

@(private = "file")
PATH :: "chunk_store_pack_test.pack"

@(private = "file")
ENTRIES :: 128                              // PackIndexSize(40) written out (arrays need constants)

@(private = "file")
noise :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    for &v, i in values { v = f32(key.x * 100 + key.y * 10 + key.z) + f32(i) }
    for &m, i in materials { m = u8(i % 7) }
}

@(private = "file")
clean :: proc() {
    os.remove(PATH)
    os.remove(PATH + ".tmp")
}

// A whole world in one file: edited chunks are appended, the newest record wins, a reopened pack finds them again, a cut last record is dropped, compaction keeps the live ones.
@(test)
ChunkPackTest :: proc(t: ^testing.T) {
    SAMPLES :: 6
    clean()
    defer clean()
    entries: [ENTRIES]PackEntry
    scratch: [PACK_RECORD_HEAD + SAMPLES * 5]u8
    pack: Pack
    testing.expect(t, ChunkPackOpen(&pack, PATH, SAMPLES, true, entries[:], scratch[:], noise))
    {
        slots: [3]cs.Slot
        values: [3 * SAMPLES]f32
        layers: [3 * SAMPLES]u8
        store: cs.Store
        cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], &pack, ChunkPackGenerate, ChunkPackEvict)
        for i in 0 ..< 30 {
            key: cs.Key = {i, -i, 2 * i}
            v, m := cs.ChunkStoreGet(&store, key, edit = true)
            testing.expect_value(t, v[1], f32(i * 100 - i * 10 + 2 * i) + 1)          // generated
            v[0] = f32(-1000 - i)
            m[0] = u8(100 + i)
        }
        // the same chunk edited and saved again: a second record
        v, _ := cs.ChunkStoreGet(&store, {5, -5, 10}, edit = true)
        v[2] = 777
        cs.ChunkStoreFlush(&store)
        _, _ = cs.ChunkStoreGet(&store, {99, 0, 0}, edit = true)               // pushes more through
        _, _ = cs.ChunkStoreGet(&store, {98, 0, 0}, edit = true)
        _, _ = cs.ChunkStoreGet(&store, {97, 0, 0}, edit = true)
        _, _ = cs.ChunkStoreGet(&store, {96, 0, 0}, edit = true)
        cs.ChunkStoreFlush(&store)
    }
    testing.expect_value(t, pack.failed, 0)
    testing.expect(t, pack.records > pack.count, "the chunk that was written twice has two records")
    count_before: int = pack.count
    ChunkPackClose(&pack)
    // reopened: the index is rebuilt from the file
    reopened: Pack
    entries2: [ENTRIES]PackEntry
    testing.expect(t, ChunkPackOpen(&reopened, PATH, SAMPLES, true, entries2[:], scratch[:], noise))
    testing.expect_value(t, reopened.count, count_before)
    {
        slots: [2]cs.Slot
        values: [2 * SAMPLES]f32
        layers: [2 * SAMPLES]u8
        store: cs.Store
        cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], &reopened, ChunkPackGenerate, ChunkPackEvict)
        v, m := cs.ChunkStoreGet(&store, {7, -7, 14})
        testing.expect_value(t, v[0], f32(-1007))
        testing.expect_value(t, m[0], u8(107))
        testing.expect_value(t, v[1], f32(7 * 100 - 7 * 10 + 14) + 1)                 // the rest of the generated chunk was saved with it
        v, _ = cs.ChunkStoreGet(&store, {5, -5, 10})
        testing.expect_value(t, v[2], f32(777))                                          // the newer record
        v, _ = cs.ChunkStoreGet(&store, {500, 0, 0})
        testing.expect_value(t, v[0], f32(50000))                                        // never saved: generated
    }
    live: int = reopened.count
    size_before, _ := os_size(PATH)
    testing.expect(t, ChunkPackCompact(&reopened))
    size_after, _ := os_size(PATH)
    testing.expect(t, size_after < size_before && reopened.records == live, "compaction drops the replaced record")
    {
        slots: [1]cs.Slot
        values: [SAMPLES]f32
        layers: [SAMPLES]u8
        store: cs.Store
        cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], &reopened, ChunkPackGenerate, ChunkPackEvict)
        v, _ := cs.ChunkStoreGet(&store, {5, -5, 10})
        testing.expect_value(t, v[2], f32(777))
        v, _ = cs.ChunkStoreGet(&store, {29, -29, 58})
        testing.expect_value(t, v[0], f32(-1029))
    }
    ChunkPackClose(&reopened)
    // a cut last record is dropped at the next open, everything before it stays
    file, _ := os.open(PATH, {.Read, .Write})
    full, _ := os.file_size(file)
    _ = os.truncate(file, full - 10)
    os.close(file)
    cut: Pack
    entries3: [ENTRIES]PackEntry
    testing.expect(t, ChunkPackOpen(&cut, PATH, SAMPLES, true, entries3[:], scratch[:], noise))
    testing.expect_value(t, cut.count, live - 1)
    ChunkPackClose(&cut)
    // another chunk size: not opened
    other: Pack
    entries4: [ENTRIES]PackEntry
    small: [PACK_RECORD_HEAD + 4 * 5]u8
    testing.expect(t, !ChunkPackOpen(&other, PATH, 4, true, entries4[:], small[:], noise))
}

@(private = "file")
os_size :: proc(path: string) -> (i64, bool) {
    file, error := os.open(path)
    if error != nil { return 0, false }
    defer os.close(file)
    size, _ := os.file_size(file)
    return size, true
}
