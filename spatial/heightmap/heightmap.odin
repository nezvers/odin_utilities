package heightmap

import "core:math"
import "core:math/linalg"
import geo "../geometry3d"

// A height field: a grid of heights over the x/z plane, y is up. Every grid cell is two triangles split along the diagonal from its (0, 0) corner to its (1, 1) corner, and every query
// (height, normal, ray) answers for exactly those triangles, so a ball resting on `HeightmapHeight` and a ray cast agree. Nothing is allocated: the caller gives the heights.
//
// Limits: one resolution and one cell size for the whole map (no levels of detail, no holes), an edge of the map is a wall of no height (queries outside clamp to the border, a
// ray outside the map's footprint misses), heights written straight into `heights` need `HeightmapRefresh` before the next ray cast.

vec3 :: geo.vec3

Heightmap :: struct {
    heights: []f32,    // row after row: sample (ix, iz) is heights[iz * width + ix]
    width:   int,      // samples along x (at least 2)
    depth:   int,      // samples along z (at least 2)
    cell:    f32,      // distance between two samples
    origin:  [2]f32,   // x and z of sample (0, 0)
    low:     f32,      // the lowest and the highest sample, kept by HeightmapRefresh (a ray cast uses them to skip the empty space)
    high:    f32,
    materials: []u8,   // one id per cell (what the ground is made of), (width - 1) * (depth - 1) of them or none; see HeightmapSetMaterials
    blocks:  []f32,    // the lowest and highest sample of every block of block_cells x block_cells cells (two floats a block) or none; see HeightmapSetBlocks
    block_cells: int,
    blocks2: []f32,    // a second, coarser level over blocks of block_factor x block_factor blocks (see HeightmapSetBlocks), or none
    block_factor: int,
    thickness: f32,    // how deep the ground is solid under the surface, 0 = all the way down; see HeightmapSetThickness
    rim_depth: f32,    // the depth of the wall around a hole, 0 = none; see HeightmapSetRim
    floor_depth: f32,  // how far under the surface a hole has a floor, 0 = none; see HeightmapSetFloor
    partial: []u16,    // one 4 x 4 bit mask per cell of fine holes (bit j * 4 + i = the part i along x, j along z), or none; see HeightmapSetFineHoles
    holes:   []u8,     // one flag per cell, nonzero = no ground there (a cave mouth, a pit), (width - 1) * (depth - 1) of them or none; see HeightmapSetHoles
}

// A map over heights that already hold values (a noise grid written by the caller): they stay as they are
HeightmapView :: proc(map_: ^Heightmap, heights: []f32, width, depth: int, cell: f32, origin: [2]f32 = {}) {
    assert(width >= 2 && depth >= 2 && cell > 0)
    assert(len(heights) >= width * depth)
    map_^ = {heights = heights[:width * depth], width = width, depth = depth, cell = cell, origin = origin}
    HeightmapRefresh(map_)
}

// A map of width x depth samples over `heights` (which must hold that many), all at height 0
HeightmapInit :: proc(map_: ^Heightmap, heights: []f32, width, depth: int, cell: f32, origin: [2]f32 = {}) {
    for i in 0 ..< min(len(heights), width * depth) { heights[i] = 0 }
    HeightmapView(map_, heights, width, depth, cell, origin)
}

// Gives every cell a material id (grass, sand, snow ... the game's own numbers), row after row: cell (ix, iz) is materials[iz * (width - 1) + ix]. Kept by the map, not copied; nil removes
// them. Written after `HeightmapInit` / `HeightmapView` (they start a map without materials).
HeightmapSetMaterials :: proc(map_: ^Heightmap, materials: []u8) {
    assert(materials == nil || len(materials) >= (map_.width - 1) * (map_.depth - 1))
    map_.materials = materials[:(map_.width - 1) * (map_.depth - 1)] if materials != nil else nil
}

// Marks cells as holes: no ground there. Row after row like the materials (cell (ix, iz) is holes[iz * (width - 1) + ix], nonzero = a hole), kept by the map, not copied; nil removes
// them. Written after `HeightmapInit` / `HeightmapView`. A hole is skipped by every query that meets the ground: a ray passes through it, a sphere, capsule or box falls through
// it, nothing is solid there, and the ground around it keeps its own triangles (the edge of the opening is the neighbours' cells: no wall is added, the cave's own geometry has to
// meet the rim). `HeightmapHeight` and `HeightmapNormal` still answer with the surface that would be there, for placing things; ask `HeightmapHole` first.
HeightmapSetHoles :: proc(map_: ^Heightmap, holes: []u8) {
    assert(holes == nil || len(holes) >= (map_.width - 1) * (map_.depth - 1))
    map_.holes = holes[:(map_.width - 1) * (map_.depth - 1)] if holes != nil else nil
}

// Is the point over a hole, a whole cell or a part of one? False outside the map and on a map without holes.
HeightmapHole :: proc(map_: ^Heightmap, x, z: f32) -> bool {
    return holeKind(map_, x, z) != .NONE
}

// How many parts a cell is cut into along each side for fine holes
HEIGHTMAP_SUBCELLS :: 4

@(private = "package")
HoleKind :: enum u8 { NONE, PART, WHOLE }

// Over ground, over a part of a cell cut away, or over a hole cell (only those have a rim and a floor)
@(private = "package")
holeKind :: proc(map_: ^Heightmap, x, z: f32) -> HoleKind {
    if map_.holes == nil && map_.partial == nil { return .NONE }
    ix, iz, u, v, inside := locate(map_, x, z)
    if !inside { return .NONE }
    if isHole(map_, ix, iz) { return .WHOLE }
    if map_.partial != nil {
        i: int = min(int(u * HEIGHTMAP_SUBCELLS), HEIGHTMAP_SUBCELLS - 1)
        j: int = min(int(v * HEIGHTMAP_SUBCELLS), HEIGHTMAP_SUBCELLS - 1)
        if map_.partial[iz * (map_.width - 1) + ix] & (1 << u16(j * HEIGHTMAP_SUBCELLS + i)) != 0 { return .PART }
    }
    return .NONE
}

// Fine holes: a 4 x 4 grid of parts in every cell, so an opening can be a quarter of a cell (2 m in an 8 m grid). `partial` holds one u16 per cell (bit j * 4 + i is the part i along
// x, j along z), kept by the map, not copied; nil removes them. A cell with all 16 parts cut is a hole cell. The parts of a cell that is cut only in part are left out of the surface
// (the rest of the cell is cut into triangles that follow the same surface exactly), but they have no rim and no floor: those belong to whole cells.
HeightmapSetFineHoles :: proc(map_: ^Heightmap, partial: []u16) {
    assert(partial == nil || len(partial) >= (map_.width - 1) * (map_.depth - 1))
    map_.partial = partial[:(map_.width - 1) * (map_.depth - 1)] if partial != nil else nil
}

// Cuts the parts whose centre lies in the world rectangle `low` .. `high` (or fills them with `hole = false`); returns how many parts changed. Needs `HeightmapSetFineHoles`.
HeightmapCutHoleFine :: proc(map_: ^Heightmap, low, high: [2]f32, hole: bool = true) -> (changed: int) {
    assert(map_.partial != nil)
    part: f32 = map_.cell / HEIGHTMAP_SUBCELLS
    for iz in 0 ..< map_.depth - 1 {
        for ix in 0 ..< map_.width - 1 {
            cell_low: [2]f32 = {map_.origin.x + f32(ix) * map_.cell, map_.origin.y + f32(iz) * map_.cell}
            if cell_low.x > high.x || cell_low.y > high.y || cell_low.x + map_.cell < low.x || cell_low.y + map_.cell < low.y { continue }
            for j in 0 ..< HEIGHTMAP_SUBCELLS {
                for i in 0 ..< HEIGHTMAP_SUBCELLS {
                    x: f32 = cell_low.x + (f32(i) + 0.5) * part
                    z: f32 = cell_low.y + (f32(j) + 0.5) * part
                    if x < low.x || x > high.x || z < low.y || z > high.y { continue }
                    bit: u16 = 1 << u16(j * HEIGHTMAP_SUBCELLS + i)
                    mask: ^u16 = &map_.partial[iz * (map_.width - 1) + ix]
                    if (mask^ & bit != 0) != hole {
                        mask^ = mask^ | bit if hole else mask^ & ~bit
                        changed += 1
                    }
                }
            }
        }
    }
    return
}

// Makes the cells whose centre lies in the world rectangle `low` .. `high` (x and z) holes, or ground again with `hole = false`; returns how many cells changed. The map needs
// `HeightmapSetHoles` first. Centres, not overlap: a rectangle of two cells by two cells at cell centres cuts exactly four cells.
HeightmapCutHole :: proc(map_: ^Heightmap, low, high: [2]f32, hole: bool = true) -> (changed: int) {
    assert(map_.holes != nil)
    for iz in 0 ..< map_.depth - 1 {
        for ix in 0 ..< map_.width - 1 {
            x: f32 = map_.origin.x + (f32(ix) + 0.5) * map_.cell
            z: f32 = map_.origin.y + (f32(iz) + 0.5) * map_.cell
            if x < low.x || x > high.x || z < low.y || z > high.y { continue }
            flag: u8 = 1 if hole else 0
            if map_.holes[iz * (map_.width - 1) + ix] != flag {
                map_.holes[iz * (map_.width - 1) + ix] = flag
                changed += 1
            }
        }
    }
    return
}

@(private = "package")
isHole :: proc(map_: ^Heightmap, ix, iz: int) -> bool {
    return (map_.holes != nil && map_.holes[iz * (map_.width - 1) + ix] != 0) || (map_.partial != nil && map_.partial[iz * (map_.width - 1) + ix] == 0xFFFF)
}

// Is the point inside the ground, and the surface height over it: inside the footprint, not over a hole, below the surface and (when the ground has a thickness) not deeper than
// that. What every lift and "under the ground" test asks.
@(private = "package")
underSurface :: proc(map_: ^Heightmap, p: vec3) -> (surface: f32, under: bool) {
    inside: bool
    surface, inside = HeightmapHeight(map_, p.x, p.z)
    if !inside { return }
    switch holeKind(map_, p.x, p.z) {
    case .NONE:
    case .PART, .WHOLE:
        // over a hole there is ground only where it has a floor, and that is the floor
        if map_.floor_depth <= 0 { return }
        surface -= map_.floor_depth
    }
    if p.y >= surface { return }
    return surface, map_.thickness <= 0 || p.y > surface - map_.thickness
}

// Makes the ground a slab: solid only down to `thickness` below the surface, nothing under it (0, the start, is solid all the way down). Caves under the map need it, else every
// point of a cave counts as inside the ground and is lifted onto the surface. The surface still blocks from below (a sweep up inside a cave meets it), only the "already inside" tests,
// lifts and contacts of a start position stop at the slab. Pick a thickness bigger than the deepest a shape can sink in one move and smaller than the roof of any cave.
HeightmapSetThickness :: proc(map_: ^Heightmap, thickness: f32) {
    map_.thickness = thickness
}

// What the ground is made of under a point: the material of the cell, `ok` false outside the map or when it has no materials. For a hit of a ray or a sweep ask at `hit.point`
// (a point on a shared edge belongs to the cell on its higher side).
HeightmapMaterial :: proc(map_: ^Heightmap, x, z: f32) -> (material: u8, ok: bool) {
    if map_.materials == nil { return }
    ix, iz, _, _, inside := locate(map_, x, z)
    if !inside { return }
    return map_.materials[iz * (map_.width - 1) + ix], true
}

// The world rectangle the map covers: x and z of the first sample and of the last
HeightmapExtent :: proc(map_: ^Heightmap) -> (min, max: [2]f32) {
    min = map_.origin
    max = map_.origin + {f32(map_.width - 1), f32(map_.depth - 1)} * map_.cell
    return
}

// A sample by index; an index outside the map is clamped to the border
HeightmapAt :: proc(map_: ^Heightmap, ix, iz: int) -> f32 {
    return map_.heights[clamp(iz, 0, map_.depth - 1) * map_.width + clamp(ix, 0, map_.width - 1)]
}

// Finds the lowest and the highest sample again: call it after changing `heights` directly (the procs of this file that change heights do it themselves)
HeightmapRefresh :: proc(map_: ^Heightmap) {
    map_.low, map_.high = math.F32_MAX, -math.F32_MAX
    for h in map_.heights {
        map_.low, map_.high = min(map_.low, h), max(map_.high, h)
    }
    if map_.blocks != nil { buildBlocks(map_) }
}

// How many floats `HeightmapSetBlocks` needs: two per block of `block_cells` x `block_cells` cells, and with `factor` above 1 two per block of that many blocks a side for the second level
HeightmapBlocksSize :: proc(map_: ^Heightmap, block_cells: int = 8, factor: int = 1) -> int {
    size: int = 2 * blocksAcross(map_.width, block_cells) * blocksAcross(map_.depth, block_cells)
    if factor > 1 { size += 2 * blocksAcross(map_.width, block_cells * factor) * blocksAcross(map_.depth, block_cells * factor) }
    return size
}

// Gives the map a coarse level of lowest and highest heights over blocks of cells (`storage` is `HeightmapBlocksSize` floats, kept by reference like the heights; written after
// `HeightmapInit` / `HeightmapView`, which start a map without it; nil removes it). A ray cast then skips a whole block whose height range the ray does not meet, so a long sight
// line over a big map looks at a few blocks and the cells of the ones it passes near, not every cell under it. With `factor` above 1 there is a second level of blocks of `factor` x
// `factor` blocks that is tried first: for maps of thousands of samples a side (a level of 8 cell blocks has thousands of blocks to walk then). `HeightmapRefresh` (and what calls it)
// keeps it true; `HeightmapSet` widens it. Answers do not change, only the cost. 8 to 16 suits maps of 500 samples a side, 8 with factor 8 maps of 4 000; tiles can take one each.
HeightmapSetBlocks :: proc(map_: ^Heightmap, storage: []f32, block_cells: int = 8, factor: int = 1) {
    assert(block_cells >= 2 && factor >= 1)
    if storage == nil {
        map_.blocks, map_.blocks2, map_.block_cells, map_.block_factor = nil, nil, 0, 0
        return
    }
    map_.block_cells = block_cells
    first: int = 2 * blocksAcross(map_.width, block_cells) * blocksAcross(map_.depth, block_cells)
    map_.blocks = storage[:first]
    map_.blocks2, map_.block_factor = nil, 0
    if factor > 1 {
        map_.blocks2 = storage[first:HeightmapBlocksSize(map_, block_cells, factor)]
        map_.block_factor = factor
    }
    buildBlocks(map_)
}

@(private = "package")
blocksAcross :: proc(samples, block_cells: int) -> int {
    return (samples - 1 + block_cells - 1) / block_cells
}

// A block covers the samples of its cells, the far edge column included (a cell's corners reach one sample past it)
@(private = "file")
buildBlocks :: proc(map_: ^Heightmap) {
    across: int = blocksAcross(map_.width, map_.block_cells)
    down: int = blocksAcross(map_.depth, map_.block_cells)
    for bz in 0 ..< down {
        for bx in 0 ..< across {
            low, high: f32 = math.F32_MAX, -math.F32_MAX
            for iz in bz * map_.block_cells ..= min((bz + 1) * map_.block_cells, map_.depth - 1) {
                for ix in bx * map_.block_cells ..= min((bx + 1) * map_.block_cells, map_.width - 1) {
                    h: f32 = map_.heights[iz * map_.width + ix]
                    low, high = min(low, h), max(high, h)
                }
            }
            map_.blocks[2 * (bz * across + bx)], map_.blocks[2 * (bz * across + bx) + 1] = low, high
        }
    }
    if map_.blocks2 == nil { return }
    // the second level: the range of the blocks under each of its blocks
    f: int = map_.block_factor
    across2: int = blocksAcross(map_.width, map_.block_cells * f)
    down2: int = blocksAcross(map_.depth, map_.block_cells * f)
    for sz in 0 ..< down2 {
        for sx in 0 ..< across2 {
            low, high: f32 = math.F32_MAX, -math.F32_MAX
            for bz in sz * f ..< min((sz + 1) * f, down) {
                for bx in sx * f ..< min((sx + 1) * f, across) {
                    low, high = min(low, map_.blocks[2 * (bz * across + bx)]), max(high, map_.blocks[2 * (bz * across + bx) + 1])
                }
            }
            map_.blocks2[2 * (sz * across2 + sx)], map_.blocks2[2 * (sz * across2 + sx) + 1] = low, high
        }
    }
}

HeightmapSet :: proc(map_: ^Heightmap, ix, iz: int, height: f32) {
    assert(ix >= 0 && ix < map_.width && iz >= 0 && iz < map_.depth)
    map_.heights[iz * map_.width + ix] = height
    map_.low, map_.high = min(map_.low, height), max(map_.high, height)
    if map_.blocks != nil {
        // a sample on a block's edge belongs to the blocks on both sides; widening is enough (the next Refresh makes them tight)
        across: int = blocksAcross(map_.width, map_.block_cells)
        for bz in max((iz - 1) / map_.block_cells, 0) ..= min(iz / map_.block_cells, blocksAcross(map_.depth, map_.block_cells) - 1) {
            for bx in max((ix - 1) / map_.block_cells, 0) ..= min(ix / map_.block_cells, across - 1) {
                b: int = 2 * (bz * across + bx)
                map_.blocks[b], map_.blocks[b + 1] = min(map_.blocks[b], height), max(map_.blocks[b + 1], height)
            }
        }
        if map_.blocks2 != nil {
            size: int = map_.block_cells * map_.block_factor
            across2: int = blocksAcross(map_.width, size)
            for bz in max((iz - 1) / size, 0) ..= min(iz / size, blocksAcross(map_.depth, size) - 1) {
                for bx in max((ix - 1) / size, 0) ..= min(ix / size, across2 - 1) {
                    b: int = 2 * (bz * across2 + bx)
                    map_.blocks2[b], map_.blocks2[b + 1] = min(map_.blocks2[b], height), max(map_.blocks2[b + 1], height)
                }
            }
        }
    }
}

// Moves and stretches the heights so the lowest becomes `low` and the highest `high` (a flat map becomes `low`)
HeightmapRange :: proc(map_: ^Heightmap, low, high: f32) {
    HeightmapRefresh(map_)
    span: f32 = map_.high - map_.low
    for &h in map_.heights { h = low if span <= 0 else low + (h - map_.low) / span * (high - low) }
    HeightmapRefresh(map_)
}

// The cell under a point and where in it the point is (u along x, v along z, both 0 .. 1); a point outside the map is clamped to the border cell
@(private = "file")
locate :: proc(map_: ^Heightmap, x, z: f32) -> (ix, iz: int, u, v: f32, inside: bool) {
    gx: f32 = (x - map_.origin.x) / map_.cell
    gz: f32 = (z - map_.origin.y) / map_.cell
    inside = gx >= 0 && gz >= 0 && gx <= f32(map_.width - 1) && gz <= f32(map_.depth - 1)
    gx = clamp(gx, 0, f32(map_.width - 1))
    gz = clamp(gz, 0, f32(map_.depth - 1))
    ix = min(int(gx), map_.width - 2)
    iz = min(int(gz), map_.depth - 2)
    return ix, iz, gx - f32(ix), gz - f32(iz), inside
}

// The four corner heights of a cell: h00, h10 (next along x), h01 (next along z), h11
@(private = "package")
corners :: proc(map_: ^Heightmap, ix, iz: int) -> (h00, h10, h01, h11: f32) {
    row: int = iz * map_.width + ix
    return map_.heights[row], map_.heights[row + 1], map_.heights[row + map_.width], map_.heights[row + map_.width + 1]
}

// The height of the surface at (x, z); `inside` is false when the point is off the map (the height is then that of the nearest border point)
HeightmapHeight :: proc(map_: ^Heightmap, x, z: f32) -> (height: f32, inside: bool) {
    ix, iz, u, v, in_map := locate(map_, x, z)
    h00, h10, h01, h11 := corners(map_, ix, iz)
    if u >= v {
        height = h00 + u * (h10 - h00) + v * (h11 - h10)
    } else {
        height = h00 + u * (h11 - h01) + v * (h01 - h00)
    }
    return height, in_map
}

// The unit normal of the triangle under (x, z), pointing up
HeightmapNormal :: proc(map_: ^Heightmap, x, z: f32) -> vec3 {
    ix, iz, u, v, _ := locate(map_, x, z)
    h00, h10, h01, h11 := corners(map_, ix, iz)
    // the slope along x and along z of that triangle, per cell
    dx, dz: f32
    if u >= v {
        dx, dz = h10 - h00, h11 - h10
    } else {
        dx, dz = h11 - h01, h01 - h00
    }
    return linalg.normalize(vec3{-dx / map_.cell, 1, -dz / map_.cell})
}

// The angle between the surface and the flat ground under (x, z): 0 flat, pi / 2 upright
HeightmapSlope :: proc(map_: ^Heightmap, x, z: f32) -> f32 {
    return math.acos(clamp(HeightmapNormal(map_, x, z).y, -1, 1))
}

// The lowest and the highest point of the surface over a world rectangle (the samples around it count: the surface between them is flat triangles, so this is exact)
HeightmapRegionBounds :: proc(map_: ^Heightmap, min_xz, max_xz: [2]f32) -> (low, high: f32) {
    x0: int = int(math.floor((min_xz.x - map_.origin.x) / map_.cell))
    x1: int = int(math.ceil((max_xz.x - map_.origin.x) / map_.cell))
    z0: int = int(math.floor((min_xz.y - map_.origin.y) / map_.cell))
    z1: int = int(math.ceil((max_xz.y - map_.origin.y) / map_.cell))
    low, high = math.F32_MAX, -math.F32_MAX
    for iz in clamp(z0, 0, map_.depth - 1) ..= clamp(z1, 0, map_.depth - 1) {
        for ix in clamp(x0, 0, map_.width - 1) ..= clamp(x1, 0, map_.width - 1) {
            h: f32 = map_.heights[iz * map_.width + ix]
            low, high = min(low, h), max(high, h)
        }
    }
    return
}

// The two triangles of a cell in world coordinates
@(private = "package")
cellTriangles :: proc(map_: ^Heightmap, ix, iz: int) -> [2]geo.Triangle {
    h00, h10, h01, h11 := corners(map_, ix, iz)
    x0: f32 = map_.origin.x + f32(ix) * map_.cell
    z0: f32 = map_.origin.y + f32(iz) * map_.cell
    x1, z1: f32 = x0 + map_.cell, z0 + map_.cell
    return {
        {{x0, h00, z0}, {x0, h01, z1}, {x1, h11, z1}},
        {{x0, h00, z0}, {x1, h11, z1}, {x1, h10, z0}},
    }
}

// The most triangles one cell can give: a cell of cut parts, each with a floor and four walls (2 + 8 triangles), or two for a part that is left
SOLIDS_MAX :: 160

@(private = "package")
PartState :: enum u8 { OUT, SOLID, CUT }

// A part of a cell by its place in the grid of parts of the whole map (4 a cell): outside the map, ground, or cut away (a part cut in a fine mask, or a part of a hole cell)
@(private = "file")
partState :: proc(map_: ^Heightmap, gx, gz: int) -> PartState {
    if gx < 0 || gz < 0 || gx >= (map_.width - 1) * HEIGHTMAP_SUBCELLS || gz >= (map_.depth - 1) * HEIGHTMAP_SUBCELLS { return .OUT }
    ix, iz: int = gx / HEIGHTMAP_SUBCELLS, gz / HEIGHTMAP_SUBCELLS
    if isHole(map_, ix, iz) { return .CUT }
    if map_.partial != nil {
        bit: u16 = 1 << u16((gz % HEIGHTMAP_SUBCELLS) * HEIGHTMAP_SUBCELLS + gx % HEIGHTMAP_SUBCELLS)
        if map_.partial[iz * (map_.width - 1) + ix] & bit != 0 { return .CUT }
    }
    return .SOLID
}

// Does the map have any hole, whole or in parts (then walls and floors can hang under the surface)
@(private = "package")
hasHoles :: proc(map_: ^Heightmap) -> bool {
    return map_.holes != nil || map_.partial != nil
}

// What is solid in a cell, written to `solids` (the caller's buffer, nothing is cleared), and how many triangles: for a plain cell its two surface triangles. For a cell with cut parts
// (a hole cell is all 16 parts) every part that is left is two triangles, every part that is cut has, when the map has them, a floor (its own two triangles moved down by the floor depth)
// and a wall on each side where the next part, in this cell or the next, is ground (facing into the cut part, `rim_depth` deep, hanging from the surface). The corners of a part are on
// the cell's surface (`partPoint`: a part off the diagonal lies on one plane, one on it is split along it), so every piece is exact. Nothing is a wall at the border of the map.
@(private = "package")
cellSolids :: proc(map_: ^Heightmap, ix, iz: int, solids: ^[SOLIDS_MAX]geo.Triangle) -> (count: int) {
    mask: u16 = 0
    if isHole(map_, ix, iz) {
        mask = 0xFFFF
    } else if map_.partial != nil {
        mask = map_.partial[iz * (map_.width - 1) + ix]
    }
    h00, h10, h01, h11 := corners(map_, ix, iz)
    x0: f32 = map_.origin.x + f32(ix) * map_.cell
    z0: f32 = map_.origin.y + f32(iz) * map_.cell
    if mask == 0 {
        pair: [2]geo.Triangle = cellTriangles(map_, ix, iz)
        solids[0], solids[1] = pair[0], pair[1]
        return 2
    }
    if mask == 0xFFFF && map_.rim_depth <= 0 && map_.floor_depth <= 0 { return }
    step: f32 = 1.0 / HEIGHTMAP_SUBCELLS
    drop: vec3 = {0, map_.floor_depth, 0}
    for j in 0 ..< HEIGHTMAP_SUBCELLS {
        for i in 0 ..< HEIGHTMAP_SUBCELLS {
            u0, u1: f32 = f32(i) * step, f32(i + 1) * step
            v0, v1: f32 = f32(j) * step, f32(j + 1) * step
            p00: vec3 = partPoint(h00, h10, h01, h11, x0, z0, map_.cell, u0, v0)
            p10: vec3 = partPoint(h00, h10, h01, h11, x0, z0, map_.cell, u1, v0)
            p01: vec3 = partPoint(h00, h10, h01, h11, x0, z0, map_.cell, u0, v1)
            p11: vec3 = partPoint(h00, h10, h01, h11, x0, z0, map_.cell, u1, v1)
            if mask & (1 << u16(j * HEIGHTMAP_SUBCELLS + i)) == 0 {
                solids[count] = {p00, p01, p11}
                solids[count + 1] = {p00, p11, p10}
                count += 2
                continue
            }
            if map_.floor_depth > 0 {
                solids[count] = {p00 - drop, p01 - drop, p11 - drop}
                solids[count + 1] = {p00 - drop, p11 - drop, p10 - drop}
                count += 2
            }
            if map_.rim_depth <= 0 { continue }
            gx, gz: int = ix * HEIGHTMAP_SUBCELLS + i, iz * HEIGHTMAP_SUBCELLS + j
            if partState(map_, gx - 1, gz) == .SOLID { wallTriangles(solids, &count, p00, p01, map_.rim_depth, {1, 0, 0}) }
            if partState(map_, gx + 1, gz) == .SOLID { wallTriangles(solids, &count, p10, p11, map_.rim_depth, {-1, 0, 0}) }
            if partState(map_, gx, gz - 1) == .SOLID { wallTriangles(solids, &count, p00, p10, map_.rim_depth, {0, 0, 1}) }
            if partState(map_, gx, gz + 1) == .SOLID { wallTriangles(solids, &count, p01, p11, map_.rim_depth, {0, 0, -1}) }
        }
    }
    return
}

// The point of the cell's surface at (u, v) in 0 .. 1: the plane of the triangle it is in (u >= v is the one with the (1, 0) corner)
@(private = "file")
partPoint :: proc(h00, h10, h01, h11, x0, z0, cell, u, v: f32) -> vec3 {
    h: f32 = h00 + u * (h10 - h00) + v * (h11 - h10) if u >= v else h00 + u * (h11 - h01) + v * (h01 - h00)
    return {x0 + u * cell, h, z0 + v * cell}
}

// A wall under the edge a to b (the top corners) down `depth`, two triangles wound so that the normal (cross of c - a and b - a, as the rest of the file reads it) points `inward`
@(private = "file")
wallTriangles :: proc(solids: ^[SOLIDS_MAX]geo.Triangle, count: ^int, a, b: vec3, depth: f32, inward: vec3) {
    a_low: vec3 = a - {0, depth, 0}
    b_low: vec3 = b - {0, depth, 0}
    pair: [2]geo.Triangle = {{a, b, b_low}, {a, b_low, a_low}}
    for &triangle in pair {
        if linalg.dot(linalg.cross(triangle.c - triangle.a, triangle.b - triangle.a), inward) < 0 { triangle.b, triangle.c = triangle.c, triangle.b }
        solids[count^] = triangle
        count^ += 1
    }
}

// Gives the holes a rim: a wall of this depth under the edge of every hole where the ground goes on, facing into the hole (0, the start, leaves the edge open: a gap with no side).
// Without it a shape inside a hole moves sideways under the ground freely; with it a cave mouth has walls and the cave needs no shaft of its own. The wall hangs from the surface
// at the edge, so it is as deep as `depth` under it everywhere. Tiles do not wall a seam between two of their holes.
HeightmapSetRim :: proc(map_: ^Heightmap, depth: f32) {
    map_.rim_depth = max(depth, map_.floor_depth)
}

// Gives every hole a floor `depth` under the surface (the cell's own triangles moved down, so it follows the ground): a pit, a well, a cellar hatch with no cave geometry under it. 0,
// the start, leaves the hole open. A pit needs walls as deep as its floor, so the rim is raised to at least `depth` (`HeightmapSetRim` never goes below the floor either). Everything
// that meets the ground meets the floor too; under the floor counts as inside the ground (within the thickness). `HeightmapFloorHeight` is the height to stand on.
HeightmapSetFloor :: proc(map_: ^Heightmap, depth: f32) {
    map_.floor_depth = depth
    map_.rim_depth = max(map_.rim_depth, depth)
}

// The height of the ground to stand on at a point: the surface, the floor of a hole that has one, and `ok` false over a hole with no floor or outside the map
HeightmapFloorHeight :: proc(map_: ^Heightmap, x, z: f32) -> (height: f32, ok: bool) {
    surface, inside := HeightmapHeight(map_, x, z)
    if !inside { return }
    switch holeKind(map_, x, z) {
    case .NONE:
    case .PART, .WHOLE:
        if map_.floor_depth <= 0 { return }
        return surface - map_.floor_depth, true
    }
    return surface, true
}

// The first point of the surface that the ray meets within `max_distance`; the normal points up. A ray that starts below the surface hits it from underneath.
// It walks the cells the ray crosses (grid traversal of Amanatides and Woo) and tests a cell's two triangles only when the ray's height range over the cell meets the cell's.
HeightmapRaycast :: proc(map_: ^Heightmap, ray: geo.Ray, max_distance: f32 = math.F32_MAX) -> (hit: geo.Hit, ok: bool) {
    // the ray in cell units, clipped to the box of the map
    origin: vec3 = {(ray.origin.x - map_.origin.x) / map_.cell, ray.origin.y, (ray.origin.z - map_.origin.y) / map_.cell}
    direction: vec3 = {ray.direction.x / map_.cell, ray.direction.y, ray.direction.z / map_.cell}
    box_low: vec3 = {0, map_.low - (map_.rim_depth if hasHoles(map_) else 0), 0}
    box_high: vec3 = {f32(map_.width - 1), map_.high, f32(map_.depth - 1)}
    t_in, t_out: f32 = 0, max_distance
    for axis in 0 ..< 3 {
        if abs(direction[axis]) < 1e-12 {
            if origin[axis] < box_low[axis] || origin[axis] > box_high[axis] { return }
            continue
        }
        a: f32 = (box_low[axis] - origin[axis]) / direction[axis]
        b: f32 = (box_high[axis] - origin[axis]) / direction[axis]
        t_in, t_out = max(t_in, min(a, b)), min(t_out, max(a, b))
    }
    if t_in > t_out { return }

    start: vec3 = origin + direction * t_in
    ix: int = clamp(int(math.floor(start.x)), 0, map_.width - 2)
    iz: int = clamp(int(math.floor(start.z)), 0, map_.depth - 2)
    step_x: int = 1 if direction.x > 0 else -1
    step_z: int = 1 if direction.z > 0 else -1
    // the ray parameter at which it leaves the current cell along x and along z, and how much one whole cell adds
    next_x: f32 = math.INF_F32
    next_z: f32 = math.INF_F32
    delta_x: f32 = math.INF_F32
    delta_z: f32 = math.INF_F32
    if abs(direction.x) > 1e-12 {
        delta_x = 1 / abs(direction.x)
        next_x = (f32(ix + (1 if step_x > 0 else 0)) - origin.x) / direction.x
    }
    if abs(direction.z) > 1e-12 {
        delta_z = 1 / abs(direction.z)
        next_z = (f32(iz + (1 if step_z > 0 else 0)) - origin.z) / direction.z
    }
    t: f32 = t_in
    last_x, last_z: [2]int = {-1, -1}, {-1, -1}
    levels: int = 2 if map_.blocks2 != nil else 1
    walk: for t <= t_out {
        t_exit: f32 = min(next_x, next_z, t_out)
        if map_.blocks != nil {
            // entering a block, the coarse level first: when the ray stays above or below everything in it, the whole block is passed at once
            for pass in 0 ..< levels {
                coarse: bool = levels == 2 && pass == 0
                size: int = map_.block_cells * (map_.block_factor if coarse else 1)
                if ix / size == last_x[pass] && iz / size == last_z[pass] { continue }
                block_x, block_z: int = ix / size, iz / size
                last_x[pass], last_z[pass] = block_x, block_z
                across: int = blocksAcross(map_.width, size)
                table: []f32 = map_.blocks2 if coarse else map_.blocks
                block_low: f32 = table[2 * (block_z * across + block_x)] - (map_.rim_depth if hasHoles(map_) else 0)
                block_high: f32 = table[2 * (block_z * across + block_x) + 1]
                leave_x: f32 = math.INF_F32
                leave_z: f32 = math.INF_F32
                if abs(direction.x) > 1e-12 { leave_x = (f32((block_x + (1 if step_x > 0 else 0)) * size) - origin.x) / direction.x }
                if abs(direction.z) > 1e-12 { leave_z = (f32((block_z + (1 if step_z > 0 else 0)) * size) - origin.z) / direction.z }
                leave: f32 = min(leave_x, leave_z, t_out)
                y_a: f32 = origin.y + direction.y * t
                y_b: f32 = origin.y + direction.y * leave
                slack: f32 = 1e-3 * max(1, block_high - block_low)
                if min(y_a, y_b) > block_high + slack || max(y_a, y_b) < block_low - slack {
                    if leave >= t_out { break walk }
                    // the first cell past the block, on the side the ray leaves through (the other index is where the ray is then, kept inside the block's range)
                    if leave_x <= leave_z {
                        ix = (block_x + 1) * size if step_x > 0 else block_x * size - 1
                        iz = clamp(int(math.floor(origin.z + direction.z * leave)), block_z * size, block_z * size + size - 1)
                    } else {
                        iz = (block_z + 1) * size if step_z > 0 else block_z * size - 1
                        ix = clamp(int(math.floor(origin.x + direction.x * leave)), block_x * size, block_x * size + size - 1)
                    }
                    if ix < 0 || ix > map_.width - 2 || iz < 0 || iz > map_.depth - 2 { break walk }
                    t = leave
                    if abs(direction.x) > 1e-12 { next_x = (f32(ix + (1 if step_x > 0 else 0)) - origin.x) / direction.x }
                    if abs(direction.z) > 1e-12 { next_z = (f32(iz + (1 if step_z > 0 else 0)) - origin.z) / direction.z }
                    continue walk
                }
            }
            t_exit = min(next_x, next_z, t_out)
        }
        h00, h10, h01, h11 := corners(map_, ix, iz)
        in_hole: bool = isHole(map_, ix, iz) || (map_.partial != nil && map_.partial[iz * (map_.width - 1) + ix] != 0)
        cell_low: f32 = min(h00, h10, h01, h11) - (map_.rim_depth if in_hole else 0)
        cell_high: f32 = max(h00, h10, h01, h11)
        y0: f32 = origin.y + direction.y * t
        y1: f32 = origin.y + direction.y * t_exit
        // a little slack: the clip and the traversal are rounded, the triangles decide
        slack: f32 = 1e-3 * max(1, abs(cell_high - cell_low))
        if min(y0, y1) <= cell_high + slack && max(y0, y1) >= cell_low - slack {
            triangles: [SOLIDS_MAX]geo.Triangle = ---
            triangle_count := cellSolids(map_, ix, iz, &triangles)
            best: geo.Hit
            found: bool
            for triangle in triangles[:triangle_count] {
                if h, got := geo.RaycastTriangle(ray, triangle, max_distance); got && (!found || h.t < best.t) {
                    best, found = h, true
                }
            }
            if found {
                // the ground is hit from above (or from under it, the normal still up); the wall of a hole faces the ray
                if in_hole && (isHole(map_, ix, iz) || abs(best.normal.y) < 1e-4) {
                    if linalg.dot(best.normal, ray.direction) > 0 { best.normal = -best.normal }
                } else if best.normal.y < 0 { best.normal = -best.normal }
                return best, true
            }
        }
        if t_exit >= t_out { break }
        t = t_exit
        if next_x < next_z {
            ix += step_x
            next_x += delta_x
        } else {
            iz += step_z
            next_z += delta_z
        }
        if ix < 0 || ix > map_.width - 2 || iz < 0 || iz > map_.depth - 2 { break }
    }
    return
}

// Is the straight line from a to b clear of the surface?
HeightmapLineOfSight :: proc(map_: ^Heightmap, a, b: vec3) -> bool {
    d: vec3 = b - a
    length: f32 = linalg.length(d)
    if length < 1e-6 { return true }
    _, hit := HeightmapRaycast(map_, {a, d / length}, length * (1 - 1e-5))
    return !hit
}

// Pushes a sphere that dips into the surface out along the way the surface leads (the closest point of the triangles around it): true when it moved. A sphere centre below the
// surface is lifted onto it first. Several overlapping triangles are resolved one after another, up to 64 rounds, the deepest dent each time, which settles a sphere in a valley.
HeightmapResolveSphere :: proc(map_: ^Heightmap, centre: ^vec3, radius: f32) -> (moved: bool) {
    // a centre inside the ground is lifted onto the surface first: the push below only knows the side of a triangle's plane
    if surface, under := underSurface(map_, centre^); under {
        centre.y = surface
        moved = true
    }
    reach: int = int(math.ceil(radius / map_.cell))
    for _ in 0 ..< 64 {
        ix, iz, _, _, _ := locate(map_, centre.x, centre.z)
        // the deepest dent first: pushing out of it often frees the others, and the next round looks again
        deepest: f32 = 0
        push: vec3
        for dz in -reach ..= reach {
            for dx in -reach ..= reach {
                cx, cz: int = ix + dx, iz + dz
                if cx < 0 || cz < 0 || cx > map_.width - 2 || cz > map_.depth - 2 { continue }
                solids: [SOLIDS_MAX]geo.Triangle = ---
                solid_count := cellSolids(map_, cx, cz, &solids)
                for triangle in solids[:solid_count] {
                    n: vec3 = linalg.normalize0(linalg.cross(triangle.c - triangle.a, triangle.b - triangle.a))
                    if n.y < 0 { n = -n }
                    nearest: vec3 = geo.ClosestTrianglePoint(triangle, centre^)
                    away: vec3 = centre^ - nearest
                    distance: f32 = linalg.length(away)
                    if distance >= radius - 1e-5 { continue }
                    // under the triangle's plane the way out is the normal, else the way the centre already leads
                    below: bool = linalg.dot(centre^ - triangle.a, n) < 0
                    direction: vec3 = n if below || distance < 1e-6 else away / distance
                    target: vec3 = nearest + direction * radius
                    if dent := radius - distance; dent > deepest {
                        deepest, push = dent, target
                    }
                }
            }
        }
        if deepest == 0 { break }
        centre^ = push
        moved = true
    }
    return
}

// Thermal erosion: material slides from a cell to a lower neighbour while the drop between them is steeper than `talus` (height per cell step), `strength` (0 .. 0.5) of the
// excess per neighbour and round. `scratch` must hold as many floats as the map; the four sided neighbourhood keeps the total height unchanged.
HeightmapErode :: proc(map_: ^Heightmap, scratch: []f32, rounds: int, talus: f32, strength: f32 = 0.25) {
    assert(len(scratch) >= len(map_.heights))
    limit: f32 = talus * map_.cell
    for _ in 0 ..< rounds {
        for i in 0 ..< len(map_.heights) { scratch[i] = 0 }
        for iz in 0 ..< map_.depth {
            for ix in 0 ..< map_.width {
                here: int = iz * map_.width + ix
                h: f32 = map_.heights[here]
                for offset in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
                    nx, nz: int = ix + offset.x, iz + offset.y
                    if nx < 0 || nz < 0 || nx >= map_.width || nz >= map_.depth { continue }
                    there: int = nz * map_.width + nx
                    drop: f32 = h - map_.heights[there]
                    if drop > limit {
                        moving: f32 = (drop - limit) * strength
                        scratch[here] -= moving
                        scratch[there] += moving
                    }
                }
            }
        }
        for i in 0 ..< len(map_.heights) { map_.heights[i] += scratch[i] }
    }
    HeightmapRefresh(map_)
}

// The first touch of a sphere (centre, radius) moving by `delta` over the surface: `t` is the fraction of `delta`, `point` the touching point on the surface, `normal` points away from
// the ground (up on a floor). Faces, edges and corners are exact (each is `geometry3d.SweepSphereTriangle`); only the cells under the sphere's path are looked at. A centre below the surface
// is inside the ground: a hit at 0 with a zero normal. A sphere that already touches only hits when the move goes into the ground.
HeightmapSphereSweep :: proc(map_: ^Heightmap, centre: vec3, radius: f32, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    if below(map_, centre) { return {0, centre, {}}, true }
    low: [2]f32 = {min(centre.x, centre.x + delta.x) - radius, min(centre.z, centre.z + delta.z) - radius}
    high: [2]f32 = {max(centre.x, centre.x + delta.x) + radius, max(centre.z, centre.z + delta.z) + radius}
    x0: int = clamp(int(math.floor((low.x - map_.origin.x) / map_.cell)), 0, map_.width - 2)
    x1: int = clamp(int(math.floor((high.x - map_.origin.x) / map_.cell)), 0, map_.width - 2)
    z0: int = clamp(int(math.floor((low.y - map_.origin.y) / map_.cell)), 0, map_.depth - 2)
    z1: int = clamp(int(math.floor((high.y - map_.origin.y) / map_.cell)), 0, map_.depth - 2)
    // the cells the box covers, skipped when they lie entirely below the lowest point of the sphere's path
    path_low: f32 = min(centre.y, centre.y + delta.y) - radius
    // block by block: a block the swept shape cannot reach is passed over whole (without blocks the whole range is one block)
    size, bx0, bx1, bz0, bz1 := sweepBlocks(map_, x0, x1, z0, z1)
    for bz in bz0 ..= bz1 {
        for bx in bx0 ..= bx1 {
            if blockMissed(map_, bx, bz, centre, radius, delta) { continue }
            for iz in max(z0, bz * size) ..= min(z1, bz * size + size - 1) {
                span_low, span_high, reached := rowSpan(map_, iz, centre, radius, delta)
                if !reached { continue }
                for ix in max(x0, bx * size, span_low) ..= min(x1, bx * size + size - 1, span_high) {
                    h00, h10, h01, h11 := corners(map_, ix, iz)
                    if path_low > max(h00, h10, h01, h11) { continue }
                    solids: [SOLIDS_MAX]geo.Triangle = ---
                    solid_count := cellSolids(map_, ix, iz, &solids)
                    for triangle in solids[:solid_count] {
                        // computed around the sphere's start: the sweep squares distances, and at a few kilometres from the origin a float cannot hold them (a hit was missed at x = 2000)
                        local: geo.Triangle = {triangle.a - centre, triangle.b - centre, triangle.c - centre}
                        if h, got := geo.SweepSphereTriangle({{}, radius}, delta, local); got && (!ok || h.t < hit.t) {
                            hit, ok = h, true
                            hit.point += centre
                        }
                    }
                }
            }
        }
    }
    if ok && hit.normal.y < 0 { hit.normal = -hit.normal }
    return
}

// The blocks of the cell range (x0 .. x1, z0 .. z1): their size in cells and the range of block indices. Without blocks the whole range is one block.
@(private = "package")
sweepBlocks :: proc(map_: ^Heightmap, x0, x1, z0, z1: int) -> (size, bx0, bx1, bz0, bz1: int) {
    if map_.blocks == nil { return max(map_.width, map_.depth), 0, 0, 0, 0 }
    size = map_.block_cells
    return size, x0 / size, x1 / size, z0 / size, z1 / size
}

// Can a shape that stays within `reach` of `centre` while it moves by `delta` not touch anything of block (bx, bz)? Always false without blocks. Worked around `centre`, like the
// sweeps (floats far from the origin).
@(private = "package")
blockMissed :: proc(map_: ^Heightmap, bx, bz: int, centre: vec3, reach: f32, delta: vec3) -> bool {
    if map_.blocks == nil { return false }
    across: int = blocksAcross(map_.width, map_.block_cells)
    rim: f32 = map_.rim_depth if hasHoles(map_) else 0
    side: f32 = f32(map_.block_cells) * map_.cell
    low: vec3 = {map_.origin.x + f32(bx) * side - centre.x, map_.blocks[2 * (bz * across + bx)] - rim - centre.y, map_.origin.y + f32(bz) * side - centre.z}
    high: vec3 = {low.x + side, map_.blocks[2 * (bz * across + bx) + 1] - centre.y, low.z + side}
    return !geo.OverlapsCapsuleBox({{}, delta, reach + 1e-2}, {low - 1e-3, high + 1e-3})
}

// The cells of row `iz` that a shape within `reach` of `centre` moving by `delta` can touch: the part of the move (seen from above) inside the row's band widened by `reach`, widened by
// `reach` along x. `reached` false when the move never comes near the row. Together with `blockMissed` it makes a long diagonal sweep look at the cells along its path, not the box.
@(private = "package")
rowSpan :: proc(map_: ^Heightmap, iz: int, centre: vec3, reach: f32, delta: vec3) -> (low, high: int, reached: bool) {
    band_low: f32 = map_.origin.y + f32(iz) * map_.cell - reach - 1e-2 - centre.z
    band_high: f32 = band_low + map_.cell + 2 * (reach + 1e-2)
    u0, u1: f32 = 0, 1
    if abs(delta.z) < 1e-9 {
        if 0 < band_low || 0 > band_high { return }
    } else {
        a, b: f32 = band_low / delta.z, band_high / delta.z
        u0, u1 = max(u0, min(a, b)), min(u1, max(a, b))
        if u0 > u1 { return }
    }
    x_a, x_b: f32 = centre.x + delta.x * u0, centre.x + delta.x * u1
    low = int(math.floor((min(x_a, x_b) - reach - 1e-2 - map_.origin.x) / map_.cell))
    high = int(math.floor((max(x_a, x_b) + reach + 1e-2 - map_.origin.x) / map_.cell))
    return low, high, low <= high
}

// How far a slide keeps off the surface it touched, so the next sweep does not start in contact
HEIGHTMAP_SLIDE_SKIN :: 1e-4

// Moves a sphere by `delta` and slides along the ground it meets: what is left of the move after a hit loses its part into the surface, up to `iterations` times. Gives the new
// centre and whether the ground stopped it at all. Where a slide runs along one triangle into the crease of the next the sweeps can leave the sphere a little inside (a sweep of a
// sphere that already touches ignores a surface it only moves along), so the end is pushed out with `HeightmapResolveSphere`: the result never dips into the ground.
HeightmapSphereSlide :: proc(map_: ^Heightmap, centre: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (position: vec3, hit: bool) {
    position = centre
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := HeightmapSphereSweep(map_, position, radius, remaining)
        if !ok {
            position += remaining
            break
        }
        hit = true
        if h.normal == {} { return position, true }
        position += remaining * h.t + h.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    if HeightmapResolveSphere(map_, &position, radius) { hit = true }
    return position, hit
}
