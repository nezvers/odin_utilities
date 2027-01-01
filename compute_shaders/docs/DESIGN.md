# compute_shaders: design (2027-01-01)

What is decided, what is leaning, what is open. The facts under it are in `REFERENCES.md`.

## Decided
- One library for every data parallel workload, not graphics: buffers, kernels, passes, readback, timing. No dependency on raylib or Karl2D.
- Kernels come with a CPU reference in Odin and a test that compares them; the reference is also the fallback where no GPU path exists.
- No hidden allocations: the caller gives the capacity of every buffer, the number of kernels and of in flight submissions; a full pool fails, it does not grow.
- The API states capabilities (subgroup size range, f16, cooperative matrix shapes, host visible device local memory, timestamp queries, workgroup limits) and kernels ask for them; a kernel never assumes a subgroup size and has a shared memory path.

## Leaning
- **Backend 1: WGSL over `vendor:wgpu`.** wgpu-native takes WGSL (Naga inside) and runs on Vulkan, D3D12 and Metal; `vendor:wgpu` has the browser path, so one kernel source serves the desktop, the phone (Vulkan) and the web. No external compiler is needed. The price: 24 to 71 us of API cost a dispatch (REFERENCES, "Findings"), no confirmed way to pre record compute, and `mapAsync` readback.
- **Backend 2, only if backend 1 cannot meet the audio deadline: a native path** (Vulkan and D3D12, from `vendor:vulkan` and `vendor:directx`): recorded command buffers replayed, timeline semaphores or fences, a persistently mapped ring, a compute queue. Kernel source for it by Slang or Naga from the same WGSL; decide after the measurement below.
- Kernels are fused and one block is one submission (a few hundred microseconds of audio cannot pay for dozens of tiny dispatches); a recorded "graph" of passes replayed each block is the API for it.
- Two modes: **throughput** (deep queues, several submissions in flight, results on a ring of readback buffers) and **realtime** (one block in flight, a fixed chain, the GPU kept warm, jitter recorded, a deadline miss is counted and reported, never hidden).

## Measured (`tool/wgpu_spike`, 2027-01-01, desktop NVIDIA GPU, Vulkan through wgpu-native 29, kernel `c = a + b` over 1 024 floats, 2 000 runs, warm)
| case | median | p99 | p99.9 | max |
|---|---|---|---|---|
| submit, copy to staging, `mapAsync`, `DevicePoll(wait)`, read | 0.114 ms | 0.81 | 3.3 | 4.0 |
| submit + `DevicePoll(wait)` only | 0.106 | 0.32 | 2.0 | 2.0 |
| 8 dispatches, one submission | 0.121 | 0.32 | 1.9 | 1.9 |
| 8 dispatches, 8 submissions | 0.287 | 1.19 | 2.7 | 2.8 |
| 32 dispatches, one submission | 0.173 | 0.39 | 1.9 | 2.2 |
| 32 dispatches, 32 submissions | 0.888 | 3.1 | 4.1 | 4.6 |
| one round trip after 500 ms idle (20 runs) | 0.945 | 1.9 | | 1.9 |

What it says: the median round trip of a small kernel is 0.11 ms, so a 128 sample block at 48 kHz (2.67 ms) has 24 times the median, but the tail is the limit: 1 in 1 000 runs takes 2 to 3.3 ms (the block period itself), and the first run after an idle takes 0.95 ms (clocks ramp). Each extra dispatch in one pass costs about 2 to 2.5 microseconds, each extra submission about 25 microseconds, so a graph goes into one submission. The adapter reports subgroup support as a feature named `Subgroup` (not `Subgroups`) with sizes 0..0 in its info, timestamps, f16, cooperative matrix and 64 bit integers on this GPU; limits are the native ones (1 024 invocations, 48 KB workgroup memory, 2 GiB storage binding).

The Steam Deck could not run it: the prebuilt wgpu-native Linux library (v29.0.1.1) is linked against libm symbols of glibc 2.43 and 2.44 (`cosh`, `sinh`, `acosf` ...), the Deck has glibc 2.43, the program failed to start (`version GLIBC_2.44 not found`). A Deck run needs wgpu-native built from source against the system glibc (Rust), or the native Vulkan backend.

### Native Vulkan, same kernel (`tool/vulkan_spike`, 2027-01-01; host visible memory mapped once, no staging copy, command buffer recorded once; fence wait)
| case (median / p99 / p99.9 ms) | PC, RTX 2070 SUPER (wgpu median in brackets) | Steam Deck (RADV) |
|---|---|---|
| round trip, 1 dispatch | 0.065 / 0.35 / 5.4 (0.114) | 0.045 / 0.081 / 0.129 |
| 8 dispatches, one submission | 0.073 / 0.32 / 1.9 (0.121) | 0.059 / 0.130 / 0.183 |
| 8 dispatches, 8 submissions | 0.235 / 1.6 / 2.6 (0.287) | 0.172 / 0.316 / 0.466 |
| 32 dispatches, one submission | 0.109 / 0.31 / 2.0 (0.173) | 0.135 / 0.393 / 0.608 |
| 32 dispatches, 32 submissions | 0.828 / 3.3 / 5.7 (0.888) | 0.602 / 0.956 / 1.17 |
| one round trip after 500 ms idle | 0.704 / 1.3 (0.945) | 1.417 / 4.5 |

Reading: wgpu costs about 0.05 ms a round trip over native (0.114 against 0.065) and about 6 microseconds more a dispatch in a chain, most of it its per submission encoding and validation; the submission cost itself (25 microseconds) is the driver's, native has it too. The tail is not wgpu's: the PC's 2 to 5 ms p99.9 shows in native Vulkan too (a desktop GPU that draws the screen and is shared with other programs), while the Steam Deck's tail is tight (p99.9 0.13 ms at a single dispatch), the better place for a real time deadline. A run after an idle costs 0.7 ms on the PC and 1.4 ms on the Deck (clocks ramp): a real time job keeps the GPU busy or accepts the first block late. Decision: wgpu stays backend 1 (the median is well inside a 128 sample block); a native Vulkan backend is worth building only when a measured deadline (blocks of 64 at 96 kHz, 0.67 ms) fails on wgpu on the Deck, which the wgpu library build there (glibc) has to show first.

### Real time mode, first numbers (`tool/measure realtime`, 2027-01-01, wgpu on the PC's shared desktop GPU; a scan of one block of samples each period, one block in flight, 1 000 blocks, a miss is a latency over the period)
| block, rate (period) | keep warm off: median / p99 / missed | keep warm every 1 ms: median / p99 / missed |
|---|---|---|
| 64 at 96 kHz (0.67 ms) | 0.13 / 0.36 / 3 | 0.14 / 0.53 / 4 |
| 64 at 48 kHz (1.33 ms) | 0.18 / 1.25 / 8 | 0.20 / 2.1 / 91 |
| 128 at 48 kHz (2.67 ms) | 0.23 / 1.44 / 0 | 0.21 / 1.9 / 0 |
| 256 at 48 kHz (5.33 ms) | 0.80 / 1.66 / 0 | 0.19 / 4.5 / 5 |
| 512 at 48 kHz (10.7 ms) | 1.6 / 150 / 287 | 92 / 6 400 / 753 (the machine stalled: another program had the GPU or the cores) |

Reading, with the warning that this PC is shared with other agents and a desktop (the tails are its load, the 512 row is a stall of seconds): with a period of 5 ms and more a first block after the wait costs 0.8 ms cold and 0.17 ms with a tiny job every 1 ms, so keep warm pays exactly where the GPU would idle long enough to drop its clocks; below 2 ms the median is the same and the extra submissions only add to the tail, so it stays off there. The misses at 64 samples and 48 kHz (8 of 1 000 cold) are single 2 to 4 ms stalls (the same tail as the spikes), which no block of a millisecond survives on this machine; a real time path must run on a device whose tail was measured, the Steam Deck's native Vulkan path had p99.9 0.13 ms. Decision open until wgpu runs on the Deck: which block sizes the wgpu path promises.

## Open (each becomes a measurement in `TODO.md`)
1. (answered on the PC above, the Deck waits for a library that starts there) How fast is a round trip through `vendor:wgpu` on this PC and on the Steam Deck: submit one small kernel, read 1 KB back, median and 99.9th percentile, with the GPU warm and after an idle? Against a native Vulkan path of the same kernel.
2. (answered: one submission is cheap, 2 to 2.5 microseconds a dispatch, 25 microseconds a submission) Does `wgpu` re-encode a command list each time (no pre recorded compute)? How much is that for a chain of 8 and of 32 kernels?
3. (polling with wait is the same 0.11 ms as submit alone: the map adds about 0.01 ms; the browser is not measured) Is `mapAsync` readback polling (`wgpuDevicePoll`) as fast as a fence wait, and what does the browser give?
4. The deadline of the realtime mode: blocks of 64, 128, 256, 512 samples at 48 kHz against the measured round trip and its tail.
5. Cooperative matrix through WebGPU: is the subgroup matrix extension there in `wgpu-native`, else a shared memory tiled matmul is the portable kernel and the cooperative one a native path later.
6. Integration with `rendering`: a buffer shared with the renderer (lights, particles, skinning) without a copy, or through a texture; what `wgpu` and Karl2D (D3D11, GL) can share.
7. The shader source of the native path: WGSL translated by Naga, or Slang from its own source.
