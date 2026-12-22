package terrain_lod

// The screen error rule and a pyramid of height boxes, the two parts of null3D's terrain quadtree (`packages/terrain/src/quadtree.ts`, `blocks.ts`) that fit this library's levels.
//
// A level is right for a cell while one cell of that level shows at most `error` pixels of ground. A cell of size s at distance d spans about s / d * (screen_height / (2 tan(fov / 2)))
// pixels, so level i (cells of `cell * 2^i` metres) is used from `distance >= cell * 2^i * scale` with `scale = screen_height / (2 tan(fov / 2) error)`. `ParamsScreenError` turns that
// into the `lod_ranges` of `Params`, so a narrow field of view keeps detail farther out, a taller screen does too, and `Select` stays as it is (neighbours one level apart, merging, flags).
//
// `Bounds` is the lowest and highest ground of every cell and of every 2, 4, 8 ... cell square of the grid, made once from any `range` proc (the heightmap's `HeightmapRegionBounds`,
// which reads samples) and answered in a few reads after that: `BoundsRange` has the signature of `Params.range`, so `params.range = BoundsRange; params.range_user = &bounds`.
//
// Limits: the levels are as many as `ParamsScreenError` is given (the coarsest keeps every cell beyond its range, whatever its error); `BoundsRange` answers the box of the block squares that
// meet the rectangle, so it can be larger than the exact one (never smaller); the pyramid is made again after the ground changes (`BoundsInit`, or `BoundsRefresh` for a region).

import "core:math"

// Pixels of ground per metre a cell shows at one metre of distance, over the error allowed: a cell of `size` metres meets the error at `size * ScreenScale(...)` metres. `fov_y` is
// the whole vertical angle in radians.
ScreenScale :: proc(fov_y, screen_height, error: f32) -> f32 {
    assert(error > 0 && screen_height > 0 && fov_y > 0 && fov_y < math.PI, "terrain_lod: error, screen height and field of view are positive")
    return screen_height / (2 * math.tan(fov_y * 0.5) * error)
}

// Sets `lod_count` ranges so that no cell of level 1 and up shows more than `error` pixels: range i is the distance where a cell of level i + 1 reaches the error, `cell * 2^(i+1) * scale`.
// `lods` is the number of ranges (1 to MAX_LODS - 1, levels = lods + 1).
ParamsScreenError :: proc(params: ^Params, fov_y, screen_height, error: f32, lods: int) {
    assert(lods >= 1 && lods <= MAX_LODS - 1, "terrain_lod: 1 to MAX_LODS - 1 ranges")
    scale: f32 = ScreenScale(fov_y, screen_height, error)
    params.lod_count = lods
    for i in 0 ..< lods { params.lod_ranges[i] = params.cell * f32(int(1) << uint(i + 1)) * scale }
}

// The error in pixels that a cell of level `lod` shows at `distance` metres (what the rule keeps under `error`).
CellScreenError :: proc(params: ^Params, lod: int, distance, fov_y, screen_height: f32) -> f32 {
    if distance <= 0 { return math.INF_F32 }
    return params.cell * f32(int(1) << uint(lod)) / distance * screen_height / (2 * math.tan(fov_y * 0.5))
}

MAX_BOUND_LEVELS :: 8

BoundsLevel :: struct {
    width, depth: int,
    low, high:    []f32,
}

Bounds :: struct {
    cell:   f32,
    origin: [2]f32,
    count:  int,                                // levels kept, 1 = only the cells
    levels: [MAX_BOUND_LEVELS]BoundsLevel,      // level k holds squares of 2^k cells
}

// The floats `BoundsInit` needs for a grid and `levels` levels (two per square, low and high)
BoundsCapacity :: proc(width, depth, levels: int) -> int {
    total: int = 0
    w, d: int = width, depth
    for _ in 0 ..< levels {
        total += 2 * w * d
        w, d = (w + 1) / 2, (d + 1) / 2
    }
    return total
}

// Makes the pyramid of a grid of `width` x `depth` cells of `cell` metres from `range`, in `storage` (`BoundsCapacity` floats); `levels` is how many levels to keep (1 to MAX_BOUND_LEVELS).
BoundsInit :: proc(bounds: ^Bounds, width, depth: int, cell: f32, origin: [2]f32, levels: int, storage: []f32, range: proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32), user: rawptr = nil) {
    assert(levels >= 1 && levels <= MAX_BOUND_LEVELS, "terrain_lod: 1 to MAX_BOUND_LEVELS levels")
    assert(len(storage) >= BoundsCapacity(width, depth, levels), "terrain_lod: bounds storage is shorter than BoundsCapacity")
    bounds^ = {cell = cell, origin = origin, count = levels}
    w, d: int = width, depth
    at: int = 0
    for k in 0 ..< levels {
        bounds.levels[k] = {width = w, depth = d, low = storage[at:][:w * d], high = storage[at + w * d:][:w * d]}
        at += 2 * w * d
        w, d = (w + 1) / 2, (d + 1) / 2
    }
    BoundsRefresh(bounds, {origin.x, origin.y}, {origin.x + f32(width) * cell, origin.y + f32(depth) * cell}, range, user)
}

// Makes the cells that meet the world rectangle again (after the ground changed there) and every square above them
BoundsRefresh :: proc(bounds: ^Bounds, low, high: [2]f32, range: proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32), user: rawptr = nil) {
    base: ^BoundsLevel = &bounds.levels[0]
    x0: int = max(int(math.floor((low.x - bounds.origin.x) / bounds.cell)), 0)
    z0: int = max(int(math.floor((low.y - bounds.origin.y) / bounds.cell)), 0)
    x1: int = min(int(math.ceil((high.x - bounds.origin.x) / bounds.cell)), base.width)
    z1: int = min(int(math.ceil((high.y - bounds.origin.y) / bounds.cell)), base.depth)
    for z in z0 ..< z1 {
        for x in x0 ..< x1 {
            cell_low: [2]f32 = bounds.origin + {f32(x), f32(z)} * bounds.cell
            base.low[z * base.width + x], base.high[z * base.width + x] = range(user, cell_low, cell_low + bounds.cell)
        }
    }
    for k in 1 ..< bounds.count {
        below: ^BoundsLevel = &bounds.levels[k - 1]
        here: ^BoundsLevel = &bounds.levels[k]
        for z in z0 >> uint(k) ..= min((max(z1 - 1, 0)) >> uint(k), here.depth - 1) {
            for x in x0 >> uint(k) ..= min((max(x1 - 1, 0)) >> uint(k), here.width - 1) {
                lowest, highest: f32 = math.INF_F32, -math.INF_F32
                for dz in 0 ..< 2 {
                    for dx in 0 ..< 2 {
                        bx, bz: int = x * 2 + dx, z * 2 + dz
                        if bx >= below.width || bz >= below.depth { continue }
                        lowest = min(lowest, below.low[bz * below.width + bx])
                        highest = max(highest, below.high[bz * below.width + bx])
                    }
                }
                here.low[z * here.width + x], here.high[z * here.width + x] = lowest, highest
            }
        }
    }
}

// The lowest and highest ground of a world rectangle: the squares of the coarsest level that meet it in at most 2 x 2 blocks, so it is a handful of reads, and never smaller than the
// exact box. The signature of `Params.range`: `params.range = BoundsRange; params.range_user = &bounds`. A rectangle off the grid answers (0, 0).
BoundsRange :: proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32) {
    bounds: ^Bounds = cast(^Bounds)user
    base: ^BoundsLevel = &bounds.levels[0]
    x0: int = max(int(math.floor((low.x - bounds.origin.x) / bounds.cell)), 0)
    z0: int = max(int(math.floor((low.y - bounds.origin.y) / bounds.cell)), 0)
    x1: int = min(int(math.ceil((high.x - bounds.origin.x) / bounds.cell)) - 1, base.width - 1)
    z1: int = min(int(math.ceil((high.y - bounds.origin.y) / bounds.cell)) - 1, base.depth - 1)
    if x1 < x0 || z1 < z0 { return 0, 0 }
    k: int = 0
    for k + 1 < bounds.count && ((x1 >> uint(k)) - (x0 >> uint(k)) > 1 || (z1 >> uint(k)) - (z0 >> uint(k)) > 1) { k += 1 }
    level: ^BoundsLevel = &bounds.levels[k]
    lowest, highest = math.INF_F32, -math.INF_F32
    for z in z0 >> uint(k) ..= z1 >> uint(k) {
        for x in x0 >> uint(k) ..= x1 >> uint(k) {
            lowest = min(lowest, level.low[z * level.width + x])
            highest = max(highest, level.high[z * level.width + x])
        }
    }
    return
}
