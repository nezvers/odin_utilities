#+private file
package demo_common

// A terrain with a steep ridge, a hill and a pillar, baked into a navigation mesh through the heightmap source: the sliders are the agent and the sampling of
// `BakeConfig`, the picture is the terrain from above with the mesh over it (red edges have no neighbour: the border and the holes). Click to move the start and
// the goal in turn, the path between them is `NavMeshPath`. Hole cuts a pit into the heightmap, Pillar adds a projected obstruction, Carve cuts it after the
// agent radius was applied instead of growing it.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import nav ".."
import sources "../sources"
import geo "../../geometry3d"
import hm "../../heightmap"

@(private="package")
demo_bake: kit.Demo = {
    name = "bake",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

SAMPLES :: 65
CELL :: f32(0.5)
SIZE :: f32(SAMPLES - 1) * CELL
MAP :: kit.Rect{20, 40, 640, 640}
SCALE :: f32(640) / SIZE
HOLE_LOW :: [2]f32{20, 8}
HOLE_HIGH :: [2]f32{24, 12}
PILLAR: [4][3]f32 = {{12, 0, 21}, {12, 0, 24}, {15, 0, 24}, {15, 0, 21}}

heights: [SAMPLES * SAMPLES]f32
holes: [(SAMPLES - 1) * (SAMPLES - 1)]u8
terrain: hm.Heightmap
pixels: [SAMPLES * SAMPLES * 4]u8
texture: kit.Texture

storage: nav.NavMeshStorage
mesh: nav.NavMesh
paths: nav.PathStorage
triangles: []geo.Triangle
scratch: []byte

radius, slope, climb, detail, error_cells: f32
hole_on, pillar_on, carve_on: bool
dirty: bool
bake_error: nav.BakeError
bake_step: nav.BakeStep

start, goal: [2]f32
next_is_goal: bool
route: [256][3]f32
route_result: nav.PathResult

hillHeight :: proc(x, z: f32) -> f32 {
    ridge: f32 = 3.2 * math.exp(-(x - 8) * (x - 8) / 1.2) * clamp((24 - z) / 4, 0, 1)
    hill: f32 = 2.2 * math.exp(-((x - 20) * (x - 20) + (z - 18) * (z - 18)) / 30)
    waves: f32 = 0.5 * math.sin(x * 0.4) * math.cos(z * 0.33)
    return ridge + hill + waves
}

init :: proc(ctx: ^kit.Context) {
    hm.HeightmapInit(&terrain, heights[:], SAMPLES, SAMPLES, CELL)
    for iz in 0 ..< SAMPLES {
        for ix in 0 ..< SAMPLES {
            heights[iz * SAMPLES + ix] = hillHeight(f32(ix) * CELL, f32(iz) * CELL)
        }
    }
    hm.HeightmapRefresh(&terrain)
    hm.HeightmapSetHoles(&terrain, holes[:])
    paintTerrain()
    texture = kit.TextureFromPixels(ctx, SAMPLES, SAMPLES, pixels[:])

    storage = nav.NavMeshStorageMake(40000, 200000, 40000)
    nav.NavMeshInit(&mesh, storage)
    paths = nav.PathStorageMake(40000)
    triangles = make([]geo.Triangle, 20000)
    scratch = make([]byte, 40 * 1024 * 1024)

    radius, slope, climb, detail, error_cells = 0.5, 40, 0.4, 6, 1.3
    hole_on, pillar_on, carve_on = false, false, false
    start, goal, next_is_goal = {3, 3}, {29, 29}, false
    bake()
}

finit :: proc(ctx: ^kit.Context) {
    if texture != {} {
        kit.TextureUnload(ctx, texture)
    }
    texture = {}
    nav.NavMeshStorageFree(storage)
    nav.PathStorageFree(paths)
    delete(triangles)
    delete(scratch)
}

// The terrain from above, lit from the north west
paintTerrain :: proc() {
    for iz in 0 ..< SAMPLES {
        for ix in 0 ..< SAMPLES {
            x: f32 = f32(ix) * CELL
            z: f32 = f32(iz) * CELL
            n: [3]f32 = hm.HeightmapNormal(&terrain, x, z)
            light: f32 = clamp(0.55 + 0.6 * (-n.x * 0.5 - n.z * 0.5 + n.y * 0.7), 0.25, 1.2)
            h: f32 = heights[iz * SAMPLES + ix]
            base: [3]f32 = {110, 160, 90}
            if h > 2 { base = {150, 140, 120} }
            if h > 3.2 { base = {215, 215, 220} }
            i: int = (iz * SAMPLES + ix) * 4
            for c in 0 ..< 3 {
                pixels[i + c] = u8(clamp(base[c] * light, 0, 255))
            }
            pixels[i + 3] = 255
        }
    }
}

bake :: proc() {
    dirty = false
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = radius
    config.agent_height = 1.2
    config.agent_max_climb = climb
    config.agent_max_slope = slope
    config.edge_max_error = error_cells
    config.region_min_size = 1
    config.region_merge_size = 4
    config.detail_sample_distance = detail
    config.filter_ledge_spans = true
    config.filter_walkable_low_height_spans = true
    obstructions: [1]nav.Obstruction
    count: int = 0
    if pillar_on {
        obstructions[0] = nav.Obstruction{outline = PILLAR[:], elevation = -5, height = 40, carve = carve_on}
        count = 1
    }
    source: nav.Source = sources.HeightmapSource(&terrain)
    bake_error = nav.NavMeshBakeSource(&mesh, config, source, source.bounds, triangles, obstructions[:count], scratch, &bake_step)
    findRoute()
}

findRoute :: proc() {
    route_result = {}
    if mesh.polygon_count == 0 {
        return
    }
    a: [3]f32 = {start.x, groundAt(start), start.y}
    b: [3]f32 = {goal.x, groundAt(goal), goal.y}
    route_result = nav.NavMeshPath(&mesh, &paths, a, b, route[:])
}

groundAt :: proc(p: [2]f32) -> f32 {
    h, _ := hm.HeightmapHeight(&terrain, p.x, p.y)
    return h
}

worldOf :: proc(screen: kit.Vec2) -> [2]f32 {
    return {(screen.x - MAP.x) / SCALE, (screen.y - MAP.y) / SCALE}
}

screenOf :: proc(world: [2]f32) -> kit.Vec2 {
    return {MAP.x + world.x * SCALE, MAP.y + world.y * SCALE}
}

update :: proc(ctx: ^kit.Context) {
    if dirty && !kit.MouseDown(&ctx.input) {
        bake()
    }
    mouse: kit.Vec2 = ctx.input.mouse_position
    if kit.MousePressed(&ctx.input) && kit.PointInRect(mouse, MAP) && !ctx.ui_hover {
        p: [2]f32 = worldOf(mouse)
        if next_is_goal { goal = p } else { start = p }
        next_is_goal = !next_is_goal
        findRoute()
    }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    kit.DrawTexture(ctx, texture, MAP)
    kit.ClipBegin(ctx, MAP)
    drawMesh(ctx)
    drawPlaces(ctx)
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    drawControls(ctx)
    drawReadout(ctx)
}

drawMesh :: proc(ctx: ^kit.Context) {
    points: [nav.MAX_CORNERS][3]f32
    for p in 0 ..< mesh.polygon_count {
        n: int = nav.NavMeshPolygonPoints(&mesh, p, points[:])
        for k in 1 ..< n - 1 {
            kit.DrawTriangle(ctx, screenOf({points[0].x, points[0].z}), screenOf({points[k].x, points[k].z}), screenOf({points[k + 1].x, points[k + 1].z}), {30, 190, 210, 90})
        }
        for e in 0 ..< n {
            a: [3]f32 = points[e]
            b: [3]f32 = points[(e + 1) % n]
            open: bool = nav.NavMeshNeighbour(&mesh, p, e) == nav.NONE
            kit.DrawLine(ctx, screenOf({a.x, a.z}), screenOf({b.x, b.z}), 2 if open else 1, {200, 40, 40, 255} if open else {20, 90, 110, 160})
        }
    }
}

drawPlaces :: proc(ctx: ^kit.Context) {
    if hole_on {
        kit.DrawRectOutline(ctx, {screenOf(HOLE_LOW).x, screenOf(HOLE_LOW).y, (HOLE_HIGH.x - HOLE_LOW.x) * SCALE, (HOLE_HIGH.y - HOLE_LOW.y) * SCALE}, 2, kit.BLACK)
    }
    if pillar_on {
        kit.DrawRect(ctx, {screenOf({PILLAR[0].x, PILLAR[0].z}).x, screenOf({PILLAR[0].x, PILLAR[0].z}).y, 3 * SCALE, 3 * SCALE}, {60, 60, 60, 200})
    }
    for i in 0 ..< route_result.count - 1 {
        kit.DrawLine(ctx, screenOf({route[i].x, route[i].z}), screenOf({route[i + 1].x, route[i + 1].z}), 3, kit.ORANGE)
    }
    kit.DrawCircle(ctx, screenOf(start), 7, kit.GREEN)
    kit.DrawCircle(ctx, screenOf(goal), 7, kit.RED)
}

drawControls :: proc(ctx: ^kit.Context) {
    x: f32 = 690
    if kit.Slider(ctx, {x, 60, 300, 22}, "agent radius", &radius, 0, 1.5) { dirty = true }
    if kit.Slider(ctx, {x, 88, 300, 22}, "max slope", &slope, 10, 70) { dirty = true }
    if kit.Slider(ctx, {x, 116, 300, 22}, "max climb", &climb, 0, 1) { dirty = true }
    if kit.Slider(ctx, {x, 144, 300, 22}, "detail distance", &detail, 2, 12) { dirty = true }
    if kit.Slider(ctx, {x, 172, 300, 22}, "edge error", &error_cells, 0.5, 3) { dirty = true }
    if kit.Button(ctx, {x, 210, 100, 28}, "Hole") {
        hole_on = !hole_on
        hm.HeightmapCutHole(&terrain, HOLE_LOW, HOLE_HIGH, hole_on)
        bake()
    }
    if kit.Button(ctx, {x + 110, 210, 100, 28}, "Pillar") { pillar_on = !pillar_on; bake() }
    if kit.Button(ctx, {x + 220, 210, 100, 28}, "Carve") { carve_on = !carve_on; bake() }
}

drawReadout :: proc(ctx: ^kit.Context) {
    x: f32 = 690
    if bake_error != .NONE {
        kit.DrawText(ctx, fmt.tprintf("bake failed: %v", bake_error), {x, 260}, 16, kit.RED)
    } else {
        kit.DrawText(ctx, fmt.tprintf("%s   %d polygons", nav.BAKE_STEP_MESSAGES[bake_step], mesh.polygon_count), {x, 260}, 16, kit.BLACK)
    }
    kit.DrawText(ctx, fmt.tprintf("hole %v   pillar %v   carve %v", hole_on, pillar_on, carve_on), {x, 284}, 16, kit.BLACK)
    status: string = fmt.tprintf("%v", route_result.status)
    kit.DrawText(ctx, fmt.tprintf("path %s   %.1f m   %d points", status, route_result.length, route_result.count), {x, 308}, 16, kit.BLACK)
    kit.DrawText(ctx, "click: start, goal, start ...", {x, 340}, 16, kit.GRAY)
    kit.DrawText(ctx, "red edges have no neighbour", {x, 362}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return bake_error == .NONE || bake_error == .NO_GEOMETRY }, "the bake does not fail"),
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // nothing of the mesh over the pit
        if !hole_on { return true }
        for i in 0 ..< mesh.vertex_count {
            v: [3]f32 = mesh.vertices[i]
            if v.x > HOLE_LOW.x + 0.3 && v.x < HOLE_HIGH.x - 0.3 && v.z > HOLE_LOW.y + 0.3 && v.z < HOLE_HIGH.y - 0.3 { return false }
        }
        return true
    }, "no mesh over the hole"),
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // the mesh lies on the terrain
        for i in 0 ..< mesh.vertex_count {
            v: [3]f32 = mesh.vertices[i]
            // a vertex sits on a voxel cell (0.25 m): on the steep ridge the terrain changes metres within it, so the height is judged against the terrain
            // one cell round the vertex
            low, high: f32 = 1e9, -1e9
            any_inside: bool
            for d in ([5][2]f32{{0, 0}, {0.25, 0}, {-0.25, 0}, {0, 0.25}, {0, -0.25}}) {
                h, inside := hm.HeightmapHeight(&terrain, v.x + d.x, v.z + d.y)
                if inside {
                    any_inside = true
                    low, high = min(low, h), max(high, h)
                }
            }
            if any_inside && (v.y < low - 0.7 || v.y > high + 0.7) { return false }
        }
        return true
    }, "the mesh follows the terrain"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesh.polygon_count > 50 }, "the terrain bakes into polygons"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return route_result.status == .FOUND && route_result.length > 40 }, "a path crosses the map round the ridge"),
    // a click moves the start, the next the goal
    kit.Click({100, 600}),
    kit.Click({600, 100}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return route_result.status == .FOUND && start.x < 6 && goal.x > 25 }, "the clicks moved the start and the goal"),
    // a pit in the heightmap leaves no mesh over it
    kit.Click({740, 224}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hole_on && route_result.status != .NO_START }, "the hole is cut and the route is asked again"),
    kit.Click({850, 224}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return pillar_on && mesh.polygon_count > 0 }, "the pillar is an obstruction"),
    kit.Click({960, 224}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return carve_on && mesh.polygon_count > 0 }, "carving bakes again"),
    kit.Capture("bake"),
}
