# chunk_store: to do

- [x] Slots with least recently used eviction, generate and evict hooks, flush, world locate; adapters in `marching_squares` and `isosurface3d`
- [x] Hash index for stores with thousands of slots (`index` argument of `ChunkStoreInit`)
- [x] File backed hooks, a file per chunk, versioned header (`glue_files`)
- [x] Pack file: many chunks in one append only file with an in memory index (`ChunkPackOpen`), compaction
- [x] Pack index on disk (`ChunkPackOpenDisk`): hash buckets in a second file, grows by doubling, rebuilt from the log when missing, damaged or stale
- [x] Compaction in steps while the world is in use (`ChunkPackCompactBegin` / `ChunkPackCompactStep`)
- [x] Pinning a chunk (a chunk that must not be evicted while it is in use): `ChunkStorePin` / `ChunkStoreUnpin`, counted; a Get with every slot pinned fails (nil slices)
