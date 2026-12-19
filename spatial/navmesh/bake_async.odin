#+build !js
package navmesh

import "core:sync"
import "core:thread"
import geo "../geometry3d"

// Godot bakes on a thread and swaps the finished mesh in. `AsyncBake` is that with two maps: the game reads the FRONT map every frame, a worker thread bakes the
// tiles of a new version into the BACK map, and `AsyncBakePoll` (called from the game's thread, once a frame) swaps the two when the bake is done. Nothing is locked
// while a bake runs: the thread touches only the back map, the tile scratch, the triangle pool and the scratch arena, and the game only the front map. Everything
// is the caller's storage (two maps, a tile map, a pool, a scratch arena); a thread is made per bake and joined by the poll.
//
// Rules: the `source` callbacks run on the worker thread and the data behind them (the heightmap, the colliders, `Obstruction` outlines, `JointDef` list) must not
// change until the bake is done (`AsyncBakeBusy`): copy a changed level first or wait. A map pointer from `AsyncBakeFront` is valid until the next poll that
// reports a swap: an agent asks for it every frame. A bake stops between tiles: `AsyncBakeAbort` raises the flag the worker checks before each tile (a tile in progress finishes), and the poll drops the result.
// `AsyncBakeStartChanged` bakes only the tiles a changed box touches (the back map starts as a copy of the front one). Limits: one bake at a time; a grid on a map (`mesh.grid`) is refreshed on the thread, so both maps need their own `NavGrid` storage if they have one.

AsyncState :: enum i32 {
    IDLE,
    RUNNING,
    DONE, // the worker finished: the next poll swaps (or drops) the result
}

AsyncBake :: struct {
    maps:      [2]^NavMesh,
    tile:      ^NavMesh,
    pool:      []geo.Triangle,
    scratch:   []byte,
    front:     int,
    state:     AsyncState,
    abort:     bool,
    error:     BakeError, // of the last finished bake
    worker:    ^thread.Thread,
    // the request of the running bake
    config:    BakeConfig,
    source:    Source,
    area:      geo.Box,
    tile_size: f32,
    margin:    f32,
    obstructions: []Obstruction,
    joints:    []JointDef,
    step:      BakeStep, // what the baker is doing, for a progress bar
    incremental: bool,   // copy the front map and bake only the tiles `changed` touches
    changed:   geo.Box,
}

// `front` is the map in use, `back` an empty map of the same size, `tile` the one-tile map of `NavMeshBakeTiles`
AsyncBakeInit :: proc(job: ^AsyncBake, front, back, tile: ^NavMesh, pool: []geo.Triangle, scratch: []byte) {
    job^ = AsyncBake{maps = {front, back}, tile = tile, pool = pool, scratch = scratch}
}

// The map to query this frame
AsyncBakeFront :: proc(job: ^AsyncBake) -> ^NavMesh {
    return job.maps[job.front]
}

AsyncBakeBusy :: proc(job: ^AsyncBake) -> bool {
    return sync.atomic_load_explicit(&job.state, .Acquire) != .IDLE
}

// Where the baker is (written by the worker, read for display only)
AsyncBakeStep :: proc(job: ^AsyncBake) -> BakeStep {
    return job.step
}

// Start baking `area` in tiles into the back map. False when a bake is running already. The joint definitions (may be empty) are linked on the new map before
// it is swapped in, so the ladders are there from the first frame.
AsyncBakeStart :: proc(job: ^AsyncBake, config: BakeConfig, source: Source, area: geo.Box, tile_size, margin: f32, obstructions: []Obstruction = nil, joints: []JointDef = nil) -> bool {
    if AsyncBakeBusy(job) {
        return false
    }
    job.config, job.source, job.area, job.tile_size, job.margin = config, source, area, tile_size, margin
    job.obstructions, job.joints = obstructions, joints
    job.abort = false
    job.error = .NONE
    job.incremental = false
    sync.atomic_store_explicit(&job.state, .RUNNING, .Release)
    job.worker = thread.create(asyncWorker)
    job.worker.data = job
    thread.start(job.worker)
    return true
}

// Like `AsyncBakeStart`, but the worker copies the front map into the back one and bakes only the tiles that the box `changed` touches (`NavMeshRebakeTiles`): one
// crate moved costs a tile or two instead of the whole map. `area` and `tile_size` must be those the front map was baked with. Both maps need storage of the same
// sizes (`NavMeshCopy`); a map that does not fit reports `MESH_FULL`.
AsyncBakeStartChanged :: proc(job: ^AsyncBake, config: BakeConfig, source: Source, area: geo.Box, tile_size, margin: f32, changed: geo.Box, obstructions: []Obstruction = nil, joints: []JointDef = nil) -> bool {
    if AsyncBakeBusy(job) {
        return false
    }
    job.config, job.source, job.area, job.tile_size, job.margin = config, source, area, tile_size, margin
    job.obstructions, job.joints = obstructions, joints
    job.abort = false
    job.error = .NONE
    job.incremental, job.changed = true, changed
    sync.atomic_store_explicit(&job.state, .RUNNING, .Release)
    job.worker = thread.create(asyncWorker)
    job.worker.data = job
    thread.start(job.worker)
    return true
}

asyncWorker :: proc(t: ^thread.Thread) {
    job: ^AsyncBake = cast(^AsyncBake)t.data
    back: ^NavMesh = job.maps[1 - job.front]
    if job.incremental {
        if NavMeshCopy(back, job.maps[job.front]) {
            _, job.error = NavMeshRebakeTiles(back, job.tile, job.config, job.source, job.area, job.tile_size, job.margin, job.changed, job.pool, job.obstructions, job.scratch, &job.step, &job.abort)
        } else {
            job.error = .MESH_FULL
        }
    } else {
        NavMeshClear(back)
        job.error = NavMeshBakeTiles(back, job.tile, job.config, job.source, job.area, job.tile_size, job.margin, job.pool, job.obstructions, job.scratch, &job.step, &job.abort)
    }
    if job.error == .NONE {
        if len(job.joints) > 0 {
            NavMeshLinkJoints(back, job.joints)
        }
        NavMeshGridRefresh(back)
    }
    sync.atomic_store_explicit(&job.state, .DONE, .Release)
}

// Ask for the bake to stop: the worker quits before its next tile (one tile of delay at most) and the poll after that returns without a swap.
AsyncBakeAbort :: proc(job: ^AsyncBake) {
    sync.atomic_store_explicit(&job.abort, true, .Release)
}

// Call once a frame from the game's thread. When a bake has finished: joins the thread and, when it worked and was not aborted, makes the new map the front one
// (`swapped`); `error` is the result of the bake (an aborted one reports `.NONE` and no swap). While a bake runs it does nothing.
AsyncBakePoll :: proc(job: ^AsyncBake) -> (swapped: bool, error: BakeError) {
    if sync.atomic_load_explicit(&job.state, .Acquire) != .DONE {
        return false, .NONE
    }
    thread.join(job.worker)
    thread.destroy(job.worker)
    job.worker = nil
    aborted: bool = sync.atomic_load_explicit(&job.abort, .Acquire)
    err: BakeError = job.error
    if err == .NONE && !aborted {
        job.front = 1 - job.front
        swapped = true
    }
    sync.atomic_store_explicit(&job.state, .IDLE, .Release)
    return swapped, err if !aborted else .NONE
}
