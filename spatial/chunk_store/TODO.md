# chunk_store: to do

- [x] Slots with least recently used eviction, generate and evict hooks, flush, world locate; adapters in `marching_squares` and `isosurface3d`
- [ ] (medium) A hash index for stores with thousands of slots (open addressing in caller memory)
- [ ] (medium) A file backed `evict`/`generate` pair (one file per chunk or one pack file) as a glue package, with the format versioned
- [ ] (low priority) Pinning a chunk (a chunk that must not be evicted while it is in use)
