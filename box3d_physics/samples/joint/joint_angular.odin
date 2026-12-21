// Port of box3d/samples/sample_joint.cpp (spherical, spherical motor frame, parallel, revolute, weld, wheel)
package box3d_sample_joint

import b3 "../../box3d"
import b3o "../.."

// ------------------------------------------------------------------------------------------------
// Spherical
// ------------------------------------------------------------------------------------------------

@(private="file")
SphericalJointSample :: struct {
    body_id: b3.BodyId,
    joint_id: b3.JointId,
    target_rotation: b3.Vec3,
    motor_velocity: b3.Vec3,
    motor_torque: f32,
    hertz: f32,
    damping_ratio: f32,
    cone_angle_degrees: f32,
    lower_twist_degrees: f32,
    upper_twist_degrees: f32,
    enable_spring: bool,
    enable_motor: bool,
    enable_twist_limit: bool,
    enable_cone_limit: bool,
}

@(private="file")
spherical_sample: SphericalJointSample

spherical_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }
    s: ^SphericalJointSample = &spherical_sample
    s^ = {
        target_rotation = b3.Vec3_zero,
        motor_velocity = b3.Vec3_zero,
        motor_torque = 20,
        hertz = 2,
        damping_ratio = 0.7,
        cone_angle_degrees = 30,
        lower_twist_degrees = -35,
        upper_twist_degrees = 35,
        enable_spring = true,
        enable_motor = false,
        enable_twist_limit = false,
        enable_cone_limit = false,
    }

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 4, 0}
    body_def.gravityScale = 0
    s.body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 100

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 1.5, 0.25)
    _ = b3.CreateHullShape(s.body_id, shape_def, &box.base)

    joint_def: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.bodyIdB = s.body_id
    joint_def.base.drawScale = 2
    joint_def.base.localFrameA.p = {0, 6.5, 0}
    joint_def.base.localFrameB.p = {0, 1.5, 0}
    joint_def.enableConeLimit = s.enable_cone_limit
    joint_def.coneAngle = b3.DEG_TO_RAD * s.cone_angle_degrees
    joint_def.enableTwistLimit = s.enable_twist_limit
    joint_def.lowerTwistAngle = b3.DEG_TO_RAD * s.lower_twist_degrees
    joint_def.upperTwistAngle = b3.DEG_TO_RAD * s.upper_twist_degrees
    joint_def.enableSpring = s.enable_spring
    joint_def.hertz = s.hertz
    joint_def.dampingRatio = s.damping_ratio
    joint_def.enableMotor = s.enable_motor
    joint_def.maxMotorTorque = s.motor_torque
    joint_def.motorVelocity = s.motor_velocity

    s.joint_id = b3.CreateSphericalJoint(ctx.world, joint_def)
}

spherical_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^SphericalJointSample = &spherical_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiCheckbox(ui, "Cone Limit", &s.enable_cone_limit) {
        b3.SphericalJoint_EnableConeLimit(s.joint_id, s.enable_cone_limit)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_cone_limit {
        if b3o.UiSlider(ui, "Cone Angle", &s.cone_angle_degrees, 0, 90) {
            b3.SphericalJoint_SetConeLimit(s.joint_id, b3.DEG_TO_RAD * s.cone_angle_degrees)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Twist Limit", &s.enable_twist_limit) {
        b3.SphericalJoint_EnableTwistLimit(s.joint_id, s.enable_twist_limit)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_twist_limit {
        if b3o.UiSlider(ui, "Lower Twist", &s.lower_twist_degrees, -180, 180) {
            s.lower_twist_degrees = min(s.lower_twist_degrees, s.upper_twist_degrees)
            b3.SphericalJoint_SetTwistLimits(s.joint_id, b3.DEG_TO_RAD * s.lower_twist_degrees, b3.DEG_TO_RAD * s.upper_twist_degrees)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Upper Twist", &s.upper_twist_degrees, -180, 180) {
            s.upper_twist_degrees = max(s.upper_twist_degrees, s.lower_twist_degrees)
            b3.SphericalJoint_SetTwistLimits(s.joint_id, b3.DEG_TO_RAD * s.lower_twist_degrees, b3.DEG_TO_RAD * s.upper_twist_degrees)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Motor", &s.enable_motor) {
        b3.SphericalJoint_EnableMotor(s.joint_id, s.enable_motor)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_motor {
        if b3o.UiSlider(ui, "Max Torque", &s.motor_torque, 0, 10000) {
            b3.SphericalJoint_SetMaxMotorTorque(s.joint_id, s.motor_torque)
            b3.Joint_WakeBodies(s.joint_id)
        }

        // ImGui::SliderFloat3 is three sliders
        velocity_changed: bool = b3o.UiSlider(ui, "Velocity X", &s.motor_velocity.x, -10, 10)
        velocity_changed = b3o.UiSlider(ui, "Velocity Y", &s.motor_velocity.y, -10, 10) || velocity_changed
        velocity_changed = b3o.UiSlider(ui, "Velocity Z", &s.motor_velocity.z, -10, 10) || velocity_changed
        if velocity_changed {
            b3.SphericalJoint_SetMotorVelocity(s.joint_id, s.motor_velocity)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Spring", &s.enable_spring) {
        b3.SphericalJoint_EnableSpring(s.joint_id, s.enable_spring)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_spring {
        if b3o.UiSlider(ui, "Hertz", &s.hertz, 0, 10) {
            b3.SphericalJoint_SetSpringHertz(s.joint_id, s.hertz)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Damping", &s.damping_ratio, 0, 2) {
            b3.SphericalJoint_SetSpringDampingRatio(s.joint_id, s.damping_ratio)
            b3.Joint_WakeBodies(s.joint_id)
        }

        rotation_changed: bool = b3o.UiSlider(ui, "Rotation X", &s.target_rotation.x, -180, 180)
        rotation_changed = b3o.UiSlider(ui, "Rotation Y", &s.target_rotation.y, -180, 180) || rotation_changed
        rotation_changed = b3o.UiSlider(ui, "Rotation Z", &s.target_rotation.z, -180, 180) || rotation_changed
        if rotation_changed {
            qx: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, b3.DEG_TO_RAD * s.target_rotation.x)
            qy: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, b3.DEG_TO_RAD * s.target_rotation.y)
            qz: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, b3.DEG_TO_RAD * s.target_rotation.z)
            q: b3.Quat = b3.MulQuat(qz, b3.MulQuat(qy, qx))
            b3.SphericalJoint_SetTargetRotation(s.joint_id, q)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Spherical Motor Frame: the spherical motor velocity is relative to body A's joint frame. A kinematic base spins and the head
// motor should track the target velocity in the base's frame, not in world space.
// ------------------------------------------------------------------------------------------------

@(private="file")
SphericalMotorFrameSample :: struct {
    base_id: b3.BodyId,
    head_id: b3.BodyId,
    joint_id: b3.JointId,
    motor_velocity: b3.Vec3,
    base_speed: f32,
    motor_torque: f32,
}

@(private="file")
motor_frame_sample: SphericalMotorFrameSample

spherical_motor_frame_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 12, {0, 3, 0})
    }
    s: ^SphericalMotorFrameSample = &motor_frame_sample
    s^ = {
        motor_velocity = {0, 0, 1},
        base_speed = 0,
        motor_torque = 1000,
    }

    b3o.AddGroundBox(ctx, 20)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .kinematicBody
        body_def.rotation = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisY, b3.Vec3_axisX)
        body_def.position = {0, 2, 0}
        body_def.angularVelocity = {0, s.base_speed, 0}
        s.base_id = b3.CreateBody(ctx.world, body_def)

        neck: b3.BoxHull = b3.MakeBoxHull(1.4, 0.3, 0.3)
        _ = b3.CreateHullShape(s.base_id, shape_def, &neck.base)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, 4, 0}
        body_def.rotation = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisY, b3.Vec3_axisX)
        body_def.gravityScale = 0
        s.head_id = b3.CreateBody(ctx.world, body_def)

        head: b3.BoxHull = b3.MakeCubeHull(0.5)
        _ = b3.CreateHullShape(s.head_id, shape_def, &head.base)

        nose: b3.BoxHull = b3.MakeOffsetBoxHull(0.1, 0.1, 0.25, {0, 0, 0.75})
        _ = b3.CreateHullShape(s.head_id, shape_def, &nose.base)
    }

    joint_def: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
    joint_def.base.bodyIdA = s.base_id
    joint_def.base.bodyIdB = s.head_id
    joint_def.base.drawScale = 1.5
    joint_def.base.localFrameA.p = {-2, 0, 0}
    joint_def.enableMotor = true
    joint_def.maxMotorTorque = s.motor_torque
    joint_def.motorVelocity = s.motor_velocity
    s.joint_id = b3.CreateSphericalJoint(ctx.world, joint_def)
}

spherical_motor_frame_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^SphericalMotorFrameSample = &motor_frame_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiSlider(ui, "Base Speed", &s.base_speed, -5, 5) {
        b3.Body_SetAngularVelocity(s.base_id, {0, s.base_speed, 0})
    }

    if b3o.UiSlider(ui, "Max Torque", &s.motor_torque, 0, 1000) {
        b3.SphericalJoint_SetMaxMotorTorque(s.joint_id, s.motor_torque)
        b3.Joint_WakeBodies(s.joint_id)
    }

    changed: bool = b3o.UiSlider(ui, "Velocity X", &s.motor_velocity.x, -5, 5)
    changed = b3o.UiSlider(ui, "Velocity Y", &s.motor_velocity.y, -5, 5) || changed
    changed = b3o.UiSlider(ui, "Velocity Z", &s.motor_velocity.z, -5, 5) || changed
    if changed {
        b3.SphericalJoint_SetMotorVelocity(s.joint_id, s.motor_velocity)
        b3.Joint_WakeBodies(s.joint_id)
    }
}

spherical_motor_frame_render :: proc(ctx: ^b3o.SampleContext) {
    s: ^SphericalMotorFrameSample = &motor_frame_sample
    relative_velocity: b3.Vec3 = b3.Body_GetAngularVelocity(s.head_id) - b3.Body_GetAngularVelocity(s.base_id)
    local_velocity: b3.Vec3 = b3.InvRotateVector(b3.Body_GetRotation(s.base_id), relative_velocity)
    b3o.DrawTextLine(ctx, "target = (%.2f, %.2f, %.2f)", s.motor_velocity.x, s.motor_velocity.y, s.motor_velocity.z)
    b3o.DrawTextLine(ctx, "relative in base frame = (%.2f, %.2f, %.2f)", local_velocity.x, local_velocity.y, local_velocity.z)
}

// ------------------------------------------------------------------------------------------------
// Parallel Spring
// ------------------------------------------------------------------------------------------------

@(private="file")
ParallelJointSample :: struct {
    body_id: b3.BodyId,
    joint_id: b3.JointId,
    max_torque: f32,
    hertz: f32,
    damping_ratio: f32,
}

@(private="file")
parallel_sample: ParallelJointSample

parallel_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }
    s: ^ParallelJointSample = &parallel_sample
    s^ = {}

    s.hertz = 10
    s.damping_ratio = 0.7
    s.max_torque = 5000

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    // four walls (the C++ repeats the block for each)
    walls: [4]struct {
        center: b3.Vec3,
        hx: f32,
        hz: f32,
    } = {
        {{0, 5, -20}, 20, 0.1},
        {{0, 5, 20}, 20, 0.1},
        {{-20, 5, 0}, 0.1, 20},
        {{20, 5, 0}, 0.1, 20},
    }
    for wall in walls {
        transform: b3.Transform = {wall.center, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(wall.hx, 5, wall.hz, transform)
        wall_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(ground_id, wall_shape_def, &wall_box.base)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 4, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.25 * b3.PI)
    s.body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 1.5, 0.25)
    _ = b3.CreateHullShape(s.body_id, shape_def, &box.base)

    joint_def: b3.ParallelJointDef = b3.DefaultParallelJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.bodyIdB = s.body_id
    joint_def.base.localFrameA.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
    joint_def.base.localFrameB.q = b3.InvMulQuat(body_def.rotation, joint_def.base.localFrameA.q)

    joint_def.base.drawScale = 2
    joint_def.base.collideConnected = true
    joint_def.hertz = s.hertz
    joint_def.dampingRatio = s.damping_ratio

    s.joint_id = b3.CreateParallelJoint(ctx.world, joint_def)
}

parallel_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^ParallelJointSample = &parallel_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiSlider(ui, "Hertz", &s.hertz, 0, 5) {
        b3.ParallelJoint_SetSpringHertz(s.joint_id, s.hertz)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if b3o.UiSlider(ui, "Damping", &s.damping_ratio, 0, 2) {
        b3.ParallelJoint_SetSpringDampingRatio(s.joint_id, s.damping_ratio)
        b3.Joint_WakeBodies(s.joint_id)
    }
}

// ------------------------------------------------------------------------------------------------
// Revolute
// ------------------------------------------------------------------------------------------------

@(private="file")
RevoluteJointSample :: struct {
    body_id: b3.BodyId,
    joint_id: b3.JointId,
    target_angle: f32,
    motor_speed: f32,
    motor_torque: f32,
    hertz: f32,
    damping_ratio: f32,
    max_spring_torque: f32,
    lower_degrees: f32,
    upper_degrees: f32,
    enable_spring: bool,
    enable_motor: bool,
    enable_limit: bool,
}

@(private="file")
revolute_sample: RevoluteJointSample

revolute_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }
    s: ^RevoluteJointSample = &revolute_sample
    s^ = {
        target_angle = 0,
        motor_speed = 0,
        motor_torque = 5000,
        hertz = 2,
        damping_ratio = 0.7,
        max_spring_torque = 50000,
        lower_degrees = -35,
        upper_degrees = 35,
        enable_spring = false,
        enable_motor = false,
        enable_limit = false,
    }

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 4, 0}
    s.body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 1.5, 0.25)
    _ = b3.CreateHullShape(s.body_id, shape_def, &box.base)

    joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.bodyIdB = s.body_id
    joint_def.base.localFrameA.p = {0, 6.5, 0}
    joint_def.base.localFrameB.p = {0, 1.5, 0}
    joint_def.base.drawScale = 2
    joint_def.enableLimit = s.enable_limit
    joint_def.lowerAngle = b3.DEG_TO_RAD * s.lower_degrees
    joint_def.upperAngle = b3.DEG_TO_RAD * s.upper_degrees
    joint_def.enableSpring = s.enable_spring
    joint_def.hertz = s.hertz
    joint_def.dampingRatio = s.damping_ratio
    joint_def.maxSpringTorque = s.max_spring_torque
    joint_def.enableMotor = s.enable_motor
    joint_def.maxMotorTorque = s.motor_torque
    joint_def.motorSpeed = s.motor_speed

    s.joint_id = b3.CreateRevoluteJoint(ctx.world, joint_def)
}

revolute_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^RevoluteJointSample = &revolute_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiCheckbox(ui, "Limit", &s.enable_limit) {
        b3.RevoluteJoint_EnableLimit(s.joint_id, s.enable_limit)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_limit {
        if b3o.UiSlider(ui, "Lower Angle", &s.lower_degrees, -180, 180) {
            s.lower_degrees = min(s.lower_degrees, s.upper_degrees)
            b3.RevoluteJoint_SetLimits(s.joint_id, b3.DEG_TO_RAD * s.lower_degrees, b3.DEG_TO_RAD * s.upper_degrees)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Upper Angle", &s.upper_degrees, -180, 180) {
            s.upper_degrees = max(s.upper_degrees, s.lower_degrees)
            b3.RevoluteJoint_SetLimits(s.joint_id, b3.DEG_TO_RAD * s.lower_degrees, b3.DEG_TO_RAD * s.upper_degrees)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Motor", &s.enable_motor) {
        b3.RevoluteJoint_EnableMotor(s.joint_id, s.enable_motor)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_motor {
        if b3o.UiSlider(ui, "Max Torque", &s.motor_torque, 0, 50000) {
            b3.RevoluteJoint_SetMaxMotorTorque(s.joint_id, s.motor_torque)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Speed", &s.motor_speed, -10, 10) {
            b3.RevoluteJoint_SetMotorSpeed(s.joint_id, s.motor_speed)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Spring", &s.enable_spring) {
        b3.RevoluteJoint_EnableSpring(s.joint_id, s.enable_spring)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_spring {
        if b3o.UiSlider(ui, "Hertz", &s.hertz, 0, 10) {
            b3.RevoluteJoint_SetSpringHertz(s.joint_id, s.hertz)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Damping", &s.damping_ratio, 0, 2) {
            b3.RevoluteJoint_SetSpringDampingRatio(s.joint_id, s.damping_ratio)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Spring Torque", &s.max_spring_torque, 0, 500000) {
            b3.RevoluteJoint_SetMaxSpringTorque(s.joint_id, s.max_spring_torque)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Rotation", &s.target_angle, -180, 180) {
            b3.RevoluteJoint_SetTargetAngle(s.joint_id, b3.DEG_TO_RAD * s.target_angle)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }
}

revolute_joint_render :: proc(ctx: ^b3o.SampleContext) {
    s: ^RevoluteJointSample = &revolute_sample
    mass_data: b3.MassData = b3.Body_GetMassData(s.body_id)
    angular_velocity: b3.Vec3 = b3.Body_GetAngularVelocity(s.body_id)
    linear_velocity: b3.Vec3 = b3.Body_GetLinearVelocity(s.body_id)
    kinetic_energy: f32 = 0.5 * b3.Dot(angular_velocity, b3.MulMV(mass_data.inertia, angular_velocity))
    kinetic_energy += 0.5 * mass_data.mass * b3.Dot(linear_velocity, linear_velocity)
    center: b3.Pos = b3.Body_GetWorldCenter(s.body_id)
    gravity: b3.Vec3 = b3.World_GetGravity(ctx.world)
    potential_energy: f32 = -mass_data.mass * center.y * gravity.y
    b3o.DrawTextLine(ctx, "kinetic energy = %g", kinetic_energy)
    b3o.DrawTextLine(ctx, "potential energy = %g", potential_energy)
    b3o.DrawTextLine(ctx, "total energy = %g", kinetic_energy + potential_energy)
}

// ------------------------------------------------------------------------------------------------
// Weld
// ------------------------------------------------------------------------------------------------

@(private="file")
WeldJointSample :: struct {
    body_id: b3.BodyId,
    joint_id: b3.JointId,
    linear_hertz: f32,
    linear_damping_ratio: f32,
    angular_hertz: f32,
    angular_damping_ratio: f32,
}

@(private="file")
weld_sample: WeldJointSample

weld_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }
    s: ^WeldJointSample = &weld_sample
    s^ = {
        linear_hertz = 0,
        linear_damping_ratio = 0,
        angular_hertz = 2,
        angular_damping_ratio = 0.7,
    }

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 4, 0}
    body_def.gravityScale = 0
    s.body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 1.5, 0.25)
    _ = b3.CreateHullShape(s.body_id, shape_def, &box.base)

    joint_def: b3.WeldJointDef = b3.DefaultWeldJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.bodyIdB = s.body_id
    joint_def.base.localFrameA.p = {0, 6.5, 0}
    joint_def.base.localFrameB.p = {0, 1.5, 0}
    joint_def.base.constraintHertz = 240
    joint_def.linearHertz = s.linear_hertz
    joint_def.linearDampingRatio = s.linear_damping_ratio
    joint_def.angularHertz = s.angular_hertz
    joint_def.angularDampingRatio = s.angular_damping_ratio
    joint_def.base.drawScale = 2

    s.joint_id = b3.CreateWeldJoint(ctx.world, joint_def)
}

weld_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^WeldJointSample = &weld_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiSlider(ui, "Linear Hertz", &s.linear_hertz, 0, 10) {
        b3.WeldJoint_SetLinearHertz(s.joint_id, s.linear_hertz)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if b3o.UiSlider(ui, "Linear Damping", &s.linear_damping_ratio, 0, 2) {
        b3.WeldJoint_SetLinearDampingRatio(s.joint_id, s.linear_damping_ratio)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if b3o.UiSlider(ui, "Angular Hertz", &s.angular_hertz, 0, 10) {
        b3.WeldJoint_SetAngularHertz(s.joint_id, s.angular_hertz)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if b3o.UiSlider(ui, "Angular Damping", &s.angular_damping_ratio, 0, 2) {
        b3.WeldJoint_SetAngularDampingRatio(s.joint_id, s.angular_damping_ratio)
        b3.Joint_WakeBodies(s.joint_id)
    }
}

// ------------------------------------------------------------------------------------------------
// Wheel
// ------------------------------------------------------------------------------------------------

@(private="file")
WheelJointSample :: struct {
    body_id: b3.BodyId,
    joint_id: b3.JointId,
    spin_speed: f32,
    max_spin_torque: f32,
    suspension_hertz: f32,
    suspension_damping_ratio: f32,
    lower_translation: f32,
    upper_translation: f32,
    enable_suspension: bool,
    enable_spin_motor: bool,
    enable_suspension_limit: bool,
    enable_steering: bool,
    steering_hertz: f32,
    steering_damping_ratio: f32,
    enable_steering_limit: bool,
    lower_steering_degrees: f32,
    upper_steering_degrees: f32,
    max_steering_torque: f32,
    target_steering_degrees: f32,
}

@(private="file")
wheel_sample: WheelJointSample

wheel_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 25, 20, 7, {0, 2, 0})
    }
    s: ^WheelJointSample = &wheel_sample
    s^ = {
        spin_speed = 0,
        max_spin_torque = 20,
        suspension_hertz = 2,
        suspension_damping_ratio = 0.7,
        lower_translation = -1,
        upper_translation = 1,
        enable_suspension = false,
        enable_spin_motor = false,
        enable_suspension_limit = false,

        enable_steering = false,
        steering_hertz = 1,
        steering_damping_ratio = 0.7,
        enable_steering_limit = false,
        lower_steering_degrees = -45,
        upper_steering_degrees = 45,
        max_steering_torque = 20,
        target_steering_degrees = 0,
    }

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 2, 0}
    body_def.rotation = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisY, b3.Vec3_axisZ)
    s.body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    hull: ^b3.HullData = b3.CreateCylinder(0.25, 0.4, 0, 12)
    _ = b3.CreateHullShape(s.body_id, shape_def, hull)
    b3.DestroyHull(hull)

    joint_def: b3.WheelJointDef = b3.DefaultWheelJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.bodyIdB = s.body_id
    joint_def.base.localFrameA.p = {0, 3, 0}
    joint_def.base.localFrameA.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisX, b3.Vec3_axisY)
    joint_def.base.localFrameB.p = {0, 0, 0}
    joint_def.base.localFrameB.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
    joint_def.base.collideConnected = true
    joint_def.enableSuspensionLimit = s.enable_suspension_limit
    joint_def.lowerSuspensionLimit = s.lower_translation
    joint_def.upperSuspensionLimit = s.upper_translation
    joint_def.enableSuspensionSpring = s.enable_suspension
    joint_def.suspensionHertz = s.suspension_hertz
    joint_def.suspensionDampingRatio = s.suspension_damping_ratio
    joint_def.enableSpinMotor = s.enable_spin_motor
    joint_def.maxSpinTorque = s.max_spin_torque
    joint_def.spinSpeed = s.spin_speed
    joint_def.enableSteering = s.enable_steering
    joint_def.steeringHertz = s.steering_hertz
    joint_def.steeringDampingRatio = s.steering_damping_ratio
    joint_def.targetSteeringAngle = b3.PI / 180 * s.target_steering_degrees
    joint_def.maxSteeringTorque = s.max_steering_torque
    joint_def.enableSteeringLimit = s.enable_steering_limit
    joint_def.lowerSteeringLimit = b3.PI / 180 * s.lower_steering_degrees
    joint_def.upperSteeringLimit = b3.PI / 180 * s.upper_steering_degrees

    s.joint_id = b3.CreateWheelJoint(ctx.world, joint_def)
}

wheel_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^WheelJointSample = &wheel_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiCheckbox(ui, "Suspension Limit", &s.enable_suspension_limit) {
        b3.WheelJoint_EnableSuspensionLimit(s.joint_id, s.enable_suspension_limit)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_suspension_limit {
        if b3o.UiSlider(ui, "Min Limit", &s.lower_translation, -10, 10) {
            s.lower_translation = min(s.lower_translation, s.upper_translation)
            b3.WheelJoint_SetSuspensionLimits(s.joint_id, s.lower_translation, s.upper_translation)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Max Limit", &s.upper_translation, -10, 10) {
            s.upper_translation = max(s.upper_translation, s.lower_translation)
            b3.WheelJoint_SetSuspensionLimits(s.joint_id, s.lower_translation, s.upper_translation)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Motor", &s.enable_spin_motor) {
        b3.WheelJoint_EnableSpinMotor(s.joint_id, s.enable_spin_motor)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_spin_motor {
        if b3o.UiSlider(ui, "Max Torque", &s.max_spin_torque, 0, 100) {
            b3.WheelJoint_SetMaxSpinTorque(s.joint_id, s.max_spin_torque)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Speed", &s.spin_speed, -10, 10) {
            b3.WheelJoint_SetSpinMotorSpeed(s.joint_id, s.spin_speed)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Suspension Spring", &s.enable_suspension) {
        b3.WheelJoint_EnableSuspension(s.joint_id, s.enable_suspension)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_suspension {
        if b3o.UiSlider(ui, "Suspension Hertz", &s.suspension_hertz, 0, 10) {
            b3.WheelJoint_SetSuspensionHertz(s.joint_id, s.suspension_hertz)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Suspension Damping", &s.suspension_damping_ratio, 0, 2) {
            b3.WheelJoint_SetSuspensionDampingRatio(s.joint_id, s.suspension_damping_ratio)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Steering", &s.enable_steering) {
        b3.WheelJoint_EnableSteering(s.joint_id, s.enable_steering)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_steering {
        if b3o.UiSlider(ui, "Steering Hertz", &s.steering_hertz, 0, 10) {
            b3.WheelJoint_SetSteeringHertz(s.joint_id, s.steering_hertz)
            b3.Joint_WakeBodies(s.joint_id)
        }

        // the C++ sets the suspension damping from this slider, kept as it is
        if b3o.UiSlider(ui, "Steering Damping", &s.steering_damping_ratio, 0, 2) {
            b3.WheelJoint_SetSuspensionDampingRatio(s.joint_id, s.suspension_damping_ratio)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Steering Degrees", &s.target_steering_degrees, -90, 90) {
            b3.WheelJoint_SetTargetSteeringAngle(s.joint_id, s.target_steering_degrees * b3.PI / 180)
            b3.Joint_WakeBodies(s.joint_id)
        }

        b3o.UiSpace(ui)

        if b3o.UiCheckbox(ui, "Steering Limit", &s.enable_steering_limit) {
            b3.WheelJoint_EnableSteeringLimit(s.joint_id, s.enable_steering_limit)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if s.enable_steering_limit {
            if b3o.UiSlider(ui, "Min Degrees", &s.lower_steering_degrees, -90, 0) {
                b3.WheelJoint_SetSteeringLimits(s.joint_id, b3.PI / 180 * s.lower_steering_degrees, b3.PI / 180 * s.upper_steering_degrees)
                b3.Joint_WakeBodies(s.joint_id)
            }

            if b3o.UiSlider(ui, "Max Degrees", &s.upper_steering_degrees, 0, 90) {
                b3.WheelJoint_SetSteeringLimits(s.joint_id, b3.PI / 180 * s.lower_steering_degrees, b3.PI / 180 * s.upper_steering_degrees)
                b3.Joint_WakeBodies(s.joint_id)
            }
        }
    }
}

wheel_joint_render :: proc(ctx: ^b3o.SampleContext) {
    angle: f32 = b3.WheelJoint_GetSteeringAngle(wheel_sample.joint_id)
    b3o.DrawTextLine(ctx, "steering degrees = %.1f", 180 / b3.PI * angle)
}
