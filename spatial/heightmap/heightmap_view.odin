package heightmap

// What of the terrain a camera can see: the glue between the heightmap and `geometry3d.Frustum` (the same frustum the octree culls with). The answers are cell ranges a renderer
// iterates instead of the whole map, nothing is drawn or allocated here: the caller gives the output slices and a full one is reported, never grown.

import geo "../geometry3d"

// Cells x0 ..< x1 of row z (cell iz) that meet the view
CellSpan :: struct {
    x0, x1, z: int,
}

// The box of a cell: its footprint and the lowest and highest corner (the surface only: a rim or a floor under a hole is not drawn)
@(private = "file")
cellBox :: proc(map_: ^Heightmap, ix, iz: int) -> geo.Box {
    h00, h10, h01, h11 := corners(map_, ix, iz)
    x: f32 = map_.origin.x + f32(ix) * map_.cell
    z: f32 = map_.origin.y + f32(iz) * map_.cell
    return {{x, min(h00, h10, h01, h11), z}, {x + map_.cell, max(h00, h10, h01, h11), z + map_.cell}}
}

// The blocks (see `HeightmapSetBlocks`) whose box, footprint and lowest to highest sample, meets the frustum, as (bx, bz) into `out`; returns how many and whether all fit. Without
// blocks the whole map is one block, (0, 0). A block is conservative: the frustum may touch its box without touching any of its cells.
HeightmapVisibleBlocks :: proc(map_: ^Heightmap, frustum: geo.Frustum, out: [][2]int) -> (count: int, complete: bool) {
    complete = true
    across, down: int = 1, 1
    if map_.blocks != nil {
        across, down = blocksAcross(map_.width, map_.block_cells), blocksAcross(map_.depth, map_.block_cells)
    }
    for bz in 0 ..< down {
        for bx in 0 ..< across {
            box: geo.Box = blockBox(map_, bx, bz)
            if !geo.OverlapsFrustumBox(frustum, box) { continue }
            if count == len(out) { return count, false }
            out[count] = {bx, bz}
            count += 1
        }
    }
    return
}

// The box of a map with its lowest and highest sample
@(private = "file")
tileBox :: proc(map_: ^Heightmap) -> geo.Box {
    return {{map_.origin.x, map_.low, map_.origin.y}, {map_.origin.x + f32(map_.width - 1) * map_.cell, map_.high, map_.origin.y + f32(map_.depth - 1) * map_.cell}}
}

// The box of block (bx, bz), the whole map for a map without blocks
@(private = "file")
blockBox :: proc(map_: ^Heightmap, bx, bz: int) -> geo.Box {
    if map_.blocks == nil {
        return tileBox(map_)
    }
    B: int = map_.block_cells
    across: int = blocksAcross(map_.width, B)
    side: f32 = f32(B) * map_.cell
    x: f32 = map_.origin.x + f32(bx * B) * map_.cell
    z: f32 = map_.origin.y + f32(bz * B) * map_.cell
    index: int = 2 * (bz * across + bx)
    // the last block of a map that is not a whole number of blocks is shorter
    x_end: f32 = min(x + side, map_.origin.x + f32(map_.width - 1) * map_.cell)
    z_end: f32 = min(z + side, map_.origin.y + f32(map_.depth - 1) * map_.cell)
    return {{x, map_.blocks[index], z}, {x_end, map_.blocks[index + 1], z_end}}
}

// The cells that meet the frustum, as runs along x (`CellSpan`) into `out`, row by row inside each visible block; returns how many runs and whether all fit (when not, what fit is the
// first part and the rest is missing: pass a bigger slice). Blocks only prune: every cell is tested with its own box, so the cells are exactly the ones whose box (footprint, lowest to
// highest corner) meets the frustum. Runs do not join across blocks.
HeightmapVisibleCells :: proc(map_: ^Heightmap, frustum: geo.Frustum, out: []CellSpan) -> (count: int, complete: bool) {
    B: int = map_.block_cells if map_.blocks != nil else max(map_.width, map_.depth)
    across, down: int = 1, 1
    if map_.blocks != nil {
        across, down = blocksAcross(map_.width, B), blocksAcross(map_.depth, B)
    }
    complete = true
    for bz in 0 ..< down {
        for bx in 0 ..< across {
            if !geo.OverlapsFrustumBox(frustum, blockBox(map_, bx, bz)) { continue }
            for iz in bz * B ..< min((bz + 1) * B, map_.depth - 1) {
                run: int = -1
                last: int = min((bx + 1) * B, map_.width - 1)
                for ix in bx * B ..< last {
                    if geo.OverlapsFrustumBox(frustum, cellBox(map_, ix, iz)) {
                        if run < 0 { run = ix }
                        continue
                    }
                    if run >= 0 {
                        if count == len(out) { return count, false }
                        out[count] = {run, ix, iz}
                        count += 1
                        run = -1
                    }
                }
                if run >= 0 {
                    if count == len(out) { return count, false }
                    out[count] = {run, last, iz}
                    count += 1
                }
            }
        }
    }
    return
}

// The loaded tiles of a world whose box meets the frustum, as (tx, tz) into `out`; returns how many and whether all fit. Ask each tile for its cells with `HeightmapVisibleCells`.
HeightmapTilesVisible :: proc(world: ^HeightmapTiles, frustum: geo.Frustum, out: [][2]int) -> (count: int, complete: bool) {
    complete = true
    for tz in 0 ..< world.count_z {
        for tx in 0 ..< world.count_x {
            tile: ^Heightmap = &world.tiles[tz * world.count_x + tx]
            if tile.heights == nil { continue }
            if !geo.OverlapsFrustumBox(frustum, tileBox(tile)) { continue }
            if count == len(out) { return count, false }
            out[count] = {tx, tz}
            count += 1
        }
    }
    return
}
