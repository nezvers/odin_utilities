#+build !js
package chunk_store_files

import "core:os"
import "core:testing"
import cs ".."

@(private = "file")
PATH :: "chunk_store_pack_disk_test.pack"

@(private = "file")
INDEX :: "chunk_store_pack_disk_test.index"

@(private = "file")
SAMPLES :: 5

@(private = "file")
generated :: proc(user: rawptr, key: cs.Key, values: []f32, materials: []u8) {
    for &v, i in values { v = f32(key.x - key.y + key.z) + f32(i) * 0.5 }
    for &m in materials { m = 3 }
}

@(private = "file")
clean :: proc() {
    os.remove(PATH)
    os.remove(PATH + ".tmp")
    os.remove(INDEX)
    os.remove(INDEX + ".tmp")
}

// Writes `count` chunks (value 1000 + i in the first sample) through a store of 4 slots.
@(private = "file")
writeChunks :: proc(pack: ^Pack, first, count: int) {
    slots: [4]cs.Slot
    values: [4 * SAMPLES]f32
    layers: [4 * SAMPLES]u8
    store: cs.Store
    cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], pack, ChunkPackGenerate, ChunkPackEvict)
    for i in first ..< first + count {
        v, _ := cs.ChunkStoreGet(&store, {i, i % 7, -i}, edit = true)
        v[0] = f32(1000 + i)
    }
    cs.ChunkStoreFlush(&store)
}

@(private = "file")
readChunk :: proc(pack: ^Pack, i: int) -> f32 {
    slots: [1]cs.Slot
    values: [SAMPLES]f32
    layers: [SAMPLES]u8
    store: cs.Store
    cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], layers[:], pack, ChunkPackGenerate, ChunkPackEvict)
    v, _ := cs.ChunkStoreGet(&store, {i, i % 7, -i})
    return v[0]
}

@(private = "file")
allThere :: proc(pack: ^Pack, count: int) -> bool {
    for i in 0 ..< count {
        if readChunk(pack, i) != f32(1000 + i) { return false }
    }
    return true
}

// The index on disk: memory does not grow (no entries array), the file doubles while the world grows, a reopened pack finds everything, compaction keeps it, and a missing,
// damaged or stale index is rebuilt from the log.
@(test)
ChunkPackDiskIndexTest :: proc(t: ^testing.T) {
    clean()
    defer clean()
    scratch: [PACK_RECORD_HEAD + SAMPLES * 5]u8
    pack: Pack
    testing.expect(t, ChunkPackOpenDisk(&pack, PATH, INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
    writeChunks(&pack, 0, 100)                                      // 8 buckets grow to 256
    testing.expect_value(t, pack.failed, 0)
    testing.expect_value(t, pack.count, 100)
    testing.expect(t, pack.capacity >= 256)
    testing.expect(t, allThere(&pack, 100))
    testing.expect_value(t, readChunk(&pack, 500), f32(500 - 500 % 7 - 500) + 0)   // never saved: generated
    writeChunks(&pack, 50, 10)                                      // the same chunks again: newest wins, no new entries
    testing.expect_value(t, pack.count, 100)
    testing.expect(t, allThere(&pack, 100))
    ChunkPackClose(&pack)

    reopened: Pack
    testing.expect(t, ChunkPackOpenDisk(&reopened, PATH, INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
    testing.expect_value(t, reopened.count, 100)
    testing.expect(t, allThere(&reopened, 100))
    live: int = reopened.count
    testing.expect(t, ChunkPackCompact(&reopened))
    testing.expect_value(t, reopened.records, live)
    testing.expect(t, allThere(&reopened, 100))
    writeChunks(&reopened, 100, 5)                                  // and it still takes writes after compaction
    testing.expect(t, allThere(&reopened, 105))
    ChunkPackClose(&reopened)

    // a stale header: the log has records the index header does not know (a crash before the header was written)
    head: [INDEX_HEADER_BYTES]u8
    {
        file, _ := os.open(INDEX, {.Read, .Write})
        _, _ = os.read_at(file, head[:], 0)
        os.close(file)
    }
    stale: Pack
    testing.expect(t, ChunkPackOpenDisk(&stale, PATH, INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
    writeChunks(&stale, 200, 30)
    ChunkPackClose(&stale)
    {
        file, _ := os.open(INDEX, {.Read, .Write})
        _, _ = os.write_at(file, head[:], 0)                           // the header from before those writes
        os.close(file)
    }
    behind: Pack
    testing.expect(t, ChunkPackOpenDisk(&behind, PATH, INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
    testing.expect_value(t, behind.count, 135)
    testing.expect(t, allThere(&behind, 105))
    testing.expect_value(t, readChunk(&behind, 229), f32(1229))
    ChunkPackClose(&behind)

    // no index file: rebuilt from the log
    os.remove(INDEX)
    rebuilt: Pack
    testing.expect(t, ChunkPackOpenDisk(&rebuilt, PATH, INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
    testing.expect_value(t, rebuilt.count, 135)
    testing.expect_value(t, readChunk(&rebuilt, 229), f32(1229))
    ChunkPackClose(&rebuilt)

    // a damaged index (cut short): rebuilt too
    {
        file, _ := os.open(INDEX, {.Read, .Write})
        _ = os.truncate(file, 100)
        os.close(file)
    }
    damaged: Pack
    testing.expect(t, ChunkPackOpenDisk(&damaged, PATH, INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
    testing.expect_value(t, damaged.count, 135)
    testing.expect(t, allThere(&damaged, 105))
    ChunkPackClose(&damaged)

    // a log that lost its tail: the index is longer than the log and is rebuilt, not trusted
    {
        file, _ := os.open(PATH, {.Read, .Write})
        size, _ := os.file_size(file)
        _ = os.truncate(file, size - i64(PackRecordBytes(SAMPLES, true)) * 10)
        os.close(file)
    }
    short: Pack
    testing.expect(t, ChunkPackOpenDisk(&short, PATH, INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
    testing.expect_value(t, short.count, 125)
    ChunkPackClose(&short)
}
