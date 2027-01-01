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

The Steam Deck could not start it at first: the prebuilt wgpu-native Linux library (v29.0.1.1) asks for `cosh` and `sinh` at `GLIBC_2.44`, the Deck has glibc 2.43 (`version GLIBC_2.44 not found`). `tool/elf_version` rewrites that need to `GLIBC_2.2.5` (the same functions) and the program runs; numbers below.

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

### The Steam Deck through wgpu (2027-01-01; the library started after `tool/elf_version`, see AGENTS; Mesa radv, integrated GPU; `tool/wgpu_spike` and `tool/measure`; the six package tests pass there too)
| case (median / p99 / p99.9 ms) | wgpu on the Deck | native Vulkan on the Deck | wgpu on the PC |
|---|---|---|---|
| round trip, 1 dispatch | 0.090 / 0.32 / 0.50 | 0.045 / 0.081 / 0.129 | 0.114 / 0.81 / 3.3 |
| 8 dispatches, one submission | 0.120 / 0.66 / 1.0 | 0.059 / 0.13 / 0.18 | 0.121 / 0.32 / 1.9 |
| 32 dispatches, one submission | 0.193 / 0.65 / 0.89 | 0.135 / 0.39 / 0.61 | 0.173 / 0.39 / 1.9 |
| 32 dispatches, 32 submissions | 1.446 / 3.2 / 5.4 | 0.602 / 0.96 / 1.17 | 0.888 / 3.1 / 4.1 |
| one round trip after 500 ms idle | 1.93 / 5.9 | 1.417 / 4.5 | 0.945 / 1.9 |

Primitives on the Deck (GPU time by timestamps): reduce of 4 M words 0.235 ms (17 800 M/s), scan of 4 M 1.29 ms (3 245 M/s), sort of 1 M pairs 15.6 ms (67 Mkeys/s) and of 4 M pairs 53 ms (79 Mkeys/s), against 1.10 ms and 3.4 ms on the PC: the sort is the kernel to tune there (about 14 times slower than the desktop GPU, where reduce is 5 times slower), so the Deck is the machine to measure its speed-ups on.

Real time mode on the Deck (wgpu, 1 000 blocks of a scan of one block, a miss is a latency over the period), keep warm off / every 0.25 ms:
| block, rate (period) | off: median / p99.9 / missed | keep warm 0.25 ms: median / p99.9 / missed |
|---|---|---|
| 64 at 96 kHz (0.67 ms) | 0.149 / 0.64 / 0 | 0.126 / 1.42 / 13 |
| 64 at 48 kHz (1.33 ms) | 0.244 / 1.70 / 1 | 0.148 / 0.84 / 0 |
| 128 at 48 kHz (2.67 ms) | 0.566 / 2.05 / 0 | 0.155 / 0.81 / 0 |
| 256 at 48 kHz (5.33 ms) | 1.588 / 2.12 / 0 | 0.141 / 0.96 / 0 |
| 512 at 48 kHz (10.7 ms) | 1.708 / 6.5 / 0 | 0.151 / 0.75 / 0 |

Reading: on the quiet Deck the tail is a fraction of the PC's (p99.9 under 1 ms warm against 2 to 5 ms), and keep warm pays from a period of about 1.3 ms and longer (the median latency drops 4 to 10 times, and the tail with it); at 0.67 ms the extra submissions of the warm job cost more than the idle, so it stays off there. wgpu adds about 0.045 ms to a round trip over native Vulkan and about 2.4 times to a chain of submissions; a native Vulkan backend is not needed for blocks of 64 samples at 48 kHz and longer, and at 64 samples and 96 kHz wgpu had no miss cold (0 of 1 000, latency p99.9 0.64 ms): decision taken, backend 1 stays wgpu, the native path is only for a kernel whose own time leaves no room.

### FFT, first GPU kernel against the fast CPU transform (`fft.odin`, 2027-01-01; one workgroup a transform in workgroup memory, radix 2 with a bit reversal, f32 interleaved, in place; PC: RTX 2070 SUPER, GPU time by timestamps; the CPU is the audio DSP library's single thread transform of this PC, AVX2 and AVX-512 kernels)
| n | CPU one transform | GPU batch 1 (GPU / wall) | batch 16 | batch 256 | batch 4 096 |
|---|---|---|---|---|---|
| 256 | 0.054 us (4 760 M points/s) | 5.8 us / 141 us | 5.8 us | 13 us (5 040 M/s) | 142 us (7 400 M/s) |
| 1 024 | 0.201 us (5 080 M/s) | 8.7 us / 124 us | 8.9 us | 49 us (5 360 M/s) | 670 us (6 260 M/s) |
| 2 048 | 0.633 us (3 240 M/s) | 13.5 us / 147 us | 13.7 us | 107 us (4 900 M/s) | 1 775 us (4 730 M/s) |

Reading: one core of the CPU does a transform of an audio block in 0.05 to 0.6 microseconds, which the GPU cannot beat as a service (its round trip is 0.12 ms, 200 to 2 000 times the transform); the GPU's radix 2 kernel at a full batch reaches the speed of one CPU core (4 700 to 7 400 M points/s), the memory bandwidth of the card allows about 28 000 M points/s for data that leaves and returns to memory, so a radix 4 or 8 kernel has about four times to gain and is still only worth it for batches of hundreds (many channels, many partitions of a convolution) or data that already lives on the GPU (a neural network stage, a renderer's texture). The single block FFT of an audio thread stays on the CPU; the GPU FFT is a building block for big partitioned convolution and batches.

Radix 4 passes (two stages a pass, 2027-01-01) took the full batch to 9 000 M points/s at 256 points (was 7 400), 7 900 at 1 024 (6 260) and 7 100 at 2 048 (4 730): 1.2 to 1.5 times. Ruled out by measuring (no change): a coalesced global load with the bit reversal done into shared memory, and a workgroup array of the transform's own size (16 KB is not what limits the occupancy). The kernel moves 126 GB/s of the card's 448, so what is left is in the passes themselves (twiddle loads from global memory on every butterfly, five barriers of 256 threads, shared memory bank conflicts at the strides 1, 4, 16, 64 ...): next radix 8 and 16 passes with the twiddles of a thread's group carried in registers, and a padded shared layout.

Ablations of the radix 4 kernel (1 024 points, batch 4 096, 0.53 ms): no barriers 0.53, no store 0.52 (the kernel is not memory bound), twiddles a constant 0.36, so the three twiddle reads of each group cost a third of the time. Taking one table value a group and deriving the others (W(2m)^j is the square of W(4m)^j, W(4m)^(j+m) is it times -i) gave 0.40 ms: 10 000 M points/s at 256, 10 200 at 1 024 and 9 500 at 2 048 points (7 900 before at 1 024), 2 to 3 times one core of the CPU transform. What is left is shared memory traffic and arithmetic: radix 8 (fewer passes) and a padded layout are next.

### Throughput mode (`tool/measure throughput`, `throughput.odin`, 2027-01-01, PC, wgpu; each job is a graph plus a 64 KB read back on the ring)
| job (GPU time alone) | 1 in flight | 2 | 4 | 4 jobs a submission | 16 jobs a submission |
|---|---|---|---|---|---|
| scan of 64 K words (0.013 ms) | 6 900 jobs/s | 10 100 | 13 900 | 27 700 | 57 900 (efficiency 0.77) |
| FFT 256 x 1 024 points (0.027 ms) | 7 100 | 10 400 | 11 300 | 20 100 | 33 600 (efficiency 0.90) |
| sort of 1 M pairs (0.92 ms) | 876 (0.80) | 899 | 899 (0.83) | | |

Reading: a job costs the CPU about 70 microseconds whatever it is (encode, submit, map, poll), so small jobs run at 7 000 to 14 000 a second however many are in flight (a second job in flight helps 1.5 times, more than two adds little) and the GPU is idle 80 percent of the time; what lifts them is putting several jobs in one submission (16 scans in one graph: 8.5 times the rate, 0.77 of what the GPU alone could do), at the price of latency (a batch comes back together). Big jobs (1 ms and up) are already at 0.8 of the GPU's rate with one in flight and gain nothing from more, only a longer wait per result (4 in flight: 4.2 ms latency against 1.0). So the rule for the library: the throughput mode batches jobs into one graph up to the latency the caller allows, and keeps two submissions in flight; deeper queues only add latency.

Where the 70 microseconds of a job go (scratch program timing each call; PC, wgpu, 2 in flight): encode the graph with its copy 18 to 22 us, `QueueSubmit` 32 us, the map call 0.6 us, and 76 to 95 us of waiting in `DevicePoll(wait = true)` for a job whose GPU time is 13 to 27 us. With the poll spinning (`DevicePoll(false)` in a loop) encode falls to 3.5 to 5.4 us and submit to 11.6 us (the blocking wait puts the thread to sleep and every call after the wake is slower) and the wait stays 83 to 89 us: the time from a submit to the driver saying it is done (about 80 us here, 25 us of it the driver's cost of a submission: 32 submissions cost 0.83 ms in native Vulkan) is not CPU work. Effect of spinning on the throughput test: scan 64 K 6 900 -> 11 500 jobs/s with one in flight, 10 100 -> 18 200 with two; FFT 7 100 -> 10 300 and 10 400 -> 14 300; batches of 16: 57 900 -> 59 900 and 33 600 -> 36 600; the latency of a block in real time mode median 0.126 -> 0.075 ms at 64 samples and 96 kHz, 0.45 instead of 0.80 at 256 samples and 48 kHz without keep warm; tails unchanged (the PC's own). `Ring` spins by default (`RingInit(..., spin = false)` blocks). So: batching hides the submit to done latency, spinning removes the wake up cost, and a native recorded command buffer could only save the encode (5 us spinning).

Batcher (`batcher.odin`, PC, spinning poll, 64 K scan / FFT 256 x 1024 results of 64 KB; a batch goes at once when nothing is in flight, else when full or its first job has waited the budget, 0.5 ms here; jobs the caller has waiting -> jobs/s, latency median add to result):
scan 1 -> 10 000 (0.083 ms), 4 -> 24 900 (0.14), 16 -> 38 800 (0.37), 64 -> 49 900 (0.76, up to 16 in a batch) and 47 700 (1.28, up to 64); FFT 1 -> 9 300 (0.091), 4 -> 18 200 (0.19), 16 -> 25 200 (0.58), 64 -> 27 500 (1.5). Against a fixed 16 to a submission (69 800 scan, 36 600 FFT, latency 0.39 ms): the batcher never waits for a count, so one waiting job costs what one in flight costs and a lone job has no batching latency, but under load its batches are about half of what is waiting (the other half is in flight), so it reaches 70 % of the hand made batch rate at the same waiting count, with a latency that grows with the queue the caller lets build. The caller's number of waiting jobs is the throughput / latency knob; the budget only matters when both batches in flight are busy.

Batcher on the Steam Deck (Mesa radv, spinning poll; the jobs of the PC table; run to run the Deck's clocks moved these numbers by up to 30 %, a first run had scan at 4 outstanding 11 400 and a second 15 900): scan 64 K (GPU 0.033 ms a job) at 4 / 16 / 64 waiting 16 000 / 19 400 / 23 100 jobs/s, latency 0.24 / 0.80 / 1.9 ms, against 16 000 (2 in flight) and 13 200 (4 in flight) for plain ring jobs and 25 800 for a fixed 16 to a submission; FFT 256 x 1024 (GPU 0.074 ms a job, the Deck is GPU bound there) at 4 / 16 / 64 waiting 7 300 / 8 200 / 10 000 against 9 800 for plain ring jobs at 2 or 4 in flight and 11 900 for a fixed 16 to a submission. Batches in flight 2, 3 and 4 differ by under 5 % on the Deck and on the PC (deeper only adds latency; the default stays 2). Conclusion: a job whose GPU time is well under the submit cost (scan here, the audio block sized ones on the PC) gains from the batcher (PC up to 2.4 x, Deck 1.4 x at 64 waiting); a job of 75 microseconds or more is GPU bound on the Deck, where plain in flight jobs are as fast and have no batching latency, so use `ThroughputRun`'s ring directly for them.

Batcher, second version (PC, same jobs): two changes after the first Deck run showed it 25 to 30 % slower than plain in flight jobs at two to four waiting (FFT 7 300 against 9 800 jobs/s). Cause: with an idle GPU all collected jobs went as one batch, so one batch was in flight and the GPU idled while its results were read and the next batch sent; now the collected jobs are divided among the free slots (two waiting jobs, two free slots: two batches of one). And a budget of 0.5 ms held jobs back at few waiting without gaining at many (0 and 0.5 ms measured equal at 16 and 64 waiting on the PC and the Deck before the split), so the budget default is 0 (send at once when a slot is free). Jobs/s and median latency at 2 / 4 / 8 / 16 / 64 waiting: scan 19 100 (0.09 ms) / 27 900 (0.13) / 39 000 (0.18) / 49 700 (0.30) / 54 400 (0.76), against plain 2 in flight 21 500 and 16 to a submission 69 400; FFT 15 600 (0.11) / 19 900 (0.18) / 24 900 (0.30) / 27 200 (0.55) / 28 300 (1.5), against plain 17 100 and 36 800. So the batcher is within 10 % of plain jobs at two waiting and 1.2 to 2.3 x faster from four. Steam Deck, second version (jobs/s, median latency at 2 / 4 / 8 / 16 / 64 waiting): scan 17 900 (0.10 ms) / 21 600 (0.17) / 23 200 (0.33) / 22 800 (0.67) / 23 600 (1.9), against plain 2 in flight 19 300, 4 in flight 19 600 and 16 to a submission 25 800; FFT 10 600 (0.18) / 11 200 (0.34) / 11 500 (0.67) / 11 600 (1.3) / 11 600 (3.9), against plain 9 300 (2 in flight), 8 600 (4) and 12 000 (16 to a submission). So on the Deck the batcher is 7 % under plain jobs at two waiting for scan, 14 % over for FFT, and from four waiting 10 to 30 % over, within 10 % of the hand made batch of 16; it saturates at four to eight waiting there, so more waiting only adds latency (the Deck's GPU is the limit: FFT 0.074 ms a job). The Deck figures of the first version above are superseded.

Results that stay on the GPU (`Batcher` with `result_bytes` 0, PC; a job whose output the next job reads; completion by the queue's work done callback, no copy and no map): jobs/s and median latency at 2 / 4 / 16 / 64 waiting: scan 22 900 (0.077 ms) / 37 900 (0.083) / 70 800 (0.20) / 75 500 (0.49), against 19 100 / 27 900 / 49 700 / 54 400 with the copy out; FFT 18 500 (0.094) / 23 800 (0.14) / 32 800 (0.45) / 33 800 (1.2), against 15 600 / 19 900 / 27 200 / 28 300. So the copy and map of a result cost 20 to 40 % of a small job's time; a chain that reads back only its last result should read it through a ring of its own.

Matrix multiply (`matmul.odin`, PC, f32, bias and Relu fused, `tool/measure matmul`): a first version with 4 x 4 outputs a thread kept in a 16 element array (`acc[i * 4 + j]`) reached 248 GFLOP/s at 2048 cubed, 3 % of the peak (0.27 ms for 128 cubed: the array went to slow local memory); the second, 64 x 64 tiles, 4 x 4 outputs a thread held as four vec4 accumulators, the B tile stored as vec4 so a thread reads its four columns in one go, reached 140 / 658 / 1 656 / 2 045 / 2 496 GFLOP/s at 128 / 256 / 512 / 1024 / 2048 cubed (GPU time, 0.030 ms for 128 cubed), 10 times the first and 28 % of the adapter's f32 peak. Layer shapes: 64 x 1024 x 1024 0.190 ms (708 GFLOP/s), 1 x 1024 x 1024 0.160 ms (26 GB/s: the tile kernel is the wrong shape for a single row, a GEMV kernel is the next item). The whole call is 0.12 ms longer by the wall clock than by the GPU clock at small sizes (submit and wait, as everywhere here), so a layer stack belongs in one graph and one submission.

GEMV (`gemv.odin`, PC, m of 1 to 8, bias and Relu fused, GB/s of weights read by the GPU clock, the tile kernel of `matmul.odin` beside it): 1 x 256 x 256 37 (tile 7), 1 x 1024 x 1024 220 (27), 1 x 4096 x 4096 290 (63), 1 x 512 x 2048 210 (14), 1 x 2048 x 512 225 (47), 4 x 1024 x 1024 202 (26), 8 x 1024 x 1024 154 (25), 8 x 4096 x 4096 232 (63): 5 to 15 times the tile kernel, 0.019 ms for a 1024 wide layer (0.0072 for 256), at most 65 % of the 448 GB/s of the adapter. The wall clock adds 0.11 ms a call (the submit and the wait: a layer stack in one graph pays it once; a 3 layer network of 1024 is 0.06 ms of GPU work and 0.13 ms of round trip, against RTNeural's CPU time for the same layers in the audio DSP library, not measured here). The design: a workgroup is 32 columns by 8 slices of k so 32 neighbours read one weight row coalesced, k is cut in chunks over the grid's second axis to reach 256 workgroups (a 1024 wide layer is only 32 column groups), the partial sums go to a buffer and a second dispatch (one more 2.5 microseconds) adds them with the bias and the activation. Rows 1 to 4 and 5 to 8 are two vec4 accumulators, so m of 1 costs the same as 4.

## Open (each becomes a measurement in `TODO.md`)
1. (answered on the PC above, the Deck waits for a library that starts there) How fast is a round trip through `vendor:wgpu` on this PC and on the Steam Deck: submit one small kernel, read 1 KB back, median and 99.9th percentile, with the GPU warm and after an idle? Against a native Vulkan path of the same kernel.
2. (answered: one submission is cheap, 2 to 2.5 microseconds a dispatch, 25 microseconds a submission) Does `wgpu` re-encode a command list each time (no pre recorded compute)? How much is that for a chain of 8 and of 32 kernels?
3. (polling with wait is the same 0.11 ms as submit alone: the map adds about 0.01 ms; the browser is not measured) Is `mapAsync` readback polling (`wgpuDevicePoll`) as fast as a fence wait, and what does the browser give?
4. The deadline of the realtime mode: blocks of 64, 128, 256, 512 samples at 48 kHz against the measured round trip and its tail.
5. Cooperative matrix through WebGPU: is the subgroup matrix extension there in `wgpu-native`, else a shared memory tiled matmul is the portable kernel and the cooperative one a native path later.
6. Integration with `rendering`: a buffer shared with the renderer (lights, particles, skinning) without a copy, or through a texture; what `wgpu` and Karl2D (D3D11, GL) can share.
7. The shader source of the native path: WGSL translated by Naga, or Slang from its own source.
