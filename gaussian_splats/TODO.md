# gaussian_splats TODO

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] `.splat` reader, importer cleanups (opacity, giants, crop, fit, flip, level, factor M, normal), order by importance, `tool/inspect`.
- [x] Counting sort on 1/z with caller storage (`sort.odin`), tested against an exact sort.
- [x] EWA projection from the factored covariance (`project.odin`), tested against samples of the 3D Gaussian through the true perspective.
- [ ] (medium) A prefix budget taken from a measured frame time (the splats are already ordered most important first).
- [x] CPU reference draw (`draw.odin`) and a demo of a procedural scene (`demo_common`).
- [ ] (medium) GPU draws for `glue_raylib` and `glue_karl2d` (instanced quads from `Projected` or a vertex stage that repeats `SplatProject`), checked against the reference picture; a demo mode with the capture at full speed.
- [ ] (medium) Chunks, level of detail select and a budget over chunks for scenes of millions of splats (null3D `packages/splats`: chunks.ts, select.ts, decisions D-285 and D-298).
- [ ] (low) Readers for `.ply` (INRIA layout), SPZ and glTF `KHR_gaussian_splatting`.
- [ ] (low) Spherical harmonics (view dependent colour): the stream formats read here carry band 0 only.
