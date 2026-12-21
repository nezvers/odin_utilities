package box3d_sample_ghost

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// A long run through grid vertices. At the 45 degree heading the path meets a vertex in every cell, so rare vertex misses add up instead of hiding in
// one crossing. The wave crests and the default diagonals both cross that heading, so the path is a mirror line of the mesh and a clean run keeps its
// line and heading. Diagonals along the path fold the wave cells under it into ridges the body rolls off.

@(private = "file")
HALF_EXTENT :: f32(20)
@(private = "file")
RUN_LENGTH :: f32(50)
@(private = "file")
SETTLE_STEPS :: 10

@(private = "file")
RunStats :: struct {
    start_energy: f32,
    start_kinetic: f32,
    sum_squared_velocity: f32,
    distance: f32,
    loss: f32,
    lateral: f32,
    drift: f32,
    steps: int,
    ghosts: int,
    valid: bool,
}

@(private = "file")
probe_id: b3.BodyId
@(private = "file")
wave: bool
@(private = "file")
amplitude: f32
@(private = "file")
wavelength: f32
@(private = "file")
cell_size: f32
@(private = "file")
actual_cell_size: f32
@(private = "file")
diagonal: i32
@(private = "file")
probe: i32
@(private = "file")
speed: f32
@(private = "file")
heading_degrees: f32
@(private = "file")
offset: f32

@(private = "file")
start: b3.Vec3
@(private = "file")
current: RunStats
@(private = "file")
last: RunStats
@(private = "file")
run_count: int

diagonal_roll_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 25, 8, {-17, 0, -17})
    }

    ghost_base_init(diagonal_roll_reset_counters)

    // Gentle enough that a sphere at 5 m/s keeps contact over the crests
    wave = true
    amplitude = 0.1
    wavelength = 6
    cell_size = 0.25
    diagonal = i32(DiagonalMode.Backward)
    probe = i32(ProbeShape.Sphere)
    speed = 5
    heading_degrees = 45
    offset = 0
    probe_id = b3.nullBodyId
    start = {}
    current = {}

    build_ground(ctx)
    diagonal_roll_reset_counters()
    launch(ctx)
}

diagonal_roll_reset_counters :: proc() {
    ghost_reset_counts()
    last = {}
    run_count = 0
}

// Crests run along x + z = constant
@(private = "file")
get_height :: proc(x: f32, z: f32) -> f32 {
    if !wave {
        return 0
    }

    return amplitude * math.sin(2 * b3.PI * (x + z) / (math.SQRT_TWO * wavelength))
}

@(private = "file")
height_of_cell :: proc(i: int, j: int) -> f32 {
    return get_height(grid_xs[i], grid_xs[j])
}

@(private = "file")
build_ground :: proc(ctx: ^b3o.SampleContext) {
    // An even count keeps a vertex at the origin, so the heading line through it meets the vertices
    half_count: int = max(1, int(HALF_EXTENT / cell_size + 0.5))
    actual_cell_size = HALF_EXTENT / f32(half_count)
    samples: []f32 = make_samples(grid_xs[:], -HALF_EXTENT, HALF_EXTENT, 2 * half_count)

    mb_reset()
    add_grid(samples, samples, height_of_cell, diagonal)
    create_ground(ctx)
}

@(private = "file")
get_direction :: proc() -> b3.Vec3 {
    angle: f32 = heading_degrees * b3.DEG_TO_RAD
    return {math.cos(angle), 0, math.sin(angle)}
}

@(private = "file")
launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(probe_id) {
        b3.DestroyBody(probe_id)
    }

    d: b3.Vec3 = get_direction()
    perp: b3.Vec3 = {-d.z, 0, d.x}
    s: b3.Vec3 = -0.5 * RUN_LENGTH * d + offset * perp
    s.y = get_height(s.x, s.z) + get_probe_radius(probe) + 0.01
    start = s

    probe_id = create_probe(ctx, probe, s, d, 0, speed)
    gb.follow_id = probe_id
    gb.last_height = s.y

    current = {}
    current.start_energy = get_specific_energy(probe_id, b3.World_GetGravity(ctx.world))
    current.start_kinetic = get_specific_kinetic(probe_id)
    clear_history()
}

@(private = "file")
finish :: proc(ctx: ^b3o.SampleContext, stats: ^RunStats) {
    d: b3.Vec3 = get_direction()
    perp: b3.Vec3 = {-d.z, 0, d.x}
    position: b3.Vec3 = b3.Body_GetWorldCenter(probe_id)
    velocity: b3.Vec3 = b3.Body_GetLinearVelocity(probe_id)

    lost: f32 = stats.start_energy - get_specific_energy(probe_id, b3.World_GetGravity(ctx.world))
    stats.loss = 100 * lost / stats.start_kinetic if stats.start_kinetic > 0 else 0
    stats.lateral = b3.Dot(position - start, perp)
    stats.drift = math.atan2(b3.Dot(velocity, perp), b3.Dot(velocity, d)) / b3.DEG_TO_RAD
}

diagonal_roll_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    gb.step_center = b3.Body_GetWorldCenter(probe_id)
}

diagonal_roll_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        current.ghosts += count_ghosts(probe_id, gb.step_center)

        position: b3.Vec3 = b3.Body_GetWorldCenter(probe_id)
        vertical_speed: f32 = get_vertical_speed(ctx, position.y)
        current.steps += 1

        // Skip the drop onto the ground
        if current.steps > SETTLE_STEPS {
            current.sum_squared_velocity += vertical_speed * vertical_speed
        }
        current.distance = b3.Dot(position - start, get_direction())
        push_history(vertical_speed)

        edge: f32 = HALF_EXTENT - 0.5
        done: bool = current.distance > RUN_LENGTH || abs(position.x) > edge || abs(position.z) > edge || position.y < -3 || current.steps > 1800
        if done {
            finish(ctx, &current)
            current.valid = true
            last = current
            run_count += 1
            launch(ctx)
        }
    }

    draw_ghosts(ctx)

    d: b3.Vec3 = get_direction()
    lift: b3.Vec3 = {0, amplitude + 0.02 if wave else 0.02, 0}
    b3o.DrawLine(start + lift, start + RUN_LENGTH * d + lift, b3o.MakeColor(.Yellow))

    b3o.DrawTextLine(ctx, "cell %.3f m, completed runs %d", actual_cell_size, run_count)
    draw_ghost_summary(ctx)

    snapshot: RunStats = current
    finish(ctx, &snapshot)
    draw_run(ctx, "current", &snapshot)
    if last.valid {
        draw_run(ctx, "last", &last)
    }
}

@(private = "file")
draw_run :: proc(ctx: ^b3o.SampleContext, label: string, stats: ^RunStats) {
    sample_count: int = stats.steps - SETTLE_STEPS
    rms: f32 = math.sqrt(stats.sum_squared_velocity / f32(sample_count)) if sample_count > 0 else 0
    per_meter: f32 = f32(stats.ghosts) / stats.distance if stats.distance > 0 else 0
    b3o.DrawTextLine(ctx, "%s: %.1f m, ghosts %d (%.2f per m), energy loss %.1f%%, rms vy %.3f m/s, lateral %.3f m, drift %.2f deg", label, stats.distance, stats.ghosts, per_meter, stats.loss, rms, stats.lateral, stats.drift)
}

diagonal_roll_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    rebuild: bool = false
    relaunch: bool = false

    rebuild |= b3o.UiCheckbox(ui, "Wave", &wave)
    rebuild |= b3o.UiSlider(ui, "Amplitude (m)", &amplitude, 0, 0.5)
    rebuild |= b3o.UiSlider(ui, "Wavelength (m)", &wavelength, 1, 10)
    rebuild |= b3o.UiSlider(ui, "Cell Size (m)", &cell_size, 0.2, 1)
    rebuild |= b3o.UiCombo(ui, "Diagonals", &diagonal, DIAGONAL_NAMES[:])
    relaunch |= b3o.UiCombo(ui, "Probe", &probe, PROBE_SHAPE_NAMES[:])
    relaunch |= b3o.UiSlider(ui, "Speed (m/s)", &speed, 0.5, 15)
    relaunch |= b3o.UiSlider(ui, "Heading (deg)", &heading_degrees, 0, 45)
    relaunch |= b3o.UiSlider(ui, "Offset (m)", &offset, 0, 0.5)
    relaunch |= b3o.UiButton(ui, "Launch")

    draw_ghost_controls(ctx)

    if rebuild {
        build_ground(ctx)
    }

    if rebuild || relaunch {
        diagonal_roll_reset_counters()
        launch(ctx)
    }
}
