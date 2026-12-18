#+build !js
package heightmap

import "core:math"
import "core:math/rand"
import "core:testing"
import geo "../geometry3d"

@(private = "file")
bumps :: proc(map_: ^Heightmap, store: []f32, width, depth: int) {
    HeightmapInit(map_, store, width, depth, 2, {-10, 7})
    for iz in 0 ..< depth {
        for ix in 0 ..< width {
            x, z: f32 = f32(ix), f32(iz)
            map_.heights[iz * width + ix] = 30 + 20 * math.sin(x * 0.07) * math.cos(z * 0.05) + 6 * math.sin(x * 0.31 + z * 0.23)
        }
    }
    HeightmapRefresh(map_)
}

// The box of a cell written out again from the sample array, not through the library's own helper
@(private = "file")
boxOf :: proc(map_: ^Heightmap, ix, iz: int) -> geo.Box {
    w: int = map_.width
    h: [4]f32 = {map_.heights[iz * w + ix], map_.heights[iz * w + ix + 1], map_.heights[(iz + 1) * w + ix], map_.heights[(iz + 1) * w + ix + 1]}
    x: f32 = map_.origin.x + f32(ix) * map_.cell
    z: f32 = map_.origin.y + f32(iz) * map_.cell
    return {{x, min(h[0], h[1], h[2], h[3]), z}, {x + map_.cell, max(h[0], h[1], h[2], h[3]), z + map_.cell}}
}

@(private = "file")
randomView :: proc(gen: rand.Generator) -> geo.Frustum {
    eye: geo.vec3 = {rand.float32_range(-20, 250, gen), rand.float32_range(20, 90, gen), rand.float32_range(-20, 180, gen)}
    forward: geo.vec3 = {rand.float32_range(-1, 1, gen), rand.float32_range(-0.6, 0.1, gen), rand.float32_range(-1, 1, gen)}
    return geo.FrustumFromCamera(eye, forward, {0, 1, 0}, rand.float32_range(0.5, 1.6, gen), 1.6, 0.5, rand.float32_range(40, 300, gen))
}

@(test)
test_the_visible_cells_are_the_cells_that_meet_the_frustum :: proc(t: ^testing.T) {
    W, D :: 121, 83
    store: [W * D]f32
    blocks: [2 * 15 * 11]f32
    plain, fast: Heightmap
    bumps(&plain, store[:], W, D)
    fast = plain
    HeightmapSetBlocks(&fast, blocks[:], 8)
    spans: [W * D]CellSpan
    state: rand.Default_Random_State = rand.create(4)
    gen: rand.Generator = rand.default_random_generator(&state)
    seen_some, culled_some: bool
    for _ in 0 ..< 300 {
        frustum: geo.Frustum = randomView(gen)
        for map_ in ([]^Heightmap{&plain, &fast}) {
            count, complete := HeightmapVisibleCells(map_, frustum, spans[:])
            testing.expect(t, complete)
            inside: [W * D]bool
            for span in spans[:count] {
                for ix in span.x0 ..< span.x1 { inside[span.z * W + ix] = true }
            }
            total: int
            for iz in 0 ..< D - 1 {
                for ix in 0 ..< W - 1 {
                    expected: bool = geo.OverlapsFrustumBox(frustum, boxOf(map_, ix, iz))
                    testing.expectf(t, inside[iz * W + ix] == expected, "cell %v %v: listed %v, meets the view %v (blocks %v)", ix, iz, inside[iz * W + ix], expected, map_.blocks != nil)
                    if expected { total += 1 }
                }
            }
            if total > 0 { seen_some = true }
            if total < (W - 1) * (D - 1) { culled_some = true }
        }
    }
    testing.expect(t, seen_some && culled_some, "the views see something and cull something")
}

@(test)
test_the_visible_blocks_hold_every_visible_cell :: proc(t: ^testing.T) {
    W, D :: 121, 83
    store: [W * D]f32
    blocks: [2 * 15 * 11]f32
    map_: Heightmap
    bumps(&map_, store[:], W, D)
    HeightmapSetBlocks(&map_, blocks[:], 8)
    list: [15 * 11][2]int
    state: rand.Default_Random_State = rand.create(5)
    gen: rand.Generator = rand.default_random_generator(&state)
    for _ in 0 ..< 300 {
        frustum: geo.Frustum = randomView(gen)
        count, complete := HeightmapVisibleBlocks(&map_, frustum, list[:])
        testing.expect(t, complete)
        listed: [15 * 11]bool
        for block in list[:count] { listed[block.y * 15 + block.x] = true }
        for iz in 0 ..< D - 1 {
            for ix in 0 ..< W - 1 {
                if geo.OverlapsFrustumBox(frustum, boxOf(&map_, ix, iz)) {
                    testing.expectf(t, listed[(iz / 8) * 15 + ix / 8], "a visible cell %v %v is in a block that was dropped", ix, iz)
                }
            }
        }
    }
}

@(test)
test_a_full_output_is_reported :: proc(t: ^testing.T) {
    W, D :: 41, 41
    store: [W * D]f32
    map_: Heightmap
    bumps(&map_, store[:], W, D)
    // a view over the whole map from above: every cell, in rows
    frustum: geo.Frustum = geo.FrustumFromCamera({40, 300, 40}, {0, -1, 0.001}, {0, 0, 1}, 1.5, 1, 1, 1000)
    spans: [3]CellSpan
    count, complete := HeightmapVisibleCells(&map_, frustum, spans[:])
    testing.expect(t, count == 3 && !complete, "three runs fit, the rest does not")
    big: [64]CellSpan
    count, complete = HeightmapVisibleCells(&map_, frustum, big[:])
    testing.expect(t, complete && count == 40, "one run for every row of cells")
}

@(test)
test_visible_tiles :: proc(t: ^testing.T) {
    TILE :: 16
    storage: [4 * 3]Heightmap
    heights: [4 * 3][(TILE + 1) * (TILE + 1)]f32
    world: HeightmapTiles
    HeightmapTilesInit(&world, storage[:], 4, 3, TILE, 2)
    for tz in 0 ..< 3 {
        for tx in 0 ..< 4 {
            if tx == 3 && tz == 2 { continue }    // one tile is not loaded
            HeightmapTilesAttach(&world, tx, tz, heights[tz * 4 + tx][:])
        }
    }
    // tile size 32 m: the world is 128 x 96; a camera far away on the x axis sees the tiles along z = 0..32 only
    frustum: geo.Frustum = geo.FrustumFromCamera({-200, 0, 16}, {1, 0, 0}, {0, 1, 0}, 0.02, 1, 1, 500)
    list: [12][2]int
    count, complete := HeightmapTilesVisible(&world, frustum, list[:])
    testing.expectf(t, complete && count == 4, "the row of four tiles in front of the camera: %v %v", count, list[:count])
    for tile in list[:count] { testing.expect(t, tile.y == 0) }
    all: geo.Frustum = geo.FrustumFromCamera({64, 200, 48}, {0, -1, 0.001}, {0, 0, 1}, 1.5, 1.3, 1, 1000)
    count, _ = HeightmapTilesVisible(&world, all, list[:])
    testing.expect(t, count == 11, "every loaded tile from above, not the unloaded one")
    count, complete = HeightmapTilesVisible(&world, all, list[:5])
    testing.expect(t, count == 5 && !complete)
}
