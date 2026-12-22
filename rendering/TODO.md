# rendering TODO

## Open
- [ ] (medium) A Gaussian splat library, its own package next to `rendering` (null3D has one: `references/null3d/packages/splats`, its decisions D-285 and D-298): read the `.splat` stream (the format of antimatter15/splat, 32 bytes a splat), SPZ and glTF `KHR_gaussian_splatting`; pack into chunks with detail levels and a budget; cull and sort back to front; the projection of the 3D covariance to a screen ellipse; a CPU reference (`software`) plus `glue_raylib` and `glue_karl2d` draws (one instanced draw of quads, the sort on the CPU or a worker). Example captures live in `assets/gaussian_splats` (git ignored, third party, non commercial: `plush`, `nike`, `bonsai-7k-mini`, `bicycle-7k-mini`; the larger ones are in `references/dcsplat/tools/scenes.json`).
- [ ] (medium) Splat library, first piece: `.splat` reader, importer cleanups (opacity, giants, crop, fit, auto level, factor M) as procs plus a tool, ordered most important first (see `docs/SPLATS_DCSPLAT.md`).
- [ ] (medium) Splat library: counting sort on 1/z with caller storage, tested against an exact sort.
- [ ] (medium) Splat library: EWA projection from the factored covariance, tested against a brute force projection of sample points.
- [ ] (medium) Splat library: a prefix budget taken from a measured frame time.
- [x] Analyse `references/dcsplat`: findings in `docs/SPLATS_DCSPLAT.md` (factored covariance, 0.3 low pass, prefix budget by importance, counting sort on 1/z, import cleanups, what is Dreamcast only).

Decided limits below, kept so nobody picks them up as tasks.

## Out of scope (decided 2026-12-22)
- (out of scope) Triangle-pierces-triangle ordering in `projected`: exact depth means splitting triangles at their intersections (pairwise tests or a BSP per frame), which costs what the list exists to avoid; a scene that needs it draws with `software` (per pixel depth).
- (out of scope) Per triangle ordering of blended parts on the GPU renderers: they sort pieces (Karl2D 128 triangles, raylib 21845), so the Glassy torus shows thin streaks where pieces overlap on screen; exact order needs per triangle sorting or depth peeling.
- (out of scope) Triangle colors, normals as colors and edges on the GPU renderers (they stay with `software`), reflections and image based light for the metal look (a Blinn Phong highlight from the camera direction).
- (out of scope) `projected` for the `spatial` demos: the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree, the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit only when a `spatial` demo wants perspective and flat lit shapes.
