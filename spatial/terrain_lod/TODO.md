# terrain_lod: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Levels from distance, neighbours one apart, aligned merge, edge flags, stitched mesh indices, culling hook, clipmap snap, demo
- (medium) Heights in the level (a chunk over a high ridge is closer than its box says) and a frustum helper that uses `heightmap` region bounds
- (medium) The clipmap seams of Terrain3D (trim and fill strips between two rings) so a ring terrain can be drawn from this library
- (low) Chunks of unequal size by a quadtree of the cells, so a ring boundary needs fewer small chunks
