package navmesh

import "base:intrinsics"
import "core:math"
import geo "../geometry3d"

// Baking a big world one tile at a time (Godot's tiled NavigationMesh with its border size): every tile is baked with a border around it, so a wall just
// outside still pushes the agent away from the tile edge, but its polygons end exactly on the tile boundary. The tiles become regions of one map and
// `NavMeshLinkAll` joins the seams (the polygons on two sides of a seam do not share vertices: the margin joins them).

// Bake `area` (a box; y is the extent searched for ground) in squares of `tile_size` metres into `map_`, one region per tile (region = tile column + row * columns).
// `tile` is a NavMesh that the caller made with its own storage, big enough for one tile: it is cleared for every tile. `margin` joins the seams: about the cell
// size times two plus the climb. The border is made at least the agent radius plus three cells. Empty tiles are skipped. The map is linked at the end.
// `cancel` (optional) is read between tiles, from another thread if need be: set, the loop returns `.CANCELLED` with the map half done (the caller drops it).
NavMeshBakeTiles :: proc(map_: ^NavMesh, tile: ^NavMesh, config: BakeConfig, source: Source, area: geo.Box, tile_size, margin: f32, triangles: []geo.Triangle, obstructions: []Obstruction, scratch: []byte, progress: ^BakeStep = nil, cancel: ^bool = nil) -> BakeError {
    if tile_size <= 0 || config.cell_size <= 0 {
        return .BAD_CONFIG
    }
    columns, rows: int = tileGrid(area, tile_size)
    for row in 0 ..< rows {
        for column in 0 ..< columns {
            if cancelled(cancel) {
                return .CANCELLED
            }
            err: BakeError = bakeOneTile(map_, tile, config, source, area, tile_size, column, row, columns, triangles, obstructions, scratch, progress, false)
            if err != .NONE {
                return err
            }
        }
    }
    NavMeshLinkAll(map_, margin)
    return .NONE
}

// Bake again only the tiles that the box `changed` touches (a wall moved, an obstacle was edited): each is baked into `tile`, and only when that worked its
// old region leaves the map and the new one goes in, so a failed bake leaves the map as it was. The tile grid is that of `NavMeshBakeTiles` (same `area` and
// `tile_size`). `changed` is grown by the border the baker uses, as a wall just outside a tile still pushes the agent from its edge. A tile that is empty now
// loses its region. The seams are joined again at the end (and `mesh.joints` need `NavMeshLinkJoints` again, as after any change of polygons). Gives how many
// tiles were baked; stops at the first error (`.MESH_FULL` when the map ran out of room while the new region went in: that tile is then missing).
NavMeshRebakeTiles :: proc(map_: ^NavMesh, tile: ^NavMesh, config: BakeConfig, source: Source, area: geo.Box, tile_size, margin: f32, changed: geo.Box, triangles: []geo.Triangle, obstructions: []Obstruction, scratch: []byte, progress: ^BakeStep = nil, cancel: ^bool = nil) -> (baked: int, err: BakeError) {
    if tile_size <= 0 || config.cell_size <= 0 {
        return 0, .BAD_CONFIG
    }
    columns, rows: int = tileGrid(area, tile_size)
    grow: f32 = max(config.border_size, config.agent_radius + 3 * config.cell_size)
    for row in 0 ..< rows {
        for column in 0 ..< columns {
            low: vec3 = {area.min.x + f32(column) * tile_size, area.min.y, area.min.z + f32(row) * tile_size}
            high: vec3 = {min(low.x + tile_size, area.max.x), area.max.y, min(low.z + tile_size, area.max.z)}
            if changed.max.x < low.x - grow || changed.min.x > high.x + grow || changed.max.z < low.z - grow || changed.min.z > high.z + grow {
                continue
            }
            if cancelled(cancel) {
                return baked, .CANCELLED
            }
            err = bakeOneTile(map_, tile, config, source, area, tile_size, column, row, columns, triangles, obstructions, scratch, progress, true)
            if err != .NONE {
                return baked, err
            }
            baked += 1
        }
    }
    if baked > 0 {
        NavMeshLinkAll(map_, margin)
        NavMeshGridRefresh(map_)
    }
    return baked, .NONE
}

tileGrid :: proc(area: geo.Box, tile_size: f32) -> (columns, rows: int) {
    return max(1, int(math.ceil((area.max.x - area.min.x) / tile_size))), max(1, int(math.ceil((area.max.z - area.min.z) / tile_size)))
}

// One tile of the grid into `tile`, then into the map as region column + row * columns (replacing the old region when `replace`)
cancelled :: proc(flag: ^bool) -> bool {
    return flag != nil && intrinsics.atomic_load_explicit(flag, .Acquire)
}

bakeOneTile :: proc(map_: ^NavMesh, tile: ^NavMesh, config: BakeConfig, source: Source, area: geo.Box, tile_size: f32, column, row, columns: int, triangles: []geo.Triangle, obstructions: []Obstruction, scratch: []byte, progress: ^BakeStep, replace: bool) -> BakeError {
    cfg: BakeConfig = config
    cfg.border_size = max(config.border_size, config.agent_radius + 3 * config.cell_size)
    low: vec3 = {area.min.x + f32(column) * tile_size, area.min.y, area.min.z + f32(row) * tile_size}
    box: geo.Box = {low, {min(low.x + tile_size, area.max.x), area.max.y, min(low.z + tile_size, area.max.z)}}
    // the box of a tile is its own: a baking box in the config would bake the same place every time
    cfg.baking_box = {}
    region: i32 = i32(column + row * columns)
    err: BakeError = NavMeshBakeSource(tile, cfg, source, box, triangles, obstructions, scratch, progress)
    if err == .NO_GEOMETRY {
        if replace {
            NavMeshRemoveRegion(map_, region)
        }
        return .NONE
    }
    if err != .NONE {
        return err
    }
    if replace {
        NavMeshRemoveRegion(map_, region)
    }
    if !NavMeshAppend(map_, tile, region) {
        return .MESH_FULL
    }
    return .NONE
}

// ------------------------------------------------------------------------------------------------------------------------
// Baking over several frames: Godot bakes on a thread and swaps the result in. Here a job is a queue of tiles in the caller's buffer and `RebakeJobStep`
// bakes one tile per call, so a game spends a slice of every frame (or calls it from a worker thread while nothing queries the map: the map changes in the
// step that swaps a tile in, a step takes as long as one tile bake and no more). Changes that arrive while the job runs are added to its queue.

RebakeJob :: struct {
    queue:      []i32, // tile numbers (column + row * columns), the caller's buffer: room for every tile of the grid
    count:      int,
    next:       int,   // the first tile not baked yet
    area:       geo.Box,
    tile_size:  f32,
    margin:     f32,
    columns:    int,
    rows:       int,
    baked:      int,   // tiles baked since the job was made or last emptied
    error:      BakeError, // the first error; the job stops there
    last:       i32,   // the tile of the last step, -1 before the first
}

RebakeJobMake :: proc(queue: []i32, area: geo.Box, tile_size, margin: f32) -> RebakeJob {
    columns, rows: int = tileGrid(area, tile_size)
    assert(len(queue) >= columns * rows, "the queue needs room for every tile")
    return RebakeJob{queue = queue, area = area, tile_size = tile_size, margin = margin, columns = columns, rows = rows, last = -1}
}

// The tiles still waiting
RebakeJobPending :: proc(job: ^RebakeJob) -> int {
    return job.count - job.next
}

// Queue the tiles that the box `changed` touches (grown by the border), those already waiting are not queued twice. Gives how many were added.
RebakeJobAdd :: proc(job: ^RebakeJob, config: BakeConfig, changed: geo.Box) -> int {
    grow: f32 = max(config.border_size, config.agent_radius + 3 * config.cell_size)
    // the queue is a plain array: the tiles already baked make room again (a game that adds a change every frame while one tile is baked per frame would
    // otherwise run off the end)
    if job.next > 0 {
        copy(job.queue[:], job.queue[job.next:job.count])
        job.count -= job.next
        job.next = 0
    }
    added: int
    for row in 0 ..< job.rows {
        for column in 0 ..< job.columns {
            low: vec3 = {job.area.min.x + f32(column) * job.tile_size, 0, job.area.min.z + f32(row) * job.tile_size}
            high: vec3 = {min(low.x + job.tile_size, job.area.max.x), 0, min(low.z + job.tile_size, job.area.max.z)}
            if changed.max.x < low.x - grow || changed.min.x > high.x + grow || changed.max.z < low.z - grow || changed.min.z > high.z + grow {
                continue
            }
            number: i32 = i32(column + row * job.columns)
            waiting: bool = false
            for q in job.next ..< job.count {
                if job.queue[q] == number {
                    waiting = true
                }
            }
            if !waiting {
                job.queue[job.count] = number
                job.count += 1
                added += 1
            }
        }
    }
    return added
}

// Bake the next waiting tile (one tile of work). Gives true when nothing is left (the seams were joined by the step that took the last tile) or after an error
// (`job.error`; the tile that failed is dropped from the queue, the rest waits). `source` is read now, so it shows the world as it is at this step.
RebakeJobStep :: proc(job: ^RebakeJob, map_: ^NavMesh, tile: ^NavMesh, config: BakeConfig, source: Source, triangles: []geo.Triangle, obstructions: []Obstruction, scratch: []byte, progress: ^BakeStep = nil) -> bool {
    if job.next >= job.count {
        return true
    }
    number: int = int(job.queue[job.next])
    job.next += 1
    job.last = i32(number)
    err: BakeError = bakeOneTile(map_, tile, config, source, job.area, job.tile_size, number % job.columns, number / job.columns, job.columns, triangles, obstructions, scratch, progress, true)
    if err != .NONE {
        job.error = err
        return true
    }
    job.baked += 1
    // the polygons moved: queries between two steps keep the grid
    NavMeshGridRefresh(map_)
    if job.next == job.count {
        NavMeshLinkAll(map_, job.margin)
        return true
    }
    return false
}
