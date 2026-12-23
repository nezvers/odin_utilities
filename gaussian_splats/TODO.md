# gaussian_splats TODO

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] `.splat` reader, importer cleanups (opacity, giants, crop, fit, flip, level, factor M, normal), order by importance, `tool/inspect`.
- [ ] (medium) Counting sort on 1/z (4 096 buckets over the frame's own depth range, 16 bit keys) with caller storage, tested against an exact sort (`rendering/docs/SPLATS_DCSPLAT.md`).
- [ ] (medium) EWA projection from the factored covariance (`A = |row0|^2 + 0.3`, `C = |row1|^2 + 0.3`, `B = row0 . row1`, closed form ellipse axes, 2.0 sigma quad), tested against a brute force projection of sample points.
- [ ] (medium) A prefix budget taken from a measured frame time (the splats are already ordered most important first).
- [ ] (medium) A CPU reference draw (`rendering/software` style pixel buffer) and the draws for `glue_raylib` and `glue_karl2d`, with a demo of the captures in `assets/gaussian_splats`.
- [ ] (medium) Chunks, level of detail select and a budget over chunks for scenes of millions of splats (null3D `packages/splats`: chunks.ts, select.ts, decisions D-285 and D-298).
- [ ] (low) Readers for `.ply` (INRIA layout), SPZ and glTF `KHR_gaussian_splatting`.
- [ ] (low) Spherical harmonics (view dependent colour): the stream formats read here carry band 0 only.
