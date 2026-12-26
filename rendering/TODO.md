# rendering TODO

The splat work lives in `gaussian_splats/TODO.md`.

- [x] Sun shadows in the Karl2D 3D layer (2026-12-26, fork commit "RENDER3D: sun shadows"): `R3d_Environment.shadow` (Off, Simple), `r3d_shadow_begin/end` around the caster draws, a depth texture with a compare sampler on D3D11, GL and WebGL2 (one hardware tap), `r3d_sun_shadow` for custom shaders; the fork's RENDER3D.md "Sun shadows" has the details.
- [ ] (high) Sun shadows for the raylib renderer (the rest of the request of 2026-12-26, "simpler shadows that is as fast as possible"): `rendering/glue_raylib` has none. The same design as the layer: one depth texture (GL 3.3 `GL_DEPTH_COMPONENT32F` with `GL_COMPARE_REF_TO_TEXTURE`, through rlgl), the map fitted to the near view and texel snapped, normal offset, off by default.
- [ ] (medium) A cascaded mode in the Karl2D layer (`R3d_Shadow_Mode.Cascaded`): split the view as box3d_physics does (PSSM, quadrants of one map, a viewport per cascade in the backend), for large outdoor views where one map of 30 m is too short.

The notes below are decided limits, kept so nobody picks them up as tasks.

## Out of scope (decided 2026-12-22)
- (out of scope) Triangle-pierces-triangle ordering in `projected`: exact depth means splitting triangles at their intersections (pairwise tests or a BSP per frame), which costs what the list exists to avoid; a scene that needs it draws with `software` (per pixel depth).
- (out of scope) Per triangle ordering of blended parts on the GPU renderers: they sort pieces (Karl2D 128 triangles, raylib 21845), so the Glassy torus shows thin streaks where pieces overlap on screen; exact order needs per triangle sorting or depth peeling.
- (out of scope) Triangle colors, normals as colors and edges on the GPU renderers (they stay with `software`), reflections and image based light for the metal look (a Blinn Phong highlight from the camera direction).
- (out of scope) `projected` for the `spatial` demos: the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree, the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit only when a `spatial` demo wants perspective and flat lit shapes.
