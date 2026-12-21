# marching_squares: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Segments, chains (lines and loops), filled triangles, saddle rule, buffer overflow reporting, demo metaballs
- [x] Terrain editing: brush strokes, dirty chunks, rebuild of chunk rectangles (`...In`), point queries, demo `terrain editing`
- [ ] (high) Colliders from the outline: simplify chains (Douglas-Peucker) and join the chains of neighbouring chunks, so a physics body per chunk has no seam
- [ ] (high) Ray cast and circle sweep against the field (the same walk through the cells as `grid_collision2d`), for bullets and characters without a collider
- [ ] (medium) More edit shapes: set a rectangle or a polygon to solid or empty, flatten towards a height (a building site), smoothing
- [ ] (medium) A field from the tilemap or from `grid_collision2d` (smoothed solid cells) as the usual source of terrain
- [ ] (medium) Several levels in one pass (bands between two levels filled, for contour maps) and a material per sample (layers of soil, rock)
- [ ] (medium) A chunk ring for a big world: the field larger than memory, chunks loaded and saved as the camera moves (as `quadtree` chunks)
