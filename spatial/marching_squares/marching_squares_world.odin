package marching_squares

// The scrolling window on a chunk store (`../chunk_store`): the world lives in chunks (made by the store's `generate` hook, saved by its `evict` hook), the window is the field.
//
//   window: World = {store = &store, chunk = {16, 16}}
//   MarchingSquaresWorldFill(field[:], SIZE, &window)                     // the field from the store, at window.origin
//   MarchingSquaresWorldScroll(field[:], SIZE, {8, 0}, &window)           // move the window: what leaves is written back to the store, what comes in is read
//
// The store's chunks hold chunk.x * chunk.y samples (index x + y * chunk.x), chunk coordinates are {cx, cy, 0}. Give the store a slot for every chunk the window overlaps
// (size / chunk + 1 on each axis, multiplied) or chunks are made and evicted again and again; the samples stay right, only slower. A sample that left the window is written to the
// store only where it differs, so unedited chunks stay unedited (and are not saved). No materials here (the 2D scroll has none).

import cs "../chunk_store"

World :: struct {
    store:  ^cs.Store,
    chunk:  Vec2i,
    origin: Vec2i,          // the world position of the window's corner
    shift:  Vec2i,          // the move in progress
}

@(private)
worldKey :: proc(world: ^World, x, y: int, extra: Vec2i) -> (key: cs.Key, index: int) {
    at: Vec2i = world.origin + extra + {x, y}
    return cs.ChunkStoreLocate({at.x, at.y, 0}, {world.chunk.x, world.chunk.y, 1})
}

@(private)
worldUnload :: proc(user: rawptr, x, y: int, value: f32) {
    world: ^World = cast(^World)user
    key, index := worldKey(world, x, y, {})
    values, _ := cs.ChunkStoreGet(world.store, key)
    if values[index] == value { return }
    values, _ = cs.ChunkStoreGet(world.store, key, edit = true)
    values[index] = value
}

@(private)
worldLoad :: proc(user: rawptr, x, y: int) -> f32 {
    world: ^World = cast(^World)user
    key, index := worldKey(world, x, y, world.shift)
    values, _ := cs.ChunkStoreGet(world.store, key)
    return values[index]
}

// Reads the whole window from the store.
MarchingSquaresWorldFill :: proc(field: []f32, size: Vec2i, world: ^World) {
    assert(len(field) >= size.x * size.y)
    world.shift = {}
    for y in 0 ..< size.y {
        for x in 0 ..< size.x {
            field[x + y * size.x] = worldLoad(world, x, y)
        }
    }
}

// Moves the window by `shift` samples over the world and advances `world.origin`. Every chunk of the field is dirty afterwards.
MarchingSquaresWorldScroll :: proc(field: []f32, size: Vec2i, shift: Vec2i, world: ^World) {
    world.shift = shift
    MarchingSquaresScroll(field, size, shift, world, worldUnload, worldLoad)
    world.origin += shift
    world.shift = {}
}

// Writes every sample of the window that differs from the store back to it (before a save with `ChunkStoreFlush`).
MarchingSquaresWorldStore :: proc(field: []f32, size: Vec2i, world: ^World) {
    for y in 0 ..< size.y {
        for x in 0 ..< size.x {
            worldUnload(world, x, y, field[x + y * size.x])
        }
    }
}
