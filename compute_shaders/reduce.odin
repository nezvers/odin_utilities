#+build !js
package compute

// Sum of n u32 (wrapping), in levels of blocks of 512. Fixed at init: the input buffer and n are part of the recorded steps, so the
// steps are added to a `Graph` once and replayed. The result is one word in `ReduceResult`.

Reduce :: struct {
    sums:   [LEVELS_MAX]Buffer,
    params: [LEVELS_MAX]Buffer,
    steps:  [LEVELS_MAX]Step,
    levels: int,
}

ReduceInit :: proc(d: ^Device, r: ^Reduce, p: Primitives, input: Buffer, n: int) -> bool {
    assert(u64(n) * 4 <= input.size)
    r^ = {}
    counts, levels := levelCounts(n)
    r.levels = levels
    source := input
    for l in 0 ..< levels {
        ok: bool
        r.sums[l], ok = BufferInit(d, u64(max(counts[l + 1], 4)) * 4)
        if !ok { ReduceFinit(r); return false }
        r.params[l], ok = paramsMake(d, counts[l])
        if !ok { ReduceFinit(r); return false }
        if !StepInit(d, &r.steps[l], p.reduce, {source, r.sums[l], r.params[l]}, u32(counts[l + 1])) { ReduceFinit(r); return false }
        source = r.sums[l]
    }
    return true
}

ReduceFinit :: proc(r: ^Reduce) {
    for l in 0 ..< LEVELS_MAX {
        StepFinit(&r.steps[l])
        BufferFinit(&r.sums[l])
        BufferFinit(&r.params[l])
    }
    r^ = {}
}

// Appends the steps to `g`. False when `g` has no room (then it holds some of them: clear it).
ReduceAdd :: proc(g: ^Graph, r: Reduce) -> bool {
    for l in 0 ..< r.levels {
        if !GraphAdd(g, r.steps[l]) { return false }
    }
    return true
}

ReduceResult :: proc(r: Reduce) -> Buffer {
    return r.sums[r.levels - 1]
}

ReduceCpu :: proc(data: []u32) -> (sum: u32) {
    for x in data { sum += x }
    return
}
