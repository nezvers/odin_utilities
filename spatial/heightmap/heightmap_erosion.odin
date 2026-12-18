package heightmap

// Hydraulic erosion by droplets: each one is rained on a random spot, runs downhill (a little inertia keeps it on its way), picks up sediment where it is fast and the slope steep
// and drops it where it slows down or climbs, then dries out. Many droplets cut valleys that join into rivers and fill the hollows below with the silt: the shape the thermal erosion
// (`HeightmapErode`, slopes only) does not make. Deterministic from the seed, no allocation; the total height is kept (what a droplet still carries when it dries out or leaves the map is
// put down where it was last).

import "core:math"

HeightmapHydraulic :: struct {
    inertia:      f32,   // 0 .. 1: how much of its old direction a droplet keeps (0 follows the slope exactly)
    capacity:     f32,   // sediment a droplet can carry per unit of speed, water and slope
    min_capacity: f32,   // the slope used for the capacity on flat ground, so a droplet there still carries something
    erode:        f32,   // the share of the missing capacity picked up per step
    deposit:      f32,   // the share of the excess sediment put down per step
    evaporate:    f32,   // the share of the water lost per step
    gravity:      f32,   // how much speed a drop in height gives
    steps:        int,   // the longest life of a droplet
}

HEIGHTMAP_HYDRAULIC_DEFAULT :: HeightmapHydraulic{inertia = 0.05, capacity = 4, min_capacity = 0.01, erode = 0.3, deposit = 0.3, evaporate = 0.01, gravity = 4, steps = 40}

// A small generator of our own (splitmix style): the same seed gives the same rain on every platform
@(private = "file")
nextRandom :: proc(state: ^u64) -> f32 {
    state^ += 0x9E3779B97F4A7C15
    z: u64 = state^
    z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
    z = (z ~ (z >> 27)) * 0x94D049BB133111EB
    z = z ~ (z >> 31)
    return f32(z >> 40) / f32(1 << 24)
}

// Rains `droplets` droplets on the map. Heights are measured in cells (the slope a droplet feels is the height difference per cell), so the settings mean the same on any cell size.
// A map whose heights are 0 .. 1 over a cell of `cell / height` is a world of that height. Calls `HeightmapRefresh`.
HeightmapErodeHydraulic :: proc(map_: ^Heightmap, droplets: int, seed: u64, settings: HeightmapHydraulic = HEIGHTMAP_HYDRAULIC_DEFAULT) {
    state: u64 = seed
    inverse: f32 = 1 / map_.cell
    last_x: f32 = f32(map_.width - 1)
    last_z: f32 = f32(map_.depth - 1)
    for _ in 0 ..< droplets {
        px: f32 = nextRandom(&state) * (last_x - 1e-3)
        pz: f32 = nextRandom(&state) * (last_z - 1e-3)
        dir_x, dir_z: f32
        speed: f32 = 1
        water: f32 = 1
        sediment: f32
        for _ in 0 ..< settings.steps {
            ix, iz: int = int(px), int(pz)
            u, v: f32 = px - f32(ix), pz - f32(iz)
            here: int = iz * map_.width + ix
            h00, h10 := map_.heights[here] * inverse, map_.heights[here + 1] * inverse
            h01, h11 := map_.heights[here + map_.width] * inverse, map_.heights[here + map_.width + 1] * inverse
            height: f32 = h00 * (1 - u) * (1 - v) + h10 * u * (1 - v) + h01 * (1 - u) * v + h11 * u * v
            grad_x: f32 = (h10 - h00) * (1 - v) + (h11 - h01) * v
            grad_z: f32 = (h01 - h00) * (1 - u) + (h11 - h10) * u
            dir_x = dir_x * settings.inertia - grad_x * (1 - settings.inertia)
            dir_z = dir_z * settings.inertia - grad_z * (1 - settings.inertia)
            length: f32 = math.sqrt(dir_x * dir_x + dir_z * dir_z)
            // on a flat spot there is no way down: the droplet dries out there
            if length < 1e-6 { break }
            dir_x, dir_z = dir_x / length, dir_z / length
            nx, nz: f32 = px + dir_x, pz + dir_z
            if nx < 0 || nz < 0 || nx >= last_x || nz >= last_z {
                // it ran off the map: what it carries stays at the edge
                putDown(map_, ix, iz, u, v, sediment)
                sediment = 0
                break
            }
            nix, niz: int = int(nx), int(nz)
            nu, nv: f32 = nx - f32(nix), nz - f32(niz)
            there: int = niz * map_.width + nix
            n00, n10 := map_.heights[there] * inverse, map_.heights[there + 1] * inverse
            n01, n11 := map_.heights[there + map_.width] * inverse, map_.heights[there + map_.width + 1] * inverse
            dh: f32 = (n00 * (1 - nu) * (1 - nv) + n10 * nu * (1 - nv) + n01 * (1 - nu) * nv + n11 * nu * nv) - height
            capacity: f32 = max(-dh, settings.min_capacity) * speed * water * settings.capacity
            if sediment > capacity || dh > 0 {
                // slower, or climbing: put sediment down (when climbing, at most enough to fill up to the new height)
                amount: f32 = min(dh, sediment) if dh > 0 else (sediment - capacity) * settings.deposit
                sediment -= amount
                putDown(map_, ix, iz, u, v, amount)
            } else {
                amount: f32 = min((capacity - sediment) * settings.erode, -dh)
                sediment += amount
                putDown(map_, ix, iz, u, v, -amount)
            }
            speed = math.sqrt(max(speed * speed - dh * settings.gravity, 0))
            water *= 1 - settings.evaporate
            px, pz = nx, nz
        }
        if sediment > 0 {
            ix, iz: int = int(px), int(pz)
            putDown(map_, ix, iz, px - f32(ix), pz - f32(iz), sediment)
        }
    }
    HeightmapRefresh(map_)
}

// Adds `amount` (in cells of height, negative takes away) around the point (u, v) of cell (ix, iz), shared by the four samples by their bilinear weights
@(private = "file")
putDown :: proc(map_: ^Heightmap, ix, iz: int, u, v, amount: f32) {
    here: int = iz * map_.width + ix
    scaled: f32 = amount * map_.cell
    map_.heights[here] += scaled * (1 - u) * (1 - v)
    map_.heights[here + 1] += scaled * u * (1 - v)
    map_.heights[here + map_.width] += scaled * (1 - u) * v
    map_.heights[here + map_.width + 1] += scaled * u * v
}
