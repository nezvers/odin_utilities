package navmesh_sources

import nav ".."
import tm "../../../tilemap"

// The solid tiles of a `tilemap` as 2D obstacles for `NavMesh2DBake`. Only the game knows which tile ids block, so `solid` says it (a table lookup, `tile == WALL`);
// empty and invalid tiles are never asked. Runs of solid tiles in a row become one rectangle, in the world units of the tilemap (`position` and `tile_size`, pixels
// or metres as the game uses them: bake the floor with the same units, `TilemapBounds` gives its rectangle). Square tiles only.

TilemapSolid :: proc(user: rawptr, tile: tm.TileID) -> bool

TilemapObstacles :: proc(tilemap: ^tm.Tilemap, user: rawptr, solid: TilemapSolid, obstacles: ^nav.Obstacles2D) {
    Context :: struct {
        tilemap: ^tm.Tilemap,
        user:    rawptr,
        solid:   TilemapSolid,
    }
    context_data: Context = {tilemap, user, solid}
    assert(tilemap.tile_size.x == tilemap.tile_size.y, "square tiles: SolidCellObstacles has one cell size")
    SolidCellObstacles(int(tilemap.size.x), int(tilemap.size.y), {f32(tilemap.position.x), f32(tilemap.position.y)}, f32(tilemap.tile_size.x), &context_data, proc(user: rawptr, column, row: int) -> bool {
        data: ^Context = cast(^Context)user
        tile: tm.TileID = tm.TilemapGetTile(data.tilemap, {i32(column), i32(row)})
        return tile != tm.TILE_EMPTY && tile != tm.TILE_INVALID && data.solid(data.user, tile)
    }, obstacles)
}

// The world rectangle of a tilemap: the floor to bake
TilemapBounds :: proc(tilemap: ^tm.Tilemap) -> (low, high: [2]f32) {
    low = {f32(tilemap.position.x), f32(tilemap.position.y)}
    high = low + {f32(tilemap.size.x * tilemap.tile_size.x), f32(tilemap.size.y * tilemap.tile_size.y)}
    return
}
