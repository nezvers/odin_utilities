# chunk_store: to do

- [x] Slots with least recently used eviction, generate and evict hooks, flush, world locate; adapters in `marching_squares` and `isosurface3d`
- [x] Hash index for stores with thousands of slots (`index` argument of `ChunkStoreInit`)
- [x] File backed hooks, a file per chunk, versioned header (`glue_files`)
- [x] Pack file: many chunks in one append only file with an in memory index (`ChunkPackOpen`), compaction
- [ ] (medium) Pack index that does not hold every chunk in memory (an on disk index or sorted segments) for worlds beyond what memory holds
- [ ] (low priority) Compaction while the world is in use (now it runs between frames and rewrites the whole file)
- [ ] (low priority) Pinning a chunk (a chunk that must not be evicted while it is in use)
