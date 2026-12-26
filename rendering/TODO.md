# rendering TODO

The splat work lives in `gaussian_splats/TODO.md`.

- [x] Sun shadows in the Karl2D 3D layer (2026-12-26, fork commit "RENDER3D: sun shadows"): `R3d_Environment.shadow` (Off, Simple), `r3d_shadow_begin/end` around the caster draws, a depth texture with a compare sampler on D3D11, GL and WebGL2 (one hardware tap), `r3d_sun_shadow` for custom shaders; the fork's RENDER3D.md "Sun shadows" has the details.
- [x] Sun shadows for the raylib renderer (2026-12-26): `glue_raylib` and `glue_karl2d` take `shadows` and `light_direction` (a fixed sun) in `ModelDraw`; one depth map with a hardware compare in both; the demo has a "Sun and shadows" switch, a check and the `renderers_shadows` pictures.
- [ ] (medium) Shadows in the `software` renderer (a depth map from the light with its own rasterizer, one bilinear compare per pixel), so the demo can compare the shadowed pictures too; today they are GPU only and the comparison runs with them off.
- [ ] (medium) Shadows of the raylib glue on the web: raylib draws WebGL 1 there (GLSL 100, no depth compare); a depth packed into RGBA8 as box3d_physics does, with four fetches, would bring them.
- Cascaded mode in the Karl2D layer done (2026-12-26): `R3d_Shadow_Mode.Cascaded` (PSSM, up to four quadrants of one map, a viewport per cascade, `r3d_shadow_cascades/cascade`, a 10 % blend band), see RENDER3D.md "Sun shadows"; box3d_physics CASCADED uses it. The rendering glue keeps `.Simple` (one model).
- [ ] (medium) Shadow quality choice in `ModelDraw` for both glues: today one map fitted to the model's bounding sphere and one 2x2 hardware compare per pixel. Add a softer option with the 16 tap 7x7 kernel that box3d_physics uses (`b3_shadow_pcf`), and a cascaded option (the layer's `.Cascaded` on Karl2D, quadrants and a viewport per cascade on raylib) for a model larger than the view (a level or a terrain), where one sphere-fitted map is too coarse near the camera.
- [ ] (medium) One copy of the GL shadow calls: `glue_raylib/shadow_gl.odin` here and `box3d_physics/glue_raylib/shadow_gl.odin` are the same OpenGL 1.1 entry points; a small shared package that both glues import.

## Rendering as the base (decided 2026-12-26)

Every general 3D feature lives here; `box3d_physics` and the other drawing libraries import it and keep only their own parts (shape kinds, impostor tracing, instance layouts) as hooks or overrides. Today box3d_physics holds the most complete copy (its phases 2 and 3), so it is moved here step by step; each step keeps the box3d captures as stored.

- [ ] (high) Step 1, raylib shadow map: a `ShadowMap` in `glue_raylib` (depth texture, depth only framebuffer, quadrants with a viewport per cascade, size changes) that `ModelDraw` and box3d's casters both use; box3d's `glue_raylib/shadow_gl.odin` goes away.
- [ ] (high) Step 2, framework agnostic lighting piece (`rendering/lighting`, package `render_lighting`): the sun shadow fit of `box3d_physics/scene_shadow.odin` (SIMPLE fit, PSSM splits, texel snap, light rows, normal offset and depth bias per cascade), the same arithmetic as the Karl2D layer's `r3d_shadow_fit_cascades` (a test holds them equal). box3d keeps `GpuShadowTexels` (its atlas row) only.
- [ ] (high) Step 3, shared shader library (`rendering/shaders/lighting.glsl`, an HLSL twin for the layer's D3D11): sRGB to linear, AgX, the PBR terms, the IBL reads, the 16 tap shadow kernel and cascade blend with the `TAP` hook. box3d's `shapes.glsl` keeps the shape impostors and the grid and includes it; `ModelDraw` of both glues uses it (a Soft shadow option and Cascaded for models larger than the view come with it).
- [ ] (high) Step 4, image based light: the Preetham sky, octahedral prefilter, SH and BRDF table of `box3d_physics/scene_ibl.odin` into `rendering/lighting` with the caller's buffer; `ModelDraw` lit by it as an option.
- [ ] (medium) Step 5, instance drawing per framework: the raylib instanced draw of box3d (one dynamic buffer, rows as attributes with divisor 1, unit cube and triangle meshes) as a `glue_raylib` piece that `particles_gpu_3d`, `spatial/impostor` and `gaussian_splats` can use too; Karl2D already has the layer's instance buffer.
- [ ] (medium) Step 6, the remaining copies: render target handling of the glues, `gltf_models` skinned draw lit by the same shader library.

The notes below are decided limits, kept so nobody picks them up as tasks.

## Out of scope (decided 2026-12-22)
- (out of scope) Triangle-pierces-triangle ordering in `projected`: exact depth means splitting triangles at their intersections (pairwise tests or a BSP per frame), which costs what the list exists to avoid; a scene that needs it draws with `software` (per pixel depth).
- (out of scope) Per triangle ordering of blended parts on the GPU renderers: they sort pieces (Karl2D 128 triangles, raylib 21845), so the Glassy torus shows thin streaks where pieces overlap on screen; exact order needs per triangle sorting or depth peeling.
- (out of scope) Triangle colors, normals as colors and edges on the GPU renderers (they stay with `software`), reflections and image based light for the metal look (a Blinn Phong highlight from the camera direction).
- (out of scope) `projected` for the `spatial` demos: the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree, the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit only when a `spatial` demo wants perspective and flat lit shapes.
