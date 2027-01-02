# compute_shaders

## Build and run

Run from this folder (`cd compute_shaders`).

```
odin run tool/fetch                  # Linux and macOS: the prebuilt wgpu-native library into the Odin installation (Windows ships it); on an older glibc also `odin run tool/elf_version -- <program>`
odin test . -strict-style -vet       # the kernels on this machine's GPU against their CPU references (SKIPPED without an adapter)
odin run tool/references             # clones the reference sources into odin_utilities/references (shallow, sparse; -- --list says what; -- --update pulls)
```
The core is there (2027-01-01): `Device`, `Buffer`, `Kernel`, `Step` / `Graph`, `Ring`. Primitives and kernels come next (`TODO.md`); the design and its numbers are in `docs/DESIGN.md`.

A generic compute library for odin_utilities: run data parallel work on the GPU without a window or a graphics framework. The users it is meant for:
neural network inference, audio DSP (FFT, convolution, filters, models) and data parallel primitives (reduce, scan, sort, histogram). Throughput
and latency both count: a network wants sustained speed, an audio block wants a deadline of one to ten milliseconds with little jitter.

| File | What |
|---|---|
| `device.odin`, `buffer.odin`, `kernel.odin`, `ring.odin` | the library (package `compute`, WGSL over `vendor:wgpu`; not for the web yet) |
| `primitives.odin`, `reduce.odin`, `scan.odin` | u32 sum reduce and exclusive scan (reduce then scan, blocks of 512, no subgroups) |
| `sort.odin` | stable radix sort of u32 key and value pairs (4 bit digits, tile count, scan of the counts, scatter) and its CPU reference |
| `timing.odin`, `tool/measure` | GPU timestamps, wall and GPU statistics per run, the `[MEASURE]` report; the tool times the primitives (`odin run tool/measure -o:speed`) |
| `realtime.odin` | the real time mode: a job every block period, deadline misses counted, optional keep warm work |
| `tool/fetch` | downloads the prebuilt wgpu-native library for this system into the Odin installation (size and SHA-256 checked) |
| `tool/elf_version` | patches the glibc version a program asks of libm (the prebuilt Linux wgpu-native on an older glibc) |
| `fft.odin` | complex FFT of 2 to 2 048 points, a batch at a time, in workgroup memory, with its weight packing (f32 or f16) and f64 CPU reference |
| `matmul.odin` | matrix multiply C = act(A * B + bias), row major f32, 64 x 64 tiles, bias and Relu, Gelu or Tanh fused, with its weight packing (f32 or f16) and f64 CPU reference |
| `gemv.odin` | a few rows (1 to 32) through a layer (f32, half or int8 weights), bandwidth bound: coalesced weights, k cut over the grid, a second dispatch adds the chunks and applies bias and activation |
| `recurrent.odin` | a GRU over a block of samples, many independent streams at once (one workgroup a stream), with its weight packing (f32 or f16) and f64 CPU reference |
| `lstm.odin` | an LSTM over a block of samples, built like the GRU (shared weight packing, f32 or f16), with its f64 CPU reference |
| `normalize.odin` | softmax, layer norm and RMS norm over the rows of a matrix (one workgroup a row, short rows share one), with the f64 reference |
| `attention.odin` | scaled dot product attention over several heads: Q K^T, softmax, times V in one graph, with its f64 reference |
| `transformer.odin` | one pre-norm transformer block as a single 14 step graph (projections per head, attention, MLP, residuals), with its f64 reference |
| `elementwise.odin` | residual add and merge of the heads, the passes between the block's matrix products |
| `throughput.odin` | the throughput mode: jobs in flight on the ring, jobs a second and latency per job |
| `compute_test.odin` | the tests (a chain and a ring against the CPU reference) |
| `tool/wgpu_spike`, `tool/vulkan_spike` | the latency measurements behind the design |
| `docs/REFERENCES.md` | verified links (specs, papers, code) and what to read in each cloned repository |
| `docs/DESIGN.md` | the decisions taken and the questions open |
| `TODO.md` | the order of work |
| `tool/references` | clones the reference sources into `references/` |
