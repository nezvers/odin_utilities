#+private file
package demo_common

// Two dimensional navigation (`NavMesh2DBake`): a flat floor seen from above, rectangles are the obstacles. Left click puts a rectangle down (the floor is baked
// again, a few milliseconds), the mouse wheel is not needed: right click on a rectangle takes it away, right click on empty floor sends the crowd there. The
// crowd follows `NavMeshPath2D`-style paths (`Agent`), steers with `AvoidanceStep`, and the border of the mesh (the eroded outline of every rectangle too) is
// its wall.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import nav ".."
import nav_kit "../kit"

@(private="package")
demo_flat: kit.Demo = {
    name = "flat",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

W :: f32(40)
H :: f32(30)
MAP :: kit.Rect{20, 40, 640, 480}
VIEW :: nav_kit.View{rect = MAP, world_min = {0, 0}, scale = 16}
COUNT :: 12
RADIUS :: f32(0.4)
STEP :: f32(1) / 60
MAX_RECTS :: 16
BLOCK :: [2]f32{3, 2}

storage: nav.NavMeshStorage
mesh: nav.NavMesh
paths: nav.PathStorage
scratch: []byte
obstacles: nav.Obstacles2D
rect_low, rect_high: [MAX_RECTS][2]f32
rect_count: int
followers: [COUNT]nav.Agent
buffers: [COUNT][64][3]f32
crowd: [COUNT]nav.AvoidAgent
avoid_storage: nav.AvoidStorage
wall_buffer: []nav.AvoidWall
frame: u32
has_target: bool
target: [2]f32
deepest_overlap: f32
avoided_frames: u32 = 0

init :: proc(ctx: ^kit.Context) {
    storage = nav.NavMeshStorageMake(20000, 100000, 20000)
    nav.NavMeshInit(&mesh, storage)
    paths = nav.PathStorageMake(20000)
    scratch = make([]byte, 16 * 1024 * 1024)
    obstacles = nav.Obstacles2DMake(MAX_RECTS)
    avoid_storage = nav.AvoidStorageMake(10, 8)
    wall_buffer = make([]nav.AvoidWall, 4000)
    rect_count, frame, has_target, deepest_overlap, avoided_frames = 0, 0, false, 0, 0
    for i in 0 ..< COUNT {
        followers[i] = nav.AgentMake(buffers[i][:])
        followers[i].path_desired_distance = 0.8
        followers[i].target_desired_distance = 1.5
        crowd[i] = nav.AvoidAgent{
            position = {2 + f32(i % 3) * 1.1, 4 + f32(i / 3) * 1.1}, radius = RADIUS, max_speed = 3,
            neighbor_distance = 8, max_neighbors = 10, time_horizon = 1.5, layers = 1, mask = 1,
        }
    }
    // a first wall so the picture is not empty
    addRect({17, 0}, {19, 20})
    bake()
}

finit :: proc(ctx: ^kit.Context) {
    nav.NavMeshStorageFree(storage)
    nav.PathStorageFree(paths)
    nav.Obstacles2DFree(obstacles)
    nav.AvoidStorageFree(avoid_storage)
    delete(scratch)
    delete(wall_buffer)
}

addRect :: proc(low, high: [2]f32) {
    rect_low[rect_count], rect_high[rect_count] = low, high
    rect_count += 1
}

bake :: proc() {
    nav.Obstacles2DClear(&obstacles)
    for i in 0 ..< rect_count {
        nav.Obstacles2DAddRect(&obstacles, rect_low[i], rect_high[i])
    }
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.2
    config.cell_height = 0.1
    config.agent_radius = RADIUS
    config.region_min_size = 1
    nav.NavMesh2DBake(&mesh, config, {0, 0}, {W, H}, &obstacles, scratch)
    count, _ := nav.AvoidanceWallsFromMesh(&mesh, wall_buffer)
    avoid_storage.walls = wall_buffer[:count]
    // an agent that now stands inside an obstacle is put on the nearest floor (several may land on one spot: the overlap rule waits for them to part)
    avoided_frames = 0
    for i in 0 ..< COUNT {
        point, found := nav.NavMeshClosestPoint2D(&mesh, crowd[i].position)
        if found {
            crowd[i].position = point
        }
    }
    if has_target {
        sendAll(target)
    }
}

sendAll :: proc(place: [2]f32) {
    target, has_target = place, true
    for i in 0 ..< COUNT {
        angle: f32 = f32(i) * 2.4
        at: [2]f32 = place + {math.cos(angle), math.sin(angle)} * 1.3 * math.sqrt(f32(i))
        nav.AgentSetTarget(&followers[i], {at.x, 0, at.y})
    }
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    if kit.PointInRect(mouse, MAP) && !ctx.ui_hover {
        world: [2]f32 = nav_kit.ViewWorld(VIEW, mouse)
        if kit.MousePressed(&ctx.input) && rect_count < MAX_RECTS {
            addRect(world - BLOCK * 0.5, world + BLOCK * 0.5)
            bake()
        } else if kit.MousePressed(&ctx.input, .RIGHT) {
            hit: int = -1
            for i in 0 ..< rect_count {
                if world.x >= rect_low[i].x && world.x <= rect_high[i].x && world.y >= rect_low[i].y && world.y <= rect_high[i].y {
                    hit = i
                }
            }
            if hit >= 0 {
                rect_low[hit], rect_high[hit] = rect_low[rect_count - 1], rect_high[rect_count - 1]
                rect_count -= 1
                bake()
            } else {
                sendAll(world)
            }
        }
    }
    frame += 1
    avoided_frames += 1
    for i in 0 ..< COUNT {
        crowd[i].max_speed = 0 if followers[i].finished else 3
        position: [3]f32 = {crowd[i].position.x, 0, crowd[i].position.y}
        next: [3]f32 = nav.AgentNextPosition(&followers[i], &mesh, &paths, position)
        crowd[i].preferred = nav.AgentVelocity(position, next, 3)
        if followers[i].finished {
            crowd[i].preferred = {}
        }
    }
    nav.AvoidanceNudge(crowd[:], frame)
    nav.AvoidanceStep(crowd[:], avoid_storage, STEP)
    for i in 0 ..< COUNT {
        crowd[i].velocity = crowd[i].safe_velocity
        before: [2]f32 = crowd[i].position
        step: [2]f32 = crowd[i].velocity * STEP
        crowd[i].position = before
        for try in ([3][2]f32{step, {step.x, 0}, {0, step.y}}) {
            at: [2]f32 = before + try
            point, found := nav.NavMeshClosestPoint2D(&mesh, at)
            off: [2]f32 = point - at
            if found && off.x * off.x + off.y * off.y <= 0.0625 {
                crowd[i].position = at
                break
            }
        }
    }
    deepest_overlap = 0
    for i in 0 ..< COUNT {
        for j in i + 1 ..< COUNT {
            d: [2]f32 = crowd[j].position - crowd[i].position
            deepest_overlap = max(deepest_overlap, crowd[i].radius + crowd[j].radius - math.sqrt(d.x * d.x + d.y * d.y))
        }
    }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

arrivedCount :: proc() -> int {
    n: int
    for i in 0 ..< COUNT {
        if followers[i].finished { n += 1 }
    }
    return n
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    kit.DrawRect(ctx, MAP, {225, 228, 222, 255})
    kit.ClipBegin(ctx, MAP)
    nav_kit.DrawNavMesh(ctx, &mesh, VIEW)
    for i in 0 ..< rect_count {
        a: kit.Vec2 = nav_kit.ViewScreen(VIEW, rect_low[i])
        kit.DrawRect(ctx, {a.x, a.y, (rect_high[i].x - rect_low[i].x) * VIEW.scale, (rect_high[i].y - rect_low[i].y) * VIEW.scale}, {90, 70, 60, 255})
    }
    if has_target {
        kit.DrawCircleOutline(ctx, nav_kit.ViewScreen(VIEW, target), 8, 2, kit.RED)
        f: ^nav.Agent = &followers[0]
        nav_kit.DrawPath(ctx, f.path[:f.path_count], VIEW)
    }
    for i in 0 ..< COUNT {
        at: kit.Vec2 = nav_kit.ViewScreen(VIEW, crowd[i].position)
        kit.DrawCircle(ctx, at, crowd[i].radius * VIEW.scale, kit.BLACK)
        kit.DrawCircle(ctx, at, crowd[i].radius * VIEW.scale - 1.5, kit.GREEN if followers[i].finished else kit.BLUE)
    }
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    x: f32 = 690
    kit.DrawText(ctx, fmt.tprintf("%d obstacles, %d polygons", rect_count, mesh.polygon_count), {x, 60}, 16, kit.BLACK)
    kit.DrawText(ctx, fmt.tprintf("%d of %d arrived   deepest overlap %.2f m", arrivedCount(), COUNT, deepest_overlap), {x, 90}, 16, kit.BLACK)
    kit.DrawText(ctx, "click: put an obstacle down   right click on one: take it away", {x, 130}, 16, kit.GRAY)
    kit.DrawText(ctx, "right click on the floor: send the crowd there", {x, 154}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        for i in 0 ..< COUNT {
            point, found := nav.NavMeshClosestPoint2D(&mesh, crowd[i].position)
            d: [2]f32 = point - crowd[i].position
            if !found || d.x * d.x + d.y * d.y > 0.25 { return false }
        }
        return true
    }, "the agents stay on the floor"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return avoided_frames < 240 || deepest_overlap < 0.5 }, "the agents do not walk into each other"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesh.polygon_count > 5 && rect_count == 1 }, "the floor is baked round the first wall"),
    // an obstacle on the way, then the crowd goes to the far side
    kit.Click({420, 220}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rect_count == 2 }, "a click puts an obstacle down"),
    kit.Click({560, 400}, .RIGHT),
    kit.Wait(90),
    kit.Capture("flat"),
    // DEMO_SHORT: go on as soon as they are there, within the same 1500 frames (frames, not seconds: a slow display draws few of them a second); the check below still decides
    kit.Within(kit.Await(kit.When(proc(ctx: ^kit.Context) -> bool { return arrivedCount() >= 9 })), 1500) if kit.DEMO_SHORT else kit.Wait(1500),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return arrivedCount() >= 9 }, "most of the crowd gets round the walls"),
}
