// Port of box3d/samples/sample_issues.cpp (the registration and the small samples; the others are in the issues_*.odin files)
package box3d_sample_issues

import b3 "vendor:box3d"
import b3o "../.."

@(init)
register_issues :: proc "contextless" () {
    b3o.RegisterSample({category = "Issues", name = "Crash", create = crash_create, controls = crash_controls, destroy = crash_destroy})
    b3o.RegisterSample({category = "Issues", name = "Multiple Prismatic", create = multiple_prismatic_create})
    b3o.RegisterSample({category = "Issues", name = "Hull Crash", create = hull_crash_create, controls = hull_crash_controls, render = hull_crash_render, destroy = hull_crash_destroy})
    b3o.RegisterSample({category = "Issues", name = "Thin Slab Hull", create = thin_slab_create, controls = thin_slab_controls, render = thin_slab_render, destroy = thin_slab_destroy})
    b3o.RegisterSample({category = "Issues", name = "Convex Jitter", create = convex_jitter_create})
    b3o.RegisterSample({category = "Issues", name = "s&box mover", create = sbox_mover_create, render = sbox_mover_render, destroy = sbox_mover_destroy})
    b3o.RegisterSample({category = "Issues", name = "Capsule Mesh", create = capsule_mesh_create, destroy = capsule_mesh_destroy})
    b3o.RegisterSample({category = "Issues", name = "s&box Ghost Collisions", create = ghost_create, step = ghost_step, render = ghost_render, controls = ghost_controls, destroy = ghost_destroy})
    b3o.RegisterSample({category = "Issues", name = "GMod Wheel Stack", create = wheel_stack_create, render = wheel_stack_render, destroy = wheel_stack_destroy})
    b3o.RegisterSample({category = "Issues", name = "Restitution Overshoot", create = overshoot_create, render = overshoot_render})
    b3o.RegisterSample({category = "Issues", name = "Slide Twist Off Center Shape", create = slide_twist_create})
    b3o.RegisterSample({category = "Issues", name = "Huge Box", create = huge_box_create})
    b3o.RegisterSample({category = "Issues", name = "Heightfield", create = heightfield_create, destroy = heightfield_destroy})
    b3o.RegisterSample({category = "Issues", name = "Thin Wall Push Out", create = thin_wall_create, controls = thin_wall_controls, step = thin_wall_step, render = thin_wall_render})
    b3o.RegisterSample({category = "Issues", name = "Rolling Deck", create = rolling_deck_create, controls = rolling_deck_controls, step = rolling_deck_step, render = rolling_deck_render})
    b3o.RegisterSample({category = "Issues", name = "Turning Platform", create = turning_platform_create, controls = turning_platform_controls, step = turning_platform_step, render = turning_platform_render})
    b3o.RegisterSample({category = "Vehicle", name = "Raycast Vehicle", create = raycast_vehicle_create, controls = raycast_vehicle_controls, step = raycast_vehicle_step, render = raycast_vehicle_render, keyboard = raycast_vehicle_keyboard, destroy = raycast_vehicle_destroy})
    b3o.RegisterSample({category = "Issues", name = "Static Load", create = static_load_create, controls = static_load_controls, render = static_load_render, step = static_load_step})
    b3o.RegisterSample({category = "Issues", name = "Translation Locked Platform", create = locked_platform_create, render = locked_platform_render})
    b3o.RegisterSample({category = "Issues", name = "Bullet Thin Plate", create = bullet_plate_create, controls = bullet_plate_controls, render = bullet_plate_render, destroy = bullet_plate_destroy})
    b3o.RegisterSample({category = "Issues", name = "Bollard Twist Spring", create = bollard_create})
}

// ------------------------------------------------------------------------------------------------
// Crash
// ------------------------------------------------------------------------------------------------

@(private = "file") crash_body1: b3.BodyId
@(private = "file") crash_body2: b3.BodyId
@(private = "file") crash_grid_mesh: ^b3.MeshData

crash_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        crash_grid_mesh = b3.CreateGridMesh(20, 20, 2, 0, true)
        _ = b3.CreateMeshShape(ground_id, shape_def, crash_grid_mesh, b3.Vec3_one)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {2, 4, 0}
    crash_body1 = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
    _ = b3.CreateHullShape(crash_body1, shape_def, &box.base)

    body_def.position = {-2, 4, 0}
    crash_body2 = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(crash_body2, shape_def, &box.base)
}

crash_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(crash_grid_mesh)
    crash_grid_mesh = nil
}

crash_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiButton(ctx.ui, "Add Joint") {
        joint_def: b3.WeldJointDef = b3.DefaultWeldJointDef()
        joint_def.base.bodyIdA = crash_body1
        joint_def.base.bodyIdB = crash_body2
        _ = b3.CreateWeldJoint(ctx.world, joint_def)
    }
}

// ------------------------------------------------------------------------------------------------
// Multiple Prismatic
// ------------------------------------------------------------------------------------------------

multiple_prismatic_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 0, 25, {0, 5, 0})
    }

    ground_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, ground_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
    joint_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.localFrameA.p = {0, 0, 0}
    joint_def.base.localFrameB.p = {0, -0.6, 0}
    joint_def.base.drawScale = 2
    joint_def.base.constraintHertz = 240
    joint_def.lowerTranslation = -6
    joint_def.upperTranslation = 6
    joint_def.enableLimit = true

    for i in 0 ..< 6 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 0.6 + 1.2 * f32(i), 0}
        body_def.type = .dynamicBody
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        joint_def.base.bodyIdB = body_id
        _ = b3.CreatePrismaticJoint(ctx.world, joint_def)

        joint_def.base.bodyIdA = body_id
        joint_def.base.localFrameA.p = {0, 0.6, 0}
    }

    // huge mouse force
    ctx.mouse_force_scale = 1000000
}

// ------------------------------------------------------------------------------------------------
// Convex Jitter
// ------------------------------------------------------------------------------------------------

convex_jitter_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 10, {0, 2, 0})
    }

    b3o.AddGroundBox(ctx, 10)

    s: f32 = 0.01

    {
        b: b3.Vec3 = {-459.292877, 217.398331, 1.00115335}
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {s * b.x, s * b.z + 2, s * b.y}
        body_def.rotation = quaternion(x = 0, y = -0.707106769, z = 0, w = 0.707106769)
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        points: [16]b3.Vec3 = {
            {-44.8770714, -91.6598053, -1.92012548},
            {-92.5001831, 51.0151291, 15.8006573},
            {-91.0282211, -9.44371605, 15.6148796},
            {90.2375641, 77.3870087, 15.9356089},
            {-85.5353241, 91.3750992, -1.36629653},
            {88.9092178, -87.2975464, -1.86754704},
            {83.7932816, -89.8572235, 15.4168339},
            {87.0243988, 88.9776535, -1.32423306},
            {-91.6564941, -85.4949493, 15.3782759},
            {-90.2922516, -87.2074127, -1.92012548},
            {-87.2944870, 89.9510498, 15.9215889},
            {79.2338104, 89.9690781, 15.9724140},
            {-91.6744461, 81.0823212, -1.39959598},
            {90.3452759, -76.4459610, 15.4588966},
            {-87.4021912, -89.2263107, 15.3677588},
            {76.3258057, 92.0059967, 1.82873762},
        }
        for &p in points {
            p = {s * p.x, s * p.z, s * p.y}
        }

        hull: ^b3.HullData = b3.CreateHull(raw_data(points[:]), 16, 16)
        _ = b3.CreateHullShape(body_id, shape_def, hull)
        b3.DestroyHull(hull)
    }

    {
        b: b3.Vec3 = {-402.321838, 157.310364, 16.8169250}
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {s * b.x, s * b.z + 2, s * b.y}
        body_def.rotation = quaternion(x = 0, y = -0.00152086187, z = 0, w = 0.999998868)
        body_def.type = .dynamicBody

        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.rollingResistance = 0.1

        points: [18]b3.Vec3 = {
            {29.5000000, 17.1488495, 0.175081104},
            {29.5000000, -17.2990532, 0.125000000},
            {29.4840164, -17.3057766, 24.0200863},
            {29.4840164, 17.1648350, 24.1781254},
            {-29.1345520, 17.5529804, 0.125000000},
            {-29.1345520, 17.5529804, 23.7899799},
            {-29.1441040, 16.9679585, 24.3750000},
            {-29.1345520, -17.2990532, 24.3750000},
            {-29.1345520, -17.2990532, 0.175081253},
            {29.0720215, 17.5529785, 0.125000000},
            {29.0859070, 17.5629406, 23.8120594},
            {29.1401348, -17.2990532, 24.3750000},
            {29.1123581, 16.9722290, 24.4027710},
            {29.3944912, 17.2543602, 24.1206398},
            {-29.1345520, -17.2990532, 24.0759430},
            {-29.1345520, -16.9722252, 24.4027710},
            {29.1123619, -16.9722271, 24.4027729},
            {29.5000000, 17.3429642, 24.0000000},
        }
        for &p in points {
            p = {s * p.x, s * p.z, s * p.y}
        }

        hull: ^b3.HullData = b3.CreateHull(raw_data(points[:]), 18, 18)
        _ = b3.CreateHullShape(body_id, shape_def, hull)
        b3.DestroyHull(hull)
    }
}

// ------------------------------------------------------------------------------------------------
// Slide Twist Off Center Shape
// ------------------------------------------------------------------------------------------------

slide_twist_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -30, 17, 30, {0, 5, 0})
    }

    b3o.AddGroundBox(ctx, 50)

    orientation: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 20 * b3.DEG_TO_RAD)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    body_def.position = {0, 4, 0}
    body_def.rotation = orientation
    plane_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    plane: b3.BoxHull = b3.MakeBoxHull(10, 0.5, 10)
    shape_def.baseMaterial.friction = 0.6
    _ = b3.CreateHullShape(plane_body, shape_def, &plane.base)

    box_local_center: b3.Vec3 = {1, 0.5, 1}
    box_offset: b3.Vec3 = b3.RotateVector(orientation, box_local_center)

    body_def.type = .dynamicBody
    body_def.position = {-box_offset.x, 5 - box_offset.y, -box_offset.z}
    body_def.rotation = orientation
    box_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    m_box: b3.BoxHull = b3.MakeOffsetBoxHull(1, 0.5, 1, box_local_center)
    shape_def.baseMaterial.friction = 0.3
    _ = b3.CreateHullShape(box_body, shape_def, &m_box.base)

    b3.Body_SetAngularVelocity(box_body, 25 * b3.RotateVector(orientation, b3.Vec3_axisY))
}

// ------------------------------------------------------------------------------------------------
// Huge Box
// ------------------------------------------------------------------------------------------------

// Very large dynamic bodies have overflow when computing the inertia tensor.
huge_box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 25, 10, b3.Vec3_zero)
    }

    b3o.AddGroundBox(ctx, 400)

    a: f32 = 100

    cube: b3.BoxHull = b3.MakeCubeHull(a)
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "cube"
    body_def.type = .dynamicBody
    body_def.position = {0, a, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle({0, 0, 1}, 0.2)
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(body_id, shape_def, &cube.base)
}

// ------------------------------------------------------------------------------------------------
// Heightfield
// ------------------------------------------------------------------------------------------------

@(private = "file") heightfield_data: ^b3.HeightFieldData

// A tilted cylinder whose bounds cover more than 512 height field triangles
heightfield_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -90, 5, 50, {50, 10, 50})
    }

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    body_def: b3.BodyDef = b3.DefaultBodyDef()

    heightfield_data = b3.CreateGrid(100, 100, {1, 1, 1}, false)
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHeightFieldShape(ground_id, shape_def, heightfield_data)

    hull: ^b3.HullData = b3.CreateCylinder(20, 5, -10, 24)
    body_def.type = .dynamicBody
    body_def.position = {50, 20, 50}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, b3.PI / 4)
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(body_id, shape_def, hull)
    b3.DestroyHull(hull)
}

heightfield_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHeightField(heightfield_data)
    heightfield_data = nil
}

// ------------------------------------------------------------------------------------------------
// Thin Wall Push Out
// ------------------------------------------------------------------------------------------------
// Issue #135: the quasi static push out idiom, zero the velocity then step, drives a deeply overlapping body out through a thin static
// wall instead of back into the room. This is not a bug, it is how the separating axis works. Interior is -x, exterior is +x.

THIN_WALL_HALF_THICKNESS :: 0.1
THIN_WALL_HALF_HEIGHT :: 1.5
THIN_WALL_MOVER_HALF :: 0.5
THIN_WALL_TOLERANCE :: 0.01

@(private = "file") thin_wall_mover: b3.BodyId
@(private = "file") thin_wall_start_x: f32

thin_wall_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 15, 6, {0, THIN_WALL_HALF_HEIGHT, 0})
    }

    thin_wall_start_x = 0.2

    // Furniture is dragged into place, never dropped
    b3.World_SetGravity(ctx.world, b3.Vec3_zero)

    b3o.AddGroundBox(ctx, 20)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    body_def: b3.BodyDef = b3.DefaultBodyDef()

    body_def.name = "wall"
    body_def.position = {0, THIN_WALL_HALF_HEIGHT, 0}
    wall_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    wall: b3.BoxHull = b3.MakeBoxHull(THIN_WALL_HALF_THICKNESS, THIN_WALL_HALF_HEIGHT, 2)
    _ = b3.CreateHullShape(wall_id, shape_def, &wall.base)

    body_def.name = "mover"
    body_def.type = .dynamicBody
    body_def.position = {thin_wall_start_x, THIN_WALL_HALF_HEIGHT, 0}

    // Velocity is zeroed every step, so without this the mover falls asleep on the first one
    body_def.enableSleep = false

    thin_wall_mover = b3.CreateBody(ctx.world, body_def)

    mover: b3.BoxHull = b3.MakeBoxHull(THIN_WALL_MOVER_HALF, THIN_WALL_MOVER_HALF, THIN_WALL_MOVER_HALF)
    shape_def.baseMaterial.friction = 0
    _ = b3.CreateHullShape(thin_wall_mover, shape_def, &mover.base)

    // A room planner slides items on the floor plane and yaws them to face a wall
    _ = b3o.LockMotion(ctx, thin_wall_mover, {linear_y = true, rotation = .SPIN_Y})
}

@(private = "file")
thin_wall_place_mover :: proc() {
    b3.Body_SetTransform(thin_wall_mover, {thin_wall_start_x, THIN_WALL_HALF_HEIGHT, 0}, b3.Quat_identity)
    b3.Body_SetLinearVelocity(thin_wall_mover, b3.Vec3_zero)
    b3.Body_SetAngularVelocity(thin_wall_mover, b3.Vec3_zero)
}

thin_wall_controls :: proc(ctx: ^b3o.SampleContext) {
    // Anywhere past the wall mid plane tunnels out, even while the near face is far deeper
    changed: bool = b3o.UiSlider(ctx.ui, "Start X", &thin_wall_start_x, -0.6, 0.6)
    changed = b3o.UiButton(ctx.ui, "Reset Mover") || changed

    if changed {
        thin_wall_place_mover()
    }
}

thin_wall_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // The reported idiom. Zeroing the velocity leaves the penetration correction as the only thing that can move the body.
    b3.Body_SetLinearVelocity(thin_wall_mover, b3.Vec3_zero)
    b3.Body_SetAngularVelocity(thin_wall_mover, b3.Vec3_zero)
}

thin_wall_render :: proc(ctx: ^b3o.SampleContext) {
    interior_rest_x: f32 = -THIN_WALL_HALF_THICKNESS - THIN_WALL_MOVER_HALF
    exterior_rest_x: f32 = THIN_WALL_HALF_THICKNESS + THIN_WALL_MOVER_HALF

    lower: b3.Vec3 = {interior_rest_x - THIN_WALL_MOVER_HALF, THIN_WALL_HALF_HEIGHT - THIN_WALL_MOVER_HALF, -THIN_WALL_MOVER_HALF}
    upper: b3.Vec3 = {interior_rest_x + THIN_WALL_MOVER_HALF, THIN_WALL_HALF_HEIGHT + THIN_WALL_MOVER_HALF, THIN_WALL_MOVER_HALF}
    b3o.DrawAabb(lower, upper, b3o.MakeColor(.Lime))

    x: f32 = b3.Body_GetPosition(thin_wall_mover).x
    b3o.DrawTextLine(ctx, "start x         = %.3f m", thin_wall_start_x)
    b3o.DrawTextLine(ctx, "current x       = %.3f m", x)
    b3o.DrawTextLine(ctx, "interior rest x = %.3f m", interior_rest_x)

    if abs(x - exterior_rest_x) < THIN_WALL_TOLERANCE {
        b3o.DrawTextLine(ctx, "FAIL: mover pushed out of the room")
    } else if abs(x - interior_rest_x) < THIN_WALL_TOLERANCE {
        b3o.DrawTextLine(ctx, "PASS: mover pushed back into the room")
    } else {
        b3o.DrawTextLine(ctx, "relaxing ...")
    }
}

// ------------------------------------------------------------------------------------------------
// Translation Locked Platform
// ------------------------------------------------------------------------------------------------

LOCKED_PLATFORM_Y :: 2.0
LOCKED_PLATFORM_HALF_HEIGHT :: 0.05
LOCKED_PLATFORM_RADIUS :: 0.5

@(private = "file") locked_spheres: [2]b3.BodyId

locked_platform_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 10, 10, {0, 0.5, 0})
    }

    ctx.hertz = 50
    ctx.sub_steps = 4
    b3.World_SetGravity(ctx.world, {0, -20, 0})

    b3o.AddGroundBox(ctx, 20)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 2.5
    box: b3.BoxHull = b3.MakeBoxHull(2, LOCKED_PLATFORM_HALF_HEIGHT, 0.5)
    sphere: b3.Sphere = {b3.Vec3_zero, LOCKED_PLATFORM_RADIUS}

    for i in 0 ..< 2 {
        x: f32 = -3 if i == 0 else 3
        platform_def: b3.BodyDef = b3.DefaultBodyDef()
        platform_def.type = .staticBody if i == 0 else .dynamicBody
        platform_def.position = {x, LOCKED_PLATFORM_Y, 0}
        platform_def.gravityScale = 0
        platform_def.enableSleep = false
        platform_id: b3.BodyId = b3.CreateBody(ctx.world, platform_def)
        _ = b3.CreateHullShape(platform_id, shape_def, &box.base)

        if platform_def.type == .dynamicBody {
            _ = b3o.LockMotion(ctx, platform_id, {linear_x = true, linear_y = true, linear_z = true, rotation = .SPIN_Z})
        }

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {x, LOCKED_PLATFORM_Y + LOCKED_PLATFORM_HALF_HEIGHT + LOCKED_PLATFORM_RADIUS + 0.1, 0}
        body_def.enableSleep = false
        locked_spheres[i] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateSphereShape(locked_spheres[i], shape_def, &sphere)

        mass_data: b3.MassData = b3.Body_GetMassData(locked_spheres[i])
        for r in 0 ..< 3 {
            for c in 0 ..< 3 {
                mass_data.inertia[r, c] *= 10 / mass_data.mass
            }
        }
        mass_data.mass = 10
        b3.Body_SetMassData(locked_spheres[i], mass_data)
    }
}

@(private = "file")
locked_platform_gap :: proc(index: int) -> f32 {
    rest_y: f32 = LOCKED_PLATFORM_Y + LOCKED_PLATFORM_HALF_HEIGHT + LOCKED_PLATFORM_RADIUS
    return b3.Body_GetPosition(locked_spheres[index]).y - rest_y
}

locked_platform_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "10 kg spheres dropped onto 0.1 m thick platforms.")
    b3o.DrawTextLine(ctx, "Right platform: 1 kg, translation locked, rotation about Z free.")
    b3o.DrawTextLine(ctx, "Expected: both gaps settle near zero. Negative means penetration.")
    b3o.DrawTextLine(ctx, "Left  (static): gap = %.3f m", locked_platform_gap(0))
    b3o.DrawTextLine(ctx, "Right (locked): gap = %.3f m", locked_platform_gap(1))
}

// ------------------------------------------------------------------------------------------------
// Bullet Thin Plate
// ------------------------------------------------------------------------------------------------
// Issue #219: a small bullet sphere fired into a thin static plate at high speed must stay on the approach side. The near plate is a hull,
// the far plate a mesh. A sphere marked red has crossed its plate.

PLATE_Y :: 1.0
PLATE_HALF_THICKNESS :: 0.0125
PLATE_HALF_LENGTH :: 5.0
PLATE_HALF_WIDTH :: 0.5
PLATE_DROP_HEIGHT :: 2.0
PLATE_FIRE_INTERVAL :: 60

@(private = "file") plate_mesh: ^b3.MeshData
@(private = "file") plate_bullets: [2]b3.BodyId
@(private = "file") plate_shot_count: [2]int
@(private = "file") plate_cross_count: [2]int
@(private = "file") plate_crossed: [2]bool
@(private = "file") plate_steps_since_fire: int
@(private = "file") plate_fired_radius: f32
@(private = "file") plate_radius: f32
@(private = "file") plate_speed: f32
@(private = "file") plate_lateral_speed: f32
@(private = "file") plate_auto_fire: bool

bullet_plate_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 20, 6, {0, PLATE_Y, 0})
    }

    plate_steps_since_fire = 0
    plate_fired_radius = 0.01
    plate_radius = 0.01
    plate_speed = 300
    plate_lateral_speed = 30
    plate_auto_fire = true

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "hull plate"
    body_def.position = {0, PLATE_Y, -1}
    hull_plate_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    // Top face at the body origin
    offset: b3.Transform = b3.Transform_identity
    offset.p.y = -PLATE_HALF_THICKNESS
    hull: b3.BoxHull = b3.MakeTransformedBoxHull(PLATE_HALF_LENGTH, PLATE_HALF_THICKNESS, PLATE_HALF_WIDTH, offset)
    _ = b3.CreateHullShape(hull_plate_id, shape_def, &hull.base)

    body_def.name = "mesh plate"
    body_def.position = {0, PLATE_Y, 1}
    mesh_plate_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    plate_mesh = b3.CreateBoxMesh({0, -PLATE_HALF_THICKNESS, 0}, {PLATE_HALF_LENGTH, PLATE_HALF_THICKNESS, PLATE_HALF_WIDTH}, true)
    _ = b3.CreateMeshShape(mesh_plate_id, shape_def, plate_mesh, b3.Vec3_one)

    for i in 0 ..< 2 {
        plate_bullets[i] = b3.nullBodyId
        plate_shot_count[i] = 0
        plate_cross_count[i] = 0
        plate_crossed[i] = false
    }

    bullet_plate_fire(ctx)
}

bullet_plate_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(plate_mesh)
    plate_mesh = nil
}

@(private = "file")
bullet_plate_fire :: proc(ctx: ^b3o.SampleContext) {
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.isBullet = true
    body_def.enableSleep = false
    body_def.linearVelocity = {plate_lateral_speed, -plate_speed, 0}

    sphere: b3.Sphere = {b3.Vec3_zero, plate_radius}

    for i in 0 ..< 2 {
        if b3.IS_NON_NULL(plate_bullets[i]) {
            b3.DestroyBody(plate_bullets[i])
        }

        body_def.position = {-PLATE_HALF_LENGTH + 1, PLATE_Y + PLATE_DROP_HEIGHT, -1 if i == 0 else 1}
        plate_bullets[i] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateSphereShape(plate_bullets[i], shape_def, &sphere)

        plate_shot_count[i] += 1
        plate_crossed[i] = false
    }

    plate_fired_radius = plate_radius
    plate_steps_since_fire = 0
}

bullet_plate_controls :: proc(ctx: ^b3o.SampleContext) {
    _ = b3o.UiSlider(ctx.ui, "Radius (m)", &plate_radius, 0.005, 0.1)
    _ = b3o.UiSlider(ctx.ui, "Speed (m/s)", &plate_speed, 10, 1000)
    _ = b3o.UiSlider(ctx.ui, "Lateral (m/s)", &plate_lateral_speed, 0, 100)
    _ = b3o.UiCheckbox(ctx.ui, "Auto Fire", &plate_auto_fire)

    if b3o.UiButton(ctx.ui, "Fire") {
        bullet_plate_fire(ctx)
    }

    if b3o.UiButton(ctx.ui, "Clear Counts") {
        for i in 0 ..< 2 {
            plate_shot_count[i] = 0
            plate_cross_count[i] = 0
        }
    }
}

bullet_plate_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        plate_bottom: f32 = PLATE_Y - 2 * PLATE_HALF_THICKNESS
        for i in 0 ..< 2 {
            position: b3.Pos = b3.Body_GetPosition(plate_bullets[i])

            // A sphere that slid off the far end falls past the plate legitimately
            if !plate_crossed[i] && position.x < PLATE_HALF_LENGTH && position.y + plate_fired_radius < plate_bottom {
                plate_crossed[i] = true
                plate_cross_count[i] += 1
            }
        }

        plate_steps_since_fire += 1
        if plate_auto_fire && plate_steps_since_fire >= PLATE_FIRE_INTERVAL {
            bullet_plate_fire(ctx)
        }
    }

    names: [2]string = {"hull", "mesh"}
    for i in 0 ..< 2 {
        p: b3.Pos = b3.Body_GetPosition(plate_bullets[i])
        b3o.DrawPoint(p, 10, b3o.MakeColor(.Red if plate_crossed[i] else .Lime))

        b3o.DrawTextLine(ctx, "%s plate: %s, crossed %d of %d shots", names[i], "CROSSED" if plate_crossed[i] else "ok", plate_cross_count[i], plate_shot_count[i])
    }

    substep_time: f32 = 1 / (ctx.hertz * f32(ctx.sub_steps))
    b3o.DrawTextLine(ctx, "plate thickness %.3f m, travel per substep %.3f m", 2 * PLATE_HALF_THICKNESS, plate_speed * substep_time)
}

// ------------------------------------------------------------------------------------------------
// Bollard Twist Spring
// ------------------------------------------------------------------------------------------------

BOLLARD_MAX :: 40

// kept across restarts so the sliders take effect when the sample is restarted (the sliders are inside #if 0 in the C++ file)
@(private = "file") bollard_count_setting: i32 = 19
@(private = "file") bollard_hertz: f32 = 1.5
@(private = "file") bollard_damping_ratio: f32 = 0.3

bollard_create :: proc(ctx: ^b3o.SampleContext) {
    spacing: f32 = 1.8
    count: i32 = clamp(bollard_count_setting, 2, BOLLARD_MAX)
    first_x: f32 = -0.5 * spacing * f32(count - 1)

    if !ctx.restart {
        b3o.SetView(ctx, 20, 20, 0.9 * spacing * f32(count) + 10, {0, 0.5, 0})
    }

    // AddGroundBox( 0.5f * m_spacing * m_count + 12.0f ) is commented out in the C++ file

    anchor_def: b3.BodyDef = b3.DefaultBodyDef()
    anchor_id: b3.BodyId = b3.CreateBody(ctx.world, anchor_def)

    // The joint frame z-axis is the bollard's longitudinal axis. Rotate frame A so that z is world up.
    // The spring target rotation is identity, which means the bollard stands upright.
    frame_q: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -0.5 * b3.PI)

    // Capsule along the body z-axis, starting at the pivot.
    capsule: b3.Capsule = {{0, 0, 0}, {0, 0, 0.9}, 0.15}
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.5

    // The C++ loop runs for i < 1: only the first bollard exists
    for i in 0 ..< 1 {
        pivot: b3.Pos = {first_x + f32(i) * spacing, 0.15, 0}

        // 180 degrees at the first bollard down to 0 at the last. The spherical joint twist limit tops out at
        // 0.99 pi, so the pinned twist is capped just below 180.
        twist: f32 = 180 * (1 - f32(10) / f32(count - 1))
        twist_degrees: f32 = min(twist, 176)

        // twist about the bollard's own axis, applied in the body frame
        twist_q: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, b3.DEG_TO_RAD * twist_degrees)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.name = "bollard"
        body_def.position = pivot
        body_def.rotation = b3.MulQuat(frame_q, twist_q)
        bollard_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(bollard_id, shape_def, &capsule)

        joint_def: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
        joint_def.base.bodyIdA = anchor_id
        joint_def.base.bodyIdB = bollard_id
        joint_def.base.localFrameA.p = pivot
        joint_def.base.localFrameA.q = frame_q
        joint_def.base.drawScale = 0.3
        joint_def.enableSpring = true
        joint_def.hertz = bollard_hertz
        joint_def.dampingRatio = bollard_damping_ratio
        joint_def.targetRotation = b3.Quat_identity
        joint_def.enableTwistLimit = true
        joint_def.lowerTwistAngle = -b3.DEG_TO_RAD * twist_degrees
        joint_def.upperTwistAngle = b3.DEG_TO_RAD * twist_degrees
        _ = b3.CreateSphericalJoint(ctx.world, joint_def)
    }

    // not ported: CreateCar (never called in the C++ file), the #if 0 Step, DrawControls and Render
}
