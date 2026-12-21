#+build !js
package chunk_store_files

import "core:os"
import "core:testing"
import cs ".."

@(private = "file")
PATH :: "chunk_store_pack_disk_test.pack"

@(private = "file")
STEP_PATH :: "chunk_store_pack_step_test.pack"

@(private = "file")
STEP_INDEX :: "chunk_store_pack_step_test.index"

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

@(private = "file")
STEP_ENTRIES :: 512

// Compaction in small steps while the world is used: reads and saves between the steps see the newest data, the file shrinks at the end, and everything is there after a reopen.
@(test)
ChunkPackStepCompactionTest :: proc(t: ^testing.T) {
    scratch: [PACK_RECORD_HEAD + SAMPLES * 5]u8
    entries: [STEP_ENTRIES]PackEntry
    for on_disk in ([2]bool{false, true}) {
        cleanStep()
        pack: Pack
        if on_disk {
            testing.expect(t, ChunkPackOpenDisk(&pack, STEP_PATH, STEP_INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
        } else {
            testing.expect(t, ChunkPackOpen(&pack, STEP_PATH, SAMPLES, true, entries[:], scratch[:], generated))
        }
        writeChunks(&pack, 0, 60)
        writeChunks(&pack, 0, 60)                                   // every chunk twice: half of the log is dead
        size_full, _ := fileSize(STEP_PATH)
        testing.expect(t, ChunkPackCompactBegin(&pack))
        testing.expect(t, !ChunkPackCompactBegin(&pack), "one compaction at a time")
        steps: int
        next_write: int = 60
        for {
            done, ok := ChunkPackCompactStep(&pack, 7)
            testing.expect(t, ok)
            if done { break }
            steps += 1
            // between the steps: old chunks (copied or not) read right, saves and rewrites work
            if !allThere(&pack, 60 + (next_write - 60)) {
                testing.expectf(t, false, "a chunk was wrong after step %d (disk %v)", steps, on_disk)
                break
            }
            writeChunks(&pack, next_write, 3)
            next_write += 3
            if steps > 500 { break }
        }
        testing.expect(t, steps > 5, "it took several steps")
        testing.expect(t, allThere(&pack, next_write))
        size_small, _ := fileSize(STEP_PATH)
        testing.expect(t, size_small < size_full + i64(PackRecordBytes(SAMPLES, true)) * i64(next_write - 60), "dead records are gone")
        testing.expect_value(t, pack.failed, 0)
        testing.expect_value(t, pack.count, next_write)
        ChunkPackClose(&pack)
        again: Pack
        if on_disk {
            testing.expect(t, ChunkPackOpenDisk(&again, STEP_PATH, STEP_INDEX, SAMPLES, true, scratch[:], generated, nil, 8))
        } else {
            entries2: [STEP_ENTRIES]PackEntry
            testing.expect(t, ChunkPackOpen(&again, STEP_PATH, SAMPLES, true, entries2[:], scratch[:], generated))
            testing.expect(t, allThere(&again, next_write))
            ChunkPackClose(&again)
            cleanStep()
            continue
        }
        testing.expect_value(t, again.count, next_write)
        testing.expect(t, allThere(&again, next_write))
        ChunkPackClose(&again)
    }
    cleanStep()
}

@(private = "file")
cleanStep :: proc() {
    os.remove(STEP_PATH)
    os.remove(STEP_PATH + ".tmp")
    os.remove(STEP_INDEX)
    os.remove(STEP_INDEX + ".tmp")
}

@(private = "file")
fileSize :: proc(path: string) -> (i64, bool) {
    file, error := os.open(path)
    if error != nil { return 0, false }
    defer os.close(file)
    size, _ := os.file_size(file)
    return size, true
}
