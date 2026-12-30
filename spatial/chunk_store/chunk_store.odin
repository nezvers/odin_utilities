package chunk_store

// A cache of the chunks of a big world, for the scrolling windows of `marching_squares` and `isosurface3d` (or anything that keeps a world in fixed size pieces). The caller
// owns all memory: a slice of slots and the arrays that hold the values of those slots. A chunk that is not in a slot is made by your `generate` hook (from noise, a file, a
// network), and when the slots are full the least recently used chunk is given to your `evict` hook (to save it if it was edited) and its slot is reused. Nothing is allocated.
//
//   slots: [N]Slot, values: [N * SAMPLES]f32, materials: [N * SAMPLES]u8      // materials may be left out (nil)
//   ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], user, generate, evict)
//   data, layers := ChunkStoreGet(&store, {cx, cy, cz}, edit = true)           // slices of SAMPLES; edit = true marks the chunk to be saved on eviction
//
// A 2D world uses z = 0 for the chunk coordinate. `ChunkStoreFlush` gives every edited chunk to `evict` (at the end of a session).
//
// Finding a chunk: by a scan of the slots (the last chunk used is remembered, and a window reads whole chunks one after the other), fine for a few hundred slots. For thousands give
// the store a hash index in your memory: `index: [ChunkStoreIndexSize(N)]i32` as the last argument of ChunkStoreInit (open addressing with linear probing, entries removed by
// shifting back, so there are no tombstones to clean up). A chunk slice is valid until the next Get that may evict, so use it before asking for another chunk.
//
// Pinning: `ChunkStorePin` is a Get that also keeps the chunk in its slot until as many `ChunkStoreUnpin` calls (a count, so two users may pin one chunk): its slices stay
// valid while other chunks come and go (a chunk being meshed on another frame, a player's chunk). Eviction takes the least recently used unpinned chunk; when every slot is
// pinned a Get of a chunk that is not in a slot fails (nil slices, nothing evicted) instead of growing.

Key :: [3]int

Slot :: struct {
    key:    Key,
    used:   bool,
    edited: bool,
    stamp:  u64,        // the use counter at the last Get: the smallest is the oldest
    pins:   u32,        // ChunkStorePin calls not yet undone: never evicted while above 0
}

// Fills a new chunk: `values` (and `materials`, which is nil when the store has none) have the chunk's SAMPLES entries.
GenerateProc :: proc(user: rawptr, key: Key, values: []f32, materials: []u8)

// Receives a chunk that leaves its slot (`edited`: it changed since it was made, so it is the one to save). The slices are only valid during the call.
EvictProc :: proc(user: rawptr, key: Key, values: []f32, materials: []u8, edited: bool)

Store :: struct {
    samples:   int,
    slots:     []Slot,
    values:    []f32,
    materials: []u8,
    user:      rawptr,
    generate:  GenerateProc,
    evict:     EvictProc,
    clock:     u64,
    last:      int,         // the slot of the last Get
    index:     []i32,       // the hash index (slot + 1, 0 empty), or nil for the scan
    generated: int,         // counters for tests and tuning
    evicted:   int,
}

// The size of the hash index for a store of `slot_count` slots: a power of two of at least twice the slots (the table is never more than half full).
ChunkStoreIndexSize :: proc(slot_count: int) -> int {
    size: int = 8
    for size < slot_count * 2 { size *= 2 }
    return size
}

ChunkStoreInit :: proc(
    store: ^Store, samples: int, slots: []Slot, values: []f32, materials: []u8, user: rawptr, generate: GenerateProc, evict: EvictProc, index: []i32 = nil,
) {
    assert(samples > 0 && len(slots) > 0)
    assert(len(values) >= samples * len(slots), "values must hold samples for every slot")
    assert(materials == nil || len(materials) >= samples * len(slots))
    assert(index == nil || (len(index) >= len(slots) * 2 && len(index) & (len(index) - 1) == 0), "the index must be a power of two, twice the slots at least: ChunkStoreIndexSize")
    store^ = {samples = samples, slots = slots, values = values, materials = materials, user = user, generate = generate, evict = evict, index = index}
    for &slot in slots { slot = {} }
    for &entry in index { entry = 0 }
}

@(private)
slotData :: proc(store: ^Store, slot: int) -> (values: []f32, materials: []u8) {
    values = store.values[slot * store.samples:][:store.samples]
    if store.materials != nil { materials = store.materials[slot * store.samples:][:store.samples] }
    return
}

// The chunk of `key`: found in its slot, else a slot is freed (an empty one, or the least recently used unpinned one, given to `evict`) and `generate` fills it. `edit` marks
// the chunk as changed. A store without a generate hook gives zeroed chunks. Nil slices when the chunk is not in a slot and every slot is pinned.
ChunkStoreGet :: proc(store: ^Store, key: Key, edit: bool = false) -> (values: []f32, materials: []u8) {
    slot: int = getSlot(store, key, edit)
    if slot < 0 { return nil, nil }
    return slotData(store, slot)
}

// A Get that also pins the chunk: it stays in its slot, and its slices stay valid, until `ChunkStoreUnpin`. Nil slices (nothing pinned) when every slot is pinned already.
ChunkStorePin :: proc(store: ^Store, key: Key, edit: bool = false) -> (values: []f32, materials: []u8) {
    slot: int = getSlot(store, key, edit)
    if slot < 0 { return nil, nil }
    store.slots[slot].pins += 1
    return slotData(store, slot)
}

// Undoes one `ChunkStorePin` of the chunk; at zero pins it can be evicted again (as the least recently used, by its last Get). False when the chunk was not pinned.
ChunkStoreUnpin :: proc(store: ^Store, key: Key) -> bool {
    slot: int = findSlot(store, key)
    if slot < 0 || store.slots[slot].pins == 0 { return false }
    store.slots[slot].pins -= 1
    return true
}

// How many pins the chunk holds (0 when it is not in a slot)
ChunkStorePins :: proc(store: ^Store, key: Key) -> int {
    slot: int = findSlot(store, key)
    return 0 if slot < 0 else int(store.slots[slot].pins)
}

@(private)
getSlot :: proc(store: ^Store, key: Key, edit: bool) -> int {
    store.clock += 1
    slot: int = findSlot(store, key)
    if slot < 0 {
        slot = freeSlot(store)
        if slot < 0 { return -1 }
        values, materials := slotData(store, slot)
        for &v in values { v = 0 }
        for &m in materials { m = 0 }
        if store.generate != nil { store.generate(store.user, key, values, materials) }
        store.slots[slot] = {key = key, used = true, edited = false, stamp = store.clock}
        indexInsert(store, key, slot)
        store.generated += 1
    }
    store.slots[slot].stamp = store.clock
    if edit { store.slots[slot].edited = true }
    store.last = slot
    return slot
}

// An empty slot, else the least recently used unpinned one after `evict`; -1 when every slot is pinned
@(private)
freeSlot :: proc(store: ^Store) -> int {
    oldest: int = -1
    for s, i in store.slots {
        if !s.used { return i }
        if s.pins == 0 && (oldest < 0 || s.stamp < store.slots[oldest].stamp) { oldest = i }
    }
    if oldest < 0 { return -1 }
    victim: Slot = store.slots[oldest]
    if store.evict != nil {
        values, materials := slotData(store, oldest)
        store.evict(store.user, victim.key, values, materials, victim.edited)
    }
    indexRemove(store, victim.key)
    store.slots[oldest].used = false
    store.evicted += 1
    return oldest
}

// Is the chunk in a slot right now (no hook is called, nothing changes)?
ChunkStoreHas :: proc(store: ^Store, key: Key) -> bool {
    return findSlot(store, key) >= 0
}

// Gives every edited chunk to `evict` and marks it unedited (the chunks stay in their slots): the end of a session, or a save point.
ChunkStoreFlush :: proc(store: ^Store) {
    if store.evict == nil { return }
    for &s, i in store.slots {
        if !s.used || !s.edited { continue }
        values, materials := slotData(store, i)
        store.evict(store.user, s.key, values, materials, true)
        s.edited = false
    }
}

// The chunk and the sample inside of it that hold the world sample (x, y, z), for chunks of `chunk` samples a side (floor division: negative coordinates work).
ChunkStoreLocate :: proc(world: Key, chunk: Key) -> (key: Key, index: int) {
    local: Key
    for axis in 0 ..< 3 {
        key[axis] = floor_div(world[axis], chunk[axis])
        local[axis] = world[axis] - key[axis] * chunk[axis]
    }
    return key, local.x + local.y * chunk.x + local.z * chunk.x * chunk.y
}

@(private)
floor_div :: proc(a, b: int) -> int {
    q: int = a / b
    if a % b != 0 && (a < 0) != (b < 0) { q -= 1 }
    return q
}

// ---------------------------------------------------------------------------------------------------------------------- the index

@(private)
hashKey :: proc(key: Key) -> u64 {
    h: u64 = 1469598103934665603
    for axis in 0 ..< 3 {
        h = (h ~ u64(key[axis])) * 1099511628211
        h ~= h >> 29
    }
    return h
}

// The slot that holds a chunk, or -1: the remembered last slot first, then the hash index (or the scan when there is none).
@(private)
findSlot :: proc(store: ^Store, key: Key) -> int {
    if store.slots[store.last].used && store.slots[store.last].key == key { return store.last }
    if store.index == nil {
        for s, i in store.slots {
            if s.used && s.key == key { return i }
        }
        return -1
    }
    mask: int = len(store.index) - 1
    position: int = int(hashKey(key)) & mask
    for store.index[position] != 0 {
        slot: int = int(store.index[position]) - 1
        if store.slots[slot].key == key { return slot }
        position = (position + 1) & mask
    }
    return -1
}

@(private)
indexInsert :: proc(store: ^Store, key: Key, slot: int) {
    if store.index == nil { return }
    mask: int = len(store.index) - 1
    position: int = int(hashKey(key)) & mask
    for store.index[position] != 0 { position = (position + 1) & mask }
    store.index[position] = i32(slot + 1)
}

// Removes a key by shifting later entries of the run back (linear probing without tombstones).
@(private)
indexRemove :: proc(store: ^Store, key: Key) {
    if store.index == nil { return }
    mask: int = len(store.index) - 1
    position: int = int(hashKey(key)) & mask
    for store.index[position] != 0 {
        if store.slots[int(store.index[position]) - 1].key == key { break }
        position = (position + 1) & mask
    }
    if store.index[position] == 0 { return }
    hole: int = position
    next: int = (position + 1) & mask
    for store.index[next] != 0 {
        home: int = int(hashKey(store.slots[int(store.index[next]) - 1].key)) & mask
        // the entry may move into the hole when its home is not between the hole (exclusive) and its place (inclusive)
        in_between: bool = (hole <= next) ? (hole < home && home <= next) : (hole < home || home <= next)
        if !in_between {
            store.index[hole] = store.index[next]
            hole = next
        }
        next = (next + 1) & mask
    }
    store.index[hole] = 0
}
