package box3d_sample_ghost

import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

// Ghost collision scenes. The scenes, launch and ghost test live in shared/ghost_collisions.odin so a headless ghost scan measures the same thing.

@(private = "file")
MARKER_CAPACITY :: 256

@(private = "file")
data: shared.GhostCollisionsData
@(private = "file")
markers: [MARKER_CAPACITY]Marker
@(private = "file")
marker_count: int
@(private = "file")
marker_index: int

// The combo values of the settings (GhostScene, GhostBody are enums, the preset is an index)
@(private = "file")
scene_value: i32
@(private = "file")
body_value: i32

scenarios_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 90, 20, 30, {0, 1, 0})
    }

    marker_count = 0
    marker_index = 0
    shared.CreateGhostCollisions(ctx.world, shared.GetDefaultGhostSettings(), &data)
    scene_value = i32(data.settings.scene)
    body_value = i32(data.settings.body)
}

// The C++ Step() has nothing before Sample::Step(), the rest runs after the world step
scenarios_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        reports: [16]shared.GhostReport
        ghost_count: int = shared.UpdateGhostCollisions(ctx.world, &data, reports[:])
        ghost_count = min(ghost_count, len(reports))
        for i in 0 ..< ghost_count {
            markers[marker_index] = {reports[i].point, reports[i].normal}
            marker_index = (marker_index + 1) % MARKER_CAPACITY
            marker_count = min(marker_count + 1, MARKER_CAPACITY)
        }
    }

    for i in 0 ..< marker_count {
        p: b3.Pos = markers[i].point
        b3o.DrawPoint(p, 8, b3o.MakeColor(.Red))
        b3o.DrawLine(p, p + 0.5 * markers[i].normal, b3o.MakeColor(.Red))
    }

    velocity: b3.Vec3 = b3.Body_GetLinearVelocity(data.body_id)
    b3o.DrawTextLine(ctx, "ghost manifolds: %d this run, %d total over %d runs", data.run_ghost_count, data.ghost_count, data.run_count + 1)
    b3o.DrawTextLine(ctx, "speed: %.2f m/s, vertical velocity: %.2f m/s", b3.Length(velocity), velocity.y)
}

scenarios_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    settings: ^shared.GhostSettings = &data.settings
    rebuild: bool = false
    relaunch: bool = false

    if b3o.UiCombo(ui, "Scene", &scene_value, shared.GHOST_SCENE_NAMES[:]) {
        settings.scene = shared.GhostScene(scene_value)
        rebuild = true

        // The chamfer ghost needs the s&box character, a fixed rotation hull without speculative contact
        if settings.scene == .Chamfer {
            settings.fixed_rotation = true
            settings.speculative = false
            if settings.body != .Box && settings.body != .Cylinder {
                settings.body = .Box
            }
            relaunch = true
        }

        // The beams ghost needs the s&box character hovering on speculative contacts
        if settings.scene == .Beams {
            settings.fixed_rotation = true
            settings.speculative = true
            settings.speed = shared.GHOST_BEAM_SPEED
            if settings.body != .Box && settings.body != .Cylinder {
                settings.body = .Box
            }
            relaunch = true
        }

        if settings.scene == .Internal {
            b3o.SetView(ctx, 60, 20, 160, {0, 30, 0})
        } else {
            b3o.SetView(ctx, 90, 20, 30, {0, 1, 0})
        }
    }

    if settings.scene == .Internal {
        rebuild |= b3o.UiCombo(ui, "Preset", &settings.peel_preset, shared.GHOST_PEEL_PRESET_NAMES[:])
    }

    body_value = i32(settings.body)
    if b3o.UiCombo(ui, "Body", &body_value, shared.GHOST_BODY_NAMES[:]) {
        settings.body = shared.GhostBody(body_value)
        relaunch = true
    }

    rebuild |= b3o.UiCheckbox(ui, "Mirror", &settings.mirror)
    rebuild |= b3o.UiCheckbox(ui, "Height Field", &settings.height_field)
    rebuild |= b3o.UiSlider(ui, "Cell Size (m)", &settings.cell_size, 0.1, 1)
    relaunch |= b3o.UiSlider(ui, "Speed (m/s)", &settings.speed, 0, 15)
    relaunch |= b3o.UiSlider(ui, "Yaw (deg)", &settings.yaw, 0, 45)
    relaunch |= b3o.UiSlider(ui, "Friction", &settings.friction, 0, 1)
    relaunch |= b3o.UiCheckbox(ui, "Fixed Rotation", &settings.fixed_rotation)
    relaunch |= b3o.UiCheckbox(ui, "Speculative", &settings.speculative)
    relaunch |= b3o.UiButton(ui, "Launch")

    if b3o.UiButton(ui, "Reset Counters") {
        data.ghost_count = 0
        data.run_ghost_count = 0
        data.run_count = 0
        marker_count = 0
        marker_index = 0
    }

    if rebuild {
        shared.CreateGhostGround(ctx.world, &data)
        marker_count = 0
        marker_index = 0
    }

    if rebuild || relaunch {
        shared.LaunchGhostBody(ctx.world, &data)
    }
}

scenarios_destroy :: proc(ctx: ^b3o.SampleContext) {
    // the mesh and height field data and the hulls are ours: the bodies that use them go first
    if b3.IS_NON_NULL(data.ground_id) {
        b3.DestroyBody(data.ground_id)
    }
    for i in 0 ..< data.height_field_count {
        b3.DestroyBody(data.height_body_ids[i])
    }
    data.ground_id = b3.nullBodyId
    shared.DestroyGhostCollisions(&data)
}
