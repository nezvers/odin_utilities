# impostor: to do

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] Octahedral view atlas math, blend, billboard quad, CPU bake into color and surface atlases, hand over distances and fades, demo
- [x] CPU cost of selection, plants and grouping measured (`tool/bench`, numbers in the README)
- [x] GPU side measured with the forest demo's three modes (numbers in the README)
- (low) Measure again with a real tree model from the foliage assets and at the full window size
- [x] Glue that draws the cards instanced on raylib and Karl2D (one view per card, unlit, cut out), forest demo
- [x] The raylib card shader: three views blended, IGN coverage pick, lit by the surface atlas normals
- [x] The hand over fade (dither) in the card shader (raylib, `CardsBucket`'s `hand_over`)
- [x] A shader hook in the Karl2D fork (card mode of the 3D layer shaders): cards blend, light and fade
- [x] Select the cards with `foliage.Select` (frustum and range) and keep a mesh for the near ones, so the demo shows the hand over (`Trees` in both glues, `MeshInstance`)
- [x] Bake from glTF meshes with their textures and alpha cut out leaves, smooth normals (`BakeTextured`, `glue_gltf`, `tool/bake`)
- (medium) Textured near meshes in both glues (the mesh pass draws one flat color per triangle, so a near tree shows less than its card)
- (low) Normal maps, emissive and vertex colors in the textured bake
- (medium) The top view's uv turn by the eye heading (null3D `topTurn`), so a camera high above reads the view straight up upright for any turn
- (medium) A merged middle band: group far plants by cell and merge their meshes into one draw per cell (null3D `merge.ts`, mirrored copies flip the winding)
- (low) Ambient occlusion in the bake with a BVH of the triangles, and a per plant mean roughness
- (low) A bake cache on disk (version plus content hash) so a level does not bake at start
