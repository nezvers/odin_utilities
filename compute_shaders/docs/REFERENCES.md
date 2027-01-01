# compute_shaders: references

Collected 2027-01-01 for the design of a generic GPU compute library (neural networks, audio DSP, data parallel primitives; throughput and latency).
"V" = the page or repository was opened when this was written; "U" = seen only in a search result or not confirmed, check before relying on it.
Source files to read are cloned by `odin run compute_shaders/tool/references` into `references/` (git ignored; sparse, so llama.cpp and
onnxruntime cost a few MB); the table at the end says what to read in each.

## What Odin already has
`vendor:wgpu` (wgpu-native bindings, `wgpu_native.odin`; the browser path `wgpu_js.odin` + `wgpu.js`; features `TimestampQuery`, `ShaderF16`, `Subgroups`
are in its enums; only the Windows x86_64 MSVC library is in the repository, the others are fetched), `vendor:vulkan`, `vendor:directx` (d3d11,
d3d12, dxgi, d3d_compiler, dxc), `vendor:OpenGL` (4.3 compute), `vendor:darwin` (Metal). Karl2D has no compute (D3D11, GL 3.3, WebGL2).

## Backends and the WebGPU model
- WebGPU spec (limits, features, `mapAsync`) V: https://www.w3.org/TR/webgpu/
- WebGPU subgroups proposal, merged, a feature to request V: https://github.com/gpuweb/gpuweb/blob/main/proposals/subgroups.md
- wgpu-native (Rust wgpu-core behind `webgpu.h`; WGSL goes through Naga inside; Apache-2.0 or MIT) V: https://github.com/gfx-rs/wgpu-native
- Dawn (Chromium's WebGPU; Tint; BSD-3) V: https://github.com/google/dawn
- Vulkan: cooperative matrix (ratified KHR; shapes queried at run time) V: https://docs.vulkan.org/refpages/latest/refpages/source/VK_KHR_cooperative_matrix.html
- Vulkan: memory allocation guide (UMA exposes DEVICE_LOCAL|HOST_VISIBLE: no staging; discrete GPUs stage over PCIe) V: https://docs.vulkan.org/guide/latest/memory_allocation.html
- Vulkan: synchronization2 (timeline value inside each submit info) V: https://docs.vulkan.org/guide/latest/extensions/VK_KHR_synchronization2.html
- D3D12 ExecuteIndirect (dispatch plus root constants, the GPU fills the argument buffer) V: https://learn.microsoft.com/en-us/windows/win32/direct3d12/indirect-drawing
- DirectML (MIT, maintenance mode: do not build on it) V: https://github.com/microsoft/DirectML
- Metal `simdgroup_matrix` (8x8, float only on M1 to M5 according to a third party page) U: https://docs.modular.com/api/mojo/gpu/compute/arch/mma_apple/

## Shader languages and translation (one source, many targets)
- Slang: the only tool that starts from one source (HLSL and SPIR-V/GLSL supported, MSL and WGSL experimental; prebuilt `slangc`; Apache-2.0 with LLVM exception) V: https://github.com/shader-slang/slang
- Naga (WGSL, SPIR-V, GLSL in; SPIR-V, MSL, HLSL, WGSL, GLSL out; MIT or Apache-2.0) V: https://github.com/gfx-rs/wgpu/tree/trunk/naga
- SPIRV-Cross (SPIR-V to GLSL, HLSL, MSL; Apache-2.0) V: https://github.com/KhronosGroup/SPIRV-Cross
- DXC (HLSL to DXIL and SPIR-V; University of Illinois licence) V: https://github.com/microsoft/DirectXShaderCompiler
- shaderc / glslang (GLSL to SPIR-V) V: https://github.com/google/shaderc

## Compute layers to learn the API shape from
- Kompute (Vulkan; Manager, Tensor, Algorithm, Sequence with `eval` and `evalAsync`; Apache-2.0) V: https://github.com/KomputeProject/kompute
- VkFFT (header only; plans on the CPU, generates and compiles kernels at run time; works on the caller's buffers and command buffer; MIT) V: https://github.com/DTolm/VkFFT
- wonnx (ONNX on wgpu, a WGSL template per operator; archived 2025-05) V: https://github.com/webonnx/wonnx
- tinygrad (each backend a small runtime file, about 25 low level ops; TinyJit records and replays kernels; MIT) V: https://github.com/tinygrad/tinygrad
- Taichi (kernel and field model; Vulkan, OpenGL, Metal, CUDA; Apache-2.0), Futhark (ISC), Halide (algorithm apart from schedule) V: https://github.com/taichi-dev/taichi, https://github.com/diku-dk/futhark, https://github.com/halide/Halide
- ONNX Runtime WebGPU provider: program, shader helper and buffer manager show a pipeline cache keyed by shape and a buffer pool (MIT) V: https://github.com/microsoft/onnxruntime (`onnxruntime/core/providers/webgpu`)

## Neural network kernels
- llama.cpp Vulkan shaders (`ggml/src/ggml-vulkan/vulkan-shaders/`: `mul_mm.comp` tiled matmul, `mul_mat_vec.comp` batch 1 GEMV with quantized weights, `flash_attn*.comp` scalar, cooperative matrix 1 and 2, split-k decode, `conv2d_mm.comp`, `conv2d_dw.comp`, `dequant_*.comp`, `argsort*.comp`, `cumsum*.comp`; MIT) V: https://github.com/ggml-org/llama.cpp
- llama.cpp Metal kernels (`ggml/src/ggml-metal/kernels/`: `mul_mm.metal`, `mul_mv.metal`, `fa_*.metal`, `norm`, `softmax`, `rope`) V
- ncnn Vulkan layers (`src/layer/vulkan/shader/`: pack4 and pack8 layouts, fp16 storage, fused activations; BSD-3) V: https://github.com/Tencent/ncnn
- ONNX Runtime WGSL templates (`matmul_gemv`, `matmul_small_kn`, `subgroup_matrix_gemm_8x16x16`; it picks a variant by shape) V
- webgpu-samples (`bitonicSort`, `timestampQuery`, `visionTransformer`, `imageBlur`; BSD-3) V: https://github.com/webgpu/webgpu-samples
- RTNeural: the CPU latency baseline for small real time audio models (BSD-3) V: https://github.com/jatinchowdhury18/RTNeural
- MNN (mobile GPU kernels, Apache-2.0, 380 MB: not cloned) V: https://github.com/alibaba/MNN
- WebLLM: no kernels itself (they come from MLC-LLM and TVM, not checked) V: https://github.com/mlc-ai/web-llm

## Audio DSP on a GPU
- Renney, Mitchell, Gaster, "There and Back Again: The Practicality of GPU Accelerated Digital Audio" (NIME 2020): about 0.1 ms baseline overhead; buffers of 8 samples or more fit the budget; a physical model failed at 1 to 16 samples (rate) and at 512 and more (latency or jitter), 256 met all three V: https://nime.org/proc/nime2020_39/
- DAFx24 paper 56, a benchmark proposal for real time GPU audio with latency tails U: https://dafx.de/paper-archive/2024/papers/DAFx24_paper_56.pdf
- "Accelerated Interactive Auralization of Highly Reverberant Spaces using Graphics Hardware" (uniform partitioned convolution; the abstract has no numbers) V: https://arxiv.org/abs/2509.04390
- Wefers and Vorlaender, "Optimal filter partitions for real-time FIR filtering using uniformly-partitioned FFT-based convolution" (DAFx 2011) U: https://www.dafx.de/paper-archive/2011/Papers/74_e.pdf
- IIR as a scan (the state as a matrix, an associative operator): Nehab et al., "GPU-efficient recursive filtering and summed-area tables" (SIGGRAPH Asia 2011) U; the ASPLOS 2018 linear recurrence paper U: https://userweb.cs.txstate.edu/~mb92/papers/asplos18.pdf
- GPU Audio SDK (licence unclear, commercial use needs a separate licence: read, never copy; not cloned) V: https://github.com/gpuaudio/gpuaudio-sdk. The company's own technical material could not be fetched; treat its latency claims as marketing.
- clFFT (OpenCL Stockham generator, archived) V: https://github.com/clMathLibraries/clFFT

## Data parallel primitives
- Raph Levien, "Prefix sum on Vulkan" (decoupled look back, the memory model, the forward progress caveat) V: https://raphlinus.github.io/gpu/2020/04/30/prefix-sum.html
- Vello shaders (WGSL reduce then scan with no look back, runs anywhere; Apache-2.0 or MIT) V: https://github.com/linebender/vello
- Mesa / Fuchsia radix sort (subgroup based, tuned per GPU target; MIT in Mesa U) V: https://fuchsia.googlesource.com/third_party/mesa/+/main/src/vulkan/runtime/radix_sort
- wgpu_sort (a WGSL port of the Fuchsia sort with key and value, 54 KB, BSD-2) V: https://github.com/KeKsBoTer/wgpu_sort
- GPUSorting (OneSweep and DeviceRadixSort in HLSL; the author finds reduce then scan more portable than OneSweep; MIT, but its bb_segsort is LGPL) V: https://github.com/b0nes164/GPUSorting
- FidelityFX ParallelSort (HLSL SM 6.0 wave ops, MIT) V: https://github.com/GPUOpen-Effects/FidelityFX-ParallelSort
- MircoWerner/VkRadixSort (small Vulkan GLSL radix sort, MIT) V: https://github.com/MircoWerner/VkRadixSort
- CUB and Thrust (CCCL; decoupled look back, OneSweep; CUDA, 175 MB: not cloned) V: https://github.com/NVIDIA/cccl
- Adinets and Merrill, "Onesweep" V: https://arxiv.org/abs/2206.01784; Merrill and Garland, "Single-pass parallel prefix scan with decoupled look-back" (NVR-2016-002) U

## Throughput, latency, measuring
- Dispatch cost of many tiny kernels: 2.9 us kernels cost 9.6 us each with a sync after every launch, 3.8 us overlapped, 3.4 us as a graph of 20 (NVIDIA) V: https://developer.nvidia.com/blog/cuda-graphs/
- "Characterizing WebGPU Dispatch Overhead for LLM Inference": API cost about 24 to 36 us a dispatch on Vulkan, 32 to 71 us on Metal (Dawn and wgpu, four vendors); fusing kernels gave +53 % on Vulkan, nothing on CUDA; a naive single op benchmark overestimates the cost about 20 times V: https://arxiv.org/abs/2604.02344
- Vulkan Dos and Don'ts (reuse command buffers, avoid tiny ones, few `vkQueueSubmit`) V: https://developer.nvidia.com/blog/vulkan-dos-donts/
- AMD RDNA performance guide (at least 10 dispatches per command buffer; workgroups a multiple of 64; LDS 32 banks of 32 bits) V: https://gpuopen.com/learn/rdna-performance-guide/
- AMD Vulkan barriers explained V: https://gpuopen.com/learn/vulkan-barriers-explained/
- D3D12 GPU upload heap (needs ReBAR; CPU access is write combined: never read, write in order, keep it mapped, a ring with fences; strides over 32 DWORDs about 2x slower) V: https://gpuopen.com/learn/using-d3d12-heap-type-gpu-upload/
- Windows TDR: a default 2 s timeout, then a GPU reset; five hangs in a minute bugcheck V: https://learn.microsoft.com/en-us/windows-hardware/drivers/display/timeout-detection-and-recovery
- Clock ramp after idle: a first batch went from about 13 ms to about 160 ms on an NVIDIA GPU (a forum report; keep the GPU busy or lock clocks) V: https://forums.developer.nvidia.com/t/first-batch-after-idle-between-workloads-is-much-slower-even-with-preloaded-data/369077. Keep warm kernels on Apple and Intel U (threads on their forums).
- `VK_EXT_calibrated_timestamps`: core timestamps are not comparable across submits; this makes them monotonic and correlates GPU and host clocks V: https://docs.vulkan.org/features/latest/features/proposals/VK_EXT_calibrated_timestamps.html
- `VK_KHR_global_priority` (LOW to REALTIME, elevated levels need OS privilege; how it preempts compute is not documented) U
- Persistent threads (Aila and Laine) gave about 2x on old GPUs and nothing after the hardware distributor improved U
- Nsight Compute (locks clocks and flushes caches by default: its numbers differ from a real run) V: https://docs.nvidia.com/nsight-compute/ProfilingGuide/index.html; Radeon GPU Profiler V: https://gpuopen.com/rgp/; RenderDoc V (compute debugging not confirmed); Tracy GPU zones U
- Kernel optimisation: shared memory and banks V https://developer.nvidia.com/blog/using-shared-memory-cuda-cc/; vectorized loads (int4 cuts instructions about 4x, costs registers) V https://developer.nvidia.com/blog/cuda-pro-tip-increase-performance-with-vectorized-memory-access/; warp shuffles V https://developer.nvidia.com/blog/using-cuda-warp-level-primitives/; cooperative matrix in Vulkan (f16 in, f32 accumulate, the subgroup size must match) V https://docs.vulkan.org/tutorial/latest/Advanced_Vulkan_Compute/09_Specialized_Math/02_cooperative_matrices.html
- Arm GPU best practices (mobile compute advice; content not read) U: https://support.arm.com/documentation/101897/latest/

## Findings that change the design
- WebGPU defaults: 16 384 bytes of workgroup memory, 256 invocations a workgroup, 65 535 workgroups a dimension, 128 MiB a storage binding, 256 MiB a buffer; compatibility mode halves the invocations. The portable core stays inside them, anything bigger is requested.
- Subgroups are a feature to request, and the size ranges from 4 (Metal) to 128 (D3D12): a kernel never assumes a size, reductions and scans keep a shared memory fallback.
- `mapAsync` resolves only when the GPU is done and is ordered only against `onSubmittedWorkDone`: a readback is a callback, so the design has a ring of readback buffers and an asynchronous API, never a synchronous read. timestamps and f16 are optional features, and web timestamps are coarsened.
- wgpu-native takes WGSL directly (Naga inside), so a WGSL first design needs no external compiler on Windows, Linux and macOS, and `vendor:wgpu` has the browser path. Slang stays an offline tool for the paths that need one source for Vulkan, D3D and Metal.
- WebGPU costs 24 to 71 us a dispatch in the API alone: an audio block of a few hundred microseconds cannot afford dozens of small dispatches, so kernels are fused and the chain of a block is one submission. Whether WebGPU can pre-record compute is not confirmed (render bundles are render only); measure `wgpu` against a native Vulkan and D3D12 path before deciding the real time mode goes through it.
- DirectML is in maintenance: the network path is own kernels, with cooperative matrix where the device has it (shapes per device).
- On unified memory, host visible device local memory removes the copies; the buffer API reports it as a capability, it is not assumed.
- Audio: the best published figure is about 0.1 ms overhead with blocks of 256 samples meeting latency and jitter together; the GPU must be kept warm, and a dispatch must stay far under the 2 s TDR.

## Clones (`odin run compute_shaders/tool/references`)
| Folder in `references/` | Read |
|---|---|
| `llama.cpp` | `ggml/src/ggml-vulkan/vulkan-shaders/mul_mm.comp`, `mul_mat_vec*.comp`, `flash_attn*.comp`, `ggml/src/ggml-metal/kernels/` |
| `onnxruntime` | `onnxruntime/core/providers/webgpu/math/*.wgsl.template`, `shader_helper.cc`, `buffer_manager.h`, `program.h` |
| `VkFFT` | `vkFFT/vkFFT.h` and its documentation |
| `wgpu_sort` | `src/radix_sort.wgsl` |
| `vello` | `research/vello_shaders/shader` (reduce and scan, WGSL), `vello_gpu_shaders` |
| `ncnn` | `src/layer/vulkan/shader/` |
| `RTNeural` | the layers as the CPU baseline |
| `kompute` | the `Manager`, `Tensor`, `Algorithm`, `Sequence` API and `examples` |
| `GPUSorting` | OneSweep and DeviceRadixSort |
| `webgpu-samples` | `sample/bitonicSort`, `sample/timestampQuery` |
| `mesa_radix_sort` | `src/vulkan/runtime/radix_sort` (cloned from Fuchsia's mirror of Mesa; upstream Mesa has no such folder any more) |
| `wgpu` | `naga`, the compute examples |
