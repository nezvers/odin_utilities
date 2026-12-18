#+private file
package demo_common

// The editor tools over a flat floor: the outline of an obstacle is edited with the mouse (click on empty space adds a point, drag a point to move it, right
// click on a point deletes it; `navmesh/kit` `OutlineEditor`) and the mesh is baked again at every change, with the convex hull of the outline as a baker
// obstruction (Godot's NavigationObstacle / region outline editing). "Goal" mode moves the goal of the path from the fixed start; Carve cuts the obstacle
// after the agent radius instead of growing it.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import nav ".."
import nav_kit "../kit"
import geo "../../geometry3d"

@(private="package")
demo_editor: kit.Demo = {
    name = "editor",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

SIZE :: f32(32)
MAP :: kit.Rect{20, 40, 640, 640}
VIEW :: nav_kit.View{rect = MAP, world_min = {0, 0}, scale = 20}
START :: [2]f32{3, 3}

storage: nav.NavMeshStorage
mesh: nav.NavMesh
paths: nav.PathStorage
floor: [2]geo.Triangle
triangles: []geo.Triangle
scratch: []byte
outline_points: [32][2]f32
outline: nav_kit.OutlineEditor
hull: [32 * 2 + 2][2]f32
hull_count: int
goal: [2]f32
goal_mode: bool
carve: bool
dirty: bool
route: [128][3]f32
route_result: nav.PathResult

init :: proc(ctx: ^kit.Context) {
    storage = nav.NavMeshStorageMake(20000, 100000, 20000)
    nav.NavMeshInit(&mesh, storage)
    paths = nav.PathStorageMake(20000)
    triangles = make([]geo.Triangle, 16)
    scratch = make([]byte, 16 * 1024 * 1024)
    floor = {{{0, 0, 0}, {0, 0, SIZE}, {SIZE, 0, 0}}, {{SIZE, 0, SIZE}, {SIZE, 0, 0}, {0, 0, SIZE}}}
    outline = nav_kit.OutlineEditorMake(outline_points[:])
    start_points: [5][2]f32 = {{12, 10}, {20, 10}, {21, 18}, {16, 22}, {11, 18}}
    copy(outline.points, start_points[:])
    outline.count = 5
    goal, goal_mode, carve = {29, 29}, false, false
    dirty = true
}

finit :: proc(ctx: ^kit.Context) {
    nav.NavMeshStorageFree(storage)
    nav.PathStorageFree(paths)
    delete(triangles)
    delete(scratch)
}

bake :: proc() {
    dirty = false
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.agent_height = 1.2
    config.region_min_size = 1
    config.region_merge_size = 4
    hull_count = nav_kit.OutlineHull(outline.points[:outline.count], hull[:])
    shape: [32][3]f32
    obstructions: [1]nav.Obstruction
    count: int = 0
    if hull_count >= 3 {
        for i in 0 ..< hull_count {
            shape[i] = {hull[i].x, 0, hull[i].y}
        }
        obstructions[0] = nav.Obstruction{outline = shape[:hull_count], elevation = -1, height = 4, carve = carve}
        count = 1
    }
    list: nav.TriangleList = {triangles = floor[:]}
    source: nav.Source = nav.SourceFromList(&list)
    nav.NavMeshBakeSource(&mesh, config, source, source.bounds, triangles, obstructions[:count], scratch)
    findRoute()
}

findRoute :: proc() {
    route_result = {}
    if mesh.polygon_count > 0 {
        route_result = nav.NavMeshPath(&mesh, &paths, {START.x, 0, START.y}, {goal.x, 0, goal.y}, route[:])
    }
}

update :: proc(ctx: ^kit.Context) {
    if goal_mode {
        if kit.MousePressed(&ctx.input) && kit.PointInRect(ctx.input.mouse_position, MAP) && !ctx.ui_hover {
            goal = nav_kit.ViewWorld(VIEW, ctx.input.mouse_position)
            findRoute()
        }
    } else if nav_kit.OutlineEditorUpdate(ctx, &outline, VIEW) {
        dirty = true
    }
    // while a point is dragged the bake runs at every change: a flat 32 m floor takes a few milliseconds
    if dirty {
        bake()
    }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    kit.DrawRect(ctx, MAP, {225, 228, 222, 255})
    kit.ClipBegin(ctx, MAP)
    nav_kit.DrawNavMesh(ctx, &mesh, VIEW)
    nav_kit.DrawPath(ctx, route[:route_result.count], VIEW)
    nav_kit.OutlineEditorDraw(ctx, &outline, VIEW, kit.RED if !goal_mode else kit.GRAY)
    kit.DrawCircle(ctx, nav_kit.ViewScreen(VIEW, START), 6, kit.GREEN)
    kit.DrawCircleOutline(ctx, nav_kit.ViewScreen(VIEW, goal), 8, 2, kit.RED)
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    x: f32 = 690
    if kit.Button(ctx, {x, 60, 240, 28}, "Mode: set goal" if goal_mode else "Mode: edit outline") {
        goal_mode = !goal_mode
    }
    if kit.Button(ctx, {x, 100, 240, 28}, "Carve on" if carve else "Carve off") {
        carve = !carve
        dirty = true
    }
    kit.DrawText(ctx, fmt.tprintf("%d points, %d polygons, path %v  %.1f m", outline.count, mesh.polygon_count, route_result.status, route_result.length), {x, 150}, 16, kit.BLACK)
    kit.DrawText(ctx, "click: add a point   drag: move it   right click: delete it", {x, 180}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

// A path corner inside the convex hull of the outline would be a path through the obstacle
insideHull :: proc(p: [2]f32) -> bool {
    if hull_count < 3 {
        return false
    }
    for i in 0 ..< hull_count {
        a: [2]f32 = hull[i]
        b: [2]f32 = hull[(i + 1) % hull_count]
        // a carved obstacle is cut after the agent radius, so a path may run along its edge: only a corner more than a cell or so inside counts
        if ((b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)) / math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)) < 0.3 {
            return false
        }
    }
    return true
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        for i in 0 ..< route_result.count {
            if insideHull({route[i].x, route[i].z}) { return false }
        }
        return true
    }, "the path never goes through the obstacle"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesh.polygon_count > 10 && route_result.status == .FOUND && route_result.length > 37.5 }, "the floor is baked and the path goes round the obstacle"),
    // drag the top left point up
    kit.Drag({260, 240}, {260, 200}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return outline.points[0] == [2]f32{12, 8} || (outline.points[0].y < 8.5 && outline.points[0].y > 7.5) }, "the dragged point moved"),
    // a click on empty space adds a point, a right click on it deletes it again
    kit.Click({200, 320}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return outline.count == 6 }, "a click adds a point"),
    kit.Click({200, 320}, .RIGHT),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return outline.count == 5 }, "a right click deletes it"),
    kit.Click({800, 74}),
    kit.Click({580, 160}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return goal_mode && goal.x > 27 && goal.y < 9 && route_result.status == .FOUND }, "the goal mode moves the goal"),
    kit.Capture("editor"),
}
