# isosurface3d: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Surface nets mesher, chunks, dirty marking, brush, point queries, ray, demo `terrain 3d`
- [ ] (high) Sphere / capsule sweep against the field (a character on editable terrain), and a collider path: the triangles of a chunk into `bsp3d`
- [ ] (medium) More edit shapes (box, flatten to a height, smooth), materials per sample (soil, rock) as in `marching_squares`
- [ ] (medium) A scrolling window over a world larger than the field, with load and unload callbacks, as in `marching_squares`
- [ ] (medium) Indexed output (shared vertices) and smooth normals per vertex for rendering
- [ ] (medium) Marching cubes as a second mesher for sharper silhouettes (same chunks and edits)
- [ ] (low priority) Level of detail for far chunks (a field sampled every second sample)
