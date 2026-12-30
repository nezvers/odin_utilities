#+private file
package demo_common

// A crowd on the baked terrain: every agent follows its own path (`Agent`, the settings of Godot's NavigationAgent) and steers with the velocity that RVO2
// avoidance gives (`AvoidanceStep`). Click to send all of them to a place; they arrive around it, not on it. Avoidance can be switched off to see them
// walk through each other.

import "core:fmt"
import "core:math"
import kit "../../../demo_kit"
import nav ".."
import sources "../sources"
import geo "../../geometry3d"
import hm "../../heightmap"

@(private="package")
demo_agents: kit.Demo = {
    name = "agents",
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
COUNT :: 30
RADIUS :: f32(0.5)
STEP :: f32(1) / 60

heights: [SAMPLES * SAMPLES]f32
terrain: hm.Heightmap
pixels: [SAMPLES * SAMPLES * 4]u8
texture: kit.Texture

storage: nav.NavMeshStorage
mesh: nav.NavMesh
paths: nav.PathStorage

followers: [COUNT]nav.Agent
buffers: [COUNT][64][3]f32
crowd: [COUNT]nav.AvoidAgent
heights_y: [COUNT]f32
avoid_storage: nav.AvoidStorage
wall_buffer: []nav.AvoidWall // the mesh border: agents slide along it
avoidance_on: bool
max_speed: f32
target: [2]f32
has_target: bool
deepest_overlap: f32
frame: u32
blocked: [COUNT]bool // the step of the frame was not taken (it would leave the mesh)
avoided_frames: u32 // how long avoidance has been on in a row: agents that were walking through each other need a while to part

hillHeight :: proc(x, z: f32) -> f32 {
    ridge: f32 = 3.2 * math.exp(-(x - 8) * (x - 8) / 1.2) * clamp((18 - z) / 4, 0, 1)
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
    for iz in 0 ..< SAMPLES {
        for ix in 0 ..< SAMPLES {
            n: [3]f32 = hm.HeightmapNormal(&terrain, f32(ix) * CELL, f32(iz) * CELL)
            light: f32 = clamp(0.55 + 0.6 * (-n.x * 0.5 - n.z * 0.5 + n.y * 0.7), 0.25, 1.2)
            i: int = (iz * SAMPLES + ix) * 4
            base: [3]f32 = {110, 160, 90}
            for c in 0 ..< 3 {
                pixels[i + c] = u8(clamp(base[c] * light, 0, 255))
            }
            pixels[i + 3] = 255
        }
    }
    texture = kit.TextureFromPixels(ctx, SAMPLES, SAMPLES, pixels[:])

    storage = nav.NavMeshStorageMake(40000, 200000, 40000)
    nav.NavMeshInit(&mesh, storage)
    paths = nav.PathStorageMake(40000)
    avoid_storage = nav.AvoidStorageMake(10, 8)
    wall_buffer = make([]nav.AvoidWall, 4000)
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = RADIUS
    config.agent_height = 1.2
    config.agent_max_climb = 0.4
    config.agent_max_slope = 40
    config.edge_max_error = 1.3
    config.region_min_size = 1
    config.region_merge_size = 4
    triangles: []geo.Triangle = make([]geo.Triangle, 20000)
    scratch: []byte = make([]byte, 40 * 1024 * 1024)
    source: nav.Source = sources.HeightmapSource(&terrain)
    nav.NavMeshBakeSource(&mesh, config, source, source.bounds, triangles, nil, scratch)
    delete(triangles)
    delete(scratch)
    wall_count, _ := nav.AvoidanceWallsFromMesh(&mesh, wall_buffer)
    avoid_storage.walls = wall_buffer[:wall_count]

    avoided_frames = 0
    avoidance_on, max_speed, has_target, deepest_overlap, frame = true, 3, false, 0, 0
    for i in 0 ..< COUNT {
        followers[i] = nav.AgentMake(buffers[i][:])
        followers[i].path_desired_distance = 0.8
        followers[i].target_desired_distance = 1.5
        crowd[i] = nav.AvoidAgent{
            position = {1.8 + f32(i % 5) * 0.9, 2 + f32(i / 5) * 1.2}, radius = RADIUS * 0.8, max_speed = max_speed,
            neighbor_distance = 8, max_neighbors = 10, time_horizon = 1.5, layers = 1, mask = 1,
        }
    }
}

finit :: proc(ctx: ^kit.Context) {
    if texture != {} {
        kit.TextureUnload(ctx, texture)
    }
    texture = {}
    nav.NavMeshStorageFree(storage)
    nav.PathStorageFree(paths)
    nav.AvoidStorageFree(avoid_storage)
    delete(wall_buffer)
}

worldOf :: proc(screen: kit.Vec2) -> [2]f32 {
    return {(screen.x - MAP.x) / SCALE, (screen.y - MAP.y) / SCALE}
}

screenOf :: proc(world: [2]f32) -> kit.Vec2 {
    return {MAP.x + world.x * SCALE, MAP.y + world.y * SCALE}
}

groundAt :: proc(p: [2]f32) -> f32 {
    h, _ := hm.HeightmapHeight(&terrain, p.x, p.y)
    return h
}

sendAll :: proc(place: [2]f32) {
    target, has_target = place, true
    for i in 0 ..< COUNT {
        // a ring of places round the click, so they do not all want the same spot
        angle: f32 = f32(i) * 2.4
        spread: f32 = 1.4 * math.sqrt(f32(i))
        at: [2]f32 = place + {math.cos(angle), math.sin(angle)} * spread
        nav.AgentSetTarget(&followers[i], {at.x, groundAt(at), at.y})
    }
}

update :: proc(ctx: ^kit.Context) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    if kit.MousePressed(&ctx.input) && kit.PointInRect(mouse, MAP) && !ctx.ui_hover {
        sendAll(worldOf(mouse))
    }
    frame += 1
    avoided_frames = avoided_frames + 1 if avoidance_on else 0
    for i in 0 ..< COUNT {
        // an agent that has arrived stands: the others walk round it (with a speed it would be shoved about by everyone passing)
        crowd[i].max_speed = 0 if followers[i].finished else max_speed
        position: [3]f32 = {crowd[i].position.x, groundAt(crowd[i].position), crowd[i].position.y}
        next: [3]f32 = nav.AgentNextPosition(&followers[i], &mesh, &paths, position)
        crowd[i].preferred = nav.AgentVelocity(position, next, max_speed)
        if followers[i].finished {
            crowd[i].preferred = {}
        }
    }
    nav.AvoidanceNudge(crowd[:], frame)
    nav.AvoidanceStep(crowd[:], avoid_storage, STEP)
    for i in 0 ..< COUNT {
        crowd[i].velocity = crowd[i].safe_velocity if avoidance_on else crowd[i].preferred
        before: [2]f32 = crowd[i].position
        step: [2]f32 = crowd[i].velocity * STEP
        // the mesh is the floor: a step that would leave it is cut to a slide along the edge, or not taken (moving the agent to the nearest point of the mesh
        // could carry it over to another island)
        crowd[i].position = before
        blocked[i] = step != {}
        for try in ([3][2]f32{step, {step.x, 0}, {0, step.y}}) {
            at: [2]f32 = before + try
            point: nav.ClosestPoint = nav.NavMeshClosestPoint(&mesh, {at.x, groundAt(at), at.y})
            off: [2]f32 = {point.point.x - at.x, point.point.z - at.y}
            if point.polygon != nav.NONE && off.x * off.x + off.y * off.y <= 0.0625 {
                crowd[i].position = at
                blocked[i] = false
                break
            }
        }
    }
    deepest_overlap = 0
    for i in 0 ..< COUNT {
        for j in i + 1 ..< COUNT {
            d: [2]f32 = crowd[j].position - crowd[i].position
            // two agents that both press against the mesh edge in a passage of one agent's width cannot part: that is the map, not the avoidance
            if blocked[i] && blocked[j] { continue }
            deepest_overlap = max(deepest_overlap, crowd[i].radius + crowd[j].radius - math.sqrt(d.x * d.x + d.y * d.y))
        }
    }
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

draw :: proc(ctx: ^kit.Context) {
    kit.DrawRect(ctx, {0, 0, 1280, 720}, kit.RAY_WHITE)
    kit.DrawTexture(ctx, texture, MAP)
    kit.ClipBegin(ctx, MAP)
    points: [nav.MAX_CORNERS][3]f32
    for p in 0 ..< mesh.polygon_count {
        n: int = nav.NavMeshPolygonPoints(&mesh, p, points[:])
        for k in 1 ..< n - 1 {
            kit.DrawTriangle(ctx, screenOf({points[0].x, points[0].z}), screenOf({points[k].x, points[k].z}), screenOf({points[k + 1].x, points[k + 1].z}), {30, 190, 210, 50})
        }
    }
    if has_target {
        kit.DrawCircleOutline(ctx, screenOf(target), 8, 2, kit.RED)
        f: ^nav.Agent = &followers[0]
        for i in 0 ..< f.path_count - 1 {
            kit.DrawLine(ctx, screenOf({f.path[i].x, f.path[i].z}), screenOf({f.path[i + 1].x, f.path[i + 1].z}), 2, kit.ORANGE)
        }
    }
    for i in 0 ..< COUNT {
        at: kit.Vec2 = screenOf(crowd[i].position)
        kit.DrawCircle(ctx, at, crowd[i].radius * SCALE, kit.BLACK)
        kit.DrawCircle(ctx, at, crowd[i].radius * SCALE - 1.5, kit.GREEN if followers[i].finished else kit.BLUE)
    }
    kit.ClipEnd(ctx)
    kit.DrawRectOutline(ctx, MAP, 1, kit.DARK_GRAY)
    x: f32 = 690
    kit.Slider(ctx, {x, 60, 300, 22}, "speed", &max_speed, 1, 6)
    if kit.Button(ctx, {x, 100, 200, 28}, "Avoidance on" if avoidance_on else "Avoidance off") {
        avoidance_on = !avoidance_on
    }
    arrived: int
    for i in 0 ..< COUNT {
        if followers[i].finished { arrived += 1 }
    }
    kit.DrawText(ctx, fmt.tprintf("%d of %d arrived   deepest overlap %.2f m", arrived, COUNT, deepest_overlap), {x, 150}, 16, kit.BLACK)
    kit.DrawText(ctx, "click: send everyone there (orange: the path of the first)", {x, 180}, 16, kit.GRAY)
}

// ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

arrivedCount :: proc() -> int {
    n: int
    for i in 0 ..< COUNT {
        if followers[i].finished { n += 1 }
    }
    return n
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        // the agents stay on the floor
        for i in 0 ..< COUNT {
            p: nav.ClosestPoint = nav.NavMeshClosestPoint(&mesh, {crowd[i].position.x, groundAt(crowd[i].position), crowd[i].position.y})
            if p.distance_squared > 0.25 { return false }
        }
        return true
    }, "the agents stay on the mesh"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return avoided_frames < 240 || deepest_overlap < 0.5 }, "with avoidance they do not walk into each other"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mesh.polygon_count > 50 && arrivedCount() == 0 }, "the terrain is baked and nobody is there yet"),
    kit.Click({560, 560}),
    kit.Wait(120),
    kit.Capture("agents"),
    // DEMO_SHORT: go on as soon as they are there, within the same 2400 frames (frames, not seconds: a slow display draws few of them a second); the check below still decides
    kit.Within(kit.Await(kit.When(proc(ctx: ^kit.Context) -> bool { return arrivedCount() >= 24 })), 2400) if kit.DEMO_SHORT else kit.Wait(2400),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return arrivedCount() >= 24 }, "most agents arrive round the target"),
}
