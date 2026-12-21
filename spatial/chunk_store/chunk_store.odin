package chunk_store

// A cache of the chunks of a big world, for the scrolling windows of `marching_squares` and `isosurface3d` (or anything that keeps a world in fixed size pieces). The caller
// owns all memory: a slice of slots and the arrays that hold the values of those slots. A chunk that is not in a slot is made by your `generate` hook (from noise, a file, a
// network), and when the slots are full the least recently used chunk is given to your `evict` hook (to save it if it was edited) and its slot is reused. Nothing is allocated.
//
//   slots: [N]Slot, values: [N * SAMPLES]f32, materials: [N * SAMPLES]u8      // materials may be left out (nil)
//   ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], user, generate, evict)
//   data, layers := ChunkStoreGet(&store, {cx, cy, cz}, edit = true)           // slices of SAMPLES; edit = true marks the chunk to be saved on eviction
//
// A 2D world uses z = 0 for the chunk coordinate. `ChunkStoreFlush` gives every edited chunk to `evict` (at the end of a session). Limits: a slot is found by a scan
// (a few hundred slots are fine, the last chunk used is remembered, and a window reads whole chunks one after the other); a chunk slice is valid until the next Get that
// may evict, so use it before asking for another chunk.

Key :: [3]int

Slot :: struct {
    key:    Key,
    used:   bool,
    edited: bool,
    stamp:  u64,        // the use counter at the last Get: the smallest is the oldest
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
    generated: int,         // counters for tests and tuning
    evicted:   int,
}

ChunkStoreInit :: proc(store: ^Store, samples: int, slots: []Slot, values: []f32, materials: []u8, user: rawptr, generate: GenerateProc, evict: EvictProc) {
    assert(samples > 0 && len(slots) > 0)
    assert(len(values) >= samples * len(slots), "values must hold samples for every slot")
    assert(materials == nil || len(materials) >= samples * len(slots))
    store^ = {samples = samples, slots = slots, values = values, materials = materials, user = user, generate = generate, evict = evict}
    for &slot in slots { slot = {} }
}

@(private)
slotData :: proc(store: ^Store, slot: int) -> (values: []f32, materials: []u8) {
    values = store.values[slot * store.samples:][:store.samples]
    if store.materials != nil { materials = store.materials[slot * store.samples:][:store.samples] }
    return
}

// The chunk of `key`: found in its slot, else a slot is freed (an empty one, or the least recently used, given to `evict`) and `generate` fills it. `edit` marks the chunk as
// changed. A store without a generate hook gives zeroed chunks.
ChunkStoreGet :: proc(store: ^Store, key: Key, edit: bool = false) -> (values: []f32, materials: []u8) {
    store.clock += 1
    slot: int = -1
    if store.slots[store.last].used && store.slots[store.last].key == key {
        slot = store.last
    } else {
        for s, i in store.slots {
            if s.used && s.key == key {
                slot = i
                break
            }
        }
    }
    if slot < 0 {
        slot = freeSlot(store)
        values, materials = slotData(store, slot)
        for &v in values { v = 0 }
        for &m in materials { m = 0 }
        if store.generate != nil { store.generate(store.user, key, values, materials) }
        store.slots[slot] = {key = key, used = true, edited = false, stamp = store.clock}
        store.generated += 1
    }
    store.slots[slot].stamp = store.clock
    if edit { store.slots[slot].edited = true }
    store.last = slot
    return slotData(store, slot)
}

@(private)
freeSlot :: proc(store: ^Store) -> int {
    oldest: int
    for s, i in store.slots {
        if !s.used { return i }
        if s.stamp < store.slots[oldest].stamp { oldest = i }
    }
    victim: Slot = store.slots[oldest]
    if store.evict != nil {
        values, materials := slotData(store, oldest)
        store.evict(store.user, victim.key, values, materials, victim.edited)
    }
    store.slots[oldest].used = false
    store.evicted += 1
    return oldest
}

// Is the chunk in a slot right now (no hook is called, nothing changes)?
ChunkStoreHas :: proc(store: ^Store, key: Key) -> bool {
    for s in store.slots {
        if s.used && s.key == key { return true }
    }
    return false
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
