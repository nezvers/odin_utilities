package terrain_lod

// Level of detail for a big terrain made of equal square cells, on the caller's memory and with no engine in it. `Select` gives the chunks to draw around a camera: every cell gets a level
// from its distance, neighbours are forced to differ by at most one level (so every seam can be stitched), and aligned squares of cells that share a level are merged into one chunk of
// 2, 4, 8 ... cells a side, which cuts the draw calls far away. A chunk that has a coarser neighbour on a side carries a flag for that side; `ChunkIndices` writes the triangles of a chunk
// mesh with the vertices of flagged edges collapsed onto the coarser neighbour's spacing, so the seam has no crack and no extra triangles are needed.
//
//   levels: [W * D]u8, taken: [W * D]bool, chunks: [W * D]Chunk
//   params := terrain_lod.Params{width = W, depth = D, cell = 16, lod_ranges = {48, 120, 300}, max_cells_log2 = 3}
//   n := terrain_lod.Select(&params, {x, y, z}, levels[:], taken[:], chunks[:])
//   for chunk in chunks[:n] { count := terrain_lod.ChunkIndices(terrain_lod.ChunkSegments(chunk, 8), chunk.edges, indices[:]); ... draw ... }
//
// The mesh of a chunk is a regular grid of `ChunkSegments` quads a side (vertex (x, z) is at index z * (segments + 1) + x), so one vertex buffer per (segments) serves every chunk of that
// size and the vertex shader moves it to the chunk's place and reads the heights. The same idea as the stitched chunk meshes of the MTerrain plugin; the first answer of the clipmap
// (`ClipmapSnap`) is the other way to cover a terrain, a fixed set of rings that follow the camera.
//
// Limits: square cells in a grid (no quadtree of unequal sizes: that is the merge); the level is chosen from the distance to the cell's box (its heights from `Params.range`, flat ground when there is none); a chunk merges only when the cells
// around its sides allow one flag per side (a side with both a finer and a coarser neighbour keeps its cells apart).

import "core:math"

MAX_LODS :: 8

Edge :: enum u8 {
    West,    // -x
    East,    // +x
    North,   // -z
    South,   // +z
}
Edges :: bit_set[Edge; u8]

// A chunk of `cells` x `cells` base cells whose lowest cell is (x, z), drawn at level `lod` (0 is the finest). A flagged edge has a coarser (one level up) neighbour along all of it.
Chunk :: struct {
    x, z:  i32,
    cells: i32,
    lod:   u8,
    edges: Edges,
}

Params :: struct {
    width, depth:   int,                     // base cells
    cell:           f32,                     // metres a side of one base cell
    origin:         [2]f32,                  // world x, z of the corner of cell (0, 0)
    lod_ranges:     [MAX_LODS - 1]f32,       // level i holds the cells nearer than lod_ranges[i]; the last used range ends the last level
    lod_count:      int,                     // number of ranges; the levels are lod_count + 1
    max_cells_log2: int,                     // the largest chunk is 2^n cells a side
    // the lowest and highest ground of a world rectangle (the heightmap's `HeightmapRegionBounds`). With it the distance to a cell is the distance to its box in 3D, so a cell of a high
    // ridge is nearer than the flat plain below the camera; without it the ground is taken as flat at y = 0.
    range:          proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32),
    range_user:     rawptr,
}

// Fills the ranges (increasing). `ranges` is `{48, 120, 300}` for four levels.
ParamsLods :: proc(params: ^Params, ranges: []f32) {
    assert(len(ranges) >= 1 && len(ranges) <= MAX_LODS - 1, "terrain_lod: 1 to MAX_LODS - 1 ranges")
    params.lod_count = len(ranges)
    for r, i in ranges {
        assert(i == 0 || r > ranges[i - 1], "terrain_lod: the ranges increase")
        params.lod_ranges[i] = r
    }
}

// The level of a distance
LodAt :: proc(params: ^Params, distance: f32) -> u8 {
    for i in 0 ..< params.lod_count {
        if distance < params.lod_ranges[i] { return u8(i) }
    }
    return u8(params.lod_count)
}

// The chunks to draw for a camera at `camera` (x, y, z), in `out` (at least `width * depth` long), the number of them returned. `levels` and `taken` are scratch of `width * depth` each.
// `visible` (optional) is asked for the world rectangle of every chunk after the levels are fixed and drops the chunks it says no to (a frustum test with the heights of the region):
// culling never changes a level, so a chunk beyond the edge of the view keeps its neighbours' seams right.
Select :: proc(params: ^Params, camera: [3]f32, levels: []u8, taken: []bool, out: []Chunk, visible: proc(user: rawptr, low, high: [2]f32) -> bool = nil, user: rawptr = nil) -> int {
    w: int = params.width
    d: int = params.depth
    assert(len(levels) >= w * d && len(taken) >= w * d && len(out) >= w * d, "terrain_lod: scratch and output hold width * depth")
    assert(params.lod_count >= 1 && params.max_cells_log2 >= 0, "terrain_lod: set the ranges")
    // 1. the level of every cell from the distance to its box
    for cz in 0 ..< d {
        for cx in 0 ..< w {
            low: [2]f32 = params.origin + {f32(cx), f32(cz)} * params.cell
            dx: f32 = max(low.x - camera.x, 0, camera.x - (low.x + params.cell))
            dz: f32 = max(low.y - camera.z, 0, camera.z - (low.y + params.cell))
            lowest, highest: f32 = 0, 0
            if params.range != nil { lowest, highest = params.range(params.range_user, low, low + params.cell) }
            dy: f32 = max(lowest - camera.y, 0, camera.y - highest)
            levels[cz * w + cx] = LodAt(params, math.sqrt(dx * dx + dy * dy + dz * dz))
        }
    }
    // 2. neighbours differ by at most one level: lod(c) = min(lod(c), lod(neighbour) + 1), a forward and a backward pass give the exact result of the four neighbour rule
    for cz in 0 ..< d {
        for cx in 0 ..< w {
            i: int = cz * w + cx
            if cx > 0 { levels[i] = min(levels[i], levels[i - 1] + 1) }
            if cz > 0 { levels[i] = min(levels[i], levels[i - w] + 1) }
        }
    }
    for cz := d - 1; cz >= 0; cz -= 1 {
        for cx := w - 1; cx >= 0; cx -= 1 {
            i: int = cz * w + cx
            if cx < w - 1 { levels[i] = min(levels[i], levels[i + 1] + 1) }
            if cz < d - 1 { levels[i] = min(levels[i], levels[i + w] + 1) }
        }
    }
    for i in 0 ..< w * d { taken[i] = false }
    // 3. merge aligned squares of one level, the largest first
    count: int = 0
    for s := params.max_cells_log2; s >= 0; s -= 1 {
        size: int = 1 << uint(s)
        for bz := 0; bz + size <= d; bz += size {
            for bx := 0; bx + size <= w; bx += size {
                lod: u8 = levels[bz * w + bx]
                if !blockMergeable(levels, taken, w, d, bx, bz, size, lod) { continue }
                for z in bz ..< bz + size { for x in bx ..< bx + size { taken[z * w + x] = true } }
                edges: Edges = {}
                for edge in Edge { if sideCoarser(levels, w, d, bx, bz, size, lod, edge) { edges += {edge} } }
                chunk: Chunk = {x = i32(bx), z = i32(bz), cells = i32(size), lod = lod, edges = edges}
                if visible != nil {
                    low: [2]f32 = params.origin + {f32(bx), f32(bz)} * params.cell
                    if !visible(user, low, low + f32(size) * params.cell) { continue }
                }
                out[count] = chunk
                count += 1
            }
        }
    }
    return count
}

// every cell of the square is free and has the level, and the neighbours of a side are one kind: all one level up (a flag), or none of them (no flag)
@(private)
blockMergeable :: proc(levels: []u8, taken: []bool, w, d, bx, bz, size: int, lod: u8) -> bool {
    for z in bz ..< bz + size {
        for x in bx ..< bx + size {
            if taken[z * w + x] || levels[z * w + x] != lod { return false }
        }
    }
    if size == 1 { return true }
    for edge in Edge {
        coarser: int = 0
        total: int = 0
        sideNeighbours(levels, w, d, bx, bz, size, edge, &coarser, &total)
        if coarser != 0 && coarser != total { return false }
    }
    return true
}

@(private)
sideNeighbours :: proc(levels: []u8, w, d, bx, bz, size: int, edge: Edge, coarser, total: ^int) {
    lod: u8 = levels[bz * w + bx]
    for k in 0 ..< size {
        x, z: int
        switch edge {
        case .West:  x, z = bx - 1, bz + k
        case .East:  x, z = bx + size, bz + k
        case .North: x, z = bx + k, bz - 1
        case .South: x, z = bx + k, bz + size
        }
        if x < 0 || z < 0 || x >= w || z >= d { continue }
        total^ += 1
        if levels[z * w + x] > lod { coarser^ += 1 }
    }
}

@(private)
sideCoarser :: proc(levels: []u8, w, d, bx, bz, size: int, lod: u8, edge: Edge) -> bool {
    coarser, total: int
    sideNeighbours(levels, w, d, bx, bz, size, edge, &coarser, &total)
    return total > 0 && coarser == total
}

// ---- the mesh of a chunk ----

// The quads a side of a chunk's mesh: `base_segments` for one base cell at level 0, a chunk of several cells has that many for each cell, and every level halves it (a coarse level
// draws fewer, larger quads). At least 2 and even (the collapsed edges work on pairs of quads).
ChunkSegments :: proc(chunk: Chunk, base_segments: int) -> int {
    segments: int = (base_segments * int(chunk.cells)) >> chunk.lod
    return max(segments + (segments & 1), 2)
}

// The most indices `ChunkIndices` writes for a mesh of `segments` quads a side.
ChunkIndexCapacity :: proc(segments: int) -> int {
    return segments * segments * 6
}

// Writes the triangles (counter clockwise seen from above, x to the right and z toward the viewer: the normal is +y) of the mesh of `segments` x `segments` quads, vertex (x, z) at index
// z * (segments + 1) + x, and returns the number of indices. The mesh is made of 2 x 2 blocks of quads, each a fan of triangles around its middle vertex; on a flagged edge the middle vertex of the
// block's side is left out, so the edge has half the vertices and meets a neighbour one level coarser exactly. `segments` is even.
ChunkIndices :: proc(segments: int, edges: Edges, out: []u32) -> int {
    assert(segments >= 2 && segments % 2 == 0, "terrain_lod: even segments")
    assert(len(out) >= ChunkIndexCapacity(segments), "terrain_lod: index buffer smaller than ChunkIndexCapacity")
    stride: int = segments + 1
    count: int = 0
    for bz := 0; bz < segments; bz += 2 {
        for bx := 0; bx < segments; bx += 2 {
            // the ring around the middle, in the order that faces up; the entries are (x, z) offsets in the block and `edge` is the side an entry may be left out for
            ring := [8][2]int{{0, 0}, {0, 1}, {0, 2}, {1, 2}, {2, 2}, {2, 1}, {2, 0}, {1, 0}}
            side := [8]int{-1, 0, -1, 3, -1, 1, -1, 2}      // West, South, East, North are the entries 1, 3, 5, 7: a side's middle vertex
            keep: [8]bool
            used: int = 0
            order: [8]int
            for i in 0 ..< 8 {
                skip: bool = false
                switch side[i] {
                case 0: skip = .West in edges && bx == 0
                case 1: skip = .East in edges && bx + 2 == segments
                case 2: skip = .North in edges && bz == 0
                case 3: skip = .South in edges && bz + 2 == segments
                }
                keep[i] = !skip
                if keep[i] { order[used] = i; used += 1 }
            }
            middle: u32 = u32((bz + 1) * stride + bx + 1)
            for k in 0 ..< used {
                a: [2]int = ring[order[k]]
                b: [2]int = ring[order[(k + 1) % used]]
                out[count + 0] = u32((bz + a.y) * stride + bx + a.x)
                out[count + 1] = u32((bz + b.y) * stride + bx + b.x)
                out[count + 2] = middle
                count += 3
            }
        }
    }
    return count
}

// ---- the other way: rings that follow the camera ----

// A clipmap of `levels` rings of the same mesh, each twice as coarse as the one inside it. The ring of level l is centred on `ClipmapSnap` so that its vertices stay on the terrain's own grid
// (they do not swim as the camera moves): the camera position goes down to a whole number of `spacing` and then to a whole number of the level's step `2^(l+1) * spacing`.
ClipmapRing :: struct {
    centre: [2]f32,     // world x, z of the middle of the ring
    scale:  f32,        // the vertex spacing of the ring: spacing * 2^l
}

// Rings for a camera position, finest first. Moves by a whole step only when the camera crosses a step, so the caller can leave a ring's transform alone until `centre` changes.
ClipmapSnap :: proc(camera: [2]f32, spacing: f32, out: []ClipmapRing) {
    snapped: [2]f32 = {math.floor(camera.x / spacing), math.floor(camera.y / spacing)} * spacing
    for &ring, l in out {
        step: f32 = spacing * f32(int(1) << uint(l + 1))
        ring = {centre = {math.round(snapped.x / step), math.round(snapped.y / step)} * step, scale = spacing * f32(int(1) << uint(l))}
    }
}
