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

## Open (each becomes a measurement in `TODO.md`)
1. How fast is a round trip through `vendor:wgpu` on this PC and on the Steam Deck: submit one small kernel, read 1 KB back, median and 99.9th percentile, with the GPU warm and after an idle? Against a native Vulkan path of the same kernel.
2. Does `wgpu` re-encode a command list each time (no pre recorded compute)? How much is that for a chain of 8 and of 32 kernels?
3. Is `mapAsync` readback polling (`wgpuDevicePoll`) as fast as a fence wait, and what does the browser give?
4. The deadline of the realtime mode: blocks of 64, 128, 256, 512 samples at 48 kHz against the measured round trip and its tail.
5. Cooperative matrix through WebGPU: is the subgroup matrix extension there in `wgpu-native`, else a shared memory tiled matmul is the portable kernel and the cooperative one a native path later.
6. Integration with `rendering`: a buffer shared with the renderer (lights, particles, skinning) without a copy, or through a texture; what `wgpu` and Karl2D (D3D11, GL) can share.
7. The shader source of the native path: WGSL translated by Naga, or Slang from its own source.
