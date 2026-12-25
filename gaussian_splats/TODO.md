# gaussian_splats TODO

Next steps, most valuable first. A task starts with `(high)`, `(medium)` or `(low)`.

- [x] `.splat` reader, importer cleanups (opacity, giants, crop, fit, flip, level, factor M, normal), order by importance, `tool/inspect`.
- [x] Counting sort on 1/z with caller storage (`sort.odin`), tested against an exact sort.
- [x] EWA projection from the factored covariance (`project.odin`), tested against samples of the 3D Gaussian through the true perspective.
- [x] Prefix budget from a measured frame time (`budget.odin`, demo key B).
- [x] CPU reference draw (`draw.odin`) and a demo of a procedural scene (`demo_common`).
- [x] (medium) GPU draws for `glue_raylib` and `glue_karl2d` (instanced quads from `Projected` or a vertex stage that repeats `SplatProject`), checked against the reference picture; a demo mode with the capture at full speed.
- [x] Chunks, level of detail select and a budget over chunks (`chunks.odin`), tested; measured on the 4 million splat garden capture with `tool/inspect --chunks`.
- [x] (medium) Draw the chunk path in the demo (key for a capture from `assets/gaussian_splats`) so a big scene is seen, not only timed; needs a faster draw than the plain reference (tiles).
- [x] (medium) Coverage measurement for `grow` (`coverage.odin`).
- [x] (medium) Streaming of chunks (`chunkfile.odin`, `stream.odin`, `tool/chunkfile`, demo key U): the garden streams through a 26 MB pool, coverage stored in the file.
- [x] (medium) Harmonics in the chunked file and streamed with their chunks (pool sized texture, 4 rows a block).
- [x] A browser demo of the stream: HTTP range requests as the `read` (2026-12-23, `splat_stream.js`).
- [x] A kept browser check of the stream: `tool/web_stream` makes a small chunk file with harmonics, serves it with the page and presses U in headless Chrome (2026-12-23, in `BROWSER_CHECKS`).
- [x] The 12.6 % missing on a slow turn with page latency: serial reads of blocks, fixed by reading 3 pages ahead in `splat_stream.js` (simulated only; see AGENTS.md "StreamPrefetch").
- [x] The read ahead measured in headless Chrome with a delayed fetch (`web_stream --measure`): 3 pages ahead settles 1.8 times faster than none, 8 no better.
- [x] Prefetch of chunks just outside the view: `StreamPrefetch` (2026-12-23, free blocks only, demo key U uses it with margin 1.4).
- [x] (medium) Reader for the trainer `.ply` (`ply.odin`, tested on a file made in memory).
- [x] (low) glTF reader: nodes that turn splats differently keep their harmonics (each primitive's coefficients are turned by its own rotation, `ShRotationMake`; 2026-12-24, tested on a synthetic file only). (SPZ versions 1 to 3 are done; version 4, zstd, since 2026-12-25: `zstd.odin`, `SpzV4Unpack`, writer `SpzV4Write`, stored or compressed frames (`zstd_encode.odin`, `zstd_sequences.odin`: Huffman literals plus matches). Not in the encoder: matches that reach into an earlier block, tables reused between blocks (mode 3), optimal parsing (libzstd level 19 is about 10 percent smaller).)
- [x] (medium) Spherical harmonics on the CPU (`sh.odin`); see the next item for the GPU.
- [x] (medium) Spherical harmonics on the GPU (coefficient texture, evaluated in the vertex shader; raylib and Karl2D D3D11 checked against the CPU shading).
- [x] Karl2D harmonics shader on its GLSL path: OpenGL ran and agrees with the CPU (2026-12-23, needed a flip of the target).
- [x] The same GLSL on WebGL: the page of the demo plays its script in headless Chrome and the GPU check passes (2026-12-23).
- [x] dcsplat's fireworks, aurora and jellyfish scenes (`demo_common/scene_more.odin`, demo key N cycles them with the garden). Its galaxy and orrery followed (2026-12-23), so all five procedural scenes of dcsplat are in.
