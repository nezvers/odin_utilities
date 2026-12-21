// Port of box3d/samples/sample_world.cpp
package box3d_sample_world

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_world :: proc "contextless" () {
    b3o.RegisterSample({category = "World", name = "Far Stack", create = far_stack_create, controls = far_stack_controls, render = far_stack_render})
    b3o.RegisterSample({category = "World", name = "Far Motion Lock", create = far_lock_create, controls = far_lock_controls, step = far_lock_step, render = far_lock_render})
    b3o.RegisterSample({category = "World", name = "Far Pyramid", create = far_pyramid_create, render = far_pyramid_render})
    b3o.RegisterSample({category = "World", name = "Far Ragdolls", create = far_ragdolls_create, destroy = far_ragdolls_destroy, render = far_ragdolls_render})
    b3o.RegisterSample({category = "World", name = "Far Mesh Drop", create = far_mesh_drop_create, destroy = far_mesh_drop_destroy, render = far_mesh_drop_render})
}

MAX_OFFSET :: 10000.0

// The binding is built for single precision: out there a float Pos has no sub meter resolution and the fixed offset scenes would only
// jitter. They fall back to the origin, like the C++ Far Stack does for a float build of the library.
@(private = "file")
fixed_offset :: proc(kilometers: f32) -> f32 {
    return b3.IsDoublePrecision() ? kilometers : 0
}

@(private = "file")
precision_text :: proc() -> string {
    return "ON" if b3.IsDoublePrecision() else "OFF"
}

// ------------------------------------------------------------------------------------------------
// Far Stack
// ------------------------------------------------------------------------------------------------

@(private = "file") stack_offset_km: f32
@(private = "file") stack_column_count: int
@(private = "file") stack_top_body: b3.BodyId
@(private = "file") stack_base: b3.Pos

far_stack_create :: proc(ctx: ^b3o.SampleContext) {
    // Double precision opens at the dramatic offset, float opens at the origin so it is usable out of the box
    stack_offset_km = MAX_OFFSET if b3.IsDoublePrecision() else 0
    stack_column_count = 6

    if !ctx.restart {
        b3o.SetView(ctx, 0, 8, 16, {0, 2, 0})
    }

    far_stack_build(ctx)
}

@(private = "file")
far_stack_build :: proc(ctx: ^b3o.SampleContext) {
    base: b3.Pos = {1000 * stack_offset_km, 0, 0}
    stack_base = base
    ctx.camera.pivot = b3.OffsetPos(base, {0, 2, 0})
    b3o.CameraUpdate(&ctx.camera)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "ground"
    body_def.position = b3.OffsetPos(base, {0, -1, 0})
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    ground_hull: b3.BoxHull = b3.MakeBoxHull(12, 1, 12)
    // not ported: SetGroundShape (selection highlight of the ground shape)
    _ = b3.CreateHullShape(ground_id, shape_def, &ground_hull.base)

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
    box_def: b3.BodyDef = b3.DefaultBodyDef()
    box_def.type = .dynamicBody
    box_shape: b3.ShapeDef = b3.DefaultShapeDef()

    stack_top_body = b3.nullBodyId
    for i in 0 ..< stack_column_count {
        // A small alternating skew so a float build visibly drifts rather than balancing by luck.
        skew: f32 = 0.02 * (1 if i & 1 != 0 else -1)
        box_def.position = b3.OffsetPos(base, {skew, 0.5 + 1 * f32(i), 0})
        body: b3.BodyId = b3.CreateBody(ctx.world, box_def)
        _ = b3.CreateHullShape(body, box_shape, &box.base)
        stack_top_body = body
    }
}

@(private = "file")
far_stack_rebuild :: proc(ctx: ^b3o.SampleContext) {
    capacity: b3.Capacity
    b3o.SampleCreateWorld(ctx, &capacity)
    far_stack_build(ctx)
}

far_stack_controls :: proc(ctx: ^b3o.SampleContext) {
    presets: [5]f32 = {0, 10, 100, 1000, MAX_OFFSET}
    labels: [5]string = {"origin", "10km", "100km", "1000km", "10000km"}
    for i in 0 ..< 5 {
        if b3o.UiButton(ctx.ui, labels[i]) {
            stack_offset_km = presets[i]
            far_stack_rebuild(ctx)
        }
    }
}

far_stack_render :: proc(ctx: ^b3o.SampleContext) {
    // Height of the top box above the ground, measured in the offset's own frame. This holds steady at any offset under
    // double precision and drifts once float runs out of resolution.
    top: b3.Vec3 = b3o.PosToVec3(b3.Body_GetWorldCenter(stack_top_body) - stack_base)

    b3o.DrawTextLine(ctx, "double precision: %s", precision_text())
    b3o.DrawTextLine(ctx, "world offset: %.1f km", stack_offset_km)
    b3o.DrawTextLine(ctx, "top box height above ground: %.4f m", top.y)
}

// ------------------------------------------------------------------------------------------------
// Far Motion Lock
// ------------------------------------------------------------------------------------------------
// Motion lock joints on bodies far from the static ground body's center. The ground sits at the world origin and the locks sit at the
// offset, so each joint spans the whole distance.

LOCK_COUNT :: 4

@(private = "file") lock_offset_km: f32
@(private = "file") lock_step_index: int
@(private = "file") lock_body_ids: [LOCK_COUNT]b3.BodyId
@(private = "file") lock_start: [LOCK_COUNT]b3.Pos
@(private = "file") lock_axes: [LOCK_COUNT][3]bool
@(private = "file") lock_max_separation: [LOCK_COUNT]f32

far_lock_create :: proc(ctx: ^b3o.SampleContext) {
    lock_offset_km = MAX_OFFSET if b3.IsDoublePrecision() else 0

    if !ctx.restart {
        b3o.SetView(ctx, 0, 20, 30, {0, 0, 0})
    }

    far_lock_build(ctx)
}

@(private = "file")
far_lock_build :: proc(ctx: ^b3o.SampleContext) {
    // Every coordinate is an integer number of meters so the ground's float anchors are exact at 1e7
    offset: f32 = 1000 * lock_offset_km
    base: b3.Pos = {offset, offset, offset}
    ctx.camera.pivot = b3.OffsetPos(base, {0, -2, 0})
    b3o.CameraUpdate(&ctx.camera)


    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.enableSleep = false

    Preset :: struct {
        x, y, z, rotation: bool,
        local_anchor: b3.Vec3,
    }

    presets: [LOCK_COUNT]Preset = {
        {true, true, false, false, {0, 0, 0}},
        {false, true, false, false, {0, 0, 0}},
        {true, true, true, false, {0.5, 0.5, 0.5}},
        {false, false, true, true, {0, 0, 0}},
    }

    for i in 0 ..< LOCK_COUNT {
        anchor: b3.Pos = b3.OffsetPos(base, {-6 + 4 * f32(i), 0, 0})
        body_def.position = b3.OffsetPos(anchor, -presets[i].local_anchor)
        lock_body_ids[i] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(lock_body_ids[i], shape_def, &box.base)

        // vendor: no motion lock joint, the body motion locks hold the body center instead of the anchor (the corner anchor of "point at corner" now
        // lets the box spin about its center); the error is the drift of the center along the locked axes
        flags: b3o.MotionLockFlags = {linear_x = presets[i].x, linear_y = presets[i].y, linear_z = presets[i].z}
        if presets[i].rotation { flags.rotation = .SPIN_Z }
        b3o.LockMotion(ctx, lock_body_ids[i], flags)
        lock_start[i] = b3.Body_GetWorldCenter(lock_body_ids[i])
        lock_axes[i] = {presets[i].x, presets[i].y, presets[i].z}

        lock_max_separation[i] = 0
    }

    lock_step_index = 0
}

far_lock_controls :: proc(ctx: ^b3o.SampleContext) {
    presets: [4]f32 = {0, 10, 1000, MAX_OFFSET}
    labels: [4]string = {"origin", "10km", "1000km", "10000km"}
    for i in 0 ..< 4 {
        if b3o.UiButton(ctx.ui, labels[i]) {
            lock_offset_km = presets[i]
            capacity: b3.Capacity
            b3o.SampleCreateWorld(ctx, &capacity)
            far_lock_build(ctx)
        }
    }
}

far_lock_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !ctx.pause || ctx.single_step > 0 {
        // Bounded back and forth push along the free axes
        push: f32 = 2 * math.cos(f32(lock_step_index) / 60)
        for i in 0 ..< LOCK_COUNT {
            b3.Body_ApplyForceToCenter(lock_body_ids[i], {push, 0, -push}, true)
        }
        lock_step_index += 1
    }
}

far_lock_render :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< LOCK_COUNT {
        drift: b3.Vec3 = b3o.PosToVec3(b3.Body_GetWorldCenter(lock_body_ids[i]) - lock_start[i])
        separation: f32 = 0
        for axis in 0 ..< 3 {
            if lock_axes[i][axis] { separation += drift[axis] * drift[axis] }
        }
        lock_max_separation[i] = max(lock_max_separation[i], math.sqrt(separation))
    }

    b3o.DrawTextLine(ctx, "double precision: %s", precision_text())
    b3o.DrawTextLine(ctx, "locks %.0f km from the ground body center", lock_offset_km)

    names: [LOCK_COUNT]string = {"line", "plane", "point at corner", "planar"}
    for i in 0 ..< LOCK_COUNT {
        b3o.DrawTextLine(ctx, "%s: max lock error %.4f mm", names[i], 1000 * lock_max_separation[i])
    }
}

// ------------------------------------------------------------------------------------------------
// Far Pyramid
// ------------------------------------------------------------------------------------------------

@(private = "file") pyramid_offset_km: f32

far_pyramid_create :: proc(ctx: ^b3o.SampleContext) {
    pyramid_offset_km = fixed_offset(10000)
    base: b3.Pos = {1000 * pyramid_offset_km, 0, 0}

    if !ctx.restart {
        b3o.SetView(ctx, 40, -10, 60, b3.OffsetPos(base, {0, 20, 0}))
    }

    base_count: int = 40

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = b3.OffsetPos(base, {0, -1, 0})
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    ground_hull: b3.BoxHull = b3.MakeBoxHull(400, 1, 400)
    // not ported: SetGroundShape (selection highlight of the ground shape)
    _ = b3.CreateHullShape(ground_id, shape_def, &ground_hull.base)

    h: f32 = 0.5
    shift: f32 = h
    box: b3.BoxHull = b3.MakeBoxHull(h, h, h)
    shape_def.density = 100
    body_def.type = .dynamicBody
    for i in 0 ..< base_count {
        y: f32 = (2 * f32(i) + 1) * shift
        for j in i ..< base_count {
            x: f32 = (f32(i) + 1) * shift + 2 * f32(j - i) * shift - h * f32(base_count)
            body_def.position = b3.OffsetPos(base, {x, y, 0})
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, &box.base)
        }
    }
}

far_pyramid_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "double precision: %s", precision_text())
    b3o.DrawTextLine(ctx, "pyramid built %.0f km from the world origin", pyramid_offset_km)
}

// ------------------------------------------------------------------------------------------------
// Far Ragdolls
// ------------------------------------------------------------------------------------------------

RAGDOLL_COUNT :: 20

@(private = "file") ragdolls_ground_mesh: ^b3.MeshData
@(private = "file") ragdolls_humans: [RAGDOLL_COUNT]shared.Human
@(private = "file") ragdolls_offset_km: f32

far_ragdolls_create :: proc(ctx: ^b3o.SampleContext) {
    ragdolls_offset_km = fixed_offset(1000)
    base: b3.Pos = {1000 * ragdolls_offset_km, 0, 0}

    if !ctx.restart {
        b3o.SetView(ctx, 180, 30, 20, base)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = b3.OffsetPos(base, {0, -1, 0})
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    ragdolls_ground_mesh = b3.CreateGridMesh(20, 20, 1, 1, true)
    _ = b3.CreateMeshShape(ground_id, shape_def, ragdolls_ground_mesh, b3.Vec3_one)

    ragdolls_humans = {}
    for i in 0 ..< RAGDOLL_COUNT {
        offset: b3.Vec3 = {
            0.15 * (f32(i) - 0.5 * RAGDOLL_COUNT),
            2 + 0.25 * f32(i),
            0.15 * (0.5 * RAGDOLL_COUNT - f32(i)),
        }
        position: b3.Pos = b3.OffsetPos(base, offset)
        shared.CreateHuman(&ragdolls_humans[i], ctx.world, position, 10, 0.5, 0.7, i32(i), nil, false)
    }
}

far_ragdolls_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(ragdolls_ground_mesh)
    ragdolls_ground_mesh = nil
}

far_ragdolls_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "double precision: %s", precision_text())
    b3o.DrawTextLine(ctx, "%d ragdolls piled %.0f km from the world origin", RAGDOLL_COUNT, ragdolls_offset_km)
}

// ------------------------------------------------------------------------------------------------
// Far Mesh Drop
// ------------------------------------------------------------------------------------------------
// The Mesh Drop unit test, run 1000 km out in both x and z. Past 300 steps any body still moving trips the failure readout.

@(private = "file") mesh_drop_data: shared.StabilityMeshDropData
@(private = "file") mesh_drop_failed: bool
@(private = "file") mesh_drop_offset_km: f32

far_mesh_drop_create :: proc(ctx: ^b3o.SampleContext) {
    mesh_drop_offset_km = fixed_offset(1000)
    base: b3.Pos = {1000 * mesh_drop_offset_km, 0, 1000 * mesh_drop_offset_km}

    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 20, base)
        ctx.debug_draw.forceScale = 0.1
    }

    mesh_drop_data = shared.CreateStabilityMeshDrop(ctx.world, base)
    mesh_drop_failed = false
}

far_mesh_drop_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyStabilityMeshDrop(&mesh_drop_data)
}

far_mesh_drop_render :: proc(ctx: ^b3o.SampleContext) {
    // Once the pile should have settled, any remaining body motion means it did not come to rest far from the origin.
    if !mesh_drop_failed && ctx.step_count >= 300 {
        body_events: b3.BodyEvents = b3.World_GetBodyEvents(ctx.world)
        if body_events.moveCount > 0 {
            mesh_drop_failed = true
        }
    }

    b3o.DrawTextLine(ctx, "double precision: %s", precision_text())
    b3o.DrawTextLine(ctx, "mesh drop running %.0f km from the world origin", mesh_drop_offset_km)
    if mesh_drop_failed {
        b3o.DrawTextLine(ctx, "failed!")
    }
}
