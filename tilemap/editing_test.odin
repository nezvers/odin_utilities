#+build !js
package tilemap

import "core:testing"

// --- Tests ---

@(private="file")
make_edit_map :: proc(buffer: []TileID) -> Tilemap {
    return TilemapInit({0, 0}, {6, 4}, {16, 16}, buffer)
}

@(test)
test_input_state_and_type :: proc(t: ^testing.T) {
    testing.expect_value(t, GetInputState(true, true, false), InputState.START)            // a press wins over the hold
    testing.expect_value(t, GetInputState(false, true, true), InputState.HOLD)
    testing.expect_value(t, GetInputState(false, false, true), InputState.RELEASE)
    testing.expect_value(t, GetInputState(false, false, false), InputState.NONE)
    testing.expect_value(t, GetInputType(true, true), InputType.INCREASE)
    testing.expect_value(t, GetInputType(false, true), InputType.DECREASE)
    testing.expect_value(t, GetInputType(false, false), InputType.NONE)
}

@(test)
test_create_selection :: proc(t: ^testing.T) {
    buffer: [24]TileID
    tilemap: Tilemap = make_edit_map(buffer[:])
    start: vec2i
    selection: recti

    CreateSelection(&tilemap, {20, 36}, &start, &selection, .START)
    testing.expect_value(t, start, vec2i{1, 2})
    CreateSelection(&tilemap, {70, 20}, &start, &selection, .HOLD)                         // dragged up and to the right
    testing.expect_value(t, selection, recti{1, 1, 4, 2})
    CreateSelection(&tilemap, {70, 20}, &start, &selection, .RELEASE)                      // release keeps the selection
    testing.expect_value(t, selection, recti{1, 1, 4, 2})
}

@(test)
test_paint_tiles :: proc(t: ^testing.T) {
    buffer: [24]TileID
    tilemap: Tilemap = make_edit_map(buffer[:])
    last: vec2i

    PaintTiles(&tilemap, {20, 20}, &last, 3, .START)
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(3))
    PaintTiles(&tilemap, {40, 20}, &last, 3, .HOLD)
    testing.expect_value(t, TilemapGetTile(&tilemap, {2, 1}), TileID(3))
    testing.expect_value(t, last, vec2i{2, 1})

    TilemapSetTile(&tilemap, {2, 1}, 8)
    PaintTiles(&tilemap, {41, 21}, &last, 3, .HOLD)                                        // still the same cell: not painted again
    testing.expect_value(t, TilemapGetTile(&tilemap, {2, 1}), TileID(8))

    PaintTiles(&tilemap, {500, 20}, &last, 3, .HOLD)                                       // off the map
    PaintTiles(&tilemap, {20, 20}, &last, TILE_INVALID, .START)                            // the invalid id never paints
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(3))
}

@(test)
test_edit_tiles_increase_and_decrease :: proc(t: ^testing.T) {
    buffer: [24]TileID
    tilemap: Tilemap = make_edit_map(buffer[:])
    TilemapSetTile(&tilemap, {1, 1}, 5)
    state: TileID

    EditTiles(&tilemap, {20, 20}, &state, .INCREASE)
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(6))
    testing.expect_value(t, state, TileID(6))
    EditTiles(&tilemap, {20, 20}, &state, .DECREASE)
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(5))
    EditTiles(&tilemap, {20, 20}, &state, .NONE)
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(5))

    EditTiles(&tilemap, {500, 500}, &state, .INCREASE)                                     // outside the map
    TilemapSetTile(&tilemap, {1, 1}, 254)
    EditTiles(&tilemap, {20, 20}, &state, .INCREASE)                                       // 255 is reserved and is not reached
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(254))
    TilemapSetTile(&tilemap, {1, 1}, 0)
    EditTiles(&tilemap, {20, 20}, &state, .DECREASE)
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(0))
}

@(test)
test_move_tilemap :: proc(t: ^testing.T) {
    buffer: [24]TileID
    tilemap: Tilemap = make_edit_map(buffer[:])
    tilemap.position = {32, 32}
    drag_start, map_start: vec2i

    MoveTilemap(&tilemap, {50, 50}, &drag_start, &map_start, .START, false)
    MoveTilemap(&tilemap, {57, 44}, &drag_start, &map_start, .HOLD, false)
    testing.expect_value(t, tilemap.position, vec2i{39, 26})                               // follows the pointer exactly

    MoveTilemap(&tilemap, {70, 50}, &drag_start, &map_start, .HOLD, true)                  // locked to the grid: 20 px is one tile
    testing.expect_value(t, tilemap.position, vec2i{48, 32})
    MoveTilemap(&tilemap, {34, 50}, &drag_start, &map_start, .HOLD, true)                  // -16 px is exactly one tile left
    testing.expect_value(t, tilemap.position, vec2i{16, 32})
    MoveTilemap(&tilemap, {33, 50}, &drag_start, &map_start, .HOLD, true)                  // -17 px is already past it
    testing.expect_value(t, tilemap.position, vec2i{0, 32})
}

@(test)
test_drag_tiles_moves_a_selection :: proc(t: ^testing.T) {
    buffer: [24]TileID
    tilemap: Tilemap = make_edit_map(buffer[:])
    TilemapSetTileIdBlock(&tilemap, 1, 1, 2, 2, 5)

    drag_buffer: [4]TileID
    dragged: Tilemap
    drag_start: vec2i
    selection: recti = {1, 1, 2, 2}

    DragTiles(&tilemap, &dragged, {20, 20}, &drag_start, &selection, .START, true, false, drag_buffer[:])
    testing.expect_value(t, dragged.size, vec2i{2, 2})
    testing.expect_value(t, dragged.position, vec2i{16, 16})
    testing.expect_value(t, drag_buffer, [4]TileID{5, 5, 5, 5})                            // the picked up tiles

    DragTiles(&tilemap, &dragged, {68, 20}, &drag_start, &selection, .HOLD, true, false, drag_buffer[:])
    testing.expect_value(t, dragged.position, vec2i{64, 16})                               // the preview follows the pointer

    DragTiles(&tilemap, &dragged, {68, 20}, &drag_start, &selection, .RELEASE, true, false, drag_buffer[:])
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TILE_EMPTY)                  // removed from where it was
    testing.expect_value(t, TilemapGetTile(&tilemap, {2, 2}), TILE_EMPTY)
    testing.expect_value(t, TilemapGetTile(&tilemap, {4, 1}), TileID(5))                   // and dropped at the new place
    testing.expect_value(t, TilemapGetTile(&tilemap, {5, 2}), TileID(5))
    testing.expect_value(t, selection.w, i32(0))                                           // the selection is used up
    testing.expect_value(t, dragged.size, vec2i{0, 0})
}

@(test)
test_drag_tiles_ignores_empty_selection :: proc(t: ^testing.T) {
    buffer: [24]TileID
    tilemap: Tilemap = make_edit_map(buffer[:])
    TilemapSetTile(&tilemap, {1, 1}, 5)
    drag_buffer: [4]TileID
    dragged: Tilemap
    drag_start: vec2i
    selection: recti

    DragTiles(&tilemap, &dragged, {20, 20}, &drag_start, &selection, .START, true, false, drag_buffer[:])
    testing.expect_value(t, dragged.size, vec2i{0, 0})

    outside: recti = {20, 20, 2, 2}                                                        // a selection that is not on the map
    DragTiles(&tilemap, &dragged, {20, 20}, &drag_start, &outside, .START, true, false, drag_buffer[:])
    testing.expect_value(t, dragged.size, vec2i{0, 0})
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(5))
}

// The selection can be made while the drag button is held, and be larger than the map and its buffer
@(test)
test_drag_tiles_places_nothing_it_did_not_pick_up :: proc(t: ^testing.T) {
    buffer: [24]TileID
    tilemap: Tilemap = make_edit_map(buffer[:])
    TilemapSetTile(&tilemap, {1, 1}, 5)
    drag_buffer: [4]TileID
    dragged: Tilemap
    drag_start: vec2i
    selection: recti = {0, 0, 20, 20}

    DragTiles(&tilemap, &dragged, {20, 20}, &drag_start, &selection, .HOLD, true, true, drag_buffer[:])
    DragTiles(&tilemap, &dragged, {68, 20}, &drag_start, &selection, .RELEASE, true, true, drag_buffer[:])
    testing.expect_value(t, TilemapGetTile(&tilemap, {1, 1}), TileID(5))
    testing.expect_value(t, selection.w, i32(20))
}
