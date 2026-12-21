# chunk_store: to do

- [x] Slots with least recently used eviction, generate and evict hooks, flush, world locate; adapters in `marching_squares` and `isosurface3d`
- [ ] (medium) A hash index for stores with thousands of slots (open addressing in caller memory)
- [x] File backed hooks, a file per chunk, versioned header (`glue_files`)
- [ ] (medium) A pack file (many chunks in one file with an index) for worlds with many thousands of chunks
- [ ] (low priority) Pinning a chunk (a chunk that must not be evicted while it is in use)
