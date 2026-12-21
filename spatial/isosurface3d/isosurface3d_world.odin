package isosurface3d

// The scrolling window on a chunk store (`../chunk_store`): the world lives in chunks (made by the store's `generate` hook, saved by its `evict` hook), the window is the field.
//
//   window: World = {store = &store, chunk = {16, 16, 16}}
//   IsoSurfaceWorldFill(field[:], SIZE, &window, materials[:])                  // the field from the store, at window.origin
//   IsoSurfaceWorldScroll(field[:], SIZE, {8, 0, 0}, &window, materials[:])     // move the window: what leaves is written back to the store, what comes in is read
//
// The store should have slots for every chunk the window overlaps (size / chunk + 1 on each axis, multiplied) or the chunks are made and evicted again and again; it still gives
// the right samples, only slowly. The store's SAMPLES per chunk are chunk.x * chunk.y * chunk.z, indexed x + y * chunk.x + z * chunk.x * chunk.y, and its materials may be nil.
// Samples that left the window are written to the store only where they differ from what the store holds, so unedited chunks stay unedited (and are not saved).

import cs "../chunk_store"

World :: struct {
    store:  ^cs.Store,
    chunk:  Vec3i,          // samples a side of a chunk
    origin: Vec3i,          // the world position of the window's corner (sample 0, 0, 0); the scroll keeps it
    shift:  Vec3i,          // the move in progress (the load callback needs it)
}

@(private)
worldKey :: proc(world: ^World, x, y, z: int, extra: Vec3i) -> (key: cs.Key, index: int) {
    at: Vec3i = world.origin + extra + {x, y, z}
    return cs.ChunkStoreLocate({at.x, at.y, at.z}, {world.chunk.x, world.chunk.y, world.chunk.z})
}

@(private)
worldUnload :: proc(user: rawptr, x, y, z: int, value: f32, material: u8) {
    world: ^World = cast(^World)user
    key, index := worldKey(world, x, y, z, {})
    values, layers := cs.ChunkStoreGet(world.store, key)
    if values[index] == value && (layers == nil || layers[index] == material) { return }
    values, layers = cs.ChunkStoreGet(world.store, key, edit = true)
    values[index] = value
    if layers != nil { layers[index] = material }
}

@(private)
worldLoad :: proc(user: rawptr, x, y, z: int) -> (value: f32, material: u8) {
    world: ^World = cast(^World)user
    key, index := worldKey(world, x, y, z, world.shift)
    values, layers := cs.ChunkStoreGet(world.store, key)
    value = values[index]
    if layers != nil { material = layers[index] }
    return
}

// Reads the whole window from the store (the start, or after the origin was set by hand).
IsoSurfaceWorldFill :: proc(field: []f32, size: Vec3i, world: ^World, materials: []u8 = nil) {
    assert(len(field) >= size.x * size.y * size.z)
    world.shift = {}
    for z in 0 ..< size.z {
        for y in 0 ..< size.y {
            for x in 0 ..< size.x {
                index: int = sampleIndex(size, x, y, z)
                value, material := worldLoad(world, x, y, z)
                field[index] = value
                if materials != nil { materials[index] = material }
            }
        }
    }
}

// Moves the window by `shift` samples over the world (`IsoSurfaceScroll` with the store behind it) and advances `world.origin`. Every chunk of the field is dirty afterwards.
IsoSurfaceWorldScroll :: proc(field: []f32, size: Vec3i, shift: Vec3i, world: ^World, materials: []u8 = nil) {
    world.shift = shift
    IsoSurfaceScroll(field, size, shift, world, worldUnload, worldLoad, materials)
    world.origin += shift
    world.shift = {}
}

// Writes every sample of the window that differs from the store back to it (before a save with `ChunkStoreFlush`).
IsoSurfaceWorldStore :: proc(field: []f32, size: Vec3i, world: ^World, materials: []u8 = nil) {
    for z in 0 ..< size.z {
        for y in 0 ..< size.y {
            for x in 0 ..< size.x {
                index: int = sampleIndex(size, x, y, z)
                worldUnload(world, x, y, z, field[index], materials[index] if materials != nil else 0)
            }
        }
    }
}
