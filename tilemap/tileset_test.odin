#+build !js
package tilemap

import "core:testing"

// --- Tests ---

@(private="file")
make_tileset :: proc(tiles: []Tile, ids: []TileID) -> Tileset {
    tileset: Tileset
    TilesetInit(&tileset, tiles, 0)
    for i in 0 ..< 3 {
        tile: Tile = TileNewDefault(ids[i * 2:i * 2 + 2], 1, TileID(20 + i))
        tile.data[1] = TileID(30 + i)
        tile.length = 2
        TilesetAppend(&tileset, tile)
    }
    return tileset
}

@(test)
test_tileset_editing :: proc(t: ^testing.T) {
    tiles: [8]Tile
    ids: [8]TileID
    tileset: Tileset = make_tileset(tiles[:], ids[:])
    testing.expect_value(t, tileset.length, u32(3))
    testing.expect_value(t, tileset.capacity, u32(8))
    testing.expect_value(t, TilesetGetId(&tileset, 1), TileID(21))
    testing.expect_value(t, TilesetGetId(&tileset, 3), TILE_EMPTY)                         // past the end
    testing.expect_value(t, TilesetGetTile(&tileset, 2).length, u32(2))
    testing.expect_value(t, TilesetGetTile(&tileset, 9).length, u32(0))

    extra_ids: [2]TileID = {50, 51}
    TilesetInsert(&tileset, TileNewDefault(extra_ids[:], 1, 50), 1)
    testing.expect_value(t, tileset.length, u32(4))
    testing.expect_value(t, TilesetGetId(&tileset, 1), TileID(50))
    testing.expect_value(t, TilesetGetId(&tileset, 2), TileID(21))                         // the old second tile moved up one slot

    TilesetRemoveIndex(&tileset, 0)
    testing.expect_value(t, tileset.length, u32(3))
    testing.expect_value(t, TilesetGetId(&tileset, 0), TileID(50))

    empty: Tileset
    TilesetInit(&empty, tiles[:], 0)
    testing.expect_value(t, TilesetGetId(&empty, 0), TILE_EMPTY)                           // an empty set has no ids
    testing.expect_value(t, TilesetGetTile(&empty, 0).length, u32(0))
}

@(test)
test_tileset_alternatives :: proc(t: ^testing.T) {
    tiles: [8]Tile
    ids: [8]TileID
    tileset: Tileset = make_tileset(tiles[:], ids[:])
    tileset.random_seed = 99

    seen: [2]bool
    seed: u32 = tileset.random_seed
    for _ in 0 ..< 200 {
        id: TileID = TilesetGetTileAltRandom(&tileset, 1, &seed)
        testing.expect(t, id == 21 || id == 31)
        seen[0] = seen[0] || id == 21
        seen[1] = seen[1] || id == 31
    }
    testing.expect_value(t, seen, [2]bool{true, true})
    seed = 1
    testing.expect_value(t, TilesetGetTileAltRandom(&tileset, 7, &seed), TILE_EMPTY)

    first: TileID = TilesetGetTileAltDeterministic(&tileset, 2, 5, 6)
    testing.expect_value(t, TilesetGetTileAltDeterministic(&tileset, 2, 5, 6), first)
    testing.expect(t, first == 22 || first == 32)
    testing.expect_value(t, TilesetGetTileAltDeterministic(&tileset, 8, 5, 6), TILE_EMPTY)
}
