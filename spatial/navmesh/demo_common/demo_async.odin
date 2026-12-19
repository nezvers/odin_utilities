#+build !js
#+private file
package demo_common

// The obstacles demo with the bake on a worker thread (`AsyncBake`): a crate changes, the worker copies the map and bakes only the tiles the change touches
// (`AsyncBakeStartChanged`), and the game keeps walking the old map until the poll swaps the new one in. A change while a bake runs aborts it (the worker stops
// before its next tile) and the changes since the last swap are baked together. The worker reads a snapshot of the crates, never the set the mouse is editing.
// Click on empty floor puts a crate down, drag a crate moves it, right click takes it away. Threads do not exist in the browser: this demo is native only.

import "core:fmt"
import kit "../../../demo_kit"
import nav ".."
import nav_kit "../kit"
import geo "../../geometry3d"

@(private="package")
demo_async: kit.Demo = {
    name = "async",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

SIZE :: f32(40)
TILE :: f32(10)
MAP :: kit.Rect{20, 40, 640, 640}
VIEW :: nav_kit.View{rect = MAP, world_min = {0, 0}, scale = 16}
START :: [2]f32{2, 2}
GOAL :: [2]f32{38, 38}
MAX_CRATES :: 8
CRATE :: f32(3)

storages: [2]nav.NavMeshStorage
tile_storage: nav.NavMeshStorage
maps: [2]nav.NavMesh
tile: nav.NavMesh
job: nav.AsyncBake
paths: nav.PathStorage
pool: []geo.Triangle
scratch: []byte
floor: [2]geo.Triangle
list: nav.TriangleList
set: nav.ObstacleSet
snapshot: nav.ObstacleSet
snapshot_obstructions: [MAX_CRATES]nav.Obstruction
route: [128][3]f32
route_result: nav.PathResult
config: nav.BakeConfig
area: geo.Box = {{0, -1, 0}, {SIZE, 3, SIZE}}
dirty: geo.Box          // changes since the last swap that are not in the running bake
has_dirty: bool
running: geo.Box        // what the running bake covers
was_busy: bool
grabbed: nav.ObstacleId = {-1, 0}
last_world: [2]f32
crates: int
swaps: int
aborts: int

grow :: proc(a: geo.Box, b: geo.Box) -> geo.Box {
    return {{min(a.min.x, b.min.x), min(a.min.y, b.min.y), min(a.min.z, b.min.z)}, {max(a.max.x, b.max.x), max(a.max.y, b.max.y), max(a.max.z, b.max.z)}}
}

init :: proc(ctx: ^kit.Context) {
    for i in 0 ..< 2 {
        storages[i] = nav.NavMeshStorageMake(40000, 200000, 40000, 2000)
        nav.NavMeshInit(&maps[i], storages[i])
    }
    tile_storage = nav.NavMeshStorageMake(8000, 40000, 8000)
    nav.NavMeshInit(&tile, tile_storage)
    paths = nav.PathStorageMake(40000)
    pool = make([]geo.Triangle, 16)
    scratch = make([]byte, 16 * 1024 * 1024)
    set = nav.ObstacleSetMake(MAX_CRATES, 4)
    snapshot = nav.ObstacleSetMake(MAX_CRATES, 4)
    config = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.agent_height = 1.2
    config.region_min_size = 1
    config.region_merge_size = 4
    floor = {{{0, 0, 0}, {0, 0, SIZE}, {SIZE, 0, 0}}, {{SIZE, 0, SIZE}, {SIZE, 0, 0}, {0, 0, SIZE}}}
    list = {triangles = floor[:]}
    grabbed, crates, has_dirty, was_busy, swaps, aborts = {-1, 0}, 0, false, false, 0, 0
    wall: [4][3]f32 = {{19, 0, 12}, {19, 0, 28}, {21, 0, 28}, {21, 0, 12}}
    nav.ObstacleAdd(&set, wall[:], -1, 4)
    crates = 1
    n: int = nav.ObstacleObstructions(&set, snapshot_obstructions[:])
    nav.NavMeshBakeTiles(&maps[0], &tile, config, nav.SourceFromList(&list), area, TILE, 0.5, pool, snapshot_obstructions[:n], scratch)
    nav.AsyncBakeInit(&job, &maps[0], &maps[1], &tile, pool, scratch)
    findRoute()
}

finit :: proc(ctx: ^kit.Context) {
    // the worker uses this memory: wait for it
    nav.AsyncBakeAbort(&job)
    for nav.AsyncBakeBusy(&job) {
        nav.AsyncBakePoll(&job)
    }
    nav.NavMeshStorageFree(storages[0])
    nav.NavMeshStorageFree(storages[1])
    nav.NavMeshStorageFree(tile_storage)
    nav.PathStorageFree(paths)
    nav.ObstacleSetFree(set)
    nav.ObstacleSetFree(snapshot)
    delete(pool)
    delete(scratch)
}

front :: proc() -> ^nav.NavMesh {
    return nav.AsyncBakeFront(&job)
}

findRoute :: proc() {
    route_result = nav.NavMeshPath(front(), &paths, {START.x, 0, START.y}, {GOAL.x, 0, GOAL.y}, route[:])
}

idle :: proc() -> bool {
    return !nav.AsyncBakeBusy(&job) && !has_dirty
}

crateAt :: proc(world: [2]f32) -> (id: nav.ObstacleId, found: bool) {
    for i in 0 ..< len(set.items) {
        item: nav.ObstacleItem = set.items[i]
        if item.used && world.x >= item.box.min.x && world.x <= item.box.max.x && world.y >= item.box.min.z && world.y <= item.box.max.z {
            return nav.ObstacleId{index = i32(i), generation = item.generation}, true
        }
    }
    return {}, false
}

changed :: proc(box: geo.Box) {
    dirty = grow(dirty, box) if has_dirty else box
    has_dirty = true
    if nav.AsyncBakeBusy(&job) {
        nav.AsyncBakeAbort(&job)
    }
}

// Start a bake of the changes: the worker gets a copy of the crates, the mouse keeps editing the set
startBake :: proc() {
    copy(snapshot.items, set.items)
    copy(snapshot.points, set.points)
    n: int = nav.ObstacleObstructions(&snapshot, snapshot_obstructions[:])
    if nav.AsyncBakeStartChanged(&job, config, nav.SourceFromList(&list), area, TILE, 0.5, dirty, snapshot_obstructions[:n]) {
        running = dirty
        has_dirty = false
        was_busy = true
    }
}

update :: proc(ctx: ^kit.Context) {
    swapped, _ := nav.AsyncBakePoll(&job)
    if was_busy && !nav.AsyncBakeBusy(&job) {
        was_busy = false
        if swapped {
            swaps += 1
            findRoute()
        } else {
            // aborted or failed: its tiles are still stale in the front map
            aborts += 1
            dirty = grow(dirty, running) if has_dirty else running
            has_dirty = true
        }
    }
    if has_dirty && !nav.AsyncBakeBusy(&job) {
        startBake()
    }
    mouse: kit.Vec2 = ctx.input.mouse_position
    if grabbed.index >= 0 {
        if kit.MouseDown(&ctx.input) {
            world: [2]f32 = nav_kit.ViewWorld(VIEW, mouse)
            delta: [2]f32 = world - last_world
            if box, ok := nav.ObstacleMove(&set, grabbed, {delta.x, 0, delta.y}); ok && (delta.x != 0 || delta.y != 0) {
                changed(box)
            }
            last_world = world
        } else {
            grabbed = {-1, 0}
        }
        return
    }
    if !kit.PointInRect(mouse, MAP) || ctx.ui_hover {
        return
    }
    world: [2]f32 = nav_kit.ViewWorld(VIEW, mouse)
    if kit.MousePressed(&ctx.input) {
        if id, found := crateAt(world); found {
            grabbed, last_world = id, world
        } else if crates < MAX_CRATES {
            square: [4][3]f32 = {{world.x - CRATE / 2, 0, world.y - CRATE / 2}, {world.x - CRATE / 2, 0, world.y + CRATE / 2}, {world.x + CRATE / 2, 0, world.y + CRATE / 2}, {world.x + CRATE / 2, 0, world.y - CRATE / 2}}
            if _, box, ok := nav.ObstacleAdd(&set, square[:], -1, 4); ok {
                crates += 1
                changed(box)
            }
        }
    } else if kit.MousePressed(&ctx.input, .RIGHT) {
        if id, found := crateAt(world); found {
            if box, ok := nav.ObstacleRemove(&set, id); ok {
                crates -= 1
                changed(box)
            }
        }
    }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    kit.DrawRect(ctx, MAP, {225, 228, 222, 255})
    kit.ClipBegin(ctx, MAP)
    nav_kit.DrawNavMesh(ctx, front(), VIEW)
    for item in set.items {
        if item.used {
            a: kit.Vec2 = nav_kit.ViewScreen(VIEW, {item.box.min.x, item.box.min.z})
            kit.DrawRect(ctx, {a.x, a.y, (item.box.max.x - item.box.min.x) * VIEW.scale, (item.box.max.z - item.box.min.z) * VIEW.scale}, {90, 70, 60, 255})
        }
    }
    nav_kit.DrawPath(ctx, route[:route_result.count], VIEW)
    kit.DrawCircle(ctx, nav_kit.ViewScreen(VIEW, START), 6, kit.GREEN)
    kit.DrawCircleOutline(ctx, nav_kit.ViewScreen(VIEW, GOAL), 8, 2, kit.RED)
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    x: f32 = 690
    state: string = "baking on the worker thread" if nav.AsyncBakeBusy(&job) else ("changes waiting" if has_dirty else "map is current")
    kit.DrawText(ctx, fmt.tprintf("%d crates, %d polygons", crates, front().polygon_count), {x, 60}, 16, kit.BLACK)
    kit.DrawText(ctx, state, {x, 90}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("path %v  %.1f m", route_result.status, route_result.length), {x, 120}, 16, kit.BLACK)
    kit.DrawText(ctx, "click on floor: put a crate   drag a crate: move it", {x, 160}, 16, kit.GRAY)
    kit.DrawText(ctx, "right click on a crate: take it away", {x, 184}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // the map is whole while the worker bakes (the front map is never touched), and a path of a current map keeps out of the crates
        if route_result.status == .PARTIAL && idle() { return false }
        if route_result.status != .FOUND || !idle() { return true }
        for i in 0 ..< route_result.count {
            for item in set.items {
                p: [3]f32 = route[i]
                if item.used && p.x > item.box.min.x + 0.2 && p.x < item.box.max.x - 0.2 && p.z > item.box.min.z + 0.2 && p.z < item.box.max.z - 0.2 { return false }
            }
        }
        return true
    }, "the path never goes through a crate"),
}

current :: proc(ctx: ^kit.Context) -> bool {
    return idle()
}

script: []kit.Step = {
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return front().polygon_count > 20 && route_result.status == .FOUND && crates == 1 }, "the floor is baked round the first crate"),
    kit.Click({140, 600}),
    kit.WaitUntil(current, "the worker finishes the bake of the new crate"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return crates == 2 && swaps >= 1 }, "a click puts a crate down and the map was swapped"),
    // a drag changes the set every frame: running bakes are aborted and the changes baked together
    kit.Drag({340, 360}, {340, 200}, 10),
    kit.WaitUntil(current, "the worker finishes the bake of the dragged crate"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return set.items[0].box.min.z < 6 && route_result.status == .FOUND }, "a dragged crate moves and the map follows"),
    kit.Click({140, 600}, .RIGHT),
    kit.WaitUntil(current, "the worker finishes the bake after the crate is taken away"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return crates == 1 && route_result.status == .FOUND }, "a right click takes a crate away"),
    kit.Capture("async"),
}
