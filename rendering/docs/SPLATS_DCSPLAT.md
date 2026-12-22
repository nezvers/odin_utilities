# What dcsplat teaches the splat library

dcsplat (MIT, a checkout in `references/dcsplat`, git ignored) renders Gaussian splats on a Sega Dreamcast: 16 000 splats a scene, SH-4 CPU for the projection, a PowerVR2 for blending. Read for this note: `docs/how-it-works.md`, `docs/performance.md`, `docs/why-dreamcast.md`, `tools/make_scene.py` (the format and the import), the projection loop in `src/main.c` (`emit_presorted`, about line 1214 and 1863). The sample captures are not in the repository; they come from the sources named in `tools/scenes.json` (research licences, mostly non commercial) and live in the git ignored `assets/gaussian_splats`.

## Transfers to the library

- **Covariance as a factor, not a matrix.** Each splat stores M with Sigma = M * M^T (eigenvectors times the standard deviations). Projection is then three matrix times vector products (M's columns into camera space), the perspective Jacobian, and `A = |row0|^2 + 0.3`, `C = |row1|^2 + 0.3`, `B = row0 . row1` (EWA). The CPU reference of the library can take the same path: no 3x3 matrix products per splat, and it is the same arithmetic a vertex shader does. Source splats (scale + quaternion, as in `.ply` and `.splat`) become M once at load.
- **The 0.3 px^2 low pass** added to the diagonal of the 2D covariance, so a splat never shrinks under a pixel and vanishes. null3D has the same term; keep one named constant.
- **Closed form 2x2 eigen decomposition** for the ellipse axes (`lambda = (A + C) / 2 +- sqrt(((A - C) / 2)^2 + B^2)`), one quad per splat sized 2.0 sigma each way. 2.0 instead of 2.5 sigma cost nothing visible and saved 25 percent of fill (148 against 210 ms on the heaviest scene).
- **Rank by importance and store most important first.** `importance = opacity * s_mid * s_max` (area of the two largest axes). A budget then is "draw the first N", no per frame selection: it is the cheapest LOD there is. dcsplat measures the render time each frame and picks N to hit a target frame time (15 fps default); the library's `Budget` should take N from a measured cost, not a constant. null3D chunks the same idea per chunk; the global order is the fallback for small scenes.
- **Import cleanups that pay for themselves:** drop opacity below 1/64, drop giant splats (largest scale above a fraction of the subject), crop to a radius around the median centre, fit the scene to a size from the 85th percentile of the distance to the median (robust against floaters). A tool (Odin, under the library's `tool/`) does these, not the runtime.
- **Auto level** by RANSAC: sample 6 000 points, 3 000 candidate planes, accept a plane only when at least 95 percent of the points lie on one side of it and its normal is within 50 degrees of up, keep the plane with most inliers (threshold 2 percent of the 90th percentile radius), then rotate the normal onto +y. Captures come out y down (`--flip-y`) and tilted; this makes them usable as a demo without a hand edited rotation.
- **Lighting normal of a splat** = its shortest axis, scaled by flatness `1 - sqrt(lambda_min / lambda_mid)`: round splats shade evenly, flat ones by facing. Cheap relighting without spherical harmonics. Worth a field next to M (dcsplat packs it in the spare fourth float of each column).
- **Record size.** 64 bytes: position 12, colour and opacity 4 (ARGB8), M 36 plus 12 of normal. That is two cache lines and exact for a CPU reference. A `.splat` file is 32 bytes (position, scale, rgba, quaternion); the library should keep the loader format (32) and the draw format (a GPU friendly one, decided with the glue) apart.
- **What a scene costs is data worth printing:** the demo reports splat count, fill time and CPU time per scene; the library's demo does the same (the impostor forest demo already prints GPU timings).

## Sorting

Blending is back to front, so someone sorts. The Dreamcast sorts per pixel in hardware (autosort). Measured on the real chip, autosort grows with the square of the overlap per tile (15 500 splats: 1 049 ms), and a CPU presort is 4 to 5 times faster (216 ms): a **counting sort on 1/z quantised to 4 096 buckets over the frame's own depth range**, 16 bit keys, two passes over the visible splats. Our CPU and GPU glue have no per pixel sorter, so this is the sort to start from: O(n), no comparisons, stable, and the key range is taken from this frame's visible splats so no precision is wasted. It matches what null3D does on workers (sort back to front per frame) only in outcome; the counting sort is simpler and needs `n` keys plus `n` indices of caller storage. An approximate order (4 096 buckets) was visually fine there; check it for scenes of millions of splats with a test against an exact sort.

## Belongs to the hardware, not to us

- Store queues, Tile Accelerator, `ftrv`, `fsrra`, sprites with three corners, the 16 x 16 texture that fits the PowerVR texture cache (a 64 x 64 one doubled the render time). On a GPU the Gaussian falloff is evaluated in the pixel shader from the distance to the centre; no texture. A small falloff texture is still an option on a software path.
- The 16 000 splat cap, point sampling, 320 x 240 and "size cap" tricks: they cut fill rate of one chip. Fill rate on a PC GPU is not the limit at these counts; the sort and the upload are. Keep the idea (a size cap on one splat, so a huge floater cannot cover the screen), not the numbers.
- Glass case, plinth with hardware bump mapping, plaques, scan line transitions, music and jingle, camera director: presentation of the demo, nothing for a library.
- Spherical harmonics are dropped in dcsplat (colour is the band 0 term, `0.5 + 0.28209 * f_dc`): view dependent colour is lost. null3D keeps SH; the library decides per format (`.splat` has band 0 only anyway).
- Flycast (the emulator) does not model fill rate or sorting at all (7 ms for scenes that take 1 000 ms on the console): any timing taken in an emulator says nothing about the GPU side. The same caution applies to our software renderer: it times the CPU path only.

## Differences to keep in mind against null3D

| | dcsplat | null3D `packages/splats` |
|---|---|---|
| Scale | one scene, at most 16 000 splats | chunks, LOD select, budget, millions |
| Order | most important first, a prefix is the budget | chunk selection, then a sort per frame |
| Sort | per pixel in hardware, or counting sort of 4 096 buckets | CPU sort back to front on workers |
| Colour | band 0 only, ARGB8 | SH bands, packed |
| Formats | own `.gsp` (from `.ply` or `.splat`) | SPZ, splat streams, glTF `KHR_gaussian_splatting` |

For the library: dcsplat is the model for the small, flat path (one array, a prefix budget, a counting sort, a CPU reference), null3D for the chunked path. Build the flat path first; chunks only add a level above it.

## Follow-up tasks (written into `TODO.md`)

- The `.splat` reader and the importer cleanups as library procs plus a tool (loader, drop rules, fit, auto level, factor M).
- The counting sort on 1/z with caller storage, tested against an exact sort.
- The EWA projection with the factored covariance and the 0.3 low pass, tested against a brute force projection of sample points.
- A prefix budget from a measured frame time.
