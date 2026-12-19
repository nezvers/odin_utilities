#+private file
package demo_common

// The editor tools over a flat floor: up to four outlines of obstacles are edited with the mouse (a press on a point of another outline selects it) (click on empty space adds a point, drag a point to move it, right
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
INSET :: kit.Rect{690, 330, 560, 350} // the 3D view: how high things are
HEIGHT_BLOCKS :: f32(0.05)
mode_names: [4]string = {"Mode: edit outline", "Mode: set goal", "Mode: move joint end", "Mode: obstacle height"}

storage: nav.NavMeshStorage
mesh: nav.NavMesh
paths: nav.PathStorage
floor: [2]geo.Triangle
triangles: []geo.Triangle
scratch: []byte
MAX_OUTLINES :: 4
POINTS :: 32
outline_points: [MAX_OUTLINES][POINTS][2]f32
outlines: [MAX_OUTLINES]nav_kit.OutlineEditor // the first `outline_count` are in use
outline_count: int
current: int // the outline the editor and the height gizmo work on
hulls: [MAX_OUTLINES][POINTS * 2 + 2][2]f32
hull_counts: [MAX_OUTLINES]int
goal: [2]f32
orbit: nav_kit.OrbitView
orbit_drag: bool
last_mouse: kit.Vec2
mode: int // 0 edit the outline, 1 set the goal, 2 move a joint end, 3 drag the height of the obstacle
heights: [MAX_OUTLINES]nav_kit.HeightGizmo // the top of the obstacle above the floor; below HEIGHT_BLOCKS there is no obstacle at all (it lies under the floor)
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
    for i in 0 ..< MAX_OUTLINES {
        outlines[i] = nav_kit.OutlineEditorMake(outline_points[i][:])
    }
    start_points: [5][2]f32 = {{12, 10}, {20, 10}, {21, 18}, {16, 22}, {11, 18}}
    copy(outlines[0].points, start_points[:])
    outlines[0].count = 5
    outline_count, current = 1, 0
    goal, mode, carve = {29, 29}, 0, false
    orbit = nav_kit.OrbitViewMake(INSET, {SIZE / 2, 0, SIZE / 2}, 40)
    orbit_drag = false
    for i in 0 ..< MAX_OUTLINES {
        heights[i] = nav_kit.HeightGizmoMake(3, 0, 4)
    }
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
    shapes: [MAX_OUTLINES][POINTS * 2 + 2][3]f32
    obstructions: [MAX_OUTLINES]nav.Obstruction
    count: int = 0
    for k in 0 ..< outline_count {
        hull_counts[k] = nav_kit.OutlineHull(outlines[k].points[:outlines[k].count], hulls[k][:])
        if hull_counts[k] >= 3 && heights[k].value >= HEIGHT_BLOCKS {
            for i in 0 ..< hull_counts[k] {
                shapes[k][i] = {hulls[k][i].x, 0, hulls[k][i].y}
            }
            obstructions[count] = nav.Obstruction{outline = shapes[k][:hull_counts[k]], elevation = -1, height = heights[k].value + 1, carve = carve}
            count += 1
        }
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

// A new outline: a small square in the first free spot of a row along the bottom left, selected
addOutline :: proc() {
    at: [2]f32 = {3 + f32(outline_count - 1) * 6, 24}
    editor: ^nav_kit.OutlineEditor = &outlines[outline_count]
    square: [4][2]f32 = {{at.x, at.y}, {at.x + 4, at.y}, {at.x + 4, at.y + 4}, {at.x, at.y + 4}}
    copy(editor.points, square[:])
    editor.count, editor.grabbed, editor.selected = 4, -1, -1
    heights[outline_count] = nav_kit.HeightGizmoMake(3, 0, 4)
    current = outline_count
    outline_count += 1
    dirty = true
}

// Take the current outline away; the last one takes its place
removeOutline :: proc() {
    last: int = outline_count - 1
    if current != last {
        outlines[current].count = outlines[last].count
        copy(outlines[current].points, outlines[last].points[:outlines[last].count])
        heights[current] = heights[last]
    }
    outline_count -= 1
    current = min(current, outline_count - 1)
    dirty = true
}

// The foot of the height gizmo: the middle of the outline points
outlineAnchor :: proc() -> kit.Vec2 {
    sum: [2]f32
    editor: nav_kit.OutlineEditor = outlines[current]
    for i in 0 ..< editor.count {
        sum += editor.points[i]
    }
    return nav_kit.ViewScreen(VIEW, sum / f32(max(editor.count, 1)))
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    // a drag in the 3D view turns the camera
    if kit.MousePressed(&ctx.input) && kit.PointInRect(mouse, INSET) && !ctx.ui_hover {
        orbit_drag = true
    } else if orbit_drag && !kit.MouseDown(&ctx.input) {
        orbit_drag = false
    } else if orbit_drag {
        nav_kit.OrbitViewRotate(&orbit, mouse - last_mouse)
    }
    last_mouse = mouse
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
        if nav_kit.HeightGizmoUpdate(ctx, &heights[current], outlineAnchor()) {
            dirty = true
        }
    } else {
        // a press on a point of another outline selects that outline, and the same press grabs the point
        if kit.MousePressed(&ctx.input) && outlines[current].grabbed < 0 && kit.PointInRect(mouse, MAP) && !ctx.ui_hover {
            if picked := nav_kit.OutlinesPick(outlines[:outline_count], VIEW, mouse); picked >= 0 {
                current = picked
            }
        }
        if nav_kit.OutlineEditorUpdate(ctx, &outlines[current], VIEW) {
            dirty = true
        }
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
    for i in 0 ..< outline_count {
        nav_kit.OutlineEditorDraw(ctx, &outlines[i], VIEW, kit.RED if mode == 0 && i == current else kit.GRAY)
    }
    if mode == 3 {
        nav_kit.HeightGizmoDraw(ctx, heights[current], outlineAnchor(), {200, 120, 20, 255})
    }
    kit.DrawCircle(ctx, nav_kit.ViewScreen(VIEW, START), 6, kit.GREEN)
    kit.DrawCircleOutline(ctx, nav_kit.ViewScreen(VIEW, goal), 8, 2, kit.RED)
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    drawInset(ctx)
    x: f32 = 690
    if kit.Button(ctx, {x, 60, 240, 28}, mode_names[mode]) {
        mode = (mode + 1) % 4
    }
    if kit.Button(ctx, {x, 100, 240, 28}, "Carve on" if carve else "Carve off") {
        carve = !carve
        dirty = true
    }
    if kit.Button(ctx, {x, 140, 116, 28}, "Add outline") && outline_count < MAX_OUTLINES {
        addOutline()
    }
    if kit.Button(ctx, {x + 124, 140, 116, 28}, "Remove outline") && outline_count > 1 {
        removeOutline()
    }
    kit.DrawText(ctx, fmt.tprintf("outline %d of %d: %d points, %d polygons, path %v  %.1f m", current + 1, outline_count, outlines[current].count, mesh.polygon_count, route_result.status, route_result.length), {x, 190}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("obstacle top %.1f m above the floor", heights[current].value) if heights[current].value >= HEIGHT_BLOCKS else "obstacle under the floor: none", {x, 290}, 16, kit.DARK_GRAY)
    if bake_error == .NONE {
        kit.DrawText(ctx, nav.BAKE_STEP_MESSAGES[bake_step], {x, 260}, 16, kit.DARK_GRAY)
    } else {
        kit.DrawText(ctx, nav.BakeErrorMessage(bake_error), {x, 260}, 16, kit.RED)
    }
    kit.DrawText(ctx, "click: add a point   drag: move it   right click: delete it", {x, 230}, 16, kit.GRAY)
}

// The same scene from an orbit camera: the floor, the obstacles as prisms as high as their top, the joints and the path
drawInset :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, INSET, {238, 240, 236, 255})
    kit.ClipBegin(ctx, INSET)
    nav_kit.DrawNavMesh3D(ctx, &mesh, orbit)
    for k in 0 ..< outline_count {
        if hull_counts[k] >= 3 && heights[k].value >= HEIGHT_BLOCKS {
            nav_kit.DrawPrism3D(ctx, orbit, hulls[k][:hull_counts[k]], 0, heights[k].value, kit.RED if k == current else kit.GRAY)
        }
    }
    nav_kit.DrawJoints3D(ctx, &mesh, orbit)
    nav_kit.DrawPath3D(ctx, route[:route_result.count], orbit)
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, INSET, 1, kit.DARK_GRAY)
    kit.DrawText(ctx, "3D view: drag to turn", {INSET.x + 8, INSET.y + 6}, 14, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

// A path corner inside the convex hull of an outline would be a path through the obstacle
insideHull :: proc(k: int, p: [2]f32) -> bool {
    hull: [POINTS * 2 + 2][2]f32 = hulls[k]
    hull_count: int = hull_counts[k]
    if hull_count < 3 || heights[k].value < HEIGHT_BLOCKS {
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
        // the buttons change the outlines while drawing: the bake that follows is the next update
        if dirty { return true }
        for i in 0 ..< route_result.count {
            for k in 0 ..< outline_count {
                if insideHull(k, {route[i].x, route[i].z}) { return false }
            }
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return outlines[0].points[0] == [2]f32{12, 8} || (outlines[0].points[0].y < 8.5 && outlines[0].points[0].y > 7.5) }, "the dragged point moved"),
    // a click on empty space adds a point, a right click on it deletes it again
    kit.Click({200, 320}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return outlines[0].count == 6 }, "a click adds a point"),
    kit.Click({200, 320}, .RIGHT),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return outlines[0].count == 5 }, "a right click deletes it"),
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return heights[0].value < HEIGHT_BLOCKS && route_result.status == .FOUND && route_result.length < 30 }, "an obstacle under the floor is gone and the path is straight"),
    kit.Drag({340, 344}, {340, 290}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return heights[0].value > 1.5 && heights[0].value < 2.5 && route_result.status == .FOUND }, "dragged up it is an obstacle again"),
    // several outlines: a second one appears beside the first, the path still finds its way
    kit.Click({800, 74}),
    kit.Click({748, 154}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return outline_count == 2 && current == 1 && mode == 0 && route_result.status == .FOUND }, "a second outline is added and selected"),
    // a press on a point of the first outline selects it again
    kit.Click({260, 200}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return current == 0 }, "a press on a point of the first outline selects it"),
    // a drag in the 3D view turns the camera
    kit.Drag({900, 500}, {980, 520}, 8),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return orbit.yaw < 0.5 && orbit.pitch > 0.7 }, "a drag in the 3D view turns the camera"),
    kit.Capture("editor"),
}
