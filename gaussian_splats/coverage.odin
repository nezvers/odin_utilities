package splats

// How much of a chunk's surface its first splats cover (null3D `coverage.ts`). A chunk keeps its splats most important first, and a coarse
// level draws a prefix of them. A prefix that still covers the surface needs no help (a dense cloud whose splats overlap); a prefix that
// leaves holes (a scan's ground of small flat splats) grows its splats until they cover the holes again. So the growth of a prefix is
// sqrt(1 / share), where share is the part of the whole chunk's covered cells that the prefix covers, instead of the area estimate
// sqrt(count / prefix) that over-grows an overlapping cloud into a blur.
//
// The chunk is seen from three directions, along each axis, through a grid of cells the size of its middle splat. Every splat hides the cells
// under its projected ellipse by its own Gaussian; a cell counts as covered once the splats over it hide half of what lies behind. The share
// is recorded at prefix lengths that shrink by sqrt(2) each step. The table of touched cells is the caller's (`CoverageScratch`).
//
// Limits: a splat reaches at most COVERAGE_REACH cells either side of its centre; a full table counts new cells as covered (which only
// lowers the growth); the share is measured once, from the chunk's own splats, not for a view.

import "core:math"
import "core:slice"

COVERAGE_STEPS :: 48        // prefix lengths from the whole chunk down to one splat: enough for 2^23 splats
COVERAGE_REACH :: 16        // cells a splat reaches either side of its centre, at most
COVERAGE_COVERED :: 0.5     // share of what lies behind a cell that must be hidden for it to count as covered
COVERAGE_FAINTEST :: 1.0 / 255.0
COVERAGE_CELLS :: 65536     // cells of one axis of the grid, at most
COVERAGE_MAX_GROWTH :: 3.0  // so a chunk far away never draws as a few big blobs
COVERAGE_TABLE_MAX :: 1 << 22
SQRT_TWO_PI :: f32(2.5066282746310002)

CoverageScratch :: struct {
    keys:  []u64, // the cells that were touched (0 = free)
    clear: []f32, // what is left visible behind each of them
    sizes: []f32, // one number per splat of the biggest chunk, to find the middle splat
}

// The size of the table for a chunk of `count` splats (a power of two).
CoverageTableSize :: proc(count: int) -> int {
    want: int = 1024
    for want < count * 16 && want < COVERAGE_TABLE_MAX {
        want *= 2
    }
    return want
}

// The prefix length that step `k` of the shares measures.
CoveragePrefix :: proc(count, k: int) -> int {
    return max(1, int(math.ceil(f64(count) / math.pow(2, f64(k) / 2))))
}

// The share of the chunk's covered cells that its first `kept` splats cover, read between the recorded steps. `steps` is how many were
// written for the chunk (0 = never measured: the answer is then 1, no growth help).
CoverageAt :: proc(shares: []f32, steps, count, kept: int) -> f32 {
    if kept >= count || steps < 2 {
        return 1
    }
    step: f32 = min(2 * math.log2(f32(count) / f32(max(kept, 1))), f32(steps - 1))
    low: int = int(math.floor(step))
    high: int = min(low + 1, steps - 1)
    t: f32 = step - f32(low)
    return shares[low] * (1 - t) + shares[high] * t
}

@(private = "file")
coverageHash :: proc(x, y, z: int) -> u32 {
    return (u32(x) * 73856093) ~ (u32(y) * 19349663) ~ (u32(z) * 83492791)
}

// Measures one chunk: `splats` are its splats in importance order, `centre` and `radius` its sphere. Writes `shares` (COVERAGE_STEPS long) and
// returns how many steps are meaningful. `scratch.keys` and `scratch.clear` need CoverageTableSize(len(splats)) entries, `scratch.sizes` len(splats).
ChunkCoverage :: proc(splats: []Splat, centre: [3]f32, radius: f32, scratch: CoverageScratch, shares: []f32) -> int {
    count: int = len(splats)
    steps: int = int(math.floor(2 * math.log2(f32(count)))) + 1 if count > 1 else 1
    steps = min(steps, COVERAGE_STEPS)
    for k in 0 ..< steps {
        shares[k] = 1
    }
    if count < 2 {
        return steps
    }
    capacity: int = CoverageTableSize(count)
    assert(len(scratch.keys) >= capacity && len(scratch.clear) >= capacity && len(scratch.sizes) >= count)
    mask: int = capacity - 1
    // a cell about the size of the chunk's middle splat
    largest: f32 = 0
    for s, i in splats {
        v: [3]f32 = SplatScales(s)
        scratch.sizes[i] = math.sqrt(max(v[0] * v[1], v[1] * v[2], v[0] * v[2]))
        largest = max(largest, v[0], v[1], v[2])
    }
    sizes: []f32 = scratch.sizes[:count]
    slice.sort(sizes)
    span: f32 = 2 * (radius + 2 * largest) + 1e-6
    cell: f32 = max(sizes[count >> 1], span / f32(COVERAGE_CELLS - 1), 1e-9)
    origin: [3]f32 = centre - span / 2
    for i in 0 ..< capacity {
        scratch.keys[i] = 0
        scratch.clear[i] = 1
    }
    used: int = 0
    covered: int = 0
    marks: [COVERAGE_STEPS]int
    covered_at: [COVERAGE_STEPS]int
    for k in 0 ..< steps {
        marks[k] = CoveragePrefix(count, k)
    }
    next: int = steps - 1
    views: [3][2]int = {{0, 1}, {1, 2}, {0, 2}}
    for s, i in splats {
        alpha: f32 = clamp(f32(s.color.a) / 255, 0, 1)
        if alpha >= COVERAGE_FAINTEST {
            // Sigma = M Mt from the axes
            sigma: [3][3]f32
            for a in 0 ..< 3 {
                for b in 0 ..< 3 {
                    sigma[a][b] = s.axes[0][a] * s.axes[0][b] + s.axes[1][a] * s.axes[1][b] + s.axes[2][a] * s.axes[2][b]
                }
            }
            for view in 0 ..< 3 {
                a: int = views[view][0]
                b: int = views[view][1]
                saa: f32 = sigma[a][a] + 1e-12
                sbb: f32 = sigma[b][b] + 1e-12
                sab: f32 = sigma[a][b]
                det: f32 = max(saa * sbb - sab * sab, 1e-24)
                wa: f32 = math.sqrt(saa)
                wb: f32 = math.sqrt(sbb)
                ra: int = min(COVERAGE_REACH, int(math.floor(2 * wa / cell)))
                rb: int = min(COVERAGE_REACH, int(math.floor(2 * wb / cell)))
                fa: f32 = min(1, SQRT_TWO_PI * wa / cell) if ra == 0 else 1
                fb: f32 = min(1, SQRT_TWO_PI * wb / cell) if rb == 0 else 1
                pa: f32 = s.position[a] - origin[a]
                pb: f32 = s.position[b] - origin[b]
                ca: int = int(math.floor(pa / cell))
                cb: int = int(math.floor(pb / cell))
                for v in cb - rb ..= cb + rb {
                    for u in ca - ra ..= ca + ra {
                        if u < 0 || v < 0 || u >= COVERAGE_CELLS || v >= COVERAGE_CELLS {
                            continue
                        }
                        // the cell's centre from the splat's, in the ellipse's own measure; an axis the splat is narrower than a cell on
                        // takes its share instead
                        da: f32 = 0 if ra == 0 else (f32(u) + 0.5) * cell - pa
                        db: f32 = 0 if rb == 0 else (f32(v) + 0.5) * cell - pb
                        power: f32 = 0.5 * (sbb * da * da - 2 * sab * da * db + saa * db * db) / det
                        hides: f32 = alpha * fa * fb * math.exp(-power)
                        if hides < COVERAGE_FAINTEST {
                            continue
                        }
                        key: u64 = u64(u) + u64(v) * COVERAGE_CELLS + u64(view) * COVERAGE_CELLS * COVERAGE_CELLS + 1
                        slot: int = int(coverageHash(u, v, view)) & mask
                        for scratch.keys[slot] != 0 && scratch.keys[slot] != key {
                            slot = (slot + 1) & mask
                        }
                        if scratch.keys[slot] == 0 {
                            // a full table counts each new cell as covered, which only lowers the growth
                            if used * 4 >= capacity * 3 {
                                covered += 1
                                continue
                            }
                            scratch.keys[slot] = key
                            used += 1
                        }
                        before: f32 = scratch.clear[slot]
                        after: f32 = before * (1 - hides)
                        scratch.clear[slot] = after
                        if before > COVERAGE_COVERED && after <= COVERAGE_COVERED {
                            covered += 1
                        }
                    }
                }
            }
        }
        for next >= 0 && i + 1 == marks[next] {
            covered_at[next] = covered
            next -= 1
        }
    }
    if covered_at[0] > 0 {
        for k in 0 ..< steps {
            shares[k] = f32(covered_at[k]) / f32(covered_at[0])
        }
    }
    return steps
}

// The factor the first `kept` splats of a chunk grow by so that together they cover what the whole chunk covers: 1 for the whole chunk or
// a prefix that covers its surface already, at most COVERAGE_MAX_GROWTH for a prefix that leaves most of it bare.
CoverageGrowth :: proc(shares: []f32, steps, count, kept: int) -> f32 {
    if kept >= count {
        return 1
    }
    share: f32 = CoverageAt(shares, steps, count, kept)
    if !(share > 0) {
        return COVERAGE_MAX_GROWTH
    }
    return min(COVERAGE_MAX_GROWTH, max(1, math.sqrt(1 / share)))
}
