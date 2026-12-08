#+build !js
package tilemap

import "core:testing"

// --- Tests ---

@(test)
test_tile_editing :: proc(t: ^testing.T) {
    buffer: [4]TileID
    tile: Tile = TileNewDefault(buffer[:], 1, 10)
    testing.expect_value(t, tile.length, u32(1))
    testing.expect_value(t, tile.capacity, u32(4))
    testing.expect_value(t, TileGetId(&tile), TileID(10))

    TileAppend(&tile, 11)
    TileAppend(&tile, 12)
    testing.expect_value(t, tile.length, u32(3))
    testing.expect_value(t, tile.data[2], TileID(12))

    TileRemoveId(&tile, 11)
    testing.expect_value(t, tile.length, u32(2))
    testing.expect_value(t, tile.data[1], TileID(12))                                      // the tail moves up
    TileRemoveId(&tile, 99)                                                                // an id that is not there changes nothing
    testing.expect_value(t, tile.length, u32(2))

    TileRemoveIndex(&tile, 0)
    testing.expect_value(t, tile.length, u32(1))
    testing.expect_value(t, TileGetId(&tile), TileID(12))

    other: Tile
    TileInit(&other, buffer[:], 2)
    testing.expect_value(t, other.length, u32(2))
    testing.expect_value(t, other.capacity, u32(4))
}

@(test)
test_tile_random_alternatives :: proc(t: ^testing.T) {
    buffer: [4]TileID = {10, 11, 12, 13}
    tile: Tile
    TileInit(&tile, buffer[:], 4)

    seen: [4]bool
    seed: u32 = 1234
    for _ in 0 ..< 400 {
        id: TileID = TileGetRandomSeed(&tile, &seed)
        testing.expect(t, id >= 10 && id <= 13)
        seen[id - 10] = true
    }
    testing.expect_value(t, seen, [4]bool{true, true, true, true})                         // every alternative, including the last, can be picked

    first, second: u32 = 77, 77
    testing.expect_value(t, TileGetRandomSeed(&tile, &first), TileGetRandomSeed(&tile, &second))
    testing.expect(t, first == second, "the same seed walks the same way")

    single: Tile = TileNewDefault(buffer[:1], 1, 42)                                       // one alternative: no division by zero
    seed = 5
    testing.expect_value(t, TileGetRandomSeed(&single, &seed), TileID(42))

    testing.expect_value(t, TileGetRandomXY(&tile, 9, 3, 4), TileGetRandomXY(&tile, 9, 3, 4))
    picked: [256]bool                                                                      // a TileID is a byte: a flag per id, no map
    for x in 0 ..< 64 { picked[TileGetRandomXY(&tile, 9, x, 0)] = true }
    variety: int = 0
    for flag in picked { if flag { variety += 1 } }
    testing.expect(t, variety > 1, "neighbouring cells do not all pick the same alternative")
}
