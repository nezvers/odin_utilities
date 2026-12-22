package foliage

// Foliage for a big world: millions of grass blades, bushes and trees that cost no memory until they are near. Nothing is stored per instance. A cell of the world (`Layer.cell`
// metres a side) makes its instances from a hash of its own coordinates, so the same cell always gives the same instances (a seed, no random state), painting a density mask changes
// only the cells it touches, and the ground can change under a cell without the cell moving. The caller owns all memory: the output slices, the cache slots, the mask.
//
//   layer := foliage.Layer{seed = 1, cell = 16, per_cell = 400, scale_min = 0.8, scale_max = 1.2, slope_max = 0.7, ...}
//   foliage.LayerLods(&layer, {20, 50, 120})                  // the end distance of each level of detail
//   n := foliage.Select(&layer, ground, view, 200_000, cells[:])  // the cells to draw, nearest first, within an instance budget
//   for cell in cells[:n] { list := foliage.CacheGet(&cache, &layer, ground, &mask, cell.cx, cell.cz, int(cell.lod)); ... draw list ... }
//
// Not a renderer: `PackTransforms` writes the 3x4 rows that an instanced draw (a multimesh, a vertex buffer of instances) takes. The ground comes through three procs (`Ground`), so
// the heightmap of `../heightmap`, a mesh raycast or a noise function can stand under the foliage. Imports `../geometry3d` for the frustum.
//
// Limits: one layer is one kind of foliage (a game keeps one `Layer`, `Cache` and `Mask` per kind); a cell holds at most `Layer.per_cell` instances; the cache is direct mapped (two cells
// that share a slot evict each other, nothing is lost but the work).

import geo "../geometry3d"
import "core:math"
import "core:slice"

vec3 :: [3]f32

MAX_LODS :: 6

// A placed plant. `up` is the direction it grows (the surface normal mixed with straight up by `Layer.align`), `yaw` turns it around `up`, `shade` is a random 0 .. 255 the shader can
// use for color variation, `variant` picks one of `Layer.variants` meshes.
Instance :: struct {
    position: vec3,
    up:       vec3,
    yaw:      f32,
    scale:    f32,
    variant:  u8,
    shade:    u8,
}

Layer :: struct {
    seed:       u32,
    cell:       f32,         // metres a side of one cell
    per_cell:   int,         // candidate points of a cell at full density and level 0
    scale_min:  f32,
    scale_max:  f32,
    slope_max:  f32,         // radians from flat: steeper ground has no plants
    height_min: f32,         // the ground must be at least / at most this high (world y)
    height_max: f32,
    align:      f32,         // 0: straight up, 1: along the ground normal
    variants:   int,         // number of meshes to choose from (at least 1)
    min_distance: f32,       // no two plants of the layer closer than this (metres, at most `cell`); 0: no rule. For trees: keep `per_cell` small, the test costs per_cell^2 a cell
    height_pad: f32,         // how tall the plants grow, so a cell's box is tall enough for the frustum test
    fade:       f32,         // metres before the last range where the plants fade out (see `LayerFade`)
    lod_count:  int,
    lod_ranges: [MAX_LODS]f32,
}

// The ground under the foliage. `range` answers the lowest and highest ground in a rectangle of the world (the heightmap's `HeightmapRegionBounds`); without it a whole-world
// range `(low, high)` of `LayerBounds` is used, which is correct and only culls less.
Ground :: struct {
    user:   rawptr,
    height: proc(user: rawptr, x, z: f32) -> (height: f32, ok: bool),    // ok false: no ground (a hole, off the map)
    normal: proc(user: rawptr, x, z: f32) -> vec3,
    range:  proc(user: rawptr, low, high: [2]f32) -> (lowest, highest: f32),
    // used when `range` is nil
    world_low:  f32,
    world_high: f32,
}

// Sets the end distance of each level (nearest first, increasing). Level i is drawn from ranges[i-1] to ranges[i]; nothing is drawn beyond the last.
LayerLods :: proc(layer: ^Layer, ranges: []f32) {
    assert(len(ranges) >= 1 && len(ranges) <= MAX_LODS, "foliage: 1 to MAX_LODS levels")
    layer.lod_count = len(ranges)
    for r, i in ranges {
        assert(i == 0 || r > ranges[i - 1], "foliage: the ranges increase")
        layer.lod_ranges[i] = r
    }
}

// 1 at the camera side, falling to 0 at the last range over `layer.fade` metres: multiply the alpha or the scale of a plant by it so the far edge does not pop.
LayerFade :: proc(layer: ^Layer, distance: f32) -> f32 {
    if layer.fade <= 0 || layer.lod_count == 0 { return 1 }
    end: f32 = layer.lod_ranges[layer.lod_count - 1]
    return math.clamp((end - distance) / layer.fade, 0, 1)
}

// The level for a distance, `lod_count` (nothing is drawn) beyond the last range.
LayerLod :: proc(layer: ^Layer, distance: f32) -> int {
    for i in 0 ..< layer.lod_count {
        if distance < layer.lod_ranges[i] { return i }
    }
    return layer.lod_count
}

// ---- the hash: the whole randomness of the library ----

// splitmix64 over the cell, the candidate and the layer's seed: the same inputs give the same number on every machine and every run.
@(private)
mix :: proc(seed: u32, cx, cz, i: int, channel: u64) -> u64 {
    z: u64 = u64(seed) * 0x9E3779B97F4A7C15
    z += u64(i64(cx)) * 0xBF58476D1CE4E5B9
    z ~= u64(i64(cz)) * 0x94D049BB133111EB
    z += u64(i) * 0xD6E8FEB86659FD93 + channel * 0xCA5A826395121157
    z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * 0x94D049BB133111EB
    return z ~ (z >> 31)
}

// 0 .. 1 from one channel of the hash
@(private)
unit :: proc(seed: u32, cx, cz, i: int, channel: u64) -> f32 {
    return f32(mix(seed, cx, cz, i, channel) >> 40) * (1.0 / f32(1 << 24))
}

// ---- the density mask ----

// One byte of density per mask cell (0: none, 255: full), painted by the user. Outside the mask the density is 0.
Mask :: struct {
    values:  []u8,
    width:   int,
    depth:   int,
    cell:    f32,
    origin:  [2]f32,         // world x, z of sample (0, 0)
    version: u32,            // counts the paints
}

MaskInit :: proc(mask: ^Mask, values: []u8, width, depth: int, cell: f32, origin: [2]f32 = {}, fill: u8 = 255) {
    assert(len(values) >= width * depth && width >= 2 && depth >= 2 && cell > 0, "foliage: mask storage")
    mask^ = {values = values[:width * depth], width = width, depth = depth, cell = cell, origin = origin}
    for &v in mask.values { v = fill }
}

// The density 0 .. 1 at a point (bilinear between the four samples around it).
MaskAt :: proc(mask: ^Mask, x, z: f32) -> f32 {
    fx: f32 = (x - mask.origin.x) / mask.cell
    fz: f32 = (z - mask.origin.y) / mask.cell
    if fx < 0 || fz < 0 || fx > f32(mask.width - 1) || fz > f32(mask.depth - 1) { return 0 }
    ix: int = min(int(fx), mask.width - 2)
    iz: int = min(int(fz), mask.depth - 2)
    tx: f32 = fx - f32(ix)
    tz: f32 = fz - f32(iz)
    a: f32 = f32(mask.values[iz * mask.width + ix])
    b: f32 = f32(mask.values[iz * mask.width + ix + 1])
    c: f32 = f32(mask.values[(iz + 1) * mask.width + ix])
    d: f32 = f32(mask.values[(iz + 1) * mask.width + ix + 1])
    return (a + (b - a) * tx + (c - a + (a - b - c + d) * tx) * tz) * (1.0 / 255.0)
}

// A round brush: moves the samples within `radius` of `centre` toward `target` (0 erases, 255 plants) by `strength` (0 .. 1) at the middle, less toward the rim. Returns the world
// rectangle that changed, which goes to `CacheInvalidate`.
MaskPaint :: proc(mask: ^Mask, centre: [2]f32, radius: f32, target: u8, strength: f32) -> (low, high: [2]f32) {
    low = centre - radius
    high = centre + radius
    x0: int = max(int(math.floor((low.x - mask.origin.x) / mask.cell)), 0)
    z0: int = max(int(math.floor((low.y - mask.origin.y) / mask.cell)), 0)
    x1: int = min(int(math.ceil((high.x - mask.origin.x) / mask.cell)), mask.width - 1)
    z1: int = min(int(math.ceil((high.y - mask.origin.y) / mask.cell)), mask.depth - 1)
    for iz in z0 ..= z1 {
        for ix in x0 ..= x1 {
            dx: f32 = mask.origin.x + f32(ix) * mask.cell - centre.x
            dz: f32 = mask.origin.y + f32(iz) * mask.cell - centre.y
            t: f32 = (dx * dx + dz * dz) / (radius * radius)
            if t >= 1 { continue }
            weight: f32 = math.clamp(strength * (1 - t), 0, 1)
            old: f32 = f32(mask.values[iz * mask.width + ix])
            mask.values[iz * mask.width + ix] = u8(math.clamp(old + (f32(target) - old) * weight + 0.5, 0, 255))
        }
    }
    mask.version += 1
    return
}

// ---- the instances of one cell ----

// Fills `out` with the instances of the cell (cx, cz) at level `lod` and returns how many. Candidate i of a cell is the same point at every level and every call, the levels only keep
// fewer of them (level l keeps one in 2^l, always the same ones, so a plant that is there at a distance is also there when you come close) and grow what is kept by sqrt(2^l), so a
// far field covers as much ground. A candidate is dropped when the mask says so, when there is no ground, when the ground is too steep or outside the height band. `mask` may be nil.
Scatter :: proc(layer: ^Layer, ground: Ground, mask: ^Mask, cx, cz: int, lod: int, out: []Instance) -> int {
    count: int = 0
    keep: f32 = 1.0 / f32(int(1) << uint(lod))
    grow: f32 = math.sqrt(f32(int(1) << uint(lod)))
    cos_slope: f32 = math.cos(layer.slope_max)
    for i in 0 ..< layer.per_cell {
        if count >= len(out) { break }
        // the cheapest tests first: the thinning of the level, then the mask, before the ground is asked
        if unit(layer.seed, cx, cz, i, 2) >= keep { continue }
        x: f32 = (f32(cx) + unit(layer.seed, cx, cz, i, 0)) * layer.cell
        z: f32 = (f32(cz) + unit(layer.seed, cx, cz, i, 1)) * layer.cell
        if mask != nil && unit(layer.seed, cx, cz, i, 3) >= MaskAt(mask, x, z) { continue }
        height, ok := ground.height(ground.user, x, z)
        if !ok || height < layer.height_min || height > layer.height_max { continue }
        normal: vec3 = ground.normal(ground.user, x, z)
        if normal.y < cos_slope { continue }
        if layer.min_distance > 0 && crowded(layer, cx, cz, i, x, z) { continue }
        up: vec3 = normalize(vec3{0, 1, 0} + (normal - vec3{0, 1, 0}) * layer.align)
        variant: u8 = 0
        if layer.variants > 1 { variant = u8(min(int(unit(layer.seed, cx, cz, i, 6) * f32(layer.variants)), layer.variants - 1)) }
        out[count] = {
            position = {x, height, z},
            up       = up,
            yaw      = unit(layer.seed, cx, cz, i, 4) * math.TAU,
            scale    = (layer.scale_min + (layer.scale_max - layer.scale_min) * unit(layer.seed, cx, cz, i, 5)) * grow,
            variant  = variant,
            shade    = u8(unit(layer.seed, cx, cz, i, 7) * 255),
        }
        count += 1
    }
    return count
}

// Matern type II thinning: a candidate gives way when another candidate (of its cell or of the 8 around it) within `min_distance` has a lower priority number. Every candidate counts, whether
// the mask, the ground or the level would keep it or not, so the answer for a plant never depends on a brush stroke, the ground under its neighbour or the level: painting still changes only
// the cells it touches and the far level's plants are still a subset of the near level's. Neighbouring cells need no data from each other beyond the hash.
@(private)
crowded :: proc(layer: ^Layer, cx, cz, i: int, x, z: f32) -> bool {
    assert(layer.min_distance <= layer.cell, "foliage: min_distance is at most the cell size")
    limit: f32 = layer.min_distance * layer.min_distance
    mine: u64 = mix(layer.seed, cx, cz, i, 8)
    for dz in -1 ..= 1 {
        for dx in -1 ..= 1 {
            ox: int = cx + dx
            oz: int = cz + dz
            // the whole neighbour cell is too far to hold a close plant: skip its candidates
            near_x: f32 = max(f32(ox) * layer.cell - x, 0, x - f32(ox + 1) * layer.cell)
            near_z: f32 = max(f32(oz) * layer.cell - z, 0, z - f32(oz + 1) * layer.cell)
            if near_x * near_x + near_z * near_z >= limit { continue }
            for j in 0 ..< layer.per_cell {
                if dx == 0 && dz == 0 && j == i { continue }
                px: f32 = (f32(ox) + unit(layer.seed, ox, oz, j, 0)) * layer.cell
                pz: f32 = (f32(oz) + unit(layer.seed, ox, oz, j, 1)) * layer.cell
                if (px - x) * (px - x) + (pz - z) * (pz - z) >= limit { continue }
                // the lower number wins; equal numbers (never in practice) go to the lower cell and index
                other: u64 = mix(layer.seed, ox, oz, j, 8)
                if other < mine || (other == mine && (oz < cz || (oz == cz && (ox < cx || (ox == cx && j < i))))) { return true }
            }
        }
    }
    return false
}

@(private)
normalize :: proc(v: vec3) -> vec3 {
    length: f32 = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    if length < 1e-6 { return {0, 1, 0} }
    return v / length
}

// ---- which cells to draw ----

View :: struct {
    eye:         vec3,
    frustum:     geo.Frustum,
    use_frustum: bool,           // false: every cell in range counts (a shadow pass, a 360 degree view)
}

CellRef :: struct {
    cx, cz:   int,
    lod:      u8,
    distance: f32,               // metres from the eye to the nearest point of the cell (on the ground plane)
    estimate: int,               // instances this cell is counted as in the budget (`per_cell` >> lod, at least 1)
}

// The most cells `Select` can return for a layer, so you can size the output: the square of cells within the last range.
SelectCapacity :: proc(layer: ^Layer) -> int {
    reach: int = int(math.ceil(layer.lod_ranges[layer.lod_count - 1] / layer.cell)) + 1
    side: int = reach * 2 + 1
    return side * side
}

// The cells to draw, nearest first, in `out` (at least `SelectCapacity` long); returns how many. A cell is chosen when its nearest point is within the last range and its box (the
// ground's range over the cell, plus `height_pad` above) meets the frustum. The cells are taken nearest first until their estimates add up to `budget` instances (0: no limit), so a
// crowded view loses the far cells and never the near ones: the draw time is bounded by the budget.
Select :: proc(layer: ^Layer, ground: Ground, view: View, budget: int, out: []CellRef) -> int {
    assert(layer.lod_count > 0, "foliage: set the levels with LayerLods")
    assert(len(out) >= SelectCapacity(layer), "foliage: output smaller than SelectCapacity")
    end: f32 = layer.lod_ranges[layer.lod_count - 1]
    x0: int = int(math.floor((view.eye.x - end) / layer.cell))
    x1: int = int(math.floor((view.eye.x + end) / layer.cell))
    z0: int = int(math.floor((view.eye.z - end) / layer.cell))
    z1: int = int(math.floor((view.eye.z + end) / layer.cell))
    count: int = 0
    for cz in z0 ..= z1 {
        for cx in x0 ..= x1 {
            low: [2]f32 = {f32(cx) * layer.cell, f32(cz) * layer.cell}
            high: [2]f32 = low + layer.cell
            dx: f32 = max(low.x - view.eye.x, 0, view.eye.x - high.x)
            dz: f32 = max(low.y - view.eye.z, 0, view.eye.z - high.y)
            distance: f32 = math.sqrt(dx * dx + dz * dz)
            if distance >= end { continue }
            if view.use_frustum {
                lowest, highest: f32 = ground.world_low, ground.world_high
                if ground.range != nil { lowest, highest = ground.range(ground.user, low, high) }
                box: geo.Box = {{low.x, lowest, low.y}, {high.x, highest + layer.height_pad, high.y}}
                if !geo.OverlapsFrustumBox(view.frustum, box) { continue }
            }
            lod: int = LayerLod(layer, distance)
            out[count] = {cx = cx, cz = cz, lod = u8(lod), distance = distance, estimate = max(layer.per_cell >> uint(lod), 1)}
            count += 1
        }
    }
    slice.sort_by(out[:count], proc(a, b: CellRef) -> bool { return a.distance < b.distance })
    if budget > 0 {
        total: int = 0
        for i in 0 ..< count {
            total += out[i].estimate
            if total > budget && i > 0 { return i }
        }
    }
    return count
}

// ---- cache ----

// The instances of recently drawn cells, so a cell that stays in view is made once. Direct mapped: the slot of a cell comes from its coordinates, a cell that finds another in its
// slot replaces it (a miss costs the work of `Scatter`, nothing else). Each slot holds up to `per_slot` instances.
CacheSlot :: struct {
    cx, cz: int,
    lod:    i8,
    used:   bool,
    count:  int,
}

Cache :: struct {
    slots:     []CacheSlot,
    instances: []Instance,       // slots * per_slot
    per_slot:  int,
    hits:      int,
    misses:    int,
}

CacheInit :: proc(cache: ^Cache, slots: []CacheSlot, instances: []Instance, per_slot: int) {
    assert(per_slot > 0 && len(instances) >= len(slots) * per_slot, "foliage: cache storage")
    cache^ = {slots = slots, instances = instances, per_slot = per_slot}
    for &s in cache.slots { s = {} }
}

// The instances of a cell at a level: from the cache, or made and kept. The slice is valid until the next call that may take the same slot.
CacheGet :: proc(cache: ^Cache, layer: ^Layer, ground: Ground, mask: ^Mask, cx, cz: int, lod: int) -> []Instance {
    index: int = int(mix(0, cx, cz, 0, 99) % u64(len(cache.slots)))
    slot: ^CacheSlot = &cache.slots[index]
    base: int = index * cache.per_slot
    if slot.used && slot.cx == cx && slot.cz == cz && int(slot.lod) == lod {
        cache.hits += 1
        return cache.instances[base:][:slot.count]
    }
    cache.misses += 1
    n: int = Scatter(layer, ground, mask, cx, cz, lod, cache.instances[base:][:cache.per_slot])
    slot^ = {cx = cx, cz = cz, lod = i8(lod), used = true, count = n}
    return cache.instances[base:][:n]
}

// Forgets the cells that meet the world rectangle (after a paint, a terrain edit): they are made again when next asked for.
CacheInvalidate :: proc(cache: ^Cache, layer: ^Layer, low, high: [2]f32) {
    for &slot in cache.slots {
        if !slot.used { continue }
        cell_low: [2]f32 = {f32(slot.cx) * layer.cell, f32(slot.cz) * layer.cell}
        if cell_low.x <= high.x && cell_low.x + layer.cell >= low.x && cell_low.y <= high.y && cell_low.y + layer.cell >= low.y { slot.used = false }
    }
}

// ---- for the draw call ----

FLOATS_PER_TRANSFORM :: 12

// The 3x4 transform of an instance as 12 floats, row by row (x axis, y axis, z axis and the position in the last column of each row): the layout of an instanced draw's buffer. The
// axes are `up` and the direction `yaw` turns it to, all scaled by `scale`.
InstanceTransform :: proc(instance: Instance, out: ^[FLOATS_PER_TRANSFORM]f32) {
    up: vec3 = instance.up
    // any direction not along up to start the frame, then turned by yaw around up
    start: vec3 = {1, 0, 0}
    if abs(up.x) > 0.9 { start = {0, 0, 1} }
    right0: vec3 = normalize(cross(up, start))
    forward0: vec3 = cross(right0, up)
    c: f32 = math.cos(instance.yaw)
    s: f32 = math.sin(instance.yaw)
    right: vec3 = (right0 * c + forward0 * s) * instance.scale
    forward: vec3 = (forward0 * c - right0 * s) * instance.scale
    y: vec3 = up * instance.scale
    out^ = {
        right.x, y.x, forward.x, instance.position.x,
        right.y, y.y, forward.y, instance.position.y,
        right.z, y.z, forward.z, instance.position.z,
    }
}

@(private)
cross :: proc(a, b: vec3) -> vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

// Writes the transforms of `instances` to `out` (`FLOATS_PER_TRANSFORM` floats each) and returns how many instances fit.
PackTransforms :: proc(instances: []Instance, out: []f32) -> int {
    n: int = min(len(instances), len(out) / FLOATS_PER_TRANSFORM)
    for i in 0 ..< n {
        InstanceTransform(instances[i], (^[FLOATS_PER_TRANSFORM]f32)(&out[i * FLOATS_PER_TRANSFORM]))
    }
    return n
}
