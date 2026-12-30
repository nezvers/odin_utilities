#+build !js
package chunk_store

import "core:math/rand"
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

// A pinned chunk is never evicted and keeps its slice; with every slot pinned a Get fails without evicting; the scan and the hash index alike
@(test)
ChunkStorePinTest :: proc(t: ^testing.T) {
    SAMPLES :: 4
    for hashed in ([2]bool{false, true}) {
        slots: [3]Slot
        values: [3 * SAMPLES]f32
        materials: [3 * SAMPLES]u8
        index: [8]i32
        disk: Disk
        disk.saved = make(map[Key][4]f32)
        defer delete(disk.saved)
        store: Store
        ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], &disk, generate, evict, index[:] if hashed else nil)
        pinned, _ := ChunkStorePin(&store, {1, 0, 0}, edit = true)
        pinned[0] = 42
        testing.expect_value(t, ChunkStorePins(&store, {1, 0, 0}), 1)
        // many other chunks pass through the two free slots: the pinned one, the oldest by its stamp, stays
        for i in 0 ..< 10 { _, _ = ChunkStoreGet(&store, {0, i, 0}) }
        testing.expect(t, ChunkStoreHas(&store, {1, 0, 0}))
        testing.expect_value(t, pinned[0], f32(42))
        testing.expect_value(t, store.evicted, 8)
        // a second pin of the same chunk counts, and two more pinned chunks fill the store
        _, _ = ChunkStorePin(&store, {1, 0, 0})
        testing.expect_value(t, ChunkStorePins(&store, {1, 0, 0}), 2)
        _, _ = ChunkStorePin(&store, {2, 0, 0})
        _, _ = ChunkStorePin(&store, {3, 0, 0})
        evicted: int = store.evicted
        full, full_layers := ChunkStoreGet(&store, {9, 9, 9})
        testing.expect(t, full == nil && full_layers == nil)
        testing.expect_value(t, store.evicted, evicted)
        again, _ := ChunkStorePin(&store, {9, 9, 9})
        testing.expect(t, again == nil && ChunkStorePins(&store, {9, 9, 9}) == 0)
        // a chunk in a slot is still found while all are pinned
        found, _ := ChunkStoreGet(&store, {2, 0, 0})
        testing.expect(t, found != nil)
        // unpinned once of twice: still pinned; then free, and as the least recently used it goes first
        testing.expect(t, ChunkStoreUnpin(&store, {1, 0, 0}))
        free, _ := ChunkStoreGet(&store, {9, 9, 9})
        testing.expect(t, free == nil)
        testing.expect(t, ChunkStoreUnpin(&store, {1, 0, 0}))
        testing.expect(t, !ChunkStoreUnpin(&store, {1, 0, 0}))
        testing.expect(t, !ChunkStoreUnpin(&store, {5, 5, 5}))
        free, _ = ChunkStoreGet(&store, {9, 9, 9})
        testing.expect(t, free != nil)
        testing.expect(t, !ChunkStoreHas(&store, {1, 0, 0}))
        testing.expect_value(t, disk.saved[{1, 0, 0}][0], f32(42))               // edited while pinned: saved when it finally left
    }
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

@(private = "file")
Tally :: struct {
    generated: int,
    evicted:   int,
    order:     u64,         // a running hash of the order in which chunks left
}

@(private = "file")
tallyGenerate :: proc(user: rawptr, key: Key, values: []f32, materials: []u8) {
    values[0] = f32(key.x * 7 + key.y * 3 + key.z)
}

@(private = "file")
tallyEvict :: proc(user: rawptr, key: Key, values: []f32, materials: []u8, edited: bool) {
    tally := cast(^Tally)user
    tally.evicted += 1
    tally.order = (tally.order ~ u64(key.x * 31 + key.y * 17 + key.z + 1000)) * 1099511628211
}

// A store with the hash index behaves exactly like the scanning one: the same chunks come back, the same ones are evicted in the same order, also with many keys that collide.
@(test)
ChunkStoreIndexTest :: proc(t: ^testing.T) {
    for slot_count in ([3]int{8, 300, 3000}) {
        state: rand.Default_Random_State
        generator: rand.Generator = rand.default_random_generator(&state)
        rand.reset(u64(slot_count), generator)
        context.random_generator = generator
        slots_a: []Slot = make([]Slot, slot_count)
        slots_b: []Slot = make([]Slot, slot_count)
        values_a: []f32 = make([]f32, slot_count)
        values_b: []f32 = make([]f32, slot_count)
        index: []i32 = make([]i32, ChunkStoreIndexSize(slot_count))
        defer { delete(slots_a); delete(slots_b); delete(values_a); delete(values_b); delete(index) }
        tally_a, tally_b: Tally
        scan, hashed: Store
        ChunkStoreInit(&scan, 1, slots_a, values_a, nil, &tally_a, tallyGenerate, tallyEvict)
        ChunkStoreInit(&hashed, 1, slots_b, values_b, nil, &tally_b, tallyGenerate, tallyEvict, index)
        key_range: int = slot_count * 3
        for _ in 0 ..< slot_count * 12 {
            // some keys repeat a lot (the window), most are spread out
            k: int = rand.int_max(key_range) if rand.int_max(4) == 0 else rand.int_max(max(slot_count / 2, 2))
            key: Key = {k % 37 - 10, (k / 37) % 41 - 20, k / (37 * 41)}
            a, _ := ChunkStoreGet(&scan, key)
            b, _ := ChunkStoreGet(&hashed, key)
            if a[0] != b[0] || a[0] != f32(key.x * 7 + key.y * 3 + key.z) {
                testing.expectf(t, false, "%d slots: the chunk %v came back wrong", slot_count, key)
                return
            }
        }
        testing.expect_value(t, hashed.generated, scan.generated)
        testing.expect_value(t, hashed.evicted, scan.evicted)
        testing.expect(t, scan.evicted > 0)
        for k in 0 ..< key_range {
            key: Key = {k % 37 - 10, (k / 37) % 41 - 20, k / (37 * 41)}
            testing.expect_value(t, ChunkStoreHas(&hashed, key), ChunkStoreHas(&scan, key))
        }
    }
}
