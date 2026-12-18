package navmesh

import "core:math"
import geo "../geometry3d"

// Baking a big world one tile at a time (Godot's tiled NavigationMesh with its border size): every tile is baked with a border around it, so a wall just
// outside still pushes the agent away from the tile edge, but its polygons end exactly on the tile boundary. The tiles become regions of one map and
// `NavMeshLinkAll` joins the seams (the polygons on two sides of a seam do not share vertices: the margin joins them).

// Bake `area` (a box; y is the extent searched for ground) in squares of `tile_size` metres into `map_`, one region per tile (region = tile column + row * columns).
// `tile` is a NavMesh that the caller made with its own storage, big enough for one tile: it is cleared for every tile. `margin` joins the seams: about the cell
// size times two plus the climb. The border is made at least the agent radius plus three cells. Empty tiles are skipped. The map is linked at the end.
NavMeshBakeTiles :: proc(map_: ^NavMesh, tile: ^NavMesh, config: BakeConfig, source: Source, area: geo.Box, tile_size, margin: f32, triangles: []geo.Triangle, obstructions: []Obstruction, scratch: []byte, progress: ^BakeStep = nil) -> BakeError {
    if tile_size <= 0 || config.cell_size <= 0 {
        return .BAD_CONFIG
    }
    cfg: BakeConfig = config
    cfg.border_size = max(config.border_size, config.agent_radius + 3 * config.cell_size)
    columns: int = max(1, int(math.ceil((area.max.x - area.min.x) / tile_size)))
    rows: int = max(1, int(math.ceil((area.max.z - area.min.z) / tile_size)))
    for row in 0 ..< rows {
        for column in 0 ..< columns {
            low: vec3 = {area.min.x + f32(column) * tile_size, area.min.y, area.min.z + f32(row) * tile_size}
            box: geo.Box = {low, {min(low.x + tile_size, area.max.x), area.max.y, min(low.z + tile_size, area.max.z)}}
            // the box of a tile is its own: a baking box in the config would bake the same place every time
            cfg.baking_box = {}
            err: BakeError = NavMeshBakeSource(tile, cfg, source, box, triangles, obstructions, scratch, progress)
            if err == .NO_GEOMETRY {
                continue
            }
            if err != .NONE {
                return err
            }
            if !NavMeshAppend(map_, tile, i32(column + row * columns)) {
                return .MESH_FULL
            }
        }
    }
    NavMeshLinkAll(map_, margin)
    return .NONE
}
