# marching_squares: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Segments, chains (lines and loops), filled triangles, saddle rule, buffer overflow reporting, demo metaballs
- [x] Terrain editing: brush strokes, dirty chunks, rebuild of chunk rectangles (`...In`), point queries, demo `terrain editing`
- [x] Colliders from the outline: `MarchingSquaresSimplify` (chunk lines keep their border ends, so chunks meet without a seam)
- [x] A `box2d_physics` glue: static chain bodies per chunk, replaced when the chunk is rebuilt (`glue_box2d`)
- [x] Ray cast and circle sweep (`marching_squares_cast.odin`)
- [x] More edit shapes: box, polygon, level, smooth; a field from a tile mask; materials; levels by drawing order; a scrolling window; `glue_box2d`
- [x] `MarchingSquaresSweepBox` and `MarchingSquaresSlideBox` (box character), box character in the terrain demo
- [x] Which chunk a ray ended in: `MarchingSquaresChunkOf(size, chunk_cells, hit.point)` (and `IsoSurfaceChunkOf` in 3D)
- [x] Sub-cell accuracy of the point queries: `MarchingSquaresInside` tests against the fill's polygons (rays and sweeps use it); `Value` and `Normal` stay bilinear
- [x] A world store for `Scroll`: `chunk_store` + `MarchingSquaresWorldScroll` (generate and evict hooks, edited flag so only edited chunks are handed over)
- [x] A file backed generate/evict pair as glue (`chunk_store/glue_files`, also a pack file)
- [x] Join the lines of neighbouring chunks into one chain (`MarchingSquaresJoin`)
- [ ] (medium) Karl2D window captures: only raylib pictures are stored; `captures --karl2d` writes new ones on every run. Look at them and commit `captures/karl2d/`.
