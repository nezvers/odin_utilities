package box3d_sample_ghost

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// Roof ridges with crest angles from 1 to 20 degrees, separated by flat runs. The angles straddle the cutoffs of engines that keep one convex bit per
// edge, about 5 degrees in Jolt and PhysX, while Box3D stores the angle in 1.4 degree steps. Each crest reports, from its foot to the next foot, the
// energy lost and the peak vertical velocity. The slope alone lifts the body at its speed times the sine of half the crest angle.

@(private = "file")
CREST_COUNT :: 9
@(private = "file")
SLOPE_RUN :: f32(1.5)
@(private = "file")
GAP :: f32(2.5)
@(private = "file")
LEAD_IN :: f32(5)
@(private = "file")
RUN_OUT :: f32(5)
@(private = "file")
HALF_WIDTH :: f32(2)

@(private = "file")
CrestStats :: struct {
    start_energy: f32,
    start_kinetic: f32,
    slope_velocity: f32,
    peak_velocity: f32,
    loss: f32,
    ghosts: int,
    valid: bool,
}

@(private = "file")
ANGLES := [CREST_COUNT]f32{1, 2, 3, 4, 5, 6, 8, 12, 20}

@(private = "file")
probe_id: b3.BodyId
@(private = "file")
probe: i32
@(private = "file")
speed: f32
@(private = "file")
yaw: f32
@(private = "file")
cell_size: f32
@(private = "file")
diagonal: i32

@(private = "file")
window_start: [CREST_COUNT]f32
@(private = "file")
crest_points: [CREST_COUNT]b3.Vec2
@(private = "file")
window_end: f32
@(private = "file")
length: f32

@(private = "file")
current: [CREST_COUNT]CrestStats
@(private = "file")
last: [CREST_COUNT]CrestStats
@(private = "file")
crest_ghosts: [CREST_COUNT]int
@(private = "file")
window: int
@(private = "file")
run_steps: int
@(private = "file")
run_count: int

@(private = "file")
ys: [GRID_MAX_SAMPLES]f32

crest_ladder_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 60, 20, 12, {2, 0.5, 0})
    }

    ghost_base_init(crest_ladder_reset_counters)

    probe = i32(ProbeShape.Box)
    speed = 4
    yaw = 0
    cell_size = 0.25
    diagonal = i32(DiagonalMode.Alternate)
    probe_id = b3.nullBodyId
    window = -1
    run_steps = 0

    build_ground(ctx)
    crest_ladder_reset_counters()
    launch(ctx)
}

crest_ladder_reset_counters :: proc() {
    ghost_reset_counts()
    current = {}
    last = {}
    crest_ghosts = {}
    run_count = 0
}

@(private = "file")
height_of_row :: proc(i: int, j: int) -> f32 {
    return ys[i]
}

@(private = "file")
build_ground :: proc(ctx: ^b3o.SampleContext) {
    corners: [2 + 3 * CREST_COUNT]b3.Vec2
    corner_count: int = 0
    corners[corner_count] = {0, 0}
    corner_count += 1

    x: f32 = LEAD_IN
    for i in 0 ..< CREST_COUNT {
        rise: f32 = SLOPE_RUN * math.tan(0.5 * ANGLES[i] * b3.DEG_TO_RAD)
        window_start[i] = x
        crest_points[i] = {x + SLOPE_RUN, rise}
        corners[corner_count] = {x, 0}
        corners[corner_count + 1] = {x + SLOPE_RUN, rise}
        corners[corner_count + 2] = {x + 2 * SLOPE_RUN, 0}
        corner_count += 3
        x += 2 * SLOPE_RUN + GAP
    }

    window_end = x
    length = x + RUN_OUT
    corners[corner_count] = {length, 0}
    corner_count += 1

    // Every corner lands on a vertex row
    count_x: int = 0
    for k in 0 ..< corner_count - 1 {
        a: b3.Vec2 = corners[k]
        b: b3.Vec2 = corners[k + 1]
        count: int = max(1, int(math.ceil((b.x - a.x) / cell_size - 0.001)))
        assert(count_x + count + 1 <= GRID_MAX_SAMPLES, "crest ladder grid capacity")
        for s in 0 ..< count {
            t: f32 = f32(s) / f32(count)
            grid_xs[count_x] = a.x + t * (b.x - a.x)
            ys[count_x] = a.y + t * (b.y - a.y)
            count_x += 1
        }
    }
    grid_xs[count_x] = corners[corner_count - 1].x
    ys[count_x] = corners[corner_count - 1].y
    count_x += 1

    z_count: int = max(1, int(math.ceil(2 * HALF_WIDTH / cell_size - 0.001)))
    zs: []f32 = make_samples(grid_zs[:], -HALF_WIDTH, HALF_WIDTH, z_count)

    mb_reset()
    add_grid(grid_xs[:count_x], zs, height_of_row, diagonal)
    create_ground(ctx)
}

@(private = "file")
launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(probe_id) {
        b3.DestroyBody(probe_id)
    }

    position: b3.Pos = {2, get_probe_radius(probe) + 0.01, 0}
    probe_id = create_probe(ctx, probe, position, b3.Vec3_axisX, yaw, speed)
    gb.follow_id = probe_id
    gb.last_height = position.y
    window = -1
    run_steps = 0
    current = {}
    clear_history()
}

@(private = "file")
find_window :: proc(x: f32) -> int {
    for i in 0 ..< CREST_COUNT {
        end: f32 = window_start[i + 1] if i + 1 < CREST_COUNT else window_end
        if window_start[i] <= x && x < end {
            return i
        }
    }

    return -1
}

@(private = "file")
open_window :: proc(ctx: ^b3o.SampleContext, index: int) {
    gravity: b3.Vec3 = b3.World_GetGravity(ctx.world)
    v: f32 = b3.Length(b3.Body_GetLinearVelocity(probe_id))
    stats: ^CrestStats = &current[index]
    stats^ = {}
    stats.start_energy = get_specific_energy(probe_id, gravity)
    stats.start_kinetic = get_specific_kinetic(probe_id)
    stats.slope_velocity = v * math.sin(0.5 * ANGLES[index] * b3.DEG_TO_RAD)
    stats.peak_velocity = -max(f32)
}

@(private = "file")
close_window :: proc(ctx: ^b3o.SampleContext, index: int) {
    gravity: b3.Vec3 = b3.World_GetGravity(ctx.world)
    stats: ^CrestStats = &current[index]
    lost: f32 = stats.start_energy - get_specific_energy(probe_id, gravity)
    stats.loss = 100 * lost / stats.start_kinetic if stats.start_kinetic > 0 else 0
    stats.valid = true
}

// The first line of the C++ Step(): the contacts are computed at the start of the step
crest_ladder_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    gb.step_center = b3.Body_GetWorldCenter(probe_id)
}

crest_ladder_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        ghost_count: int = count_ghosts(probe_id, gb.step_center)

        position: b3.Pos = b3.Body_GetWorldCenter(probe_id)
        vertical_speed: f32 = get_vertical_speed(ctx, position.y)
        push_history(vertical_speed)

        w: int = find_window(position.x)
        if w != window {
            if window >= 0 {
                close_window(ctx, window)
            }

            if w >= 0 {
                open_window(ctx, w)
            }

            window = w
        }

        if window >= 0 {
            stats: ^CrestStats = &current[window]
            stats.ghosts += ghost_count
            stats.peak_velocity = max(stats.peak_velocity, vertical_speed)
            crest_ghosts[window] += ghost_count
        }

        run_steps += 1
        done: bool = position.x > length - 3 || position.y < -2 || run_steps > 1800
        if done {
            if window >= 0 {
                close_window(ctx, window)
            }

            last = current
            run_count += 1
            launch(ctx)
        }
    }

    draw_ghosts(ctx)

    for i in 0 ..< CREST_COUNT {
        p: b3.Pos = {crest_points[i].x, crest_points[i].y + 0.6, HALF_WIDTH}
        b3o.DrawString3D(p, b3o.MakeColor(.White), "%.0f deg", ANGLES[i])
    }

    b3o.DrawTextLine(ctx, "completed runs: %d, crest values from the last run, ghosts over all runs", run_count)
    draw_ghost_summary(ctx)

    stats: ^[CREST_COUNT]CrestStats = &last if run_count > 0 else &current
    for i in 0 ..< CREST_COUNT {
        if stats[i].valid {
            b3o.DrawTextLine(ctx, "crest %2.0f deg: ghosts %d, energy loss %5.1f%%, peak vy %.2f m/s, slope vy %.2f m/s", ANGLES[i], crest_ghosts[i], stats[i].loss, stats[i].peak_velocity, stats[i].slope_velocity)
        } else {
            b3o.DrawTextLine(ctx, "crest %2.0f deg: ghosts %d", ANGLES[i], crest_ghosts[i])
        }
    }
}

crest_ladder_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    rebuild: bool = false
    relaunch: bool = false

    relaunch |= b3o.UiCombo(ui, "Probe", &probe, PROBE_SHAPE_NAMES[:])
    relaunch |= b3o.UiSlider(ui, "Speed (m/s)", &speed, 0.5, 15)
    relaunch |= b3o.UiSlider(ui, "Yaw (deg)", &yaw, 0, 45)
    rebuild |= b3o.UiSlider(ui, "Cell Size (m)", &cell_size, 0.1, 1)
    rebuild |= b3o.UiCombo(ui, "Diagonals", &diagonal, DIAGONAL_NAMES[:])
    relaunch |= b3o.UiButton(ui, "Launch")

    draw_ghost_controls(ctx)

    if rebuild {
        build_ground(ctx)
        crest_ladder_reset_counters()
    }

    if rebuild || relaunch {
        launch(ctx)
    }
}
