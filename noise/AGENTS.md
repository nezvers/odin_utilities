# noise: notes for agents

Port of FastNoise2 (MIT, Jordan Peck). Rules that hold everywhere: [../AGENTS.md](../AGENTS.md). User description: README.md.

- `noise.odin` types and the tree API; `noise_gen.odin` the evaluator (`gen`, a switch over `NodeKind`; sources are asked through `lookup` (must be a node) and `hybrid` (node or constant)); one file per node family (`noise_basic`, `noise_coherent`
  (Value, Perlin by corner loops over N axes), `noise_simplex`, `noise_cellular`, `noise_blend`, `noise_modifier`, `noise_fractal`, `noise_warp`); `noise_derive.odin` values worked out when a variable is set (1 / scale, output range, rotation matrix).
- `noise_metadata.odin` is generated: `odin run tool/reference -- metadata`. The order of `NodeKind` is the node id of the encoded strings; the order of vars, lookups and hybrids of a node is the index the string uses. Never reorder by hand.
- Evaluation takes `Pos` (4 vectors) and `dims` (2..4); nodes that change the axes (AddDimension, RemoveDimension, rotations) pass another `dims` down. A float to int conversion in the reference rounds to nearest (`nearestToInt`), it does not truncate.
- Parity is checked against a local reference build only (`tool/reference compare`, `encoded`): a change to a node is finished when `compare` says 0 failures. No reference files are used by committed tests; `noise_test.odin` holds golden values taken from it.
- GLSL (`noise_glsl.odin`): the same code per node with the numbers baked in; `packed` is a GLSL keyword. GLSL has no 4 axis path for the nodes not written yet (`ok == false`). `tool/gpu_check` is the proof (CPU against GPU).
- The demos reach the GPU through `demo_common.GpuRender`, set by `demo_raylib/main.odin`.
