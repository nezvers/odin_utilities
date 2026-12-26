# rendering TODO

The splat work lives in `gaussian_splats/TODO.md`.

- [ ] (high) Sun shadows for the general 3D drawing (asked 2026-12-26: "simpler shadows that is as fast as possible"): the Karl2D 3D layer (fork, `R3d_Environment`) and the raylib renderer have none. Start with the fast mode of box3d_physics (`scene_shadow.odin` SIMPLE: one map fitted to the near view, texel snapped, one 2x2 compare per fragment, normal offset), with off and a cascaded mode as options; in the layer itself a depth texture with a compare sampler where the backend has one (D3D11, GL; WebGL2 too), so one hardware tap replaces the four fetches box3d_physics needs.

The notes below are decided limits, kept so nobody picks them up as tasks.

## Out of scope (decided 2026-12-22)
- (out of scope) Triangle-pierces-triangle ordering in `projected`: exact depth means splitting triangles at their intersections (pairwise tests or a BSP per frame), which costs what the list exists to avoid; a scene that needs it draws with `software` (per pixel depth).
- (out of scope) Per triangle ordering of blended parts on the GPU renderers: they sort pieces (Karl2D 128 triangles, raylib 21845), so the Glassy torus shows thin streaks where pieces overlap on screen; exact order needs per triangle sorting or depth peeling.
- (out of scope) Triangle colors, normals as colors and edges on the GPU renderers (they stay with `software`), reflections and image based light for the metal look (a Blinn Phong highlight from the camera direction).
- (out of scope) `projected` for the `spatial` demos: the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree, the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit only when a `spatial` demo wants perspective and flat lit shapes.
