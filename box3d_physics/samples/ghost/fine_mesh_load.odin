package box3d_sample_ghost

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// Large bodies over thousands of triangles of a fine mesh, and a pile of small boxes for the everyday cost. Engines that cap the triangles or features
// they consider per pair can let ghosts back in where the cost is highest. Step time comes from the world profile, so the ghost count is not in it.

@(private = "file")
TIME_CAPACITY :: 60
@(private = "file")
PILE_COUNT :: 64
@(private = "file")
MAX_BODIES :: PILE_COUNT * PILE_COUNT + 8

@(private = "file")
LoadMode :: enum i32 {
    LargeBodies,
    Pile,
}

@(private = "file")
LargeStats :: struct {
    manifolds: int,
    points: int,
    ghosts: int,
    peak_speed: f32,
}

@(private = "file")
MODE_NAMES := [?]string{"Large Bodies", "Pile"}
@(private = "file")
CELL_NAMES := [?]string{"0.1 m", "0.25 m", "0.5 m"}
@(private = "file")
CELL_SIZES := [3]f32{0.1, 0.25, 0.5}

@(private = "file")
mode: i32
@(private = "file")
cell_index: i32
@(private = "file")
speed: f32
@(private = "file")
count_ghosts_enabled: bool

@(private = "file")
body_ids: [MAX_BODIES]b3.BodyId
@(private = "file")
body_count: int
@(private = "file")
centers: [MAX_BODIES]b3.Pos
@(private = "file")
walls_id: b3.BodyId

@(private = "file")
large_stats: [2]LargeStats
@(private = "file")
pass_steps: int
@(private = "file")
step_times: [TIME_CAPACITY]f32
@(private = "file")
collide_times: [TIME_CAPACITY]f32
@(private = "file")
time_count: int
@(private = "file")
time_index: int
@(private = "file")
max_step_time: f32
@(private = "file")
step_ghosts: int

fine_mesh_load_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 30, 30, {0, 0, 0})
    }

    ghost_base_init(fine_mesh_load_reset_counters)
    gb.follow = false
    gb.show_history = false

    mode = i32(LoadMode.LargeBodies)
    cell_index = 0
    speed = 3
    count_ghosts_enabled = true
    walls_id = b3.nullBodyId
    body_count = 0
    pass_steps = 0

    build(ctx)
}

fine_mesh_load_reset_counters :: proc() {
    ghost_reset_counts()
    time_count = 0
    time_index = 0
    max_step_time = 0
    step_ghosts = 0
    large_stats = {}
}

@(private = "file")
destroy_bodies :: proc() {
    for i in 0 ..< body_count {
        b3.DestroyBody(body_ids[i])
    }
    body_count = 0

    if b3.IS_NON_NULL(walls_id) {
        b3.DestroyBody(walls_id)
        walls_id = b3.nullBodyId
    }
}

@(private = "file")
flat_height :: proc(i: int, j: int) -> f32 {
    return 0
}

@(private = "file")
pile_height :: proc(i: int, j: int) -> f32 {
    k: f32 = 2 * b3.PI / 4
    return 0.3 * math.sin(k * grid_xs[i]) * math.sin(k * grid_zs[j])
}

@(private = "file")
build :: proc(ctx: ^b3o.SampleContext) {
    destroy_bodies()
    mb_reset()

    if mode == i32(LoadMode.LargeBodies) {
        cell_size: f32 = CELL_SIZES[cell_index]
        x_count: int = int(32 / cell_size + 0.5)
        z_count: int = int(20 / cell_size + 0.5)
        xs: []f32 = make_samples(grid_xs[:], -16, 16, x_count)
        zs: []f32 = make_samples(grid_zs[:], -10, 10, z_count)
        add_grid(xs, zs, flat_height, i32(DiagonalMode.Alternate))
        create_ground(ctx)
        launch_large(ctx)
    } else {
        xs: []f32 = make_samples(grid_xs[:], -10, 10, 80)
        zs: []f32 = make_samples(grid_zs[:], -10, 10, 80)
        add_grid(xs, zs, pile_height, i32(DiagonalMode.Alternate))
        create_ground(ctx)
        create_pile(ctx)
    }

    fine_mesh_load_reset_counters()
}

@(private = "file")
launch_large :: proc(ctx: ^b3o.SampleContext) {
    destroy_bodies()

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.linearVelocity = {speed, 0, 0}
    body_def.enableSleep = false

    // Recycling would skip the collision under test on some steps and make the step time bimodal
    body_def.enableContactRecycling = false

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0

    // A 4 m box over about 3200 triangles at the finest cells
    body_def.position = {-13, 0.5, -5}
    body_def.name = "big box"
    box_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    box: b3.BoxHull = b3.MakeBoxHull(2, 0.5, 2)
    _ = b3.CreateHullShape(box_id, shape_def, &box.base)
    body_ids[body_count] = box_id
    body_count += 1

    // A 6 m capsule lying across the direction of travel
    body_def.position = {-13, 0.5, 5}
    body_def.name = "long capsule"
    capsule_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    capsule: b3.Capsule = {{0, 0, -2.5}, {0, 0, 2.5}, 0.5}
    _ = b3.CreateCapsuleShape(capsule_id, shape_def, &capsule)
    body_ids[body_count] = capsule_id
    body_count += 1

    // Ghosts accumulate over passes, the peak is per pass
    large_stats[0].peak_speed = 0
    large_stats[1].peak_speed = 0
    pass_steps = 0
}

@(private = "file")
create_pile :: proc(ctx: ^b3o.SampleContext) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "walls"
    walls_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    walls: [4]b3.BoxHull = {
        b3.MakeOffsetBoxHull(10.5, 1.5, 0.5, {0, 1, -10.5}),
        b3.MakeOffsetBoxHull(10.5, 1.5, 0.5, {0, 1, 10.5}),
        b3.MakeOffsetBoxHull(0.5, 1.5, 10.5, {-10.5, 1, 0}),
        b3.MakeOffsetBoxHull(0.5, 1.5, 10.5, {10.5, 1, 0}),
    }
    for &wall in walls {
        _ = b3.CreateHullShape(walls_id, shape_def, &wall.base)
    }

    box: b3.BoxHull = b3.MakeBoxHull(0.1, 0.1, 0.1)
    body_def.type = .dynamicBody
    body_def.name = "pile box"
    spacing: f32 = 0.3
    first: f32 = -0.5 * spacing * (PILE_COUNT - 1)
    for i in 0 ..< PILE_COUNT {
        for j in 0 ..< PILE_COUNT {
            index: int = PILE_COUNT * i + j
            body_def.position = {first + spacing * f32(i), 1.5, first + spacing * f32(j)}
            body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Normalize({1, 2, 3}), 0.37 * f32(index))
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, &box.base)
            body_ids[body_count] = body_id
            body_count += 1
        }
    }
}

// The first lines of the C++ Step(): the centers at the start of the step, where the contacts were computed
fine_mesh_load_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    for i in 0 ..< body_count {
        centers[i] = b3.Body_GetWorldCenter(body_ids[i])
    }
}

fine_mesh_load_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        profile: b3.Profile = b3.World_GetProfile(ctx.world)
        step_times[time_index] = profile.step
        collide_times[time_index] = profile.collide
        time_index = (time_index + 1) % TIME_CAPACITY
        time_count = min(time_count + 1, TIME_CAPACITY)
        max_step_time = max(max_step_time, profile.step)

        step_ghosts = 0
        if count_ghosts_enabled {
            for i in 0 ..< body_count {
                ghost_count: int = count_ghosts(body_ids[i], centers[i])
                step_ghosts += ghost_count
                if mode == i32(LoadMode.LargeBodies) {
                    large_stats[i].ghosts += ghost_count
                }
            }
        }

        if mode == i32(LoadMode.LargeBodies) {
            update_large(ctx)
        }
    }

    draw_ghosts(ctx)

    step_time: f32 = 0
    collide_time: f32 = 0
    for i in 0 ..< time_count {
        step_time += step_times[i]
        collide_time += collide_times[i]
    }
    scale: f32 = 1.0 / f32(time_count) if time_count > 0 else 0

    b3o.DrawTextLine(ctx, "step %.2f ms, collide %.2f ms, averaged over %d steps, max step %.2f ms", scale * step_time, scale * collide_time, time_count, max_step_time)
    draw_ghost_summary(ctx)

    if mode == i32(LoadMode.LargeBodies) {
        cell_size: f32 = CELL_SIZES[cell_index]
        under: int = int(16 / (0.5 * cell_size * cell_size))
        b3o.DrawTextLine(ctx, "triangles under the box: about %d", under)
        names: [2]string = {"box", "capsule"}
        for i in 0 ..< 2 {
            stats: ^LargeStats = &large_stats[i]
            b3o.DrawTextLine(ctx, "%s: manifolds %d, points %d, ghosts %d, peak off plane speed %.3f m/s", names[i], stats.manifolds, stats.points, stats.ghosts, stats.peak_speed)
        }
    } else {
        counters: b3.Counters = b3.World_GetCounters(ctx.world)
        b3o.DrawTextLine(ctx, "bodies %d, awake %d, contacts %d, ghosts this step %d", body_count, b3.World_GetAwakeBodyCount(ctx.world), counters.contactCount, step_ghosts)
    }
}

// Off plane speed includes spin, since a ghost on flat ground tips or lifts the body. The first steps settle the bodies onto the grid.
@(private = "file")
update_large :: proc(ctx: ^b3o.SampleContext) {
    pass_steps += 1
    settled: bool = pass_steps > 10
    done: bool = true
    for i in 0 ..< 2 {
        body_id: b3.BodyId = body_ids[i]
        stats: ^LargeStats = &large_stats[i]

        contacts: [4]b3.ContactData
        contact_count: int = int(b3.Body_GetContactData(body_id, &contacts[0], 4))
        stats.manifolds = 0
        stats.points = 0
        for j in 0 ..< contact_count {
            stats.manifolds += int(contacts[j].manifoldCount)
            for k in 0 ..< int(contacts[j].manifoldCount) {
                stats.points += int(contacts[j].manifolds[k].pointCount)
            }
        }

        v: b3.Vec3 = b3.Body_GetLinearVelocity(body_id)
        w: b3.Vec3 = b3.Body_GetAngularVelocity(body_id)
        off_plane: f32 = abs(v.y) + b3.Length(w)
        stats.peak_speed = max(stats.peak_speed, off_plane) if settled else 0

        done = done && b3.Body_GetPosition(body_id).x > 13
    }

    if done {
        launch_large(ctx)
    }
}

fine_mesh_load_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    rebuild: bool = false

    rebuild |= b3o.UiCombo(ui, "Mode", &mode, MODE_NAMES[:])
    if mode == i32(LoadMode.LargeBodies) {
        rebuild |= b3o.UiCombo(ui, "Cell Size", &cell_index, CELL_NAMES[:])
        if b3o.UiSlider(ui, "Speed (m/s)", &speed, 0, 10) {
            launch_large(ctx)
        }
    }

    rebuild |= b3o.UiButton(ui, "Restart")
    b3o.UiCheckbox(ui, "Count Ghosts", &count_ghosts_enabled)

    draw_ghost_controls(ctx)

    if rebuild {
        build(ctx)
    }
}

fine_mesh_load_destroy :: proc(ctx: ^b3o.SampleContext) {
    body_count = 0
    walls_id = b3.nullBodyId
    ghost_destroy(ctx)
}
