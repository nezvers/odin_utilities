# Chunk store

## Build and run

Run from this folder (`cd spatial/chunk_store`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin test glue_files -strict-style -vet   # the file glue
```

A fixed size cache of the chunks of a big world, with the memory yours: a slice of slots and the arrays of their values (and materials). A chunk that is not in a slot is made by your `generate` hook, and when the slots are full the least recently used one goes to your `evict` hook (told whether it was edited, so it is the one to save). It sits behind the scrolling windows of [marching_squares](../marching_squares/README.md) (`MarchingSquaresWorldScroll`) and [isosurface3d](../isosurface3d/README.md) (`IsoSurfaceWorldScroll`), and works for anything that keeps a world in pieces.

```odin
slots: [N]cs.Slot
values: [N * SAMPLES]f32
materials: [N * SAMPLES]u8                       // or nil

store: cs.Store
cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], user, generate, evict)
data, layers := cs.ChunkStoreGet(&store, {cx, cy, cz}, edit = true)   // edit marks the chunk to be saved when it leaves
cs.ChunkStoreFlush(&store)                                           // save point: every edited chunk goes to evict
key, index := cs.ChunkStoreLocate({wx, wy, wz}, {8, 8, 8})           // the chunk and the sample of a world position (negative ones too)
```

## Files
`glue_files` (package `chunk_store_files`, not for the web) is a ready pair of hooks: `ChunkFilesGenerate` reads a chunk's file (`chunk_<x>_<y>_<z>.chk`, 16 byte header, then the values and materials) or asks your generator for a new chunk; `ChunkFilesEvict` writes edited chunks (to a temporary file that replaces the old one). A file of another chunk size or a cut file is not used.

```odin
files: cf.Files
cf.ChunkFilesOpen(&files, "world", my_noise, nil)
cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], &files, cf.ChunkFilesGenerate, cf.ChunkFilesEvict)
```

## Known limits
- A slot is found by a scan (the last one used is remembered): a few hundred slots are fine, thousands are not.
- A chunk slice is valid until the next `ChunkStoreGet` that may evict: use it, then ask for the next.
- The store keeps no files itself: `generate` and `evict` are where reading and writing happen (`glue_files` is one pair, a file per chunk). A 2D world uses z = 0 for the chunk coordinate.

## Tests
`odin test . -strict-style -vet`: generation, reuse, least recently used eviction, edited chunks handed over and read back, flush, locating samples at negative coordinates. The windows of the two terrain pieces have their own tests against a world function, with few and many slots.
