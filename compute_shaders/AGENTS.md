# compute_shaders: notes for agents

Generic GPU compute for odin_utilities (neural networks, audio DSP, data parallel primitives; throughput and latency). Rules for every library: [../AGENTS.md](../AGENTS.md). Started 2027-01-01 at the reference stage: no library code yet.

- Read `docs/DESIGN.md` (decisions, open questions) and `docs/REFERENCES.md` (verified links and the findings that shaped the design) before designing anything; `TODO.md` has the order.
- The reference sources are cloned by `odin run tool/references` into `odin_utilities/references/` (git ignored, shallow and sparse). They are there to read and port from, never to vendor: check a licence before taking code (llama.cpp, ncnn, VkFFT, vello, wgpu_sort and the Mesa sort are permissive; the GPU Audio SDK is not, and `GPUSorting` carries one LGPL file, `bb_segsort`).
- Framework agnostic, no window: the library does not import raylib or Karl2D. A glue package may hand a compute result to a renderer (a texture, a buffer), the other way round is the renderer's business (`rendering`).
- The repository rules apply: no hidden allocations (the caller gives buffers and capacities), fixed storage for per frame work, `assert` for preconditions, tests silent, every kernel has a CPU reference in Odin that its test compares with (a tolerance stated in the test).
- Measure like the rest of the repository: medians over many runs, a warm GPU, a control, the Steam Deck for the numbers that decide (`test_devices`), the PC only for shape. Timings of a GPU say which device, driver and clock state they came from.
