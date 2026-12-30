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
near, _ := cs.ChunkStorePin(&store, {px, py, pz})                    // a Get that keeps the chunk (and its slice) until Unpin
cs.ChunkStoreUnpin(&store, {px, py, pz})
key, index := cs.ChunkStoreLocate({wx, wy, wz}, {8, 8, 8})           // the chunk and the sample of a world position (negative ones too)
```

## Many chunks
With thousands of slots give the store a hash index in your memory as the last argument of `ChunkStoreInit` (open addressing with linear probing, removal by shifting back; `ChunkStoreIndexSize(slots)` is its length): the same chunks come back and the same ones are evicted in the same order as with the scan (a test compares them), only the lookup is constant time.

```odin
index: [ChunkStoreIndexSize(N)]i32
cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], user, generate, evict, index[:])
```

## Files
`glue_files` (package `chunk_store_files`, not for the web) is a ready pair of hooks: `ChunkFilesGenerate` reads a chunk's file (`chunk_<x>_<y>_<z>.chk`, 16 byte header, then the values and materials) or asks your generator for a new chunk; `ChunkFilesEvict` writes edited chunks (to a temporary file that replaces the old one). A file of another chunk size or a cut file is not used.

```odin
files: cf.Files
cf.ChunkFilesOpen(&files, "world", my_noise, nil)
cs.ChunkStoreInit(&store, SAMPLES, slots[:], values[:], materials[:], &files, cf.ChunkFilesGenerate, cf.ChunkFilesEvict)
```

## One file for the whole world
`ChunkPackOpen` / `ChunkPackGenerate` / `ChunkPackEvict` (also in `glue_files`) keep all chunks in one append only file with a checksum per record; the index is a hash table in your memory (`PackIndexSize(chunks)` entries) built by reading the file once when it is opened. A chunk that is saved again is appended again and the newest record wins; a cut or damaged record ends the log (everything before it stays); `ChunkPackCompact` rewrites the live records when the file has grown. For worlds with many thousands of chunks, where a file per chunk would be too many files.

A terrain window on a pack across two sessions (dig, scroll far enough that chunks are evicted and written, close, open again: the dig is there) is the test `ChunkPackWorldSessionsTest`; it is the shortest example of `IsoSurfaceWorldFill`, `IsoSurfaceWorldScroll`, `IsoSurfaceWorldStore`, `ChunkStoreFlush` and the pack together.

`ChunkPackOpenDisk(&pack, path, index_path, SAMPLES, true, scratch[:], generator, user)` keeps the index in a second file instead of memory (32 byte buckets, doubling when half full), so memory use does not grow with the world: no `entries` array, a lookup is one to a few small reads. The index is only a cache of the log: a missing, damaged or longer-than-the-log index is rebuilt from the log, one that is behind it (a crash) reads the records it has not seen. `ChunkPackSync` writes its header; close does too.

Compaction without a stall: `ChunkPackCompactBegin`, then `ChunkPackCompactStep(&pack, budget)` every frame (budget = index slots looked at) until it says done. Reads and saves keep working between the steps. `ChunkPackCompact` does all of it at once. A failed step drops the compaction and the old log stays (saves made during it are counted in `failed`).

## Known limits
- Without the index a slot is found by a scan (the last one used is remembered): a few hundred slots are fine, thousands want the index.
- A chunk slice is valid until the next `ChunkStoreGet` that may evict: use it, then ask for the next. A pinned chunk (`ChunkStorePin`, counted: two pins need two `ChunkStoreUnpin`) is never evicted, so its slice stays valid (a chunk being meshed over several frames, the chunk under the player). When every slot is pinned, a Get of a chunk that is not in a slot answers nil slices and evicts nothing: give the store more slots than you ever pin.
- The store keeps no files itself: `generate` and `evict` are where reading and writing happen (`glue_files` is one pair, a file per chunk). A 2D world uses z = 0 for the chunk coordinate.

## Tests
`odin test . -strict-style -vet`: generation, reuse, least recently used eviction, pinning (scan and hash index), edited chunks handed over and read back, flush, locating samples at negative coordinates. The windows of the two terrain pieces have their own tests against a world function, with few and many slots.
