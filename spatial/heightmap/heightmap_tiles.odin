package heightmap

// An open world as a grid of tiles, each a `Heightmap` that shares its edge column of samples with the next one (a tile of `tile_cells` cells has `tile_cells + 1` samples a side), so
// no cell is missing between tiles. The tiles are the caller's storage and the caller's heights: `HeightmapTilesAttach` gives a tile its heights (a streaming game fills them from
// noise or a file, the same function of world x and z on the shared edge makes the tiles agree) and `HeightmapTilesDetach` takes them away. A query looks only at the tiles under the
// shape's swept box, and an unloaded tile is simply not there: nothing is solid, nothing is hit. Every query answers as one map would (the tests compare).

import "core:math"
import "core:math/linalg"
import geo "../geometry3d"

HeightmapTiles :: struct {
    tiles:      []Heightmap,   // count_x * count_z, tile (tx, tz) at tz * count_x + tx; a tile with no heights is not loaded
    count_x:    int,
    count_z:    int,
    tile_cells: int,
    cell:       f32,
    origin:     [2]f32,        // world x and z of the first sample of tile (0, 0)
    thickness:  f32,           // given to every tile when it is attached, see HeightmapTilesSetGround
    rim_depth:  f32,
    floor_depth: f32,
}

// How thick the ground is and how deep the wall around a hole goes (`HeightmapSetThickness`, `HeightmapSetRim`) for the tiles attached from now on
HeightmapTilesSetGround :: proc(world: ^HeightmapTiles, thickness: f32, rim_depth: f32, floor_depth: f32 = 0) {
    world.thickness, world.rim_depth, world.floor_depth = thickness, rim_depth, floor_depth
}

// `storage` holds count_x * count_z tiles; none is loaded yet
HeightmapTilesInit :: proc(world: ^HeightmapTiles, storage: []Heightmap, count_x, count_z, tile_cells: int, cell: f32, origin: [2]f32 = {}) {
    assert(len(storage) >= count_x * count_z && tile_cells >= 1)
    world^ = {tiles = storage[:count_x * count_z], count_x = count_x, count_z = count_z, tile_cells = tile_cells, cell = cell, origin = origin}
    for &tile in world.tiles { tile = {} }
}

// How many floats a tile's heights take
HeightmapTilesSamples :: proc(world: ^HeightmapTiles) -> int {
    return (world.tile_cells + 1) * (world.tile_cells + 1)
}

// The side of a tile in world units
HeightmapTilesSize :: proc(world: ^HeightmapTiles) -> f32 {
    return f32(world.tile_cells) * world.cell
}

// Gives tile (tx, tz) its heights (`HeightmapTilesSamples` floats, row by row along x, kept by the map, not copied) and loads it, with the material ids of its cells when given
// (`tile_cells * tile_cells` of them). Write the heights before or after: call `HeightmapRefresh(tile)` when they change (`HeightmapTilesGet`).
HeightmapTilesAttach :: proc(world: ^HeightmapTiles, tx, tz: int, heights: []f32, materials: []u8 = nil, holes: []u8 = nil, fine_holes: []u16 = nil) {
    assert(tx >= 0 && tz >= 0 && tx < world.count_x && tz < world.count_z)
    size: f32 = HeightmapTilesSize(world)
    HeightmapView(&world.tiles[tz * world.count_x + tx], heights, world.tile_cells + 1, world.tile_cells + 1, world.cell, {world.origin.x + f32(tx) * size, world.origin.y + f32(tz) * size})
    HeightmapSetMaterials(&world.tiles[tz * world.count_x + tx], materials)
    HeightmapSetHoles(&world.tiles[tz * world.count_x + tx], holes)
    HeightmapSetFineHoles(&world.tiles[tz * world.count_x + tx], fine_holes)
    HeightmapSetThickness(&world.tiles[tz * world.count_x + tx], world.thickness)
    HeightmapSetRim(&world.tiles[tz * world.count_x + tx], world.rim_depth)
    HeightmapSetFloor(&world.tiles[tz * world.count_x + tx], world.floor_depth)
}

HeightmapTilesDetach :: proc(world: ^HeightmapTiles, tx, tz: int) {
    world.tiles[tz * world.count_x + tx] = {}
}

// The tile, or nil when it is outside the grid or not loaded
HeightmapTilesGet :: proc(world: ^HeightmapTiles, tx, tz: int) -> ^Heightmap {
    if tx < 0 || tz < 0 || tx >= world.count_x || tz >= world.count_z { return nil }
    tile: ^Heightmap = &world.tiles[tz * world.count_x + tx]
    return tile if tile.heights != nil else nil
}

// The tile a world point is over (the lower index on a shared edge), nil when there is none
HeightmapTilesAt :: proc(world: ^HeightmapTiles, x, z: f32) -> ^Heightmap {
    size: f32 = HeightmapTilesSize(world)
    tx: int = clamp(int(math.floor((x - world.origin.x) / size)), 0, world.count_x - 1)
    tz: int = clamp(int(math.floor((z - world.origin.y) / size)), 0, world.count_z - 1)
    tile: ^Heightmap = HeightmapTilesGet(world, tx, tz)
    if tile == nil { return nil }
    if _, inside := HeightmapHeight(tile, x, z); !inside { return nil }
    return tile
}

HeightmapTilesHeight :: proc(world: ^HeightmapTiles, x, z: f32) -> (height: f32, inside: bool) {
    if tile := HeightmapTilesAt(world, x, z); tile != nil { return HeightmapHeight(tile, x, z) }
    return 0, false
}

HeightmapTilesMaterial :: proc(world: ^HeightmapTiles, x, z: f32) -> (material: u8, ok: bool) {
    if tile := HeightmapTilesAt(world, x, z); tile != nil { return HeightmapMaterial(tile, x, z) }
    return
}

// The tiles a box covers in x and z, a hair wider so a shape on a shared edge meets both
@(private = "file")
tileRange :: proc(world: ^HeightmapTiles, box: geo.Box) -> (tx0, tx1, tz0, tz1: int, any: bool) {
    size: f32 = HeightmapTilesSize(world)
    pad: f32 = 1e-3
    tx0 = int(math.floor((box.min.x - pad - world.origin.x) / size))
    tx1 = int(math.floor((box.max.x + pad - world.origin.x) / size))
    tz0 = int(math.floor((box.min.z - pad - world.origin.y) / size))
    tz1 = int(math.floor((box.max.z + pad - world.origin.y) / size))
    if tx1 < 0 || tz1 < 0 || tx0 >= world.count_x || tz0 >= world.count_z { return }
    return max(tx0, 0), min(tx1, world.count_x - 1), max(tz0, 0), min(tz1, world.count_z - 1), true
}

// ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
// queries: the same answers as one map, the smallest t over the tiles a shape meets

// A ray cast over the tiles under the ray's box up to `max_distance` (pass a finite one: a long ray covers many tiles)
HeightmapTilesRaycast :: proc(world: ^HeightmapTiles, ray: geo.Ray, max_distance: f32) -> (hit: geo.Hit, ok: bool) {
    end: vec3 = ray.origin + ray.direction * max_distance
    tx0, tx1, tz0, tz1, any := tileRange(world, {linalg.min(ray.origin, end), linalg.max(ray.origin, end)})
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            tile: ^Heightmap = HeightmapTilesGet(world, tx, tz)
            if tile == nil { continue }
            if h, got := HeightmapRaycast(tile, ray, max_distance); got && (!ok || h.t < hit.t) { hit, ok = h, true }
        }
    }
    return
}

HeightmapTilesLineOfSight :: proc(world: ^HeightmapTiles, a, b: vec3) -> bool {
    tx0, tx1, tz0, tz1, any := tileRange(world, {linalg.min(a, b), linalg.max(a, b)})
    if !any { return true }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            if tile := HeightmapTilesGet(world, tx, tz); tile != nil && !HeightmapLineOfSight(tile, a, b) { return false }
        }
    }
    return true
}

HeightmapTilesSphereSweep :: proc(world: ^HeightmapTiles, centre: vec3, radius: f32, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    bounds: geo.Box = geo.BoxMerge(geo.SphereBounds({centre, radius}), geo.SphereBounds({centre + delta, radius}))
    tx0, tx1, tz0, tz1, any := tileRange(world, bounds)
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            tile: ^Heightmap = HeightmapTilesGet(world, tx, tz)
            if tile == nil { continue }
            if h, got := HeightmapSphereSweep(tile, centre, radius, delta); got && (!ok || h.t < hit.t) { hit, ok = h, true }
        }
    }
    return
}

HeightmapTilesCapsuleSweep :: proc(world: ^HeightmapTiles, a, b: vec3, radius: f32, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    bounds: geo.Box = geo.BoxMerge(geo.CapsuleBounds({a, b, radius}), geo.CapsuleBounds({a + delta, b + delta, radius}))
    tx0, tx1, tz0, tz1, any := tileRange(world, bounds)
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            tile: ^Heightmap = HeightmapTilesGet(world, tx, tz)
            if tile == nil { continue }
            if h, got := HeightmapCapsuleSweep(tile, a, b, radius, delta); got && (!ok || h.t < hit.t) { hit, ok = h, true }
        }
    }
    return
}

HeightmapTilesBoxSweep :: proc(world: ^HeightmapTiles, box: geo.Obb, delta: vec3) -> (hit: geo.SweepHit, ok: bool) {
    bounds: geo.Box = geo.BoxMerge(geo.ObbBounds(box), geo.ObbBounds({box.centre + delta, box.half, box.axes}))
    tx0, tx1, tz0, tz1, any := tileRange(world, bounds)
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            tile: ^Heightmap = HeightmapTilesGet(world, tx, tz)
            if tile == nil { continue }
            if h, got := HeightmapBoxSweep(tile, box, delta); got && (!ok || h.t < hit.t) { hit, ok = h, true }
        }
    }
    return
}

HeightmapTilesSphereBlocked :: proc(world: ^HeightmapTiles, centre: vec3, radius: f32) -> bool {
    tx0, tx1, tz0, tz1, any := tileRange(world, {centre - radius, centre + radius})
    if !any { return false }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            if tile := HeightmapTilesGet(world, tx, tz); tile != nil && HeightmapSphereBlocked(tile, centre, radius) { return true }
        }
    }
    return false
}

// Pushes a sphere out of every tile it dips into
HeightmapTilesResolveSphere :: proc(world: ^HeightmapTiles, centre: ^vec3, radius: f32) -> (moved: bool) {
    for _ in 0 ..< 4 {
        changed: bool
        tx0, tx1, tz0, tz1, any := tileRange(world, {centre^ - radius, centre^ + radius})
        if !any { break }
        for tz in tz0 ..= tz1 {
            for tx in tx0 ..= tx1 {
                if tile := HeightmapTilesGet(world, tx, tz); tile != nil && HeightmapResolveSphere(tile, centre, radius) { changed, moved = true, true }
            }
        }
        if !changed { break }
    }
    return
}

HeightmapTilesResolveCapsule :: proc(world: ^HeightmapTiles, a, b: ^vec3, radius: f32) -> (moved: bool) {
    for _ in 0 ..< 4 {
        changed: bool
        tx0, tx1, tz0, tz1, any := tileRange(world, geo.CapsuleBounds({a^, b^, radius}))
        if !any { break }
        for tz in tz0 ..= tz1 {
            for tx in tx0 ..= tx1 {
                if tile := HeightmapTilesGet(world, tx, tz); tile != nil && HeightmapCapsuleResolve(tile, a, b, radius) { changed, moved = true, true }
            }
        }
        if !changed { break }
    }
    return
}

// Slides like the single map ones, over the tiles; the end is pushed out of every tile it dips into
HeightmapTilesSphereSlide :: proc(world: ^HeightmapTiles, centre: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (position: vec3, hit: bool) {
    position = centre
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := HeightmapTilesSphereSweep(world, position, radius, remaining)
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
    if HeightmapTilesResolveSphere(world, &position, radius) { hit = true }
    return
}

HeightmapTilesCapsuleSlide :: proc(world: ^HeightmapTiles, a, b: vec3, radius: f32, delta: vec3, iterations: int = 4) -> (moved: vec3, hit: bool) {
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        h, ok := HeightmapTilesCapsuleSweep(world, a + moved, b + moved, radius, remaining)
        if !ok {
            moved += remaining
            break
        }
        hit = true
        if h.normal == {} { return moved, true }
        moved += remaining * h.t + h.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    ra, rb: vec3 = a + moved, b + moved
    if HeightmapTilesResolveCapsule(world, &ra, &rb, radius) {
        moved = ra - a
        hit = true
    }
    return
}

HeightmapTilesBoxSlide :: proc(world: ^HeightmapTiles, box: geo.Obb, delta: vec3, iterations: int = 4) -> (moved: vec3, hit: bool) {
    remaining: vec3 = delta
    for _ in 0 ..< iterations {
        moving: geo.Obb = box
        moving.centre += moved
        h, ok := HeightmapTilesBoxSweep(world, moving, remaining)
        if !ok { return moved + remaining, hit }
        hit = true
        if h.normal == {} { return moved, true }
        moved += remaining * h.t + h.normal * HEIGHTMAP_SLIDE_SKIN
        remaining *= 1 - h.t
        remaining -= h.normal * linalg.dot(remaining, h.normal)
        if linalg.length2(remaining) < 1e-12 { break }
    }
    return moved, hit
}

// The deepest contact of a capsule over the tiles it meets (see `HeightmapCapsuleContact`)
HeightmapTilesCapsuleContact :: proc(world: ^HeightmapTiles, a, b: vec3, radius: f32) -> (contact: geo.Contact, ok: bool) {
    tx0, tx1, tz0, tz1, any := tileRange(world, geo.CapsuleBounds({a, b, radius}))
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            tile: ^Heightmap = HeightmapTilesGet(world, tx, tz)
            if tile == nil { continue }
            if h, got := HeightmapCapsuleContact(tile, a, b, radius); got && (!ok || h.depth > contact.depth) { contact, ok = h, true }
        }
    }
    return
}

// The deepest contact of a box over the tiles it meets (see `HeightmapBoxContact`)
HeightmapTilesBoxContact :: proc(world: ^HeightmapTiles, box: geo.Obb) -> (contact: geo.Contact, ok: bool) {
    tx0, tx1, tz0, tz1, any := tileRange(world, geo.ObbBounds(box))
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            tile: ^Heightmap = HeightmapTilesGet(world, tx, tz)
            if tile == nil { continue }
            if h, got := HeightmapBoxContact(tile, box); got && (!ok || h.depth > contact.depth) { contact, ok = h, true }
        }
    }
    return
}

// The manifold of a capsule or a box over the tiles it meets: the contacts of each tile one after another (see `HeightmapCapsuleManifold`, `HeightmapBoxManifold`)
HeightmapTilesCapsuleManifold :: proc(world: ^HeightmapTiles, a, b: vec3, radius: f32, out: []HeightmapContact) -> (count: int) {
    tx0, tx1, tz0, tz1, any := tileRange(world, geo.CapsuleBounds({a, b, radius}))
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            if tile := HeightmapTilesGet(world, tx, tz); tile != nil && count < len(out) { count += HeightmapCapsuleManifold(tile, a, b, radius, out[count:]) }
        }
    }
    return
}

HeightmapTilesBoxManifold :: proc(world: ^HeightmapTiles, box: geo.Obb, out: []HeightmapContact) -> (count: int) {
    tx0, tx1, tz0, tz1, any := tileRange(world, geo.ObbBounds(box))
    if !any { return }
    for tz in tz0 ..= tz1 {
        for tx in tx0 ..= tx1 {
            if tile := HeightmapTilesGet(world, tx, tz); tile != nil && count < len(out) { count += HeightmapBoxManifold(tile, box, out[count:]) }
        }
    }
    return
}
