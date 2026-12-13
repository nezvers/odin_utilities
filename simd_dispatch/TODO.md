# simd_dispatch

Tasks; a task starts with `(high)`, `(medium)` (the default) or `(low)`; tick it when it is done, verified and committed.

## From the reading of simdutf8 (`references/simdutf8`)
- [x] Text kernels (`text.odin`, `text_vector.odin`, `text_vector_x86.odin`; GB/s on 1 MB, 9950X, `odin run simd_dispatch/tool/info -o:speed -- --bench`, SSE2 / SSSE3 / AVX2 / AVX-512 / scalar):
      `AsciiPrefix` 70 / 71 / 131 / 173 / 39, `IndexOfByte` 66 / 65 / 127 / 174 / 22, `RuneCount` 40 / 40 / 79 / 150 / 8, `Utf8Valid` on ASCII 40 / 74 / 75 / 75 / 40 and on mixed text with
      accents and CJK 5.7 / 21.9 / 25.3 / 25.3 / 5.7 (the lookup method with a byte shuffle: SSSE3, NEON and SIMD128 have it). `AsciiRun`, `IndexOfAny`, `ScanText`, `Utf8ValidUpTo`,
      `Utf8Next` (the maximal subpart rule), `Utf8TrimPartial`, `Utf8Clean`. Tests: every kernel of every level against the scalar one on 6000 random texts with damage (stray and cut
      bytes, the edges of the ranges), the standard library as the judge of validity, every length and position of the byte that ends a run, the examples of Unicode table 3-8, cuts of a
      stream, and everything again at `-o:none`, `-o:minimal`, `-o:speed`. The pitfall of the research showed up as written: a `load32` helper without the target feature lost the upper
      half of a 256 bit value at `-o:none`; every wide kernel loads inline now. Not done: the 32 byte ASCII skip inside the validator (AVX2 on ASCII is 75, the same as SSSE3).
- [x] The AVX-512 throttling rule: `Feature.AVX512VBMI2` (CPUID 7 ecx bit 6, with AVX512BF16 and AVX-VNNI from subleaf 1), `Cpu.throttles` (Intel with AVX-512 and no VBMI2: Skylake-X, Cascade Lake; AMD and Ice Lake and later are not), `Policy.allow_throttling` (false by default): on such a CPU a client that asks for "the best" gets AVX2 (reason THROTTLES), only a client that names AVX-512 gets it. Tested on synthetic records of Skylake-X, Ice Lake, Zen 4, an AMD CPU with the same features and an unknown vendor. Not measured on a real Skylake-X (the dev machine is a Zen 5): the rule is simdutf8's
- [x] A prefetch hint, measured: `DotAvx2Prefetch` (the example) against `DotAvx2` on 64 MB: 74 GB/s with the hint, 80 to 86 without (three runs: 5 to 12 percent slower with it) on the Zen 5; the hardware prefetcher does the work. No kernel of the library has one; a measurement on an Intel CPU where simdutf8 found a gain would change that (the tool is `odin run simd_dispatch/tool/info -o:speed -- --bench`)
- [x] `BuildCovers(level)`: does the build itself run the level (`-microarch:native` targets it: its kernels need no `enable_target_feature` and no run time check); simdutf8 does the same (the run time selection is off when the build targets the wide level). README says so

## From the reading of ghostty (`references/ghostty/src/simd`)
- [x] `IndexOfByte` and `IndexOfAny` (see the text kernels above: 4 byte set, 16, 32 and 64 byte steps, move mask and count trailing zeros)
- [x] `ScanText(bytes, stop)`: where `stop` is first and whether everything before it is ASCII, in one pass (SIMD at 16, 32, 64 bytes)
- [x] `RuneWidthRanges` is not needed: the width comes from the two stage table of `unicode_data` (two array reads; measured faster than the chain of ranges, and exact by construction from the Unicode files). The range vector kernel of ghostty would only pay for a table too big for the cache
- [x] `LanesOf(level, T)`: twice the native vector for a hot loop (two registers an iteration)
- [x] The maximal subpart decoder as a library piece: `Utf8Next`, `Utf8TrimPartial`, `Utf8Clean` (`vector_font`, `immediate_ui` and the cell screen move to it next)
- [x] A benchmark convention: `odin run simd_dispatch/tool/gen -- <folder> [megabytes]` writes `ascii.txt`, `mixed.txt` and `damaged.txt` from a fixed seed, `odin run simd_dispatch/tool/info -o:speed -- --bench --data <folder>` reads them, so two revisions run the same bytes and the generator is not measured

## The library
- [x] The data cache sizes in `Cpu.caches` (CPUID 4 / 0x8000001D / the old AMD leaves), `CacheOverride` and `SIMD_L1D_KB` / `SIMD_L2_KB` / `SIMD_L3_KB`, for the libraries that choose block sizes from the machine: for tuning tables of adaptive algorithm choice
- [x] Kernels with a measured range of sizes: `TableSetRange(table, level, kernel, min_size, max_size)`, `TablePickSized`, `ManagerSelectSized` (AVX-512 for 8192 points and under, AVX2 above)
- [x] Features that are not levels: `CpuHas`, `CpuAddFeatures`, F16C, AVX-VNNI, AVX512VNNI, VBMI, VBMI2, BF16 detected on x86; NEON_DOTPROD, SVE and FP16 are in the list and are not detected (no portable way to ask: a program that asked the operating system says so with `CpuAddFeatures`)
- [x] A test run per level: `odin run tool/test -- --levels [packages]` builds the test program of every package that uses `simd_dispatch` once and runs it with `SIMD_LEVEL` = scalar, sse2, sse4.2, avx, avx2, avx512 (a level above the CPU runs its best)
- [x] A real old CPU, done 2026-12-01 on the Core i7 Q 720 (Nehalem, SSE4.2, no AVX; 1.6 GHz): `odin run tool/test -- --levels simd_dispatch vector_font` passes (simd 23 tests, font 34, at every level from scalar to avx512; the levels above SSE4.2 run their best there), and `odin run simd_dispatch/tool/info -o:speed -- --bench` gives (GB/s on 1 MB, SSE2 / SSSE3 / SSE4.2 / scalar): `AsciiPrefix` 12.4 / 12.6 / 12.2 / 7.2, `IndexOfByte` 10.8 / 10.9 / 9.3 / 4.6, `RuneCount` 8.5 / 8.5 / 8.5 / 2.2, `Utf8Valid` on ASCII 7.4 / 12.3 / 12.3 / 7.3 and on mixed text 0.9 / 4.4 / 4.4 / 0.9 (the byte shuffle of SSSE3 is what makes the validator 4.9 times faster, as on the 9950X); the dot product of 4096 floats 6790 ns scalar, 1806 ns SSE2 (3.76 times). `AsciiPrefix` and `IndexOfByte` are slightly slower at SSE4.2 than at SSE2 there (12.2 against 12.4, 9.3 against 10.8): not looked at. Not run there: `immediate_ui` (needs the window libraries).
