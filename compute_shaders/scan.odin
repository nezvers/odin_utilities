#+build !js
package compute

// Exclusive prefix sum of n u32 (wrapping): output[i] = input[0] + ... + input[i - 1]. Reduce then scan: each level scans its blocks of
// 512 and writes the block totals, the top level is one block, then the scanned totals are added back down level by level. `output`
// must not be `input` (a buffer cannot be read and written by one dispatch).

Scan :: struct {
    output:  [LEVELS_MAX]Buffer, // output[0] is the caller's
    sums:    [LEVELS_MAX]Buffer,
    params:  [LEVELS_MAX]Buffer,
    scans:   [LEVELS_MAX]Step,
    adds:    [LEVELS_MAX]Step,
    levels:  int,
}

ScanInit :: proc(d: ^Device, s: ^Scan, p: Primitives, input: Buffer, output: Buffer, n: int) -> bool {
    assert(u64(n) * 4 <= input.size && u64(n) * 4 <= output.size && input.handle != output.handle)
    s^ = {}
    counts, levels := levelCounts(n)
    s.levels = levels
    s.output[0] = output
    source := input
    for l in 0 ..< levels {
        ok: bool
        if l > 0 {
            s.output[l], ok = BufferInit(d, u64(counts[l]) * 4)
            if !ok { ScanFinit(s); return false }
        }
        s.sums[l], ok = BufferInit(d, u64(max(counts[l + 1], 4)) * 4)
        if !ok { ScanFinit(s); return false }
        s.params[l], ok = paramsMake(d, counts[l])
        if !ok { ScanFinit(s); return false }
        if !StepInit(d, &s.scans[l], p.scan, {source, s.output[l], s.sums[l], s.params[l]}, u32(counts[l + 1])) { ScanFinit(s); return false }
        source = s.sums[l]
    }
    for l in 0 ..< levels - 1 {
        if !StepInit(d, &s.adds[l], p.offsets, {s.output[l], s.output[l + 1], s.params[l]}, u32((counts[l] + 255) / 256)) { ScanFinit(s); return false }
    }
    return true
}

ScanFinit :: proc(s: ^Scan) {
    for l in 0 ..< LEVELS_MAX {
        StepFinit(&s.scans[l])
        StepFinit(&s.adds[l])
        if l > 0 { BufferFinit(&s.output[l]) }
        BufferFinit(&s.sums[l])
        BufferFinit(&s.params[l])
    }
    s^ = {}
}

// Appends the steps to `g` in the order they must run. False when `g` has no room.
ScanAdd :: proc(g: ^Graph, s: Scan) -> bool {
    for l in 0 ..< s.levels {
        if !GraphAdd(g, s.scans[l]) { return false }
    }
    for l := s.levels - 2; l >= 0; l -= 1 {
        if !GraphAdd(g, s.adds[l]) { return false }
    }
    return true
}

ScanExclusiveCpu :: proc(input: []u32, output: []u32) {
    assert(len(output) >= len(input))
    sum: u32
    for x, i in input {
        output[i] = sum
        sum += x
    }
}
