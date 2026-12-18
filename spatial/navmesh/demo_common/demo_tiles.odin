#+private file
package demo_common

// A floor baked in tiles (`NavMeshBakeTiles`): click to put a wall box down (or take the last one away with a right click), and only the tiles the change
// touches are baked again (`NavMeshRebakeTiles`). The tile grid is drawn, a tile that was just baked is tinted for a moment; the counter says how many of the
// tiles the last change cost.

import "core:fmt"
import kit "../../../demo_kit"
import nav ".."
import nav_kit "../kit"
import sources "../sources"
import geo "../../geometry3d"

@(private="package")
demo_tiles: kit.Demo = {
    name = "tiles",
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
MAX_WALLS :: 12
START :: [2]f32{2, 2}
GOAL :: [2]f32{38, 38}

storage: nav.NavMeshStorage
tile_storage: nav.NavMeshStorage
mesh: nav.NavMesh
tile: nav.NavMesh
paths: nav.PathStorage
pool: []geo.Triangle
scratch: []byte
soup: [2 + MAX_WALLS * 12]geo.Triangle
soup_count: int
list: nav.TriangleList
walls: [MAX_WALLS]geo.Box
wall_count: int
route: [128][3]f32
route_result: nav.PathResult
baked_last: int // tiles of the last change
baked_total: int
flash: [TILES * TILES]u8 // frames left of the tint of a tile that was just baked
config: nav.BakeConfig
area: geo.Box = {{0, -1, 0}, {SIZE, 3, SIZE}}

init :: proc(ctx: ^kit.Context) {
    storage = nav.NavMeshStorageMake(40000, 200000, 40000, 2000)
    tile_storage = nav.NavMeshStorageMake(8000, 40000, 8000)
    nav.NavMeshInit(&mesh, storage)
    nav.NavMeshInit(&tile, tile_storage)
    paths = nav.PathStorageMake(40000)
    pool = make([]geo.Triangle, len(soup))
    scratch = make([]byte, 16 * 1024 * 1024)
    config = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.agent_height = 1.2
    config.region_min_size = 1
    config.region_merge_size = 4
    wall_count, baked_last, baked_total, flash = 0, 0, 0, {}
    rebuildSoup()
    source: nav.Source = nav.SourceFromList(&list)
    nav.NavMeshBakeTiles(&mesh, &tile, config, source, area, TILE, 0.5, pool, nil, scratch)
    baked_last = TILES * TILES
    findRoute()
}

finit :: proc(ctx: ^kit.Context) {
    nav.NavMeshStorageFree(storage)
    nav.NavMeshStorageFree(tile_storage)
    nav.PathStorageFree(paths)
    delete(pool)
    delete(scratch)
}

rebuildSoup :: proc() {
    sink: nav.TriangleSink = {triangles = soup[:]}
    nav.SinkAdd(&sink, {{0, 0, 0}, {0, 0, SIZE}, {SIZE, 0, 0}})
    nav.SinkAdd(&sink, {{SIZE, 0, SIZE}, {SIZE, 0, 0}, {0, 0, SIZE}})
    for i in 0 ..< wall_count {
        sources.SinkAddBox(&sink, walls[i])
    }
    soup_count = sink.count
    list = {triangles = soup[:soup_count]}
}

findRoute :: proc() {
    route_result = nav.NavMeshPath(&mesh, &paths, {START.x, 0, START.y}, {GOAL.x, 0, GOAL.y}, route[:])
}

// A change of the walls: the soup is rebuilt and the tiles that `changed` reaches are baked again
rebake :: proc(changed: geo.Box) {
    rebuildSoup()
    source: nav.Source = nav.SourceFromList(&list)
    before: [TILES * TILES]i32
    for p in 0 ..< mesh.polygon_count {
        before[mesh.polygons[p].region] += 1
    }
    baked: int
    baked, _ = nav.NavMeshRebakeTiles(&mesh, &tile, config, source, area, TILE, 0.5, changed, pool, nil, scratch)
    baked_last = baked
    baked_total += baked
    // tint the tiles of the change
    grow: f32 = config.agent_radius + 3 * config.cell_size
    for row in 0 ..< TILES {
        for column in 0 ..< TILES {
            lo: [2]f32 = {f32(column) * TILE - grow, f32(row) * TILE - grow}
            if changed.max.x >= lo.x && changed.min.x <= lo.x + TILE + 2 * grow && changed.max.z >= lo.y && changed.min.z <= lo.y + TILE + 2 * grow {
                flash[column + row * TILES] = 45
            }
        }
    }
    findRoute()
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    if !kit.PointInRect(mouse, MAP) || ctx.ui_hover {
        return
    }
    world: [2]f32 = nav_kit.ViewWorld(VIEW, mouse)
    if kit.MousePressed(&ctx.input) && wall_count < MAX_WALLS {
        walls[wall_count] = geo.Box{{world.x - 1.5, 0, world.y - 1.5}, {world.x + 1.5, 2, world.y + 1.5}}
        wall_count += 1
        rebake(walls[wall_count - 1])
    } else if kit.MousePressed(&ctx.input, .RIGHT) && wall_count > 0 {
        removed: geo.Box = walls[wall_count - 1]
        wall_count -= 1
        rebake(removed)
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
    for i in 0 ..< wall_count {
        a: kit.Vec2 = nav_kit.ViewScreen(VIEW, {walls[i].min.x, walls[i].min.z})
        kit.DrawRect(ctx, {a.x, a.y, (walls[i].max.x - walls[i].min.x) * VIEW.scale, (walls[i].max.z - walls[i].min.z) * VIEW.scale}, {90, 70, 60, 255})
    }
    for k in 1 ..< TILES {
        at: f32 = f32(k) * TILE
        kit.DrawLine(ctx, nav_kit.ViewScreen(VIEW, {at, 0}), nav_kit.ViewScreen(VIEW, {at, SIZE}), 1, {120, 120, 120, 160})
        kit.DrawLine(ctx, nav_kit.ViewScreen(VIEW, {0, at}), nav_kit.ViewScreen(VIEW, {SIZE, at}), 1, {120, 120, 120, 160})
    }
    nav_kit.DrawPath(ctx, route[:route_result.count], VIEW)
    kit.DrawCircle(ctx, nav_kit.ViewScreen(VIEW, START), 6, kit.GREEN)
    kit.DrawCircleOutline(ctx, nav_kit.ViewScreen(VIEW, GOAL), 8, 2, kit.RED)
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    x: f32 = 690
    kit.DrawText(ctx, fmt.tprintf("%d walls, %d polygons", wall_count, mesh.polygon_count), {x, 60}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("last change: %d of %d tiles baked again   (all changes: %d)", baked_last, TILES * TILES, baked_total), {x, 90}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("path %v  %.1f m", route_result.status, route_result.length), {x, 120}, 16, kit.BLACK)
    kit.DrawText(ctx, "click: put a wall   right click: take the last away", {x, 150}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // no corner of a path that was found inside a wall (walls may close the way or cover the start: the path then ends short at the nearest bit of mesh)
        if route_result.status != .FOUND { return true }
        for i in 0 ..< route_result.count {
            for w in 0 ..< wall_count {
                p: [3]f32 = route[i]
                if p.x > walls[w].min.x + 0.2 && p.x < walls[w].max.x - 0.2 && p.z > walls[w].min.z + 0.2 && p.z < walls[w].max.z - 0.2 { return false }
            }
        }
        return true
    }, "the path never goes through a wall"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesh.polygon_count > 20 && route_result.status == .FOUND && baked_last == TILES * TILES }, "the whole floor is baked in sixteen tiles"),
    // a wall in the middle of a tile (the tile at column 1, row 1 spans screen 180..340): only that tile and its neighbours inside the border are baked again
    kit.Click({260, 260}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return baked_last >= 1 && baked_last <= 4 && wall_count == 1 }, "one wall costs a few tiles, not all"),
    kit.Click({420, 420}),
    kit.Click({420, 420}, .RIGHT),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return wall_count == 1 && baked_last <= 4 && route_result.status == .FOUND }, "taking a wall away bakes its tiles again"),
    kit.Click({300, 300}),
    kit.Wait(40),
    kit.Capture("tiles"),
}
