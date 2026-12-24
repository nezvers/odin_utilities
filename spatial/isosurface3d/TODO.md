# isosurface3d: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Surface nets mesher, chunks, dirty marking, brush, point queries, ray, demo `terrain 3d`
- [x] Sphere sweep and slide against the field (`IsoSurfaceSphereSweep`, `IsoSurfaceSphereSlide`), ball in the demo; a bsp3d tree per chunk was dropped: terrain chunks are open patches and the sweep needs no tree
- [x] Capsule sweep and slide, and `IsoSurfaceArea` (one mesh of the area for many movers per frame)
- [x] Walking character: `IsoSurfaceCapsuleWalk` (step up, ground snap, slope limit), character in the demo
- [x] Edit shapes (box, level, smooth) and materials per sample, in the mesh and the demo
- [x] Scrolling window (`IsoSurfaceScroll`) with load and unload callbacks and materials; demo over an endless world
- [x] A chunk store for the scrolling window: `chunk_store` + `IsoSurfaceWorldScroll`; the demo uses it
- [x] Indexed output with smooth normals: `IsoSurfaceMesh`
- [x] Second mesher for sharper silhouettes: marching tetrahedra (`IsoSurfaceTetra`), same chunks and edits; vertices on the grid edges
- [x] The tetrahedra mesher as an indexed mesh with smooth normals and materials (`IsoSurfaceTetraMesh`), switch (T) and a capture in the demo
- [x] Marching cubes (`IsoSurfaceCubes`) with a table built from a face rule, not typed in; about a third of the triangles of the tetrahedra
- [x] Level of detail for far chunks (`Lod` map: exact seams for tetrahedra and cubes, stride plus skirts for surface nets)
- [x] Exact seams between levels of detail, and a level of detail for the other two meshers (nets: skirts only, an exact seam needs a different mesher)
- [ ] (medium) Karl2D window captures: only raylib pictures are stored; `captures --karl2d` writes four new ones on every run. Look at them and commit `captures/karl2d/`.
