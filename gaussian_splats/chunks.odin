package splats

// A big cloud cut into chunks and drawn by distance: the splats are grouped by a grid in space (a chunk holds nearby splats, so one
// distance stands for all of them), each chunk keeps its splats most important first (a prefix is a coarser level), and every frame
// ChunksSelect picks a prefix of each visible chunk, nearest chunks densest, within a budget. From null3D `packages/splats`
// (chunks.ts, select-reference.ts, coverage.ts): a prefix is drawn with the axes grown by `grow`: the measured one of coverage.odin after
// `ChunksCoverage`, else the area estimate sqrt(count / prefix).
//
// Limits: the grid has at most 16 cells an axis (4 096 chunks); the whole cloud sits in one array in memory (a cloud of 4 million
// splats is 260 MB, no streaming yet); ChunksBuild sorts each chunk by importance with a comparison sort (seconds for millions);
// the measured coverage is optional (a few seconds for millions of splats), without it `grow` is the area estimate.

import "core:math"
import "core:slice"

CHUNKS_MAX :: 4096
CHUNK_SPLATS :: 25000
LEVELS :: 4       // level k keeps count / 2^k of a chunk's splats
FOCUS_SHARPNESS :: 24.0 // the exponent of the distance weight at focus 1 (a chunk twice as far gets about 1e-7 of the share of the nearest one)
LEVEL_STEP :: 2.0 // a chunk nearer than this many cloud radii is drawn at level 0, twice as far at level 1, and so on

Chunk :: struct {
    start:  int,    // first splat in the array
    count:  int,
    centre: [3]f32, // middle of the box of the splat centres
    radius: f32,    // reaches every splat's centre plus its 2 sigma extent
    // from `ChunksCoverage` (coverage.odin): the share of the chunk's covered cells that each prefix covers, in storage the caller gave
    // (a row of `shares`); nil = not measured. A slice, not an array, so a table of 4 096 chunks stays small.
    coverage: []f32,
}

// Groups `splats` by a grid in space, in place, and writes the chunks (`chunks` needs CHUNKS_MAX entries; empty cells are left out).
// Returns the number of chunks. Within each chunk the splats are most important first.
ChunksBuild :: proc(splats: []Splat, chunks: []Chunk, per_chunk: int = CHUNK_SPLATS) -> int {
    assert(len(chunks) >= CHUNKS_MAX && per_chunk > 0)
    n: int = len(splats)
    if n == 0 {
        return 0
    }
    lo, hi := SplatsBounds(splats)
    extent: [3]f32 = hi - lo
    wanted: int = max(1, (n + per_chunk - 1) / per_chunk)
    h: f32 = max(extent.x, extent.y, extent.z)
    if h <= 0 {
        h = 1
    }
    dims: [3]int
    for _ in 0 ..< 200 {
        for k in 0 ..< 3 {
            dims[k] = clamp(int(math.ceil(extent[k] / h)), 1, 16)
        }
        if dims.x * dims.y * dims.z >= wanted {
            break
        }
        h *= 0.9
    }
    cells: int = dims.x * dims.y * dims.z
    cell_of :: proc(p: [3]f32, lo: [3]f32, h: f32, dims: [3]int) -> int {
        ix: int = clamp(int((p.x - lo.x) / h), 0, dims.x - 1)
        iy: int = clamp(int((p.y - lo.y) / h), 0, dims.y - 1)
        iz: int = clamp(int((p.z - lo.z) / h), 0, dims.z - 1)
        return (iz * dims.y + iy) * dims.x + ix
    }
    counts: [CHUNKS_MAX]int
    for s in splats {
        counts[cell_of(s.position, lo, h, dims)] += 1
    }
    starts: [CHUNKS_MAX + 1]int
    for c in 0 ..< cells {
        starts[c + 1] = starts[c] + counts[c]
    }
    // In place counting sort (cycle leader): `next[c]` is the first slot of cell c that is not yet known to be right.
    next: [CHUNKS_MAX]int
    for c in 0 ..< cells {
        next[c] = starts[c]
    }
    for c in 0 ..< cells {
        for next[c] < starts[c + 1] {
            d: int = cell_of(splats[next[c]].position, lo, h, dims)
            if d == c {
                next[c] += 1
            } else {
                splats[next[c]], splats[next[d]] = splats[next[d]], splats[next[c]]
                next[d] += 1
            }
        }
    }
    m: int = 0
    for c in 0 ..< cells {
        if counts[c] == 0 {
            continue
        }
        part: []Splat = splats[starts[c]:starts[c + 1]]
        SplatsOrder(part)
        clo, chi := SplatsBounds(part)
        centre: [3]f32 = (clo + chi) / 2
        radius: f32 = 0
        for s in part {
            d: [3]f32 = s.position - centre
            scales: [3]f32 = SplatScales(s)
            radius = max(radius, math.sqrt(dot3(d, d)) + EXTENT_SIGMAS * max(scales[0], scales[1], scales[2]))
        }
        chunks[m] = Chunk{start = starts[c], count = counts[c], centre = centre, radius = radius}
        m += 1
    }
    return m
}

// False when the chunk's sphere is wholly behind the near plane or outside one of the four side planes of the view.
ChunkVisible :: proc(chunk: Chunk, view: View) -> bool {
    t: [3]f32 = view.rotation * (chunk.centre - view.eye)
    if t.z + chunk.radius < view.near {
        return false
    }
    tx: f32 = view.size.x / 2 / abs(view.focal.x)
    ty: f32 = view.size.y / 2 / abs(view.focal.y)
    nx: f32 = 1 / math.sqrt(1 + tx * tx)
    ny: f32 = 1 / math.sqrt(1 + ty * ty)
    if (abs(t.x) - tx * t.z) * nx > chunk.radius || (abs(t.y) - ty * t.z) * ny > chunk.radius {
        return false
    }
    return true
}

Candidate :: struct {
    chunk:    u32,
    distance: f32, // to the nearest point of the chunk's sphere
}

// How much of one chunk to draw: the first `count` splats, their axes grown by `grow`.
Selected :: struct {
    chunk: u32,
    count: u32,
    grow:  f32,
}

// Chooses the prefix of every visible chunk for a view, at most `budget` splats in all, nearest chunks first in `out`. Each chunk wants a count that falls
// with its distance and a budget that cannot pay them all pays them by one multiplier; `focus` (0 .. 1) moves the cuts to the far chunks: 0 thins every
// chunk by the same share, 1 keeps the near chunks whole and cuts the far ones almost at an edge (see the comment in the body). `candidates` and `out` need
// one entry per chunk. Returns how many chunks are drawn (`out[:n]`) and the number of splats.
ChunksSelect :: proc(chunks: []Chunk, view: View, budget: int, candidates: []Candidate, out: []Selected, focus: f32 = 0) -> (n: int, total: int) {
    assert(len(candidates) >= len(chunks) && len(out) >= len(chunks))
    if len(chunks) == 0 {
        return
    }
    // The cloud's radius (the unit of the level distances): the box of the chunk centres plus the chunks' own radii.
    lo: [3]f32 = chunks[0].centre
    hi: [3]f32 = lo
    for c in chunks[1:] {
        lo = {min(lo.x, c.centre.x), min(lo.y, c.centre.y), min(lo.z, c.centre.z)}
        hi = {max(hi.x, c.centre.x), max(hi.y, c.centre.y), max(hi.z, c.centre.z)}
    }
    middle: [3]f32 = (lo + hi) / 2
    cloud: f32 = 1e-3
    for c in chunks {
        d: [3]f32 = c.centre - middle
        cloud = max(cloud, math.sqrt(dot3(d, d)) + c.radius)
    }
    m: int = 0
    for c, i in chunks {
        if !ChunkVisible(c, view) {
            continue
        }
        d: [3]f32 = c.centre - view.eye
        candidates[m] = Candidate{chunk = u32(i), distance = max(math.sqrt(dot3(d, d)) - c.radius, 0)}
        m += 1
    }
    slice.sort_by(candidates[:m], proc(a, b: Candidate) -> bool {
        return a.distance < b.distance
    })
    if m == 0 {
        return
    }
    // Every chunk wants a count that falls smoothly with its distance (all of it within LEVEL_STEP cloud radii, then in proportion to 1 / distance, never
    // under the coarsest prefix). A budget that cannot pay all the wishes pays them by one multiplier `lambda`, and `focus` decides who gets more of it:
    // chunk i is paid min(wish, wish * lambda * weight_i) with weight_i = (nearest / distance_i) ^ (FOCUS_SHARPNESS * focus). Focus 0 is the same share of
    // every wish (a uniform thinning); the higher it is the more the far chunks give up before the near ones lose a splat, up to a nearly hard edge: a cut
    // at the distance where the budget ends. Everything is continuous in the view (and in `focus`), so nothing pops. Levels spent nearest first did pop: a
    // chunk went from an eighth to all of its splats when another chunk became the nearest.
    sharpness: f32 = FOCUS_SHARPNESS * clamp(focus, 0, 1) * clamp(focus, 0, 1) // squared: the low end of a slider moves in small steps
    nearest: f32 = max(candidates[0].distance, cloud * 0.02)
    wished_total: f32
    for k in 0 ..< m {
        c: Chunk = chunks[candidates[k].chunk]
        wished_total += wish_of(c, candidates[k].distance, cloud)
        // the weight waits in `grow` until the counts are made
        out[k] = Selected{chunk = candidates[k].chunk, grow = math.pow(nearest / max(candidates[k].distance, nearest), sharpness)}
    }
    log_lambda: f32 = 60 // far above anything: every wish paid in full
    if wished_total > f32(budget) {
        low, high: f32 = -30, 60
        for _ in 0 ..< 48 {
            middle: f32 = (low + high) / 2
            paid: f32
            for k in 0 ..< m {
                wish: f32 = wish_of(chunks[candidates[k].chunk], candidates[k].distance, cloud)
                paid += min(wish, wish * math.exp(middle) * out[k].grow)
            }
            if paid > f32(budget) { high = middle } else { low = middle }
        }
        log_lambda = low
    }
    lambda: f32 = math.exp(log_lambda)
    for k in 0 ..< m {
        wish: f32 = wish_of(chunks[candidates[k].chunk], candidates[k].distance, cloud)
        out[k].count = u32(min(wish, wish * lambda * out[k].grow))
    }
    for k in 0 ..< m {
        if out[k].count == 0 {
            continue
        }
        out[k].grow = ChunkGrow(chunks[out[k].chunk], int(out[k].count))
        out[n] = out[k]
        total += int(out[k].count)
        n += 1
    }
    return
}

@(private)
prefix_of :: proc(count, level: int) -> int {
    return (count + (1 << uint(level)) - 1) >> uint(level)
}

// How many splats of a chunk are wanted at its distance: all of them within LEVEL_STEP cloud radii, then fewer in proportion to the distance, down to the
// coarsest prefix. Continuous in the distance, so the picture changes by single splats.
@(private)
wish_of :: proc(c: Chunk, distance, cloud: f32) -> f32 {
    keep: f32 = clamp(LEVEL_STEP * cloud / max(distance, 1e-6), 1 / f32(int(1) << uint(LEVELS - 1)), 1)
    return f32(c.count) * keep
}

// Measures the coverage of every chunk (see coverage.odin), which `ChunksSelect` then uses for the growth of a prefix instead of the area
// estimate. `scratch` is sized for the biggest chunk: CoverageTableSize(biggest) keys and clears, `biggest` sizes. `shares` is the storage
// of the measures, one row a chunk (the chunks keep slices of it).
ChunksCoverage :: proc(splats: []Splat, chunks: []Chunk, scratch: CoverageScratch, shares: [][COVERAGE_STEPS]f32) {
    assert(len(shares) >= len(chunks))
    for &c, i in chunks {
        steps: int = ChunkCoverage(splats[c.start:][:c.count], c.centre, c.radius, scratch, shares[i][:])
        c.coverage = shares[i][:steps]
    }
}

// The biggest chunk's splat count (what to size the coverage scratch for).
ChunksBiggest :: proc(chunks: []Chunk) -> int {
    biggest: int = 0
    for c in chunks {
        biggest = max(biggest, c.count)
    }
    return biggest
}

// The growth of the first `count` splats of a chunk: the measured coverage when the chunk has it, else the area estimate sqrt(all / count).
ChunkGrow :: proc(c: Chunk, count: int) -> f32 {
    if count <= 0 {
        return 1
    }
    if len(c.coverage) > 0 {
        return CoverageGrowth(c.coverage, len(c.coverage), c.count, count)
    }
    return math.sqrt(f32(c.count) / f32(count))
}
