# isosurface3d: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Surface nets mesher, chunks, dirty marking, brush, point queries, ray, demo `terrain 3d`
- [x] Sphere sweep and slide against the field (`IsoSurfaceSphereSweep`, `IsoSurfaceSphereSlide`), ball in the demo; a bsp3d tree per chunk was dropped: terrain chunks are open patches and the sweep needs no tree
- [x] Capsule sweep and slide, and `IsoSurfaceArea` (one mesh of the area for many movers per frame)
- [x] Walking character: `IsoSurfaceCapsuleWalk` (step up, ground snap, slope limit), character in the demo
- [x] Edit shapes (box, level, smooth) and materials per sample, in the mesh and the demo
- [x] Scrolling window (`IsoSurfaceScroll`) with load and unload callbacks and materials; demo over an endless world
- [ ] (medium) A chunk store for the scrolling window (world chunks saved and loaded as a whole, in a caller buffer) instead of per sample callbacks
- [x] Indexed output with smooth normals: `IsoSurfaceMesh`
- [ ] (medium) Marching cubes as a second mesher for sharper silhouettes (same chunks and edits)
- [ ] (low priority) Level of detail for far chunks (a field sampled every second sample)
