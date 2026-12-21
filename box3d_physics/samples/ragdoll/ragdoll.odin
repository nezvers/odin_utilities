// Port of box3d/samples/sample_ragdoll.cpp
package box3d_sample_ragdoll

import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_ragdoll :: proc "contextless" () {
    b3o.RegisterSample({category = "Ragdoll", name = "Box", create = box_create, controls = box_controls})
    b3o.RegisterSample({category = "Ragdoll", name = "Mesh", create = mesh_create, controls = mesh_controls, destroy = mesh_destroy})
    b3o.RegisterSample({category = "Ragdoll", name = "Pile", create = pile_create, destroy = pile_destroy})
    b3o.RegisterSample({category = "Ragdoll", name = "Buoyancy", create = buoyancy_create, controls = buoyancy_controls, step = buoyancy_step, render = buoyancy_render})
    b3o.RegisterSample({category = "Ragdoll", name = "Incline", create = incline_create, step = incline_step, destroy = incline_destroy})
    // not ported: RagdollPose (inside #if 0 in the C++ file, it does not compile there either)
}

// m_isDebug of the C++ samples
when ODIN_DEBUG {
    PILE_COUNT :: 8
    BUOYANCY_GRID_SIZE :: 3
} else {
    PILE_COUNT :: 20
    BUOYANCY_GRID_SIZE :: 6
}
BUOYANCY_COUNT :: BUOYANCY_GRID_SIZE * BUOYANCY_GRID_SIZE
BUOYANCY_HALF_WIDTH :: 12.0
BUOYANCY_HEIGHT :: 4.0

// ------------------------------------------------------------------------------------------------
// Box
// ------------------------------------------------------------------------------------------------

@(private = "file") box_human: shared.Human
@(private = "file") box_friction_torque: f32
@(private = "file") box_hertz: f32
@(private = "file") box_damping_ratio: f32

box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 6, b3.Vec3_zero)
    }
    b3o.AddGroundBox(ctx, 20)

    box_friction_torque = 5
    box_hertz = 1
    box_damping_ratio = 0.7
    box_human = {}
    box_spawn(ctx)
}

@(private = "file")
box_spawn :: proc(ctx: ^b3o.SampleContext) {
    shared.CreateHuman(&box_human, ctx.world, {0, 2, 0}, box_friction_torque, box_hertz, box_damping_ratio, 1, nil, false)
}

box_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiSlider(ctx.ui, "Joint Friction", &box_friction_torque, 0, 20) {
        shared.Human_SetJointFrictionTorque(&box_human, box_friction_torque)
    }
    if b3o.UiSlider(ctx.ui, "Hertz", &box_hertz, 0, 20) {
        shared.Human_SetJointSpringHertz(&box_human, box_hertz)
    }
    if b3o.UiSlider(ctx.ui, "Damping", &box_damping_ratio, 0, 4) {
        shared.Human_SetJointDampingRatio(&box_human, box_damping_ratio)
    }
    if b3o.UiButton(ctx.ui, "Respawn") {
        shared.DestroyHuman(&box_human)
        box_spawn(ctx)
    }
}

// ------------------------------------------------------------------------------------------------
// Mesh
// ------------------------------------------------------------------------------------------------

@(private = "file") mesh_ground_mesh: ^b3.MeshData
@(private = "file") mesh_ground_id: b3.BodyId
@(private = "file") mesh_human: shared.Human
@(private = "file") mesh_friction_torque: f32
@(private = "file") mesh_hertz: f32
@(private = "file") mesh_damping_ratio: f32

mesh_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 6, b3.Vec3_zero)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    mesh_ground_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    mesh_ground_mesh = b3.CreateGridMesh(20, 20, 2, 2, true)
    _ = b3.CreateMeshShape(mesh_ground_id, shape_def, mesh_ground_mesh, b3.Vec3_one)

    // four walls: position and half extents
    Wall :: struct {
        p: b3.Vec3,
        hx, hy, hz: f32,
    }
    walls: [4]Wall = {
        {{0, 5, -20}, 20, 5, 0.1},
        {{0, 5, 20}, 20, 5, 0.1},
        {{-20, 5, 0}, 0.1, 5, 20},
        {{20, 5, 0}, 0.1, 5, 20},
    }
    for wall in walls {
        transform: b3.Transform
        transform.p = wall.p
        transform.q = b3.Quat_identity
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(wall.hx, wall.hy, wall.hz, transform)
        wall_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(mesh_ground_id, wall_def, &wall_box.base)
    }

    mesh_friction_torque = 5
    mesh_hertz = 2
    mesh_damping_ratio = 0.7
    mesh_human = {}
    mesh_spawn(ctx)
}

mesh_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(mesh_ground_mesh)
    mesh_ground_mesh = nil
}

@(private = "file")
mesh_spawn :: proc(ctx: ^b3o.SampleContext) {
    shared.CreateHuman(&mesh_human, ctx.world, {0, 1, 0}, mesh_friction_torque, mesh_hertz, mesh_damping_ratio, 1, nil, false)
    shared.Human_CreateParallelAnchors(&mesh_human, ctx.world)
}

mesh_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiSlider(ctx.ui, "Joint Friction", &mesh_friction_torque, 0, 20) {
        shared.Human_SetJointFrictionTorque(&mesh_human, mesh_friction_torque)
    }
    if b3o.UiSlider(ctx.ui, "Hertz", &mesh_hertz, 0, 20) {
        shared.Human_SetJointSpringHertz(&mesh_human, mesh_hertz)
    }
    if b3o.UiSlider(ctx.ui, "Damping", &mesh_damping_ratio, 0, 4) {
        shared.Human_SetJointDampingRatio(&mesh_human, mesh_damping_ratio)
    }
    if b3o.UiButton(ctx.ui, "Respawn") {
        shared.DestroyHuman(&mesh_human)
        mesh_spawn(ctx)
    }
}

// ------------------------------------------------------------------------------------------------
// Pile
// ------------------------------------------------------------------------------------------------

@(private = "file") pile_ground_mesh: ^b3.MeshData
@(private = "file") pile_humans: [PILE_COUNT]shared.Human

pile_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 180, 30, 20, b3.Vec3_zero)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, -1, 0}
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    pile_ground_mesh = b3.CreateGridMesh(20, 20, 1, 1, true)
    _ = b3.CreateMeshShape(ground_id, shape_def, pile_ground_mesh, b3.Vec3_one)

    // g_randomSeed = 42
    rng: b3o.Rng = b3o.RngInit(42)
    a: f32 = 0.1 * f32(PILE_COUNT)
    lower: b3.Vec3 = {-a, -a, -a}
    upper: b3.Vec3 = {a, a, a}
    pile_humans = {}
    for i in 0 ..< PILE_COUNT {
        offset: b3.Vec3 = b3o.RngVec3(&rng, lower, upper)
        position: b3.Pos = {offset.x, 2, offset.z}
        shared.CreateHuman(&pile_humans[i], ctx.world, position, 10, 0.5, 0.7, i32(i), nil, false)
    }
}

pile_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(pile_ground_mesh)
    pile_ground_mesh = nil
}

// ------------------------------------------------------------------------------------------------
// Buoyancy
// ------------------------------------------------------------------------------------------------

@(private = "file") buoyancy_humans: [BUOYANCY_COUNT]shared.Human
@(private = "file") buoyancy_water_level: f32
@(private = "file") buoyancy_water_density: f32
@(private = "file") buoyancy_current: f32
@(private = "file") buoyancy_linear_drag: f32
@(private = "file") buoyancy_angular_drag: f32
@(private = "file") buoyancy_spin: f32
@(private = "file") buoyancy_wake: bool

buoyancy_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 30, 26, {0, 2, 0})
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        thickness: f32 = 0.25
        outer: f32 = BUOYANCY_HALF_WIDTH + thickness
        half_height: f32 = 0.5 * BUOYANCY_HEIGHT

        floor: b3.BoxHull = b3.MakeOffsetBoxHull(outer, thickness, outer, {0, -thickness, 0})
        // not ported: SetGroundShape (selection highlight of the ground shape)
        _ = b3.CreateHullShape(ground_id, shape_def, &floor.base)

        wall: b3.BoxHull = b3.MakeOffsetBoxHull(thickness, half_height, outer, {outer, half_height, 0})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
        wall = b3.MakeOffsetBoxHull(thickness, half_height, outer, {-outer, half_height, 0})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
        wall = b3.MakeOffsetBoxHull(outer, half_height, thickness, {0, half_height, outer})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
        wall = b3.MakeOffsetBoxHull(outer, half_height, thickness, {0, half_height, -outer})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
    }

    // Human tissue is close to the density of water
    buoyancy_water_level = 3
    buoyancy_water_density = 1200
    buoyancy_current = 0
    buoyancy_linear_drag = 4
    buoyancy_angular_drag = 4
    buoyancy_spin = 10
    buoyancy_wake = true
    buoyancy_humans = {}

    buoyancy_spawn(ctx)
}

@(private = "file")
buoyancy_spawn :: proc(ctx: ^b3o.SampleContext) {
    spacing: f32 = 2 * BUOYANCY_HALF_WIDTH / BUOYANCY_GRID_SIZE
    start: f32 = -BUOYANCY_HALF_WIDTH + 0.5 * spacing
    jitter: f32 = 0.25 * spacing

    for i in 0 ..< BUOYANCY_GRID_SIZE {
        for j in 0 ..< BUOYANCY_GRID_SIZE {
            index: int = BUOYANCY_GRID_SIZE * i + j
            // argument order of the C++ initializer list: x, y, z
            x: f32 = start + spacing * f32(i) + b3o.RandomFloatRange(-jitter, jitter)
            y: f32 = buoyancy_water_level + b3o.RandomFloatRange(1, 4)
            z: f32 = start + spacing * f32(j) + b3o.RandomFloatRange(-jitter, jitter)
            position: b3.Pos = {x, y, z}

            shared.CreateHuman(&buoyancy_humans[index], ctx.world, position, 5, 1, 0.7, i32(index + 1), nil, false)
            shared.Human_ApplyRandomAngularImpulse(&buoyancy_humans[index], buoyancy_spin)
        }
    }

    buoyancy_wake = true
}

buoyancy_controls :: proc(ctx: ^b3o.SampleContext) {
    // Calm water lets ragdolls sleep, so changing the water wakes them
    if b3o.UiSlider(ctx.ui, "Level", &buoyancy_water_level, 0, 0.75 * BUOYANCY_HEIGHT) {
        buoyancy_wake = true
    }
    if b3o.UiSlider(ctx.ui, "Density", &buoyancy_water_density, 0, 2000) {
        buoyancy_wake = true
    }
    if b3o.UiSlider(ctx.ui, "Current", &buoyancy_current, -5, 5) {
        buoyancy_wake = true
    }
    b3o.UiSlider(ctx.ui, "Linear Drag", &buoyancy_linear_drag, 0, 5)
    b3o.UiSlider(ctx.ui, "Angular Drag", &buoyancy_angular_drag, 0, 5)
    b3o.UiSlider(ctx.ui, "Spin", &buoyancy_spin, 0, 50)

    if b3o.UiButton(ctx.ui, "Respawn") {
        for &human in buoyancy_humans {
            shared.DestroyHuman(&human)
        }
        buoyancy_spawn(ctx)
    }
}

buoyancy_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !ctx.pause || ctx.single_step > 0 {
        water_position: b3.Pos = {0, buoyancy_water_level, 0}
        current: b3.Vec3 = {buoyancy_current, 0, 0}

        for &human in buoyancy_humans {
            for j in 0 ..< shared.BONE_COUNT {
                shape_ids: [4]b3.ShapeId
                count: i32 = b3.Body_GetShapes(human.bones[j].bodyId, raw_data(shape_ids[:]), 4)
                for k in 0 ..< int(count) {
                    b3.Shape_ApplyBuoyancy(shape_ids[k], b3.Vec3_axisY, water_position, buoyancy_water_density, current,
                                           buoyancy_linear_drag, buoyancy_angular_drag, buoyancy_wake)
                }
            }
        }

        buoyancy_wake = false
    }
}

buoyancy_render :: proc(ctx: ^b3o.SampleContext) {
    center: b3.Pos = {0, buoyancy_water_level, 0}
    b3o.DrawGrid(center, b3.Vec3_axisY, BUOYANCY_HALF_WIDTH, 20, b3o.MakeColorAlpha(.DodgerBlue, 0.6))
}

// ------------------------------------------------------------------------------------------------
// Incline
// ------------------------------------------------------------------------------------------------

@(private = "file") incline_ground_mesh: ^b3.MeshData
@(private = "file") incline_human: shared.Human
@(private = "file") incline_time: f32
@(private = "file") incline_motorized: bool

incline_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -20, 30, 25, b3.Vec3_zero)
    }

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    incline_ground_mesh = b3.CreateGridMesh(4, 4, 2, 1, true)

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-10, 2, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, -0.2 * b3.PI)
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateMeshShape(ground_id, shape_def, incline_ground_mesh, b3.Vec3_one)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 0, 0}
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        scale: b3.Vec3 = {4, 4, 4}
        _ = b3.CreateMeshShape(ground_id, shape_def, incline_ground_mesh, scale)
    }

    incline_human = {}
    shared.CreateHuman(&incline_human, ctx.world, {-12, 6, 0}, 10, 2, 0.7, 1, nil, false)
    incline_time = 0
    incline_motorized = true
}

incline_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(incline_ground_mesh)
    incline_ground_mesh = nil
}

incline_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if incline_time > 2 && incline_motorized {
        shared.Human_SetJointFrictionTorque(&incline_human, 0.5)
        shared.Human_SetJointSpringHertz(&incline_human, 0.5)
        incline_motorized = false
    }

    incline_time += ctx.hertz > 0 ? 1 / ctx.hertz : 0
}
