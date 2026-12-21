package box3d_sample_ghost

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// A cone apex shared by 6 to 48 triangles with uneven spacing, so some triangles near the apex are slivers. Every spoke is a crest whose dihedral
// angle shrinks as the fan grows, so each engine's edge cutoff falls somewhere in the range. Vertex handling is where engines differ most. The probe
// crosses the apex along eight headings in turn.

@(private = "file")
HEADING_COUNT :: 8
@(private = "file")
RING_COUNT :: 10
@(private = "file")
RING_SPACING :: f32(1)
@(private = "file")
CONE_RADIUS :: f32(3)
@(private = "file")
LAUNCH_DISTANCE :: f32(6.5)
@(private = "file")
MAX_FAN :: 48

@(private = "file")
HubShape :: enum i32 {
    Peak,
    Pit,
    Saddle,
}

@(private = "file")
HUB_SHAPE_NAMES := [?]string{"Peak", "Pit", "Saddle"}
@(private = "file")
FAN_NAMES := [?]string{"6", "12", "24", "48"}
@(private = "file")
FAN_COUNTS := [4]int{6, 12, 24, 48}

@(private = "file")
RunStats :: struct {
    start_energy: f32,
    start_kinetic: f32,
    peak_velocity: f32,
    loss: f32,
    ghosts: int,
    vertex_ghosts: int,
    valid: bool,
}

@(private = "file")
probe_id: b3.BodyId
@(private = "file")
hub_shape: i32
@(private = "file")
fan_index: i32
@(private = "file")
slope_degrees: f32
@(private = "file")
jitter: f32
@(private = "file")
probe: i32
@(private = "file")
speed: f32
@(private = "file")
yaw: f32
@(private = "file")
offset: f32
@(private = "file")
min_dihedral: f32
@(private = "file")
max_dihedral: f32

@(private = "file")
start: b3.Vec3
@(private = "file")
heading: int
@(private = "file")
run_steps: int
@(private = "file")
run_count: int
@(private = "file")
current: RunStats
@(private = "file")
last: [HEADING_COUNT]RunStats

hub_peak_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 16, {0, 0.5, 0})
    }

    ghost_base_init(hub_peak_reset_counters)
    gb.follow = false

    hub_shape = i32(HubShape.Peak)
    fan_index = 1
    slope_degrees = 10
    jitter = 0.3
    probe = i32(ProbeShape.Box)
    speed = 5
    yaw = 0
    offset = 0
    heading = 0
    probe_id = b3.nullBodyId
    run_steps = 0
    run_count = 0
    current = {}
    last = {}
    start = {}

    build_ground(ctx)
    hub_peak_reset_counters()
    launch(ctx)
}

hub_peak_reset_counters :: proc() {
    ghost_reset_counts()
    last = {}
    run_count = 0
}

@(private = "file")
get_height :: proc(radius: f32, angle: f32) -> f32 {
    if radius >= CONE_RADIUS {
        return 0
    }

    slope: f32 = math.tan(slope_degrees * b3.DEG_TO_RAD)
    switch HubShape(hub_shape) {
    case .Peak:
        return slope * (CONE_RADIUS - radius)
    case .Pit:
        return -slope * (CONE_RADIUS - radius)
    case .Saddle:
        // Three ridges and three valleys meet at the center, the slope there is set by the angle
        return slope * radius * (1 - radius / CONE_RADIUS) * math.cos(3 * angle)
    }
    return 0
}

@(private = "file")
build_ground :: proc(ctx: ^b3o.SampleContext) {
    fan_count: int = FAN_COUNTS[fan_index]

    // Fixed seed so a fan count always gets the same slivers
    state: u32 = 12345
    angles: [MAX_FAN]f32
    for i in 0 ..< fan_count {
        u: f32 = next_unit(&state) - 0.5
        angles[i] = 2 * b3.PI * (f32(i) + jitter * u) / f32(fan_count)
    }

    mb_reset()
    mb_vertices[0] = {0, get_height(0, 0), 0}
    mb_vertex_count = 1
    for k in 1 ..= RING_COUNT {
        radius: f32 = RING_SPACING * f32(k)
        for i in 0 ..< fan_count {
            angle: f32 = angles[i]
            mb_vertices[mb_vertex_count] = {radius * math.cos(angle), get_height(radius, angle), radius * math.sin(angle)}
            mb_vertex_count += 1
        }
    }

    for i in 0 ..< fan_count {
        add_up_triangle(0, i32(1 + i), i32(1 + (i + 1) % fan_count))
    }

    // Dihedral angles between neighboring apex triangles
    min_dihedral = max(f32)
    max_dihedral = 0
    for i in 0 ..< fan_count {
        t1: []i32 = mb_indices[3 * i:][:3]
        t2: []i32 = mb_indices[3 * ((i + 1) % fan_count):][:3]
        n1: b3.Vec3 = b3.Normalize(b3.Cross(mb_vertices[t1[1]] - mb_vertices[t1[0]], mb_vertices[t1[2]] - mb_vertices[t1[0]]))
        n2: b3.Vec3 = b3.Normalize(b3.Cross(mb_vertices[t2[1]] - mb_vertices[t2[0]], mb_vertices[t2[2]] - mb_vertices[t2[0]]))
        dihedral: f32 = math.acos(clamp(b3.Dot(n1, n2), -1, 1)) / b3.DEG_TO_RAD
        min_dihedral = min(min_dihedral, dihedral)
        max_dihedral = max(max_dihedral, dihedral)
    }

    for k in 1 ..< RING_COUNT {
        inner: int = 1 + (k - 1) * fan_count
        outer: int = inner + fan_count
        for i in 0 ..< fan_count {
            next: int = (i + 1) % fan_count
            a: i32 = i32(inner + i)
            b: i32 = i32(inner + next)
            c: i32 = i32(outer + next)
            d: i32 = i32(outer + i)

            if ((i + k) & 1) != 0 {
                add_up_triangle(a, b, c)
                add_up_triangle(a, c, d)
            } else {
                add_up_triangle(a, b, d)
                add_up_triangle(b, c, d)
            }
        }
    }

    create_ground(ctx)
}

@(private = "file")
get_direction :: proc() -> b3.Vec3 {
    angle: f32 = f32(heading) * 2 * b3.PI / HEADING_COUNT
    return {math.cos(angle), 0, math.sin(angle)}
}

@(private = "file")
launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(probe_id) {
        b3.DestroyBody(probe_id)
    }

    d: b3.Vec3 = get_direction()
    perp: b3.Vec3 = {-d.z, 0, d.x}
    s: b3.Vec3 = -LAUNCH_DISTANCE * d + offset * perp
    s.y = get_probe_radius(probe) + 0.01
    start = s

    probe_id = create_probe(ctx, probe, s, d, yaw, speed)
    gb.follow_id = probe_id
    gb.last_height = s.y
    run_steps = 0

    current = {}
    current.start_energy = get_specific_energy(probe_id, b3.World_GetGravity(ctx.world))
    current.start_kinetic = get_specific_kinetic(probe_id)
    current.peak_velocity = -max(f32)
    clear_history()
}

hub_peak_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    gb.step_center = b3.Body_GetWorldCenter(probe_id)
}

hub_peak_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        ghost_count: int = count_ghosts(probe_id, gb.step_center)
        current.ghosts += ghost_count
        current.vertex_ghosts += gb.step_class_counts[.Vertex]

        position: b3.Vec3 = b3.Body_GetWorldCenter(probe_id)
        vertical_speed: f32 = get_vertical_speed(ctx, position.y)
        current.peak_velocity = max(current.peak_velocity, vertical_speed)
        push_history(vertical_speed)

        d: b3.Vec3 = get_direction()
        along: f32 = b3.Dot(position - start, d)
        radius: f32 = math.sqrt(position.x * position.x + position.z * position.z)

        run_steps += 1
        done: bool = along > 2 * LAUNCH_DISTANCE || position.y < -4 || radius > 9 || run_steps > 900
        if done {
            lost: f32 = current.start_energy - get_specific_energy(probe_id, b3.World_GetGravity(ctx.world))
            current.loss = 100 * lost / current.start_kinetic if current.start_kinetic > 0 else 0
            current.valid = true
            last[heading] = current
            run_count += 1
            heading = (heading + 1) % HEADING_COUNT
            launch(ctx)
        }
    }

    draw_ghosts(ctx)

    d: b3.Vec3 = get_direction()
    tail: b3.Vec3 = start + 0.5 * b3.Vec3_axisY
    b3o.DrawArrow(tail, tail + 1.5 * d, b3o.MakeColor(.Yellow))

    b3o.DrawTextLine(ctx, "fan %d, apex dihedral angles %.1f to %.1f deg, completed runs %d", FAN_COUNTS[fan_index], min_dihedral, max_dihedral, run_count)
    draw_ghost_summary(ctx)

    for i in 0 ..< HEADING_COUNT {
        degrees: int = i * 360 / HEADING_COUNT
        stats: ^RunStats = &last[i]
        if stats.valid {
            b3o.DrawTextLine(ctx, "heading %3d deg: ghosts %d (vertex %d), energy loss %5.1f%%, peak vy %.2f m/s", degrees, stats.ghosts, stats.vertex_ghosts, stats.loss, stats.peak_velocity)
        } else {
            b3o.DrawTextLine(ctx, "heading %3d deg: pending", degrees)
        }
    }
}

hub_peak_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    rebuild: bool = false
    relaunch: bool = false

    rebuild |= b3o.UiCombo(ui, "Hub", &hub_shape, HUB_SHAPE_NAMES[:])
    rebuild |= b3o.UiCombo(ui, "Fan", &fan_index, FAN_NAMES[:])
    rebuild |= b3o.UiSlider(ui, "Slope (deg)", &slope_degrees, 1, 20)
    rebuild |= b3o.UiSlider(ui, "Jitter", &jitter, 0, 0.45)
    relaunch |= b3o.UiCombo(ui, "Probe", &probe, PROBE_SHAPE_NAMES[:])
    relaunch |= b3o.UiSlider(ui, "Speed (m/s)", &speed, 0.5, 15)
    relaunch |= b3o.UiSlider(ui, "Yaw (deg)", &yaw, 0, 45)
    relaunch |= b3o.UiSlider(ui, "Offset (m)", &offset, 0, 0.5)
    relaunch |= b3o.UiButton(ui, "Launch")

    draw_ghost_controls(ctx)

    if rebuild {
        build_ground(ctx)
    }

    if rebuild || relaunch {
        hub_peak_reset_counters()
        heading = 0
        launch(ctx)
    }
}
