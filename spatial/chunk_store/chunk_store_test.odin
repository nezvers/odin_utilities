#+build !js
package chunk_store

import "core:testing"

@(private = "file")
Disk :: struct {
    saved:     map[Key][4]f32,
    generated: int,
    evictions: int,
}

@(private = "file")
generate :: proc(user: rawptr, key: Key, values: []f32, materials: []u8) {
    disk := cast(^Disk)user
    if saved, found := disk.saved[key]; found {
        for i in 0 ..< 4 { values[i] = saved[i] }
        materials[0] = 9
        return
    }
    disk.generated += 1
    for &v, i in values { v = f32(key.x * 100 + key.y * 10 + key.z) + f32(i) * 0.25 }
}

@(private = "file")
evict :: proc(user: rawptr, key: Key, values: []f32, materials: []u8, edited: bool) {
    disk := cast(^Disk)user
    disk.evictions += 1
    if edited { disk.saved[key] = {values[0], values[1], values[2], values[3]} }
}

@(test)
ChunkStoreTest :: proc(t: ^testing.T) {
    SAMPLES :: 4
    slots: [3]Slot
    values: [3 * SAMPLES]f32
    materials: [3 * SAMPLES]u8
    disk: Disk
    disk.saved = make(map[Key][4]f32)
    defer delete(disk.saved)
    store: Store
    ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], &disk, generate, evict)
    a, _ := ChunkStoreGet(&store, {1, 2, 3})
    testing.expect_value(t, a[0], f32(123))
    testing.expect_value(t, a[1], f32(123.25))
    _, _ = ChunkStoreGet(&store, {1, 2, 3})
    testing.expect_value(t, store.generated, 1)                                  // the second Get finds it
    edit, _ := ChunkStoreGet(&store, {0, 0, 0}, edit = true)
    edit[0] = 55
    _, _ = ChunkStoreGet(&store, {0, 0, 1})
    testing.expect_value(t, store.evicted, 0)                                    // three slots, three chunks
    _, _ = ChunkStoreGet(&store, {1, 2, 3})                                      // the oldest is now {0,0,0} (edited)
    _, _ = ChunkStoreGet(&store, {5, 5, 5})                                      // evicts the oldest: {0, 0, 0}
    testing.expect_value(t, store.evicted, 1)
    testing.expect(t, !ChunkStoreHas(&store, {0, 0, 0}) && ChunkStoreHas(&store, {5, 5, 5}))
    testing.expect_value(t, disk.saved[{0, 0, 0}][0], f32(55))                   // the edited chunk was handed over
    _, _ = ChunkStoreGet(&store, {0, 0, 1})                                      // not edited: dropped without saving
    _, _ = ChunkStoreGet(&store, {7, 7, 7})
    _, _ = ChunkStoreGet(&store, {8, 8, 8})
    testing.expect(t, !(Key{0, 0, 1} in disk.saved))
    back, layers := ChunkStoreGet(&store, {0, 0, 0})                             // read again: from the saved copy
    testing.expect_value(t, back[0], f32(55))
    testing.expect_value(t, layers[0], u8(9))
    back[1] = -1
    _, _ = ChunkStoreGet(&store, {0, 0, 0}, edit = true)
    ChunkStoreFlush(&store)
    testing.expect_value(t, disk.saved[{0, 0, 0}][1], f32(-1))
    // locating a world sample, also at negative coordinates
    key, index := ChunkStoreLocate({-1, 5, 17}, {8, 8, 8})
    testing.expect_value(t, key, Key{-1, 0, 2})
    testing.expect_value(t, index, 7 + 5 * 8 + 1 * 64)
    key, index = ChunkStoreLocate({-8, -9, 0}, {8, 8, 8})
    testing.expect_value(t, key, Key{-1, -2, 0})
    testing.expect_value(t, index, 0 + 7 * 8)
}
