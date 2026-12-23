# gaussian_splats: notes for agents

Rules for every library: [../AGENTS.md](../AGENTS.md). README.md has the API and the limits. Package `splats`.

- Source of the design: `rendering/docs/SPLATS_DCSPLAT.md` (what a Dreamcast renderer teaches; read it before adding the projection, sort or budget) and null3D `packages/splats` (clone in `references/null3d`, git ignored: chunks, select, SPZ, glTF), decisions D-285 and D-298.
- `splats.odin`: the 64 byte `Splat` (factored covariance, normal), the `.splat` decoder (the stream has real scales, not logs, and a quaternion biased by 128 in the order w, x, y, z), the import steps as separate procs in the order dcsplat runs them: `SplatsImport` (drop faint, median to the origin, scale so the 85th percentile of the distance is `fit_size`, drop far and giant), `SplatsOrder`, then the caller truncates, then `SplatsFlipY`, `SplatsLevel` + `SplatsRotate`. `Sigma = M * Mt` is kept through flip and rotation by transforming the columns of M, so none of them needs the 3x3 matrix.
- `M` here is rotation times scale (not the eigen factor dcsplat writes); any factor works for projection. The normal is recomputed with `SplatSetNormal` only after a change of shape; flip and rotate transform it directly.
- `SplatsLevel` is dcsplat's RANSAC with one change: it needs at least 1 percent of the sample on the plane. Three points of any cloud have a plane with nearly everything on one side, and without a minimum a ball "finds" a floor; the real captures hold 1 to 5 percent (measured on three), so 10 percent was too strict. A wall is refused by the tilt limit.
- Captures are y down: pass `--flip-y` to `tool/inspect` (without it no floor is found). Without the Hugging Face captures in `assets/gaussian_splats` the real capture test prints `SKIPPED`.
- Tests are `splats_test.odin` (`#+build !js`); the package builds for the web.
