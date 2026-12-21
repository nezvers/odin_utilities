// Port of box3d/samples/sample_joint.cpp (driving)
package box3d_sample_joint

import b3 "vendor:box3d"
import b3o "../.."

WHEEL_SPHERE :: 0
WHEEL_CAPSULE :: 1
WHEEL_CYLINDER :: 2

@(private="file")
DrivingSample :: struct {
    height_field: ^b3.HeightFieldData,
    chassis_id: b3.BodyId,
    wheel_ids: [4]b3.BodyId,
    wheel_shape_ids: [4]b3.ShapeId,
    wheel_type: i32,
    cylinder_sides: i32,
    front_left_id: b3.JointId,
    front_right_id: b3.JointId,
    rear_left_id: b3.JointId,
    rear_right_id: b3.JointId,

    spin_speed: f32,
    max_spin_torque: f32,
    suspension_hertz: f32,
    suspension_damping_ratio: f32,
    lower_translation: f32,
    upper_translation: f32,
    steering_hertz: f32,
    steering_damping_ratio: f32,
    lower_steering_degrees: f32,
    upper_steering_degrees: f32,
    max_steering_torque: f32,
    target_steering_degrees: f32,
}

@(private="file")
driving_sample: DrivingSample

driving_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 25, 20, 7, {0, 2, 0})
    }
    s: ^DrivingSample = &driving_sample
    s^ = {
        spin_speed = 30,
        max_spin_torque = 5,
        suspension_hertz = 4,
        suspension_damping_ratio = 0.7,
        lower_translation = -0.2,
        upper_translation = 0.2,
        steering_hertz = 10,
        steering_damping_ratio = 0.7,
        lower_steering_degrees = -45,
        upper_steering_degrees = 45,
        max_steering_torque = 5,
        target_steering_degrees = 0,
        wheel_type = WHEEL_SPHERE,
        cylinder_sides = 16,
    }

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-20, 0, -20}
        ground_id = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        s.height_field = b3.CreateWave(50, 50, {4, 2, 4}, 0.02, 0.04, false)
        _ = b3.CreateHeightFieldShape(ground_id, shape_def, s.height_field)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    {
        body_def.position = {0, 2.5, 0}
        body_def.type = .dynamicBody
        s.chassis_id = b3.CreateBody(ctx.world, body_def)

        shape_def.density = 0.5
        box: b3.BoxHull = b3.MakeBoxHull(2, 0.5, 1)
        _ = b3.CreateHullShape(s.chassis_id, shape_def, &box.base)
    }

    // Keep vehicle upright
    {
        parallel_joint_def: b3.ParallelJointDef = b3.DefaultParallelJointDef()
        parallel_joint_def.base.bodyIdA = ground_id
        parallel_joint_def.base.bodyIdB = s.chassis_id
        parallel_joint_def.base.localFrameA.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
        parallel_joint_def.base.localFrameB.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
        parallel_joint_def.base.drawScale = 2
        parallel_joint_def.base.collideConnected = true
        parallel_joint_def.hertz = 0.5
        parallel_joint_def.dampingRatio = 1
        _ = b3.CreateParallelJoint(ctx.world, parallel_joint_def)
    }

    body_def.type = .dynamicBody
    body_def.allowFastRotation = true
    body_def.rotation = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisY, b3.Vec3_axisZ)

    joint_def: b3.WheelJointDef = b3.DefaultWheelJointDef()
    joint_def.base.bodyIdA = s.chassis_id
    joint_def.base.localFrameA.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisX, b3.Vec3_axisY)
    joint_def.base.localFrameB.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
    joint_def.enableSuspensionLimit = true
    joint_def.lowerSuspensionLimit = s.lower_translation
    joint_def.upperSuspensionLimit = s.upper_translation
    joint_def.enableSuspensionSpring = true
    joint_def.suspensionHertz = s.suspension_hertz
    joint_def.suspensionDampingRatio = s.suspension_damping_ratio
    joint_def.enableSpinMotor = true
    joint_def.maxSpinTorque = s.max_spin_torque
    joint_def.enableSteering = true
    joint_def.steeringHertz = s.steering_hertz
    joint_def.steeringDampingRatio = s.steering_damping_ratio
    joint_def.targetSteeringAngle = 0
    joint_def.maxSteeringTorque = s.max_steering_torque
    joint_def.enableSteeringLimit = true
    joint_def.lowerSteeringLimit = b3.PI / 180 * s.lower_steering_degrees
    joint_def.upperSteeringLimit = b3.PI / 180 * s.upper_steering_degrees

    {
        body_def.position = {1.5, 2, 0.8}
        s.wheel_ids[0] = b3.CreateBody(ctx.world, body_def)

        joint_def.base.bodyIdB = s.wheel_ids[0]
        joint_def.base.localFrameA.p = {1.5, -0.5, 0.8}
        joint_def.enableSteering = true
        joint_def.enableSpinMotor = false
        s.front_left_id = b3.CreateWheelJoint(ctx.world, joint_def)
    }

    {
        body_def.position = {1.5, 2, -0.8}
        s.wheel_ids[1] = b3.CreateBody(ctx.world, body_def)

        joint_def.base.bodyIdB = s.wheel_ids[1]
        joint_def.base.localFrameA.p = {1.5, -0.5, -0.8}
        joint_def.enableSteering = true
        joint_def.enableSpinMotor = false
        s.front_right_id = b3.CreateWheelJoint(ctx.world, joint_def)
    }

    {
        body_def.position = {-1.5, 2, 0.8}
        s.wheel_ids[2] = b3.CreateBody(ctx.world, body_def)

        joint_def.base.bodyIdB = s.wheel_ids[2]
        joint_def.base.localFrameA.p = {-1.5, -0.5, 0.8}
        joint_def.enableSteering = false
        joint_def.enableSpinMotor = true
        s.rear_left_id = b3.CreateWheelJoint(ctx.world, joint_def)
    }

    {
        body_def.position = {-1.5, 2, -0.8}
        s.wheel_ids[3] = b3.CreateBody(ctx.world, body_def)

        joint_def.base.bodyIdB = s.wheel_ids[3]
        joint_def.base.localFrameA.p = {-1.5, -0.5, -0.8}
        joint_def.enableSteering = false
        joint_def.enableSpinMotor = true
        s.rear_right_id = b3.CreateWheelJoint(ctx.world, joint_def)
    }

    for i in 0 ..< 4 {
        s.wheel_shape_ids[i] = b3.nullShapeId
    }

    driving_create_wheel_shapes()

    ctx.third_person = false
}

driving_destroy :: proc(ctx: ^b3o.SampleContext) {
    // the third person camera is the host's: leave it
    ctx.third_person = false
    b3.DestroyHeightField(driving_sample.height_field)
    driving_sample.height_field = nil
}

@(private="file")
driving_create_wheel_shapes :: proc() {
    s: ^DrivingSample = &driving_sample

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 2
    shape_def.baseMaterial.friction = 3

    radius: f32 = 0.4
    width: f32 = 0.25

    cylinder: ^b3.HullData
    if s.wheel_type == WHEEL_CYLINDER {
        w: f32 = 1.5 * width
        cylinder = b3.CreateCylinder(w, radius, -0.5 * w, s.cylinder_sides)
    }

    for i in 0 ..< 4 {
        if b3.IS_NON_NULL(s.wheel_shape_ids[i]) {
            b3.DestroyShape(s.wheel_shape_ids[i], false)
        }

        body_id: b3.BodyId = s.wheel_ids[i]

        switch s.wheel_type {
        case WHEEL_SPHERE:
            sphere: b3.Sphere = {b3.Vec3_zero, radius}
            s.wheel_shape_ids[i] = b3.CreateSphereShape(body_id, shape_def, &sphere)

        case WHEEL_CAPSULE:
            capsule: b3.Capsule = {{0, -0.5 * width, 0}, {0, 0.5 * width, 0}, radius}
            s.wheel_shape_ids[i] = b3.CreateCapsuleShape(body_id, shape_def, &capsule)

        case WHEEL_CYLINDER:
            s.wheel_shape_ids[i] = b3.CreateHullShape(body_id, shape_def, cylinder)
        }
    }

    if cylinder != nil {
        b3.DestroyHull(cylinder)
    }
}

driving_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .T {
        b3o.ToggleThirdPerson(ctx)
    }
}

driving_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^DrivingSample = &driving_sample
    ui: ^b3o.Ui = ctx.ui

    b3o.UiLabel(ui, "Wheels")
    if b3o.UiRadio(ui, "Sphere", &s.wheel_type, WHEEL_SPHERE) {
        driving_create_wheel_shapes()
    }

    if b3o.UiRadio(ui, "Capsule", &s.wheel_type, WHEEL_CAPSULE) {
        driving_create_wheel_shapes()
    }

    if b3o.UiRadio(ui, "Cylinder", &s.wheel_type, WHEEL_CYLINDER) {
        driving_create_wheel_shapes()
    }

    if b3o.UiSliderInt(ui, "Sides", &s.cylinder_sides, 3, 32) && s.wheel_type == WHEEL_CYLINDER {
        driving_create_wheel_shapes()
    }

    b3o.UiSpace(ui)

    b3o.UiLabel(ui, "Suspension")
    if b3o.UiSlider(ui, "Suspension Min", &s.lower_translation, -10, 10) {
        s.lower_translation = min(s.lower_translation, s.upper_translation)
        b3.WheelJoint_SetSuspensionLimits(s.front_left_id, s.lower_translation, s.upper_translation)
        b3.WheelJoint_SetSuspensionLimits(s.front_right_id, s.lower_translation, s.upper_translation)
        b3.WheelJoint_SetSuspensionLimits(s.rear_left_id, s.lower_translation, s.upper_translation)
        b3.WheelJoint_SetSuspensionLimits(s.rear_right_id, s.lower_translation, s.upper_translation)
    }

    if b3o.UiSlider(ui, "Suspension Max", &s.upper_translation, -10, 10) {
        s.upper_translation = max(s.upper_translation, s.lower_translation)
        b3.WheelJoint_SetSuspensionLimits(s.front_left_id, s.lower_translation, s.upper_translation)
        b3.WheelJoint_SetSuspensionLimits(s.front_right_id, s.lower_translation, s.upper_translation)
        b3.WheelJoint_SetSuspensionLimits(s.rear_left_id, s.lower_translation, s.upper_translation)
        b3.WheelJoint_SetSuspensionLimits(s.rear_right_id, s.lower_translation, s.upper_translation)
    }

    if b3o.UiSlider(ui, "Suspension Hertz", &s.suspension_hertz, 0, 10) {
        b3.WheelJoint_SetSuspensionHertz(s.front_left_id, s.suspension_hertz)
        b3.WheelJoint_SetSuspensionHertz(s.front_right_id, s.suspension_hertz)
        b3.WheelJoint_SetSuspensionHertz(s.rear_left_id, s.suspension_hertz)
        b3.WheelJoint_SetSuspensionHertz(s.rear_right_id, s.suspension_hertz)
    }

    if b3o.UiSlider(ui, "Suspension Damping", &s.suspension_damping_ratio, 0, 2) {
        b3.WheelJoint_SetSuspensionDampingRatio(s.front_left_id, s.suspension_damping_ratio)
        b3.WheelJoint_SetSuspensionDampingRatio(s.front_right_id, s.suspension_damping_ratio)
        b3.WheelJoint_SetSuspensionDampingRatio(s.rear_left_id, s.suspension_damping_ratio)
        b3.WheelJoint_SetSuspensionDampingRatio(s.rear_right_id, s.suspension_damping_ratio)
    }

    b3o.UiSpace(ui)

    b3o.UiLabel(ui, "Motor")

    _ = b3o.UiSlider(ui, "Max Torque", &s.max_spin_torque, 0, 100)
    _ = b3o.UiSlider(ui, "Speed", &s.spin_speed, 0, 100)

    b3o.UiSpace(ui)

    b3o.UiLabel(ui, "Steering")

    if b3o.UiSlider(ui, "Steering Hertz", &s.steering_hertz, 0, 10) {
        b3.WheelJoint_SetSteeringHertz(s.front_left_id, s.steering_hertz)
        b3.WheelJoint_SetSteeringHertz(s.front_right_id, s.steering_hertz)
    }

    if b3o.UiSlider(ui, "Steering Damping", &s.steering_damping_ratio, 0, 2) {
        b3.WheelJoint_SetSteeringDampingRatio(s.front_left_id, s.steering_damping_ratio)
        b3.WheelJoint_SetSteeringDampingRatio(s.front_right_id, s.steering_damping_ratio)
    }

    if b3o.UiSlider(ui, "Steering Torque", &s.max_steering_torque, 0, 20) {
        b3.WheelJoint_SetMaxSteeringTorque(s.front_left_id, s.max_steering_torque)
        b3.WheelJoint_SetMaxSteeringTorque(s.front_right_id, s.max_steering_torque)
    }

    if b3o.UiSlider(ui, "Min Deg", &s.lower_steering_degrees, -90, 0) {
        b3.WheelJoint_SetSteeringLimits(s.front_left_id, b3.PI / 180 * s.lower_steering_degrees, b3.PI / 180 * s.upper_steering_degrees)
        b3.WheelJoint_SetSteeringLimits(s.front_right_id, b3.PI / 180 * s.lower_steering_degrees, b3.PI / 180 * s.upper_steering_degrees)
    }

    if b3o.UiSlider(ui, "Max Deg", &s.upper_steering_degrees, 0, 90) {
        b3.WheelJoint_SetSteeringLimits(s.front_left_id, b3.PI / 180 * s.lower_steering_degrees, b3.PI / 180 * s.upper_steering_degrees)
        b3.WheelJoint_SetSteeringLimits(s.front_right_id, b3.PI / 180 * s.lower_steering_degrees, b3.PI / 180 * s.upper_steering_degrees)
    }

    b3o.UiSpace(ui)

    third_person: bool = ctx.third_person
    if b3o.UiCheckbox(ui, "Third Person (T)", &third_person) {
        b3o.ToggleThirdPerson(ctx)
    }
}

driving_render :: proc(ctx: ^b3o.SampleContext) {
    s: ^DrivingSample = &driving_sample

    velocity: b3.Vec3 = b3.Body_GetLinearVelocity(s.chassis_id)
    quat: b3.Quat = b3.Body_GetRotation(s.chassis_id)
    forward: b3.Vec3 = b3.RotateVector(quat, {-1, 0, 0})
    speed: f32 = b3.Dot(velocity, forward)
    b3o.DrawTextLine(ctx, "speed = %.1f", speed)

    left_speed: f32 = b3.WheelJoint_GetSpinSpeed(s.rear_left_id)
    right_speed: f32 = b3.WheelJoint_GetSpinSpeed(s.rear_right_id)
    b3o.DrawTextLine(ctx, "spin speed = %.1f/%.1f", left_speed, right_speed)

    left_spin_torque: f32 = b3.WheelJoint_GetSpinTorque(s.rear_left_id)
    right_spin_torque: f32 = b3.WheelJoint_GetSpinTorque(s.rear_right_id)
    b3o.DrawTextLine(ctx, "spin torque = %.1f/%.1f", left_spin_torque, right_spin_torque)

    angle_left: f32 = b3.WheelJoint_GetSteeringAngle(s.front_left_id)
    angle_right: f32 = b3.WheelJoint_GetSteeringAngle(s.front_right_id)
    b3o.DrawTextLine(ctx, "steering degrees = %.1f/%.1f", 180 / b3.PI * angle_left, 180 / b3.PI * angle_right)

    left_steer_torque: f32 = b3.WheelJoint_GetSteeringTorque(s.front_left_id)
    right_steer_torque: f32 = b3.WheelJoint_GetSteeringTorque(s.front_right_id)
    b3o.DrawTextLine(ctx, "steering torque = %.1f/%.1f", left_steer_torque, right_steer_torque)

    transform: b3.WorldTransform = b3.WorldTransform_identity
    transform.p.y += 0.05
    b3o.DrawAxes(b3o.Tf(transform), 2)
}

driving_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    s: ^DrivingSample = &driving_sample
    throttle: b3o.Vec2

    if ctx.third_person {
        keys: ^[b3o.Key]bool = &ctx.input.key_down
        if keys[.W] {
            throttle.x += 1
            b3.Body_SetAwake(s.chassis_id, true)
        }

        if keys[.S] {
            throttle.x -= 1
            b3.Body_SetAwake(s.chassis_id, true)
        }

        if keys[.A] {
            throttle.y += 1
            b3.Body_SetAwake(s.chassis_id, true)
        }

        if keys[.D] {
            throttle.y -= 1
            b3.Body_SetAwake(s.chassis_id, true)
        }
    }

    max_steering_angle: f32 = 0.25 * b3.PI
    b3.WheelJoint_SetTargetSteeringAngle(s.front_left_id, max_steering_angle * throttle.y)
    b3.WheelJoint_SetTargetSteeringAngle(s.front_right_id, max_steering_angle * throttle.y)

    b3.WheelJoint_SetSpinMotorSpeed(s.rear_left_id, -s.spin_speed * throttle.x)
    b3.WheelJoint_SetSpinMotorSpeed(s.rear_right_id, -s.spin_speed * throttle.x)

    if ctx.third_person {
        transform: b3.WorldTransform = b3.Body_GetTransform(s.chassis_id)
        ctx.camera.pivot = transform.p
        b3o.CameraUpdate(&ctx.camera)
    }
}
