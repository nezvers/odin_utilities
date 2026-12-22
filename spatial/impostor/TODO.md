# impostor: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Octahedral view atlas math, blend, billboard quad, CPU bake into color and surface atlases, hand over distances and fades, demo
- (high) A 3D demo in `rendering` that bakes a tree of the foliage assets, scatters it with `spatial/foliage` and draws mesh near and cards far with the hand over, to measure the gain
- (medium) Glue that draws the cards instanced on raylib and Karl2D (one quad per plant, the three views read in the fragment stage, the IGN pick, the dither fade), a port of null3D `cards.wgsl`
- (medium) Bake from glTF meshes with their textures and alpha cut out leaves (needs a texture sampler in the rasterizer), smooth normals
- (medium) The top view's uv turn by the eye heading (null3D `topTurn`), so a camera high above reads the view straight up upright for any turn
- (medium) A merged middle band: group far plants by cell and merge their meshes into one draw per cell (null3D `merge.ts`, mirrored copies flip the winding)
- (low) Ambient occlusion in the bake with a BVH of the triangles, and a per plant mean roughness
- (low) A bake cache on disk (version plus content hash) so a level does not bake at start
