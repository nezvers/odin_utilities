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

// How much of one chunk to draw: the first `count` splats (the prefix that holds every splat the thinning keeps; without a `Thinning` all of them are drawn),
// their axes grown by `grow` (for the number of splats that are expected to stay). `wish` is the length the ranks of the chunk's splats are measured in.
Selected :: struct {
    chunk: u32,
    count: u32,
    grow:  f32,
    wish:  u32,
}

// What `ChunksSelect` decided about single splats: a splat of a chunk stays when its key (1 - focus) * rank + focus * distance * inv_scale is not over `threshold`
// (rank = index in the chunk / `Selected.wish`). Without it the first `count` splats of a pick are all drawn.
Thinning :: struct {
    focus:     f32,
    threshold: f32,
    inv_scale: f32,
    eye:       [3]f32,
}

// The thinning of one pick for a projection: `first` is the index within the chunk of the first splat that is projected (a block of a stream starts later).
Thin :: struct {
    using thinning: Thinning,
    inv_wish:       f32,
    first:          int,
}

// The thinning of `pick`, or none (focus 0 and the prefix of the pick already is the whole thinning).
ThinOf :: proc(thinning: Thinning, pick: Selected, first: int = 0) -> Thin {
    if thinning.focus <= 0 || pick.wish == 0 {
        return {}
    }
    return {thinning = thinning, inv_wish = 1 / f32(pick.wish), first = first}
}

// True when splat number `index` of the projected range (at `position`) stays.
ThinKeeps :: proc(thin: Thin, index: int, position: [3]f32) -> bool {
    if thin.focus <= 0 {
        return true
    }
    d: [3]f32 = position - thin.eye
    key: f32 = (1 - thin.focus) * f32(thin.first + index) * thin.inv_wish + thin.focus * math.sqrt(dot3(d, d)) * thin.inv_scale
    return key <= thin.threshold
}

// Chooses the prefix of every visible chunk for a view, at most `budget` splats in all, nearest chunks first in `out`. Each chunk wants a count that falls
// with its distance and a budget that cannot pay them all pays them by one multiplier; `focus` (0 .. 1) moves the cuts to the far chunks: 0 thins every
// chunk by the same share, 1 keeps the near chunks whole and cuts the far ones almost at an edge (see the comment in the body). `candidates` and `out` need
// one entry per chunk. Returns how many chunks are drawn (`out[:n]`) and the number of splats.
ChunksSelect :: proc(chunks: []Chunk, view: View, budget: int, candidates: []Candidate, out: []Selected, focus: f32 = 0, thinning: ^Thinning = nil) -> (n: int, total: int) {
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
    // under the coarsest prefix): its `wish`. The splats of a chunk are in order of importance, so splat j of a wish of w has the rank u = j / w (0 = most
    // important). A budget that cannot pay the wishes keeps the splats whose key (1 - focus) * u + focus * (distance to the eye / the farthest distance of
    // the view) is under a threshold: focus 0 keeps the first share of every chunk (the same thinning everywhere), focus 1 keeps everything nearer than a
    // radius around the eye (a hard cut of the farthest), in between a far splat has to be more important to stay. The threshold is found here from the
    // chunks' spheres (their splats taken as spread evenly in rank and in distance), the keys of the splats themselves are tested in the projection
    // (`Thin`), so the cut is made on single splats, not on whole chunks. Nothing here jumps with the view or the slider; levels spent nearest first did: a
    // chunk went from an eighth to all of its splats when another chunk became the nearest.
    mix: f32 = clamp(thinning_focus(focus, thinning), 0, 1)
    farthest: f32 = 1e-6
    for k in 0 ..< m {
        c: Chunk = chunks[candidates[k].chunk]
        d: [3]f32 = c.centre - view.eye
        farthest = max(farthest, math.sqrt(dot3(d, d)) + c.radius)
    }
    wished_total: f32
    for k in 0 ..< m {
        wished_total += wish_of(chunks[candidates[k].chunk], candidates[k].distance, cloud)
    }
    threshold: f32 = 1
    if wished_total > f32(budget) {
        low, high: f32 = 0, 1
        for _ in 0 ..< 40 {
            middle: f32 = (low + high) / 2
            kept: f32
            for k in 0 ..< m {
                c: Chunk = chunks[candidates[k].chunk]
                near, far: f32 = chunk_span(c, view, farthest)
                kept += wish_of(c, candidates[k].distance, cloud) * thin_share(middle, mix, near, far)
            }
            if kept > f32(budget) { high = middle } else { low = middle }
        }
        threshold = low
    }
    if thinning != nil {
        thinning^ = Thinning{focus = mix, threshold = threshold, inv_scale = 1 / farthest, eye = view.eye}
    }
    for k in 0 ..< m {
        c: Chunk = chunks[candidates[k].chunk]
        near, far: f32 = chunk_span(c, view, farthest)
        wish: f32 = wish_of(c, candidates[k].distance, cloud)
        // the prefix that holds every splat that can pass the key: rank under (threshold - focus * nearest distance) / (1 - focus)
        reach: f32 = 1 if threshold >= 1 else (clamp((threshold - mix * near) / (1 - mix), 0, 1) if mix < 0.9999 else (1 if near <= threshold else 0))
        kept: f32 = wish * thin_share(threshold, mix, near, far)
        out[k] = Selected{chunk = candidates[k].chunk, count = u32(min(math.floor(wish * reach), f32(c.count))), wish = u32(max(wish, 1))}
        out[k].grow = kept // waits here until the growth is made
    }
    for k in 0 ..< m {
        if out[k].count == 0 {
            continue
        }
        kept: int = max(int(out[k].grow), 1)
        out[k].grow = ChunkGrow(chunks[out[k].chunk], kept)
        out[n] = out[k]
        total += kept
        n += 1
    }
    return
}

@(private)
prefix_of :: proc(count, level: int) -> int {
    return (count + (1 << uint(level)) - 1) >> uint(level)
}

// The distances (to the eye, over `farthest`) of the nearest and the farthest point of a chunk's sphere.
@(private)
chunk_span :: proc(c: Chunk, view: View, farthest: f32) -> (near, far: f32) {
    d: [3]f32 = c.centre - view.eye
    centre: f32 = math.sqrt(dot3(d, d))
    return max(centre - c.radius, 0) / farthest, (centre + c.radius) / farthest
}

@(private)
thinning_focus :: proc(focus: f32, thinning: ^Thinning) -> f32 {
    return focus if thinning != nil else 0
}

// The share of a chunk's splats whose key (1 - focus) * rank + focus * distance is under `threshold`, rank and distance taken as independent and even in
// 0 .. 1 and near .. far: the mean of clamp((threshold - focus * distance) / (1 - focus), 0, 1) over the distances, in closed form.
@(private)
thin_share :: proc(threshold, focus, near, far: f32) -> f32 {
    span: f32 = max(1 - focus, 1e-4)
    g :: proc(z, span: f32) -> f32 {
        if z <= 0 { return 0 }
        if z <= span { return z * z / (2 * span) }
        return z - span / 2
    }
    low: f32 = focus * near
    high: f32 = focus * far
    if high - low < 1e-6 {
        return clamp((threshold - low) / span, 0, 1)
    }
    return clamp((g(threshold - low, span) - g(threshold - high, span)) / (high - low), 0, 1)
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
