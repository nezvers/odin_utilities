#+build !js
package tilemap

import "core:testing"

// --- Tests ---

@(test)
test_tile_atlas_insert_and_remove :: proc(t: ^testing.T) {
    buffer: [4]vec2f
    atlas: TileAtlas
    TileAtlasInit(&atlas, {16, 16}, buffer[:])
    testing.expect_value(t, atlas.capacity, u32(4))
    testing.expect_value(t, atlas.tile_size, vec2f{16, 16})

    TileAtlasInsert(&atlas, {0, 0}, 0)
    TileAtlasInsert(&atlas, {16, 0}, 1)
    TileAtlasInsert(&atlas, {32, 0}, 2)
    testing.expect_value(t, atlas.length, u32(3))

    TileAtlasInsert(&atlas, {99, 99}, 1)                                                   // inserting in the middle pushes the rest up
    testing.expect_value(t, atlas.length, u32(4))
    testing.expect_value(t, atlas.data[0], vec2f{0, 0})
    testing.expect_value(t, atlas.data[1], vec2f{99, 99})
    testing.expect_value(t, atlas.data[2], vec2f{16, 0})
    testing.expect_value(t, atlas.data[3], vec2f{32, 0})

    TileAtlasRemoveIndex(&atlas, 1)
    testing.expect_value(t, atlas.length, u32(3))
    testing.expect_value(t, atlas.data[1], vec2f{16, 0})
    testing.expect_value(t, atlas.data[2], vec2f{32, 0})
}
