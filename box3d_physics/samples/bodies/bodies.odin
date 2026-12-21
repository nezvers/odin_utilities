// Port of box3d/samples/sample_bodies.cpp
package box3d_sample_bodies

import "core:math"
import b3 "../../box3d"
import b3o "../.."

FLT_EPSILON :: 1.1920929e-7

@(init)
register_bodies :: proc "contextless" () {
    b3o.RegisterSample({category = "Bodies", name = "Body Type", create = body_type_create, controls = body_type_controls, step = body_type_step})
    b3o.RegisterSample({category = "Bodies", name = "Spinning Book", create = spinning_books_create})
    b3o.RegisterSample({category = "Bodies", name = "Gyroscopic Torque", create = gyro_torque_create, render = gyro_torque_render})
    b3o.RegisterSample({category = "Bodies", name = "Gyroscopic Precession", create = precession_create, render = precession_render})
    b3o.RegisterSample({category = "Bodies", name = "Spinning Capsule", create = spinning_capsule_create, controls = spinning_capsule_controls, render = spinning_capsule_render})
    b3o.RegisterSample({category = "Bodies", name = "Weeble", create = weeble_create, controls = weeble_controls, render = weeble_render})
    b3o.RegisterSample({category = "Bodies", name = "Disable", create = disable_create, controls = disable_controls, step = disable_step})
    b3o.RegisterSample({category = "Bodies", name = "Cast", custom_mouse = true, create = body_cast_create, destroy = body_cast_destroy, mouse_down = body_cast_mouse_down, mouse_up = body_cast_mouse_up, mouse_move = body_cast_mouse_move, render = body_cast_render})
    b3o.RegisterSample({category = "Bodies", name = "Kinematic", create = kinematic_create, step = kinematic_step, custom_step = true})
    b3o.RegisterSample({category = "Bodies", name = "Fixed Rotation", create = fixed_rotation_create})
    b3o.RegisterSample({category = "Bodies", name = "Class Ring", create = class_ring_create, step = class_ring_step, custom_step = true})
    b3o.RegisterSample({category = "Bodies", name = "Offset Kinematic", create = offset_kinematic_create})
}

// ------------------------------------------------------------------------------------------------
// Body Type
// ------------------------------------------------------------------------------------------------

@(private="file") body_type_attachment_id: b3.BodyId
@(private="file") body_type_second_attachment_id: b3.BodyId
@(private="file") body_type_platform_id: b3.BodyId
@(private="file") body_type_second_payload_id: b3.BodyId
@(private="file") body_type_touching_body_id: b3.BodyId
@(private="file") body_type_floating_body_id: b3.BodyId
@(private="file") body_type_type: b3.BodyType
@(private="file") body_type_radio: i32 // the radio buttons work on an i32 mirror of body_type_type
@(private="file") body_type_speed: f32
@(private="file") body_type_is_enabled: bool

body_type_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 30, {0, 1.5, 0})
    }

    body_type_type = .dynamicBody
    body_type_radio = i32(body_type_type)
    body_type_is_enabled = true

    ground_id: b3.BodyId = b3o.AddGroundBox(ctx, 20)

    // Define attachment
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-2, 3, 0}
        body_def.name = "attach1"
        body_type_attachment_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(0.5, 2, 0.5)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 1
        _ = b3.CreateHullShape(body_type_attachment_id, shape_def, &box.base)
    }

    // Define second attachment
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = body_type_type
        body_def.isEnabled = body_type_is_enabled
        body_def.position = {3, 3, 0}
        body_def.name = "attach2"
        body_type_second_attachment_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(0.5, 2, 0.5)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 1
        _ = b3.CreateHullShape(body_type_second_attachment_id, shape_def, &box.base)
    }

    // Define platform
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = body_type_type
        body_def.isEnabled = body_type_is_enabled
        body_def.position = {-4, 5, 0}
        body_def.name = "platform"
        body_type_platform_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeTransformedBoxHull(0.5, 4, 0.5, {{4, 0, 0}, b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.5 * b3.PI)})

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 2
        _ = b3.CreateHullShape(body_type_platform_id, shape_def, &box.base)

        revolute_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        pivot: b3.Pos = {-2, 5, 0}
        revolute_def.base.bodyIdA = body_type_attachment_id
        revolute_def.base.bodyIdB = body_type_platform_id
        revolute_def.base.localFrameA.p = b3.Body_GetLocalPoint(body_type_attachment_id, pivot)
        revolute_def.base.localFrameB.p = b3.Body_GetLocalPoint(body_type_platform_id, pivot)
        revolute_def.maxMotorTorque = 50
        revolute_def.enableMotor = true
        _ = b3.CreateRevoluteJoint(ctx.world, revolute_def)

        pivot = {3, 5, 0}
        revolute_def.base.bodyIdA = body_type_second_attachment_id
        revolute_def.base.bodyIdB = body_type_platform_id
        revolute_def.base.localFrameA.p = b3.Body_GetLocalPoint(body_type_second_attachment_id, pivot)
        revolute_def.base.localFrameB.p = b3.Body_GetLocalPoint(body_type_platform_id, pivot)
        revolute_def.maxMotorTorque = 50
        revolute_def.enableMotor = true
        _ = b3.CreateRevoluteJoint(ctx.world, revolute_def)

        prismatic_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
        anchor: b3.Pos = {0, 5, 0}
        prismatic_def.base.bodyIdA = ground_id
        prismatic_def.base.bodyIdB = body_type_platform_id
        prismatic_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, anchor)
        prismatic_def.base.localFrameB.p = b3.Body_GetLocalPoint(body_type_platform_id, anchor)
        prismatic_def.maxMotorForce = 1000
        prismatic_def.motorSpeed = 0
        prismatic_def.enableMotor = true
        prismatic_def.lowerTranslation = -10
        prismatic_def.upperTranslation = 10
        prismatic_def.enableLimit = true
        _ = b3.CreatePrismaticJoint(ctx.world, prismatic_def)

        body_type_speed = 3
    }

    // Create a payload
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-3, 8, 0}
        body_def.name = "crate1"
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(0.75, 0.75, 0.75)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 2
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }

    // Create a second payload
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = body_type_type
        body_def.isEnabled = body_type_is_enabled
        body_def.position = {2, 8, 0}
        body_def.name = "crate2"
        body_type_second_payload_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(0.75, 0.75, 0.75)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 2
        _ = b3.CreateHullShape(body_type_second_payload_id, shape_def, &box.base)
    }

    // Create a separate body on the ground
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = body_type_type
        body_def.isEnabled = body_type_is_enabled
        body_def.position = {8, 0.2, 0}
        body_def.name = "debris"
        body_type_touching_body_id = b3.CreateBody(ctx.world, body_def)

        capsule: b3.Capsule = {{0, 0, 0}, {1, 0, 0}, 0.25}

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 2
        _ = b3.CreateCapsuleShape(body_type_touching_body_id, shape_def, &capsule)
    }

    // Create a separate floating body
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = body_type_type
        body_def.isEnabled = body_type_is_enabled
        body_def.position = {-8, 12, 0}
        body_def.gravityScale = 0
        body_def.name = "floater"
        body_type_floating_body_id = b3.CreateBody(ctx.world, body_def)

        sphere: b3.Sphere = {{0, 0.5, 0}, 0.25}

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 2
        _ = b3.CreateSphereShape(body_type_floating_body_id, shape_def, &sphere)
    }
}

body_type_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiRadio(ctx.ui, "Static", &body_type_radio, i32(b3.BodyType.staticBody)) {
        body_type_type = .staticBody
        b3.Body_SetType(body_type_platform_id, .staticBody)
        b3.Body_SetType(body_type_second_attachment_id, .staticBody)
        b3.Body_SetType(body_type_second_payload_id, .staticBody)
        b3.Body_SetType(body_type_touching_body_id, .staticBody)
        b3.Body_SetType(body_type_floating_body_id, .staticBody)
    }

    if b3o.UiRadio(ctx.ui, "Kinematic", &body_type_radio, i32(b3.BodyType.kinematicBody)) {
        body_type_type = .kinematicBody
        b3.Body_SetType(body_type_platform_id, .kinematicBody)
        b3.Body_SetLinearVelocity(body_type_platform_id, {-body_type_speed, 0, 0})
        b3.Body_SetAngularVelocity(body_type_platform_id, b3.Vec3_zero)

        b3.Body_SetType(body_type_second_attachment_id, .kinematicBody)
        b3.Body_SetLinearVelocity(body_type_second_attachment_id, b3.Vec3_zero)
        b3.Body_SetAngularVelocity(body_type_second_attachment_id, b3.Vec3_zero)

        b3.Body_SetType(body_type_second_payload_id, .kinematicBody)
        b3.Body_SetType(body_type_touching_body_id, .kinematicBody)
        b3.Body_SetType(body_type_floating_body_id, .kinematicBody)
    }

    if b3o.UiRadio(ctx.ui, "Dynamic", &body_type_radio, i32(b3.BodyType.dynamicBody)) {
        body_type_type = .dynamicBody
        b3.Body_SetType(body_type_platform_id, .dynamicBody)
        b3.Body_SetType(body_type_second_attachment_id, .dynamicBody)
        b3.Body_SetType(body_type_second_payload_id, .dynamicBody)
        b3.Body_SetType(body_type_touching_body_id, .dynamicBody)
        b3.Body_SetType(body_type_floating_body_id, .dynamicBody)
    }

    if b3o.UiCheckbox(ctx.ui, "Enable", &body_type_is_enabled) {
        if body_type_is_enabled {
            b3.Body_Enable(body_type_attachment_id)
            b3.Body_Enable(body_type_second_payload_id)
            b3.Body_Enable(body_type_floating_body_id)
        } else {
            b3.Body_Disable(body_type_attachment_id)
            b3.Body_Disable(body_type_second_payload_id)
            b3.Body_Disable(body_type_floating_body_id)
        }
    }
}

body_type_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // Drive the kinematic body.
    if body_type_type == .kinematicBody {
        p: b3.Pos = b3.Body_GetPosition(body_type_platform_id)
        v: b3.Vec3 = b3.Body_GetLinearVelocity(body_type_platform_id)

        if (p.x < -14 && v.x < 0) || (p.x > 6 && v.x > 0) {
            v.x = -v.x
            b3.Body_SetLinearVelocity(body_type_platform_id, v)
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Spinning Book
// ------------------------------------------------------------------------------------------------

spinning_books_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 10, {0, 1, 0})
    }
    b3o.AddGroundBox(ctx, 10)

    box: b3.BoxHull = b3.MakeBoxHull(0.35, 0.08, 0.5)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.gravityScale = 0

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    body_def.position = {-2, 2, 0}
    body_def.angularVelocity = {5, 0.01, 0.01}
    body1: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(body1, shape_def, &box.base)

    body_def.position = {0, 2, 0}
    body_def.angularVelocity = {0.01, 5, 0.01}
    body2: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(body2, shape_def, &box.base)

    body_def.position = {2, 2, 0}
    body_def.angularVelocity = {0.01, 0.01, -5}
    body3: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(body3, shape_def, &box.base)
}

// ------------------------------------------------------------------------------------------------
// Gyroscopic Torque (Dzhanibekov effect)
// ------------------------------------------------------------------------------------------------

@(private="file") gyro_torque_body_id: b3.BodyId

gyro_torque_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 20, 4, {0, 2, 0})
    }
    b3o.AddGroundBox(ctx, 20)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 2, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -0.5 * b3.PI)
    body_def.gravityScale = 0
    gyro_torque_body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.updateBodyMass = false
    cylinder: ^b3.HullData = b3.CreateCylinder(0.6, 0.15, 0, 32)
    box: b3.BoxHull = b3.MakeBoxHull(1, 0.05, 0.1)
    _ = b3.CreateHullShape(gyro_torque_body_id, shape_def, cylinder)
    _ = b3.CreateHullShape(gyro_torque_body_id, shape_def, &box.base)
    b3.Body_ApplyMassFromShapes(gyro_torque_body_id)

    // Set the angular velocity after creating the shapes and the local center of mass is fixed.
    b3.Body_SetAngularVelocity(gyro_torque_body_id, {0.01, 0.01, 10})

    b3.DestroyHull(cylinder)
}

gyro_torque_render :: proc(ctx: ^b3o.SampleContext) {
    c: b3.Pos = b3.Body_GetWorldCenter(gyro_torque_body_id)
    b3o.DrawTextLine(ctx, "center %.3g %.3g %.3g", c.x, c.y, c.z)
}

// ------------------------------------------------------------------------------------------------
// Gyroscopic Precession: spinning tops ported from PEEL. The first top carries a diagnostic that compares the measured precession
// rate against the classical heavy top solution.
// ------------------------------------------------------------------------------------------------

@(private="file") precession_top_id: b3.BodyId
@(private="file") precession_mass: f32
@(private="file") precession_gravity: f32
@(private="file") precession_pivot_distance: f32
@(private="file") precession_spin_inertia: f32
@(private="file") precession_transverse_inertia: f32
@(private="file") precession_azimuth: f32
@(private="file") precession_actual_angle: f32
@(private="file") precession_expected_angle: f32
@(private="file") precession_elapsed: f32
@(private="file") precession_ground_time: f32
@(private="file") precession_rate: f32
@(private="file") precession_measuring: bool

precession_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 40, 30, 75, {0, 2, 0})
    }
    b3o.AddGroundBox(ctx, 40)

    // Top shape: a wide n-gon rim up top and a point at the origin, so it balances on its tip.
    NUM_SEGS :: 7
    R :: 2.0
    H :: 2.0
    hull_points: [NUM_SEGS + 1]b3.Vec3
    dphi: f32 = 2 * b3.PI / NUM_SEGS
    for i in 0 ..< NUM_SEGS {
        hull_points[i] = {R * math.cos(f32(i) * dphi), H, R * math.sin(f32(i) * dphi)}
    }
    hull_points[NUM_SEGS] = b3.Vec3_zero
    hull: ^b3.HullData = b3.CreateHull(raw_data(hull_points[:]), NUM_SEGS + 1, NUM_SEGS + 1)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.1

    // Tilt the top, then spin it about its own symmetry axis. Gravity does the rest.
    rotation: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 15 * b3.PI / 180)
    angular_velocity: b3.Vec3 = b3.RotateVector(rotation, {0, 75, 0})

    COUNT :: 8
    SEPARATION :: 6.0
    for x in 0 ..< COUNT {
        for z in 0 ..< COUNT {
            body_def: b3.BodyDef = b3.DefaultBodyDef()
            body_def.type = .dynamicBody
            body_def.position = {f32(x - COUNT / 2) * SEPARATION, H, f32(z - COUNT / 2) * SEPARATION}
            body_def.rotation = rotation

            // The spin rate exceeds the default cap, so bypass it as the test intends.
            body_def.allowFastRotation = true

            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, hull)

            b3.Body_SetAngularVelocity(body_id, angular_velocity)

            if x == 0 && z == 0 {
                precession_top_id = body_id
            }
        }
    }

    b3.DestroyHull(hull)

    // Mass properties of the measured top. The tip sits at the body origin, so the pivot distance is
    // just the height of the center of mass, and the symmetry axis is the local up axis.
    mass_data: b3.MassData = b3.Body_GetMassData(precession_top_id)
    precession_mass = mass_data.mass
    precession_pivot_distance = mass_data.center.y
    precession_spin_inertia = mass_data.inertia[1, 1]

    // Transverse inertia belongs about the pivot, not the center of mass
    transverse: f32 = 0.5 * (mass_data.inertia[0, 0] + mass_data.inertia[2, 2])
    precession_transverse_inertia = transverse + precession_mass * precession_pivot_distance * precession_pivot_distance

    precession_gravity = b3.Length(b3.World_GetGravity(ctx.world))

    precession_azimuth = 0
    precession_actual_angle = 0
    precession_expected_angle = 0
    precession_elapsed = 0
    precession_ground_time = 0
    precession_rate = 0
    precession_measuring = false
}

// Steady precession rate of a heavy symmetric top about the vertical. The slow root of
// I1 * W^2 * cos(tilt) - I3 * spin * W + M * g * d = 0. Goldstein 5.7.
// Collapses to torque over spin momentum for a fast top.
@(private="file")
precession_expected_rate :: proc(spin, cos_tilt: f32) -> f32 {
    momentum: f32 = precession_spin_inertia * spin
    torque: f32 = precession_mass * precession_gravity * precession_pivot_distance
    if momentum <= FLT_EPSILON {
        return 0
    }

    a: f32 = precession_transverse_inertia * cos_tilt
    discriminant: f32 = momentum * momentum - 4 * a * torque
    if a <= FLT_EPSILON || discriminant < 0 {
        // Axis at or past horizontal, or spinning too slowly to precess steadily
        return torque / momentum
    }

    return (momentum - math.sqrt(discriminant)) / (2 * a)
}

precession_render :: proc(ctx: ^b3o.SampleContext) {
    if !b3.Body_IsAwake(precession_top_id) {
        b3o.DrawTextLine(ctx, "top is sleeping")
        return
    }

    tip: b3.Pos = b3.Body_GetPosition(precession_top_id)
    quat: b3.Quat = b3.Body_GetRotation(precession_top_id)
    axis: b3.Vec3 = b3.RotateVector(quat, b3.Vec3_axisY)
    omega: b3.Vec3 = b3.Body_GetAngularVelocity(precession_top_id)
    spin: f32 = b3.Dot(omega, axis)
    cos_tilt: f32 = clamp(axis.y, -1, 1)
    expected: f32 = precession_expected_rate(spin, cos_tilt)

    if ctx.did_step {
        time_step: f32 = 1.0 / ctx.hertz

        // Gravity exerts no torque about the center of mass while the top is airborne, so the pivot
        // solution only applies once the tip lands. Give the landing impulse time to wash out too,
        // otherwise it biases the average for the rest of the run.
        if tip.y < 0.05 {
            precession_ground_time += time_step
        }

        if !precession_measuring {
            if precession_ground_time > 0.5 {
                precession_measuring = true
                precession_azimuth = b3.Atan2(-axis.z, axis.x)
            }
        } else {
            // Right handed angle of the symmetry axis about the world up axis
            azimuth: f32 = b3.Atan2(-axis.z, axis.x)
            delta: f32 = b3.UnwindAngle(azimuth - precession_azimuth)
            precession_azimuth = azimuth

            precession_actual_angle += delta
            precession_expected_angle += expected * time_step
            precession_elapsed += time_step

            // Nutation swings the instantaneous rate between zero and twice the mean, so filter it
            // with a one second time constant.
            alpha: f32 = time_step / (time_step + 1)
            precession_rate += alpha * (delta / time_step - precession_rate)
        }
    }

    b3o.DrawLine(tip, b3.OffsetPos(tip, 5 * axis), b3o.MakeColor(.Yellow))

    b3o.DrawTextLine(ctx, "spin %.1f rad/s, tilt %.1f deg", spin, (180 / b3.PI) * math.acos(cos_tilt))
    b3o.DrawTextLine(ctx, "precession: expected %.4f rad/s, actual %.4f rad/s", expected, precession_rate)

    if precession_elapsed > 0 {
        // Average both sides over the same window. The spin decays, so the expected rate drifts with it.
        expected_average: f32 = precession_expected_angle / precession_elapsed
        actual_average: f32 = precession_actual_angle / precession_elapsed
        error: f32 = 100 * (actual_average - expected_average) / expected_average if expected_average != 0 else 0
        b3o.DrawTextLine(ctx, "%.1f s average: expected %.4f, actual %.4f, error %+.1f%%", precession_elapsed, expected_average, actual_average, error)
    } else {
        b3o.DrawTextLine(ctx, "waiting for the tip to land")
    }
}

// ------------------------------------------------------------------------------------------------
// Spinning Capsule: shows that gyroscopic torque is necessary for plausible behavior on long skinny objects.
// ------------------------------------------------------------------------------------------------

@(private="file") spinning_capsule_id: b3.BodyId
@(private="file") spinning_capsule_length: f32
@(private="file") spinning_capsule_tolerance: f32

@(private="file")
spinning_capsule_create_scene :: proc(ctx: ^b3o.SampleContext) {
    // The tolerance only applies to bodies created after it is set
    capacity: b3.Capacity
    b3o.SampleCreateWorld(ctx, &capacity)
    b3.World_SetIsotropicInertiaTolerance(ctx.world, spinning_capsule_tolerance)

    b3o.AddGroundBox(ctx, 20)

    radius: f32 = 0.2
    half_length: f32 = 0.5 * spinning_capsule_length
    capsule: b3.Capsule = {{0, -half_length, 0}, {0, half_length, 0}, radius}

    // Stand on the lower cap, tilted about it
    rotation: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 15 * b3.PI / 180)
    axis: b3.Vec3 = b3.RotateVector(rotation, b3.Vec3_axisY)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = b3.OffsetPos({0, radius, 0}, half_length * axis)
    body_def.rotation = rotation
    body_def.angularVelocity = 20 * axis
    spinning_capsule_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateCapsuleShape(spinning_capsule_id, shape_def, &capsule)
}

spinning_capsule_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 25, 15, {0, 1, 0})
    }

    spinning_capsule_length = 4
    spinning_capsule_tolerance = b3.World_GetIsotropicInertiaTolerance(ctx.world)
    spinning_capsule_create_scene(ctx)
}

spinning_capsule_controls :: proc(ctx: ^b3o.SampleContext) {
    changed: bool = false
    if b3o.UiSlider(ctx.ui, "Length", &spinning_capsule_length, 0, 8) { changed = true }
    if b3o.UiSlider(ctx.ui, "Tolerance", &spinning_capsule_tolerance, 0, 1) { changed = true }
    if b3o.UiButton(ctx.ui, "Reset") || changed {
        spinning_capsule_create_scene(ctx)
    }
}

spinning_capsule_render :: proc(ctx: ^b3o.SampleContext) {
    // Same measure the world uses to skip the gyroscopic solve: the deviatoric part of the inertia
    // relative to its mean.
    inertia: b3.Matrix3 = b3.Body_GetLocalRotationalInertia(spinning_capsule_id)
    mean: f32 = (inertia[0, 0] + inertia[1, 1] + inertia[2, 2]) / 3
    dx: f32 = inertia[0, 0] - mean
    dy: f32 = inertia[1, 1] - mean
    dz: f32 = inertia[2, 2] - mean
    off_diagonal: f32 = inertia[0, 1] * inertia[0, 1] + inertia[0, 2] * inertia[0, 2] + inertia[1, 2] * inertia[1, 2]
    deviation: f32 = dx * dx + dy * dy + dz * dz + 2 * off_diagonal
    anisotropy: f32 = math.sqrt(2 * deviation / 3) / mean if mean > 0 else 0
    is_gyroscopic: bool = anisotropy > spinning_capsule_tolerance

    center: b3.Pos = b3.Body_GetWorldCenter(spinning_capsule_id)
    axis: b3.Vec3 = b3.RotateVector(b3.Body_GetRotation(spinning_capsule_id), b3.Vec3_axisY)
    omega: b3.Vec3 = b3.Body_GetAngularVelocity(spinning_capsule_id)
    tilt: f32 = math.acos(clamp(abs(axis.y), 0, 1))

    b3o.DrawLine(center, b3.OffsetPos(center, 0.2 * omega), b3o.MakeColor(.Yellow))

    b3o.DrawTextLine(ctx, "anisotropy %.2f, gyroscopic torque %s", anisotropy, "on" if is_gyroscopic else "off")
    b3o.DrawTextLine(ctx, "tilt %.0f deg, spin %.1f rad/s", (180 / b3.PI) * tilt, b3.Dot(omega, axis))
}

// ------------------------------------------------------------------------------------------------
// Weeble
// ------------------------------------------------------------------------------------------------

@(private="file") weeble_id: b3.BodyId
@(private="file") weeble_explosion_position: b3.Pos
@(private="file") weeble_explosion_radius: f32
@(private="file") weeble_explosion_magnitude: f32

weeble_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 25, b3.Pos_zero)
    }
    b3o.AddGroundBox(ctx, 30)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 3, 0}
    weeble_id = b3.CreateBody(ctx.world, body_def)

    capsule: b3.Capsule = {{0, -1, 0}, {0, 1, 0}, 1}
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.1
    _ = b3.CreateCapsuleShape(weeble_id, shape_def, &capsule)

    mass: f32 = b3.Body_GetMass(weeble_id)
    inertia_tensor: b3.Matrix3 = b3.Body_GetLocalRotationalInertia(weeble_id)

    offset: b3.Vec3 = {0, -1.5, 0}

    // See: https://en.wikipedia.org/wiki/Parallel_axis_theorem
    inertia_tensor = inertia_tensor + b3.Steiner(mass, offset)

    mass_data: b3.MassData = {
        mass = mass,
        center = offset,
        inertia = inertia_tensor,
    }

    b3.Body_SetMassData(weeble_id, mass_data)

    weeble_explosion_position = {0, -0.1, 0}
    weeble_explosion_radius = 8
    weeble_explosion_magnitude = 20000
}

weeble_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiButton(ctx.ui, "Teleport") {
        b3.Body_SetTransform(weeble_id, {0, 5, 0}, b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.95 * b3.PI))
        b3.Body_SetAwake(weeble_id, true)
    }

    if b3o.UiButton(ctx.ui, "Explode") {
        def: b3.ExplosionDef = b3.DefaultExplosionDef()
        def.position = weeble_explosion_position
        def.radius = weeble_explosion_radius
        def.falloff = 0.1
        def.impulsePerArea = weeble_explosion_magnitude
        b3.World_Explode(ctx.world, def)
    }

    _ = b3o.UiSlider(ctx.ui, "Magnitude", &weeble_explosion_magnitude, -100000, 100000)
}

weeble_render :: proc(ctx: ^b3o.SampleContext) {
    sphere: b3.Sphere = {b3.Vec3_zero, weeble_explosion_radius}
    b3o.DrawWireSphere({weeble_explosion_position, b3.Quat_identity}, sphere, 64, b3o.MakeColor(.Azure))

    // This shows how to get the velocity of a point on a body
    local_point: b3.Vec3 = {0, 2, 0}
    world_point: b3.Pos = b3.Body_GetWorldPoint(weeble_id, local_point)

    v1: b3.Vec3 = b3.Body_GetLocalPointVelocity(weeble_id, local_point)
    v2: b3.Vec3 = b3.Body_GetWorldPointVelocity(weeble_id, world_point)

    offset: b3.Vec3 = {0.05, 0, 0}
    b3o.DrawLine(world_point, world_point + v1, b3o.MakeColor(.Red))
    b3o.DrawLine(world_point + offset, world_point + v2 + offset, b3o.MakeColor(.Green))
}

// ------------------------------------------------------------------------------------------------
// Disable
// ------------------------------------------------------------------------------------------------

@(private="file") DISABLE_COUNT :: 4
@(private="file") disable_body_ids: [DISABLE_COUNT]b3.BodyId
@(private="file") disable_ball_id: b3.BodyId

disable_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 10, b3.Pos_zero)
    }
    b3o.AddGroundBox(ctx, 20)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    link_radius: f32 = 0.1
    link_length: f32 = 5 * link_radius
    capsule: b3.Capsule = {{0, 0, 0}, {0, -link_length, 0}, link_radius}

    parent_id: b3.BodyId = {}
    for link in 0 ..< DISABLE_COUNT {
        body_def.position = {0, (f32(DISABLE_COUNT) - f32(link)) * link_length + 1, 0}
        body_def.type = .dynamicBody if b3.IS_NON_NULL(parent_id) else .kinematicBody
        child_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(child_id, shape_def, &capsule)
        disable_body_ids[link] = child_id

        if b3.IS_NON_NULL(parent_id) {
            joint_def: b3.WeldJointDef = b3.DefaultWeldJointDef()
            joint_def.base.bodyIdA = parent_id
            joint_def.base.bodyIdB = child_id
            joint_def.base.localFrameA.p = {0, -link_length, 0}
            joint_def.angularHertz = 10
            joint_def.angularDampingRatio = 1
            _ = b3.CreateWeldJoint(ctx.world, joint_def)
        }

        parent_id = child_id
    }

    body_def.type = .dynamicBody
    body_def.position = {3, 3, 0}
    disable_ball_id = b3.CreateBody(ctx.world, body_def)

    sphere: b3.Sphere = {{0, 0, 0}, 0.5}
    _ = b3.CreateSphereShape(disable_ball_id, shape_def, &sphere)
}

disable_controls :: proc(ctx: ^b3o.SampleContext) {
    {
        enabled: bool = b3.Body_IsEnabled(disable_body_ids[2])
        if b3o.UiCheckbox(ctx.ui, "Enable Link", &enabled) {
            if enabled {
                b3.Body_Enable(disable_body_ids[2])
            } else {
                b3.Body_Disable(disable_body_ids[2])
            }
        }
    }

    {
        enabled: bool = b3.Body_IsEnabled(disable_ball_id)
        if b3o.UiCheckbox(ctx.ui, "Enable Ball", &enabled) {
            if enabled {
                b3.Body_Enable(disable_ball_id)
            } else {
                b3.Body_Disable(disable_ball_id)
            }
        }
    }
}

disable_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    b3.Body_ApplyLinearImpulseToCenter(disable_body_ids[2], {0, 0.1, 0}, true)
}

// ------------------------------------------------------------------------------------------------
// Cast
// ------------------------------------------------------------------------------------------------

@(private="file") body_cast_cylinder: ^b3.HullData
@(private="file") body_cast_body_id: b3.BodyId
@(private="file") body_cast_transform: b3.WorldTransform
@(private="file") body_cast_base_translation: b3.Pos
@(private="file") body_cast_origin: b3.Pos
@(private="file") body_cast_tracking: bool

body_cast_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 20, {0, 1.5, 0})
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .kinematicBody
    body_def.position = {5, 5, 0}
    body_def.angularVelocity = {0.1, -0.1, 0.1}
    body_cast_body_id = b3.CreateBody(ctx.world, body_def)

    body_cast_cylinder = b3.CreateCylinder(2, 0.5, 0, 16)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(body_cast_body_id, shape_def, body_cast_cylinder)

    body_cast_transform.p = {-10, 2, 0}
    body_cast_transform.q = b3.MakeQuatFromAxisAngle(b3.Normalize({1, -2, 3}), 0.75 * b3.PI)

    body_cast_base_translation = b3.Pos_zero
    body_cast_origin = b3.Pos_zero
    body_cast_tracking = false
}

body_cast_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(body_cast_cylinder)
    body_cast_cylinder = nil
}

// The point 10 units along the pick ray of the cursor
@(private="file")
body_cast_cursor_point :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2) -> b3.Pos {
    origin, direction := b3o.CameraPickRay(&ctx.camera, p)
    return origin + 10 * direction
}

body_cast_mouse_down :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2, button: b3o.MouseButton) {
    // modifiers == MOD_SHIFT: shift alone
    shift_only: bool = b3o.InputShift(ctx.input) && !b3o.InputControl(ctx.input) && !b3o.InputAlt(ctx.input)
    if button == .LEFT && shift_only {
        body_cast_origin = body_cast_cursor_point(ctx, p)
        body_cast_base_translation = body_cast_transform.p
        body_cast_tracking = true
    } else {
        body_cast_tracking = false
    }
}

body_cast_mouse_up :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2, button: b3o.MouseButton) {
    if button == .LEFT {
        body_cast_tracking = false
    }
}

body_cast_mouse_move :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2) {
    if body_cast_tracking {
        origin: b3.Pos = body_cast_cursor_point(ctx, p)
        body_cast_transform.p = body_cast_base_translation + (origin - body_cast_origin)
    }
}

body_cast_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)
    t: b3.WorldTransform = {{0, 0.1, 0}, b3.Quat_identity}
    b3o.DrawAxes(t, 4)

    b3o.DrawHull(body_cast_transform, body_cast_cylinder, b3o.MakeColor(.Blue))

    // Cast ray
    {
        origin: b3.Pos = {-9.75, 3, -4}
        translation: b3.Vec3 = {0, 0, 8}
        filter: b3.QueryFilter = b3.DefaultQueryFilter()
        max_fraction: f32 = 1
        result: b3.BodyCastResult = b3.Body_CastRay(body_cast_body_id, origin, translation, filter, max_fraction, body_cast_transform)

        b3o.DrawLine(origin, origin + max_fraction * translation, b3o.MakeColor(.Cyan))

        if result.hit {
            hit_point: b3.Pos = result.point
            b3o.DrawLine(hit_point, hit_point + 0.2 * result.normal, b3o.MakeColor(.Yellow))
            b3o.DrawPoint(hit_point, 10, b3o.MakeColor(.Yellow))
        }

        b3o.DrawPoint(origin, 10, b3o.MakeColor(.Green))
        b3o.DrawPoint(origin + translation, 10, b3o.MakeColor(.Red))
    }

    // Cast sphere
    {
        origin: b3.Pos = {-14.5, 2.5, 0.5}
        sphere: b3.Sphere = {b3.Vec3_zero, 0.2}

        proxy: b3.ShapeProxy = {points = &sphere.center, count = 1, radius = sphere.radius}
        translation: b3.Vec3 = {8, 0, 0}
        filter: b3.QueryFilter = b3.DefaultQueryFilter()
        max_fraction: f32 = 1
        can_encroach: bool = true
        result: b3.BodyCastResult = b3.Body_CastShape(body_cast_body_id, origin, proxy, translation, filter, max_fraction, can_encroach, body_cast_transform)

        sphere_center: b3.Pos = b3.OffsetPos(origin, sphere.center)
        if result.hit {
            st: b3.WorldTransform = {origin + result.fraction * translation, b3.Quat_identity}
            b3o.DrawSolidSphere(st, sphere, b3o.MakeColor(.Green))
            hit_point: b3.Pos = result.point
            b3o.DrawLine(hit_point, hit_point + 0.2 * result.normal, b3o.MakeColor(.Yellow))
        } else {
            st: b3.WorldTransform = {origin + max_fraction * translation, b3.Quat_identity}
            b3o.DrawSolidSphere(st, sphere, b3o.MakeColor(.White))
        }

        b3o.DrawLine(sphere_center, sphere_center + max_fraction * translation, b3o.MakeColor(.White))
        b3o.DrawPoint(sphere_center, 10, b3o.MakeColor(.Green))
        b3o.DrawPoint(sphere_center + max_fraction * translation, 10, b3o.MakeColor(.Red))
    }

    // Overlap capsule
    {
        origin: b3.Pos = {-10, 1, 0.5}
        capsule: b3.Capsule = {{-0.5, 1, 0}, {0.5, 0, 0}, 0.5}
        // center1 and center2 are adjacent: the capsule is its own two point cloud
        proxy: b3.ShapeProxy = {points = &capsule.center1, count = 2, radius = capsule.radius}
        overlaps: bool = b3.Body_OverlapShape(body_cast_body_id, origin, proxy, b3.DefaultQueryFilter(), body_cast_transform)

        if overlaps {
            b3o.DrawSolidCapsule({origin, b3.Quat_identity}, capsule, b3o.MakeColor(.Green))
        } else {
            b3o.DrawSolidCapsule({origin, b3.Quat_identity}, capsule, b3o.MakeColor(.Gray))
        }
    }

    // Collide capsule
    {
        origin: b3.Pos = {-10, 2, -0.75}
        capsule: b3.Capsule = {{-0.25, 0, 0}, {0.25, 1, 0}, 0.3}
        body_planes: [4]b3.BodyPlaneResult
        count: i32 = b3.Body_CollideMover(body_cast_body_id, raw_data(body_planes[:]), 4, origin, capsule, b3.DefaultQueryFilter(), body_cast_transform)
        b3o.DrawSolidCapsule({origin, b3.Quat_identity}, capsule, b3o.MakeColor(.Purple))

        for i in 0 ..< int(count) {
            result: b3.PlaneResult = body_planes[i].result
            b3o.DrawPlane(result.plane.normal, b3.ToPos(result.point), b3o.MakeColor(.Orange))
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Kinematic: shows how to drive a kinematic body to reach a target
// ------------------------------------------------------------------------------------------------

@(private="file") kinematic_body_id: b3.BodyId
@(private="file") kinematic_amplitude: f32
@(private="file") kinematic_time: f32

kinematic_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 10, {0, 1.5, 0})
    }
    b3o.AddGroundBox(ctx, 20)

    kinematic_amplitude = 2

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .kinematicBody
        body_def.position.x = 2 * kinematic_amplitude
        body_def.position.y = kinematic_amplitude + 1

        kinematic_body_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(0.1, 1, 0.2)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(kinematic_body_id, shape_def, &box.base)
    }

    kinematic_time = 0
}

kinematic_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    delay: f32 = 2

    if dt > 0 && kinematic_time > delay {
        t: f32 = kinematic_time - delay

        point: b3.Pos
        point.x = 2 * kinematic_amplitude * math.cos(t)
        point.y = kinematic_amplitude * (math.sin(2 * t) + 1) + 1
        point.z = 0
        rotation: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 2 * t)

        axis: b3.Vec3 = b3.RotateVector(rotation, {0, 1, 0})
        b3o.DrawLine(point - 0.5 * axis, point + 0.5 * axis, b3o.MakeColor(.Plum))
        b3o.DrawPoint(point, 10, b3o.MakeColor(.Plum))

        b3.Body_SetTargetTransform(kinematic_body_id, {point, rotation}, dt, true)
    }

    b3o.SampleStep(ctx)

    kinematic_time += dt
}

// ------------------------------------------------------------------------------------------------
// Fixed Rotation: a fully rotation locked body uses a zero inverse inertia tensor
// ------------------------------------------------------------------------------------------------

fixed_rotation_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 10, b3.Pos_zero)
    }
    b3o.AddGroundBox(ctx, 20)

    capsule: b3.Capsule = {{0, 0, 0}, {0, 1, 0}, 0.3}
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 0.5, 0}

        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0.3, 0.5, 0}
        body_def.type = .dynamicBody
        body_def.gravityScale = 0
        body_def.enableSleep = false
        body_def.fixedRotation = true

        capsule.radius = 0.2
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
    }
}

// ------------------------------------------------------------------------------------------------
// Class Ring: a spinning class ring flips its heavy gem from bottom to top, like this video:
// https://www.youtube.com/watch?v=_up0BiLCliA
// This is a fiddley test and requires careful tuning.
// ------------------------------------------------------------------------------------------------

class_ring_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 40, 30, 15, {0, 2, 0})
    }
    b3o.AddGroundBox(ctx, 100)

    N :: 24
    R :: 1.0
    TUBE_RADIUS :: 0.1 * R
    AXIS_RADIUS :: R - TUBE_RADIUS

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, R, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 13 * b3.PI / 180)
    body_def.allowFastRotation = true
    body_def.enableContactRecycling = false
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1

    // Band built from a loop of capsules.
    vertices: [N]b3.Vec3
    delta_angle: f32 = 2 * b3.PI / N
    cs: b3.CosSin = b3.ComputeCosSin(delta_angle)
    x: f32 = AXIS_RADIUS
    y: f32 = 0
    for i in 0 ..< N {
        vertices[i] = {x, y, 0}
        x2: f32 = cs.cosine * x - cs.sine * y
        y2: f32 = cs.sine * x + cs.cosine * y
        x = x2
        y = y2
    }

    for i in 0 ..< N {
        capsule: b3.Capsule = {vertices[i], vertices[(i + 1) % N], TUBE_RADIUS}
        _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
    }

    // Heavy gem provides the mass asymmetry that drives the inversion
    shape_def.density = 2
    sphere: b3.Sphere = {center = {0, -0.65 * R, 0}, radius = 0.3}
    _ = b3.CreateSphereShape(body_id, shape_def, &sphere)

    angular_velocity: b3.Vec3 = b3.RotateVector(body_def.rotation, {0, 100, 0})
    b3.Body_SetAngularVelocity(body_id, angular_velocity)
}

class_ring_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // This needs a high simulation rate so that contact points keep up with the high speed rotation.
    hertz: f32 = ctx.hertz
    sub_step_count: i32 = ctx.sub_steps

    // 960Hz simulation
    multiplier: int = 16
    ctx.hertz = f32(multiplier) * 60
    ctx.sub_steps = 8

    // Multiple hidden steps to keep the render real-time.
    for _ in 0 ..< multiplier - 1 {
        b3.World_Step(ctx.world, 1.0 / ctx.hertz, ctx.sub_steps)
    }

    b3o.SampleStep(ctx)

    ctx.hertz = hertz
    ctx.sub_steps = sub_step_count
}

// ------------------------------------------------------------------------------------------------
// Offset Kinematic: kinematic bodies skip the mass computation, so the center of mass of a shape that is
// not centered on the body origin has to be set by hand (report of mandude on the Box3D Discord).
// ------------------------------------------------------------------------------------------------

offset_kinematic_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 10, {0, 1.5, 0})
    }
    b3o.AddGroundBox(ctx, 20)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "kinematic"
    body_def.type = .kinematicBody
    body_def.position.y = 3
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    offset: b3.Vec3 = {0.5, 0.5, 1}
    box: b3.BoxHull = b3.MakeTransformedBoxHull(0.5, 0.5, 1, {p = offset, q = b3.Quat_identity})
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(body_id, shape_def, &box.base)

    mass_data: b3.MassData = b3.Body_GetMassData(body_id)
    mass_data.center = offset
    b3.Body_SetMassData(body_id, mass_data)

    angular_velocity: b3.Vec3 = {1, -1, 2}
    b3.Body_SetAngularVelocity(body_id, angular_velocity)
}
