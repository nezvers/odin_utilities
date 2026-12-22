# foliage: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Stateless cell scatter with levels, slope / height / hole rules, density mask and brush, budgeted frustum selection, direct mapped cache, packed transforms, demo and bench
- (medium) A glue package that draws a `Select` result with the instanced draw of Karl2D and raylib (`glue_karl2d/`, `glue_raylib/`) once a 3D instancing call exists in both
- (medium) Minimum distance between plants of one layer (blue noise per cell) for trees
- (low) Collision shapes only for the cells near the player (a window of cells like Terrain3D's dynamic collision)
