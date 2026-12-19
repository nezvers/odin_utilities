#+private file
package demo_common

// Obstacles that cut the mesh while the game runs (`ObstacleSet`, Godot's NavigationObstacle with affect_navigation_mesh): drag a crate and the tiles under it
// (its old place and the new one) are baked again, one per frame (`RebakeJob`); the path round the crates follows. Click on empty floor puts a crate down, click on
// a crate and drag moves it, right click takes it away.

import "core:fmt"
import kit "../../../demo_kit"
import nav ".."
import nav_kit "../kit"
import geo "../../geometry3d"

@(private="package")
demo_obstacles: kit.Demo = {
    name = "obstacles",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

SIZE :: f32(40)
TILE :: f32(10)
TILES :: 4
MAP :: kit.Rect{20, 40, 640, 640}
VIEW :: nav_kit.View{rect = MAP, world_min = {0, 0}, scale = 16}
START :: [2]f32{2, 2}
GOAL :: [2]f32{38, 38}
MAX_CRATES :: 8
CRATE :: f32(3)

storage: nav.NavMeshStorage
tile_storage: nav.NavMeshStorage
mesh: nav.NavMesh
tile: nav.NavMesh
paths: nav.PathStorage
pool: []geo.Triangle
scratch: []byte
floor: [2]geo.Triangle
list: nav.TriangleList
set: nav.ObstacleSet
obstructions: [MAX_CRATES]nav.Obstruction
route: [128][3]f32
route_result: nav.PathResult
config: nav.BakeConfig
area: geo.Box = {{0, -1, 0}, {SIZE, 3, SIZE}}
job: nav.RebakeJob
job_queue: [TILES * TILES]i32
flash: [TILES * TILES]u8
grabbed: nav.ObstacleId = {-1, 0}
last_world: [2]f32
crates: int

init :: proc(ctx: ^kit.Context) {
    storage = nav.NavMeshStorageMake(40000, 200000, 40000, 2000)
    tile_storage = nav.NavMeshStorageMake(8000, 40000, 8000)
    nav.NavMeshInit(&mesh, storage)
    nav.NavMeshInit(&tile, tile_storage)
    paths = nav.PathStorageMake(40000)
    pool = make([]geo.Triangle, 16)
    scratch = make([]byte, 16 * 1024 * 1024)
    set = nav.ObstacleSetMake(MAX_CRATES, 4)
    config = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.agent_height = 1.2
    config.region_min_size = 1
    config.region_merge_size = 4
    floor = {{{0, 0, 0}, {0, 0, SIZE}, {SIZE, 0, 0}}, {{SIZE, 0, SIZE}, {SIZE, 0, 0}, {0, 0, SIZE}}}
    list = {triangles = floor[:]}
    flash, grabbed, crates = {}, {-1, 0}, 0
    // a long crate across the middle: the path has to go round one end
    wall: [4][3]f32 = {{19, 0, 12}, {19, 0, 28}, {21, 0, 28}, {21, 0, 12}}
    nav.ObstacleAdd(&set, wall[:], -1, 4)
    crates = 1
    n: int = nav.ObstacleObstructions(&set, obstructions[:])
    nav.NavMeshBakeTiles(&mesh, &tile, config, nav.SourceFromList(&list), area, TILE, 0.5, pool, obstructions[:n], scratch)
    job = nav.RebakeJobMake(job_queue[:], area, TILE, 0.5)
    findRoute()
}

finit :: proc(ctx: ^kit.Context) {
    nav.NavMeshStorageFree(storage)
    nav.NavMeshStorageFree(tile_storage)
    nav.PathStorageFree(paths)
    nav.ObstacleSetFree(set)
    delete(pool)
    delete(scratch)
}

findRoute :: proc() {
    route_result = nav.NavMeshPath(&mesh, &paths, {START.x, 0, START.y}, {GOAL.x, 0, GOAL.y}, route[:])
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
    nav.RebakeJobAdd(&job, config, box)
}

update :: proc(ctx: ^kit.Context) {
    if nav.RebakeJobPending(&job) > 0 {
        n: int = nav.ObstacleObstructions(&set, obstructions[:])
        nav.RebakeJobStep(&job, &mesh, &tile, config, nav.SourceFromList(&list), pool, obstructions[:n], scratch)
        flash[job.last] = 45
        findRoute()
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
    for i in 0 ..< len(flash) {
        if flash[i] > 0 { flash[i] -= 1 }
    }
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    kit.DrawRect(ctx, MAP, {225, 228, 222, 255})
    kit.ClipBegin(ctx, MAP)
    for row in 0 ..< TILES {
        for column in 0 ..< TILES {
            if flash[column + row * TILES] > 0 {
                a: kit.Vec2 = nav_kit.ViewScreen(VIEW, {f32(column) * TILE, f32(row) * TILE})
                kit.DrawRect(ctx, {a.x, a.y, TILE * VIEW.scale, TILE * VIEW.scale}, {255, 200, 60, 110})
            }
        }
    }
    nav_kit.DrawNavMesh(ctx, &mesh, VIEW)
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
    kit.DrawText(ctx, fmt.tprintf("%d crates, %d polygons, %d tiles waiting", crates, mesh.polygon_count, nav.RebakeJobPending(&job)), {x, 60}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("path %v  %.1f m", route_result.status, route_result.length), {x, 90}, 16, kit.BLACK)
    kit.DrawText(ctx, "click on floor: put a crate   drag a crate: move it", {x, 130}, 16, kit.GRAY)
    kit.DrawText(ctx, "right click on a crate: take it away", {x, 154}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // no corner of a finished path inside a crate (tiles that wait still have the old mesh)
        if route_result.status != .FOUND || nav.RebakeJobPending(&job) > 0 { return true }
        for i in 0 ..< route_result.count {
            for item in set.items {
                p: [3]f32 = route[i]
                if item.used && p.x > item.box.min.x + 0.2 && p.x < item.box.max.x - 0.2 && p.z > item.box.min.z + 0.2 && p.z < item.box.max.z - 0.2 { return false }
            }
        }
        return true
    }, "the path never goes through a crate"),
}

script: []kit.Step = {
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesh.polygon_count > 20 && route_result.status == .FOUND && crates == 1 }, "the floor is baked round the first crate"),
    // a crate on empty floor (world 7.5, 35)
    kit.Click({140, 600}),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return crates == 2 && nav.RebakeJobPending(&job) == 0 }, "a click puts a crate down and its tiles are baked"),
    // drag the long crate from its middle up (about 8 m of the 10: the press frame moves nothing): it leaves the middle of the map
    kit.Drag({340, 360}, {340, 200}, 10),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return set.items[0].box.min.z < 6 && nav.RebakeJobPending(&job) == 0 }, "a dragged crate moves and the tiles are baked again"),
    kit.Click({140, 600}, .RIGHT),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return crates == 1 && nav.RebakeJobPending(&job) == 0 && route_result.status == .FOUND }, "a right click takes a crate away"),
    kit.Capture("obstacles"),
}
