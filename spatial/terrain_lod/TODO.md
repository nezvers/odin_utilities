# terrain_lod: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Levels from distance, neighbours one apart, aligned merge, edge flags, stitched mesh indices, culling hook, clipmap snap, demo
- [x] Heights in the level (`Params.range`) and a frustum helper (`ViewVisible`)
- [x] The clipmap pieces of Terrain3D (tiles, edge strips, fills, trims) with their layout around a camera, and the morph factor
- [x] The screen error rule (`ParamsScreenError`) and a pyramid of height boxes (`Bounds`) from null3D
- [x] The vertex shift of the morph as a CPU function (`ClipmapMorphed`) and a clipmap mesh builder into caller buffers (`ClipmapMeshes`)
- (low) Chunks of unequal size by a quadtree of the cells, so a ring boundary needs fewer small chunks
