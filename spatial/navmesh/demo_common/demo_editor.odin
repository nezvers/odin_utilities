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
HEIGHT_BLOCKS :: f32(0.05)
mode_names: [4]string = {"Mode: edit outline", "Mode: set goal", "Mode: move joint end", "Mode: obstacle height"}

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
mode: int // 0 edit the outline, 1 set the goal, 2 move a joint end, 3 drag the height of the obstacle
height: nav_kit.HeightGizmo // the top of the obstacle above the floor; below HEIGHT_BLOCKS there is no obstacle at all (it lies under the floor)
joint_ends: [2][2]f32
grabbed_end: int = -1
carve: bool
dirty: bool
route: [128][3]f32
route_result: nav.PathResult
bake_error: nav.BakeError
bake_step: nav.BakeStep

init :: proc(ctx: ^kit.Context) {
    storage = nav.NavMeshStorageMake(20000, 100000, 20000, 0, 8)
    nav.NavMeshInit(&mesh, storage)
    paths = nav.PathStorageMake(20000)
    triangles = make([]geo.Triangle, 16)
    scratch = make([]byte, 16 * 1024 * 1024)
    floor = {{{0, 0, 0}, {0, 0, SIZE}, {SIZE, 0, 0}}, {{SIZE, 0, SIZE}, {SIZE, 0, 0}, {0, 0, SIZE}}}
    outline = nav_kit.OutlineEditorMake(outline_points[:])
    start_points: [5][2]f32 = {{12, 10}, {20, 10}, {21, 18}, {16, 22}, {11, 18}}
    copy(outline.points, start_points[:])
    outline.count = 5
    goal, mode, carve = {29, 29}, 0, false
    height = nav_kit.HeightGizmoMake(3, 0, 4)
    joint_ends = {{8, 17}, {24, 17}}
    grabbed_end = -1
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
    if hull_count >= 3 && height.value >= HEIGHT_BLOCKS {
        for i in 0 ..< hull_count {
            shape[i] = {hull[i].x, 0, hull[i].y}
        }
        obstructions[0] = nav.Obstruction{outline = shape[:hull_count], elevation = -1, height = height.value + 1, carve = carve}
        count = 1
    }
    list: nav.TriangleList = {triangles = floor[:]}
    source: nav.Source = nav.SourceFromList(&list)
    bake_error = nav.NavMeshBakeSource(&mesh, config, source, source.bounds, triangles, obstructions[:count], scratch, &bake_step)
    findRoute()
}

findRoute :: proc() {
    route_result = {}
    if mesh.polygon_count > 0 {
        defs: [1]nav.JointDef = {{start = {joint_ends[0].x, 0, joint_ends[0].y}, end = {joint_ends[1].x, 0, joint_ends[1].y}, bidirectional = true, travel_cost = 0, enter_cost = 2, layers = 1}}
        nav.NavMeshLinkJoints(&mesh, defs[:], 2)
        route_result = nav.NavMeshPath(&mesh, &paths, {START.x, 0, START.y}, {goal.x, 0, goal.y}, route[:])
    }
}

// The foot of the height gizmo: the middle of the outline points
outlineAnchor :: proc() -> kit.Vec2 {
    sum: [2]f32
    for i in 0 ..< outline.count {
        sum += outline.points[i]
    }
    return nav_kit.ViewScreen(VIEW, sum / f32(max(outline.count, 1)))
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    if mode == 1 {
        if kit.MousePressed(&ctx.input) && kit.PointInRect(mouse, MAP) && !ctx.ui_hover {
            goal = nav_kit.ViewWorld(VIEW, mouse)
            findRoute()
        }
    } else if mode == 2 {
        if kit.MousePressed(&ctx.input) && kit.PointInRect(mouse, MAP) && !ctx.ui_hover {
            grabbed_end = -1
            for end, i in joint_ends {
                d: kit.Vec2 = nav_kit.ViewScreen(VIEW, end) - mouse
                if d.x * d.x + d.y * d.y <= 12 * 12 {
                    grabbed_end = i
                }
            }
        }
        if grabbed_end >= 0 {
            if kit.MouseDown(&ctx.input) {
                joint_ends[grabbed_end] = nav_kit.ViewWorld(VIEW, mouse)
                findRoute()
            } else {
                grabbed_end = -1
            }
        }
    } else if mode == 3 {
        if nav_kit.HeightGizmoUpdate(ctx, &height, outlineAnchor()) {
            dirty = true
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
    nav_kit.DrawJoints(ctx, &mesh, VIEW)
    for end in joint_ends {
        kit.DrawCircleOutline(ctx, nav_kit.ViewScreen(VIEW, end), 9, 2, {120, 60, 200, 255})
    }
    nav_kit.OutlineEditorDraw(ctx, &outline, VIEW, kit.RED if mode == 0 else kit.GRAY)
    if mode == 3 {
        nav_kit.HeightGizmoDraw(ctx, height, outlineAnchor(), {200, 120, 20, 255})
    }
    kit.DrawCircle(ctx, nav_kit.ViewScreen(VIEW, START), 6, kit.GREEN)
    kit.DrawCircleOutline(ctx, nav_kit.ViewScreen(VIEW, goal), 8, 2, kit.RED)
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    x: f32 = 690
    if kit.Button(ctx, {x, 60, 240, 28}, mode_names[mode]) {
        mode = (mode + 1) % 4
    }
    if kit.Button(ctx, {x, 100, 240, 28}, "Carve on" if carve else "Carve off") {
        carve = !carve
        dirty = true
    }
    kit.DrawText(ctx, fmt.tprintf("%d points, %d polygons, path %v  %.1f m", outline.count, mesh.polygon_count, route_result.status, route_result.length), {x, 150}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("obstacle top %.1f m above the floor", height.value) if height.value >= HEIGHT_BLOCKS else "obstacle under the floor: none", {x, 240}, 16, kit.DARK_GRAY)
    if bake_error == .NONE {
        kit.DrawText(ctx, nav.BAKE_STEP_MESSAGES[bake_step], {x, 210}, 16, kit.DARK_GRAY)
    } else {
        kit.DrawText(ctx, nav.BakeErrorMessage(bake_error), {x, 210}, 16, kit.RED)
    }
    kit.DrawText(ctx, "click: add a point   drag: move it   right click: delete it", {x, 180}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

// A path corner inside the convex hull of the outline would be a path through the obstacle
insideHull :: proc(p: [2]f32) -> bool {
    if hull_count < 3 || height.value < HEIGHT_BLOCKS {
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
    kit.Always(proc(ctx: ^kit.Context) -> bool { return bake_error == .NONE || bake_error == .NO_GEOMETRY }, "the bake does not fail"),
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mode == 1 && goal.x > 27 && goal.y < 9 && route_result.status == .FOUND }, "the goal mode moves the goal"),
    // the joint across the obstacle: from a goal on the other side the path takes it
    kit.Click({580, 380}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        for i in 0 ..< route_result.count {
            if route[i].x > 7.9 && route[i].x < 8.1 && route[i].z > 16.9 && route[i].z < 17.1 { return true }
        }
        return false
    }, "the path walks over the joint across the obstacle"),
    kit.Click({800, 74}),
    kit.Drag({180, 380}, {180, 460}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return joint_ends[0].y > 19.5 }, "the joint end was dragged"),
    // the height gizmo: drag the top of the obstacle under the floor and it is gone, then up to about 2 m and it is back
    kit.Click({800, 74}),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mode == 3 }, "the fourth mode is the obstacle height"),
    kit.Drag({340, 272}, {340, 420}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return height.value < HEIGHT_BLOCKS && route_result.status == .FOUND && route_result.length < 30 }, "an obstacle under the floor is gone and the path is straight"),
    kit.Drag({340, 344}, {340, 290}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return height.value > 1.5 && height.value < 2.5 && route_result.status == .FOUND }, "dragged up it is an obstacle again"),
    kit.Capture("editor"),
}
