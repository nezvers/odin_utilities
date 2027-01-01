#+build !js
package compute

// Radix sort of u32 keys with a u32 value each (`SortPairs`; sort indices to get an argsort), stable, least significant digit first,
// 4 bits a pass. A pass is three parts, as in the classic GPU radix sorts: every tile of 512 keys counts its digits (`count`), the counts
// of all tiles are scanned bin major (`Scan`, so the offset of digit d in tile t is the number of smaller digits everywhere plus the
// digit d in earlier tiles), and `scatter` writes each key to that offset plus its rank inside the tile. Ranks inside a tile are
// stable because every thread owns four consecutive keys. The passes ping pong between the caller's buffers and a second pair, so an
// even number of passes (`key_bits` 8, 16, 24 or 32) ends in the caller's buffers.

SORT_TILE :: 512
SORT_BINS :: 16
SORT_PASSES_MAX :: 8
SORT_TILES_MAX :: 65535 // one dispatch dimension: up to 33.5 million keys

SortKernels :: struct {
    count:   Kernel, // keys (read), histogram (read_write), params (read)
    scatter: Kernel, // keys in, values in, offsets (read), keys out, values out (read_write), params (read)
}

SortKernelsInit :: proc(d: ^Device, k: ^SortKernels) -> bool {
    assert(d.caps.max_invocations >= 128 && d.caps.max_workgroup_memory >= 2048 * 4, "the adapter is too small for the sort")
    ok := KernelInit(d, &k.count, SORT_COUNT_WGSL, "main", {.Read, .Read_Write, .Read})
    ok &&= KernelInit(d, &k.scatter, SORT_SCATTER_WGSL, "main", {.Read, .Read, .Read, .Read_Write, .Read_Write, .Read})
    if !ok { SortKernelsFinit(k) }
    return ok
}

SortKernelsFinit :: proc(k: ^SortKernels) {
    KernelFinit(&k.count)
    KernelFinit(&k.scatter)
}

SortPairs :: struct {
    temp_keys, temp_values: Buffer,
    histogram, offsets:     Buffer,
    params:                 [SORT_PASSES_MAX]Buffer,
    counts, scatters:       [SORT_PASSES_MAX]Step,
    scan:                   Scan,
    passes:                 int,
}

// `keys` and `values` (n words each, the caller's, also the result: sorted by the low `key_bits` bits of the keys). Made once for an n.
SortPairsInit :: proc(d: ^Device, s: ^SortPairs, p: Primitives, k: SortKernels, keys, values: Buffer, n: int, key_bits: int = 32) -> bool {
    assert(key_bits % 8 == 0 && key_bits > 0 && key_bits <= 32, "key_bits is 8, 16, 24 or 32 (an even number of passes)")
    tiles := (n + SORT_TILE - 1) / SORT_TILE
    assert(n > 0 && tiles <= SORT_TILES_MAX && u64(n) * 4 <= keys.size && u64(n) * 4 <= values.size)
    s^ = {}
    s.passes = key_bits / 4
    bytes := u64(n) * 4
    ok: bool
    s.temp_keys, ok = BufferInit(d, bytes)
    ok &&= b2(&s.temp_values, d, bytes)
    ok &&= b2(&s.histogram, d, u64(tiles * SORT_BINS) * 4)
    ok &&= b2(&s.offsets, d, u64(tiles * SORT_BINS) * 4)
    if !ok { SortPairsFinit(s); return false }
    if !ScanInit(d, &s.scan, p, s.histogram, s.offsets, tiles * SORT_BINS) { SortPairsFinit(s); return false }
    for pass in 0 ..< s.passes {
        words := [4]u32{u32(n), u32(pass * 4), u32(tiles), 0}
        s.params[pass], ok = BufferInit(d, 16)
        if !ok { SortPairsFinit(s); return false }
        BufferWriteSlice(d, s.params[pass], 0, words[:])
        in_keys, in_values, out_keys, out_values := keys, values, s.temp_keys, s.temp_values
        if pass % 2 == 1 { in_keys, in_values, out_keys, out_values = out_keys, out_values, in_keys, in_values }
        ok = StepInit(d, &s.counts[pass], k.count, {in_keys, s.histogram, s.params[pass]}, u32(tiles))
        ok &&= StepInit(d, &s.scatters[pass], k.scatter, {in_keys, in_values, s.offsets, out_keys, out_values, s.params[pass]}, u32(tiles))
        if !ok { SortPairsFinit(s); return false }
    }
    return true
}

@(private)
b2 :: proc(b: ^Buffer, d: ^Device, size: u64) -> (ok: bool) {
    b^, ok = BufferInit(d, size)
    return
}

SortPairsFinit :: proc(s: ^SortPairs) {
    for pass in 0 ..< SORT_PASSES_MAX {
        StepFinit(&s.counts[pass])
        StepFinit(&s.scatters[pass])
        BufferFinit(&s.params[pass])
    }
    ScanFinit(&s.scan)
    BufferFinit(&s.temp_keys)
    BufferFinit(&s.temp_values)
    BufferFinit(&s.histogram)
    BufferFinit(&s.offsets)
    s^ = {}
}

// The steps a graph needs for this sort.
SortPairsSteps :: proc(s: SortPairs) -> int {
    return s.passes * (2 + 2 * s.scan.levels - 1)
}

SortPairsAdd :: proc(g: ^Graph, s: SortPairs) -> bool {
    for pass in 0 ..< s.passes {
        if !GraphAdd(g, s.counts[pass]) || !ScanAdd(g, s.scan) || !GraphAdd(g, s.scatters[pass]) { return false }
    }
    return true
}

// The same sort on the CPU (stable, 4 bits a pass, the scratch slices are the caller's): the reference and the fallback.
SortPairsCpu :: proc(keys, values, scratch_keys, scratch_values: []u32, key_bits: int = 32) {
    n := len(keys)
    assert(len(values) == n && len(scratch_keys) >= n && len(scratch_values) >= n && key_bits % 8 == 0)
    in_keys, in_values, out_keys, out_values := keys, values, scratch_keys[:n], scratch_values[:n]
    for pass in 0 ..< key_bits / 4 {
        shift := u32(pass * 4)
        counts: [SORT_BINS + 1]int
        for key in in_keys { counts[int((key >> shift) & 15) + 1] += 1 }
        for b in 1 ..= SORT_BINS { counts[b] += counts[b - 1] }
        for key, i in in_keys {
            digit := int((key >> shift) & 15)
            out_keys[counts[digit]], out_values[counts[digit]] = key, in_values[i]
            counts[digit] += 1
        }
        in_keys, out_keys = out_keys, in_keys
        in_values, out_values = out_values, in_values
    }
}

// Shared by the two kernels. A thread owns four consecutive keys and counts their digits packed, 4 bits a bin in two words (a count is
// at most 4), so nothing is indexed by a digit in registers. The counts go to shared memory as a 16 bin by 128 thread matrix, and
// every bin's column of 128 is scanned by eight threads (16 entries each, then the eight partial sums): 16 + 7 + 16 steps instead of
// 128 on one thread. A slot is padded by one word every 16 entries so the eight chunks of a bin sit in different banks.
@(private)
SORT_COMMON_WGSL :: `
struct Params { n: u32, shift: u32, tiles: u32, pad: u32 }
var<workgroup> sm: array<u32, 2176>;
var<workgroup> psum: array<u32, 128>;
fn slot(bin: u32, t: u32) -> u32 { return bin * 136u + t + (t >> 4u); }
fn inc(d: u32, valid: bool) -> vec2<u32> {
    let one = select(0u, 1u, valid);
    let sh = (d & 7u) * 4u;
    return vec2<u32>(select(0u, one << sh, d < 8u), select(one << sh, 0u, d < 8u));
}
fn bin_count(w: vec2<u32>, b: u32) -> u32 { return (select(w.y, w.x, b < 8u) >> ((b & 7u) * 4u)) & 15u; }
`

@(private)
SORT_COUNT_WGSL :: SORT_COMMON_WGSL + `
@group(0) @binding(0) var<storage, read> keys: array<u32>;
@group(0) @binding(1) var<storage, read_write> histogram: array<u32>;
@group(0) @binding(2) var<storage, read> p: Params;
@compute @workgroup_size(128)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let t = lid.x;
    let base = wid.x * 512u + t * 4u;
    let v0 = base < p.n; let v1 = base + 1u < p.n; let v2 = base + 2u < p.n; let v3 = base + 3u < p.n;
    let d0 = (select(0u, keys[base], v0) >> p.shift) & 15u;
    let d1 = (select(0u, keys[base + 1u], v1) >> p.shift) & 15u;
    let d2 = (select(0u, keys[base + 2u], v2) >> p.shift) & 15u;
    let d3 = (select(0u, keys[base + 3u], v3) >> p.shift) & 15u;
    let w = inc(d0, v0) + inc(d1, v1) + inc(d2, v2) + inc(d3, v3);
    for (var b = 0u; b < 16u; b++) { sm[slot(b, t)] = bin_count(w, b); }
    workgroupBarrier();
    let bin = t >> 3u;
    let part = t & 7u;
    var run = 0u;
    for (var j = 0u; j < 16u; j++) { run += sm[slot(bin, part * 16u + j)]; }
    psum[t] = run;
    workgroupBarrier();
    if (part == 7u) {
        var total = run;
        for (var q = 0u; q < 7u; q++) { total += psum[bin * 8u + q]; }
        histogram[bin * p.tiles + wid.x] = total;
    }
}
`

@(private)
SORT_SCATTER_WGSL :: SORT_COMMON_WGSL + `
@group(0) @binding(0) var<storage, read> keys_in: array<u32>;
@group(0) @binding(1) var<storage, read> values_in: array<u32>;
@group(0) @binding(2) var<storage, read> offsets: array<u32>;
@group(0) @binding(3) var<storage, read_write> keys_out: array<u32>;
@group(0) @binding(4) var<storage, read_write> values_out: array<u32>;
@group(0) @binding(5) var<storage, read> p: Params;
@compute @workgroup_size(128)
fn main(@builtin(local_invocation_id) lid: vec3<u32>, @builtin(workgroup_id) wid: vec3<u32>) {
    let t = lid.x;
    let base = wid.x * 512u + t * 4u;
    let v0 = base < p.n; let v1 = base + 1u < p.n; let v2 = base + 2u < p.n; let v3 = base + 3u < p.n;
    let k0 = select(0u, keys_in[base], v0);
    let k1 = select(0u, keys_in[base + 1u], v1);
    let k2 = select(0u, keys_in[base + 2u], v2);
    let k3 = select(0u, keys_in[base + 3u], v3);
    let d0 = (k0 >> p.shift) & 15u; let d1 = (k1 >> p.shift) & 15u; let d2 = (k2 >> p.shift) & 15u; let d3 = (k3 >> p.shift) & 15u;
    let w = inc(d0, v0) + inc(d1, v1) + inc(d2, v2) + inc(d3, v3);
    for (var b = 0u; b < 16u; b++) { sm[slot(b, t)] = bin_count(w, b); }
    workgroupBarrier();
    let bin = t >> 3u;
    let part = t & 7u;
    var run = 0u;
    for (var j = 0u; j < 16u; j++) { run += sm[slot(bin, part * 16u + j)]; }
    psum[t] = run;
    workgroupBarrier();
    var acc = 0u;
    for (var q = 0u; q < part; q++) { acc += psum[bin * 8u + q]; }
    for (var j = 0u; j < 16u; j++) {
        let idx = slot(bin, part * 16u + j);
        let v = sm[idx];
        sm[idx] = acc;
        acc += v;
    }
    workgroupBarrier();
    // Rank among my own keys of the same digit, then the tile's offset for the digit and the threads before me.
    let r1 = select(0u, 1u, d1 == d0 && v0);
    let r2 = select(0u, 1u, d2 == d0 && v0) + select(0u, 1u, d2 == d1 && v1);
    let r3 = select(0u, 1u, d3 == d0 && v0) + select(0u, 1u, d3 == d1 && v1) + select(0u, 1u, d3 == d2 && v2);
    if (v0) {
        let dest = offsets[d0 * p.tiles + wid.x] + sm[slot(d0, t)];
        keys_out[dest] = k0; values_out[dest] = values_in[base];
    }
    if (v1) {
        let dest = offsets[d1 * p.tiles + wid.x] + sm[slot(d1, t)] + r1;
        keys_out[dest] = k1; values_out[dest] = values_in[base + 1u];
    }
    if (v2) {
        let dest = offsets[d2 * p.tiles + wid.x] + sm[slot(d2, t)] + r2;
        keys_out[dest] = k2; values_out[dest] = values_in[base + 2u];
    }
    if (v3) {
        let dest = offsets[d3 * p.tiles + wid.x] + sm[slot(d3, t)] + r3;
        keys_out[dest] = k3; values_out[dest] = values_in[base + 3u];
    }
}
`
