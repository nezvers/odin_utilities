// Port of box3d/samples/sample_joint.cpp (this file: registration, distance, filter, motor, top down friction, prismatic)
package box3d_sample_joint

import b3 "vendor:box3d"
import b3o "../.."
import "core:math"

// The order of the C++ file
@(init)
register_joint :: proc "contextless" () {
    b3o.RegisterSample({category = "Joints", name = "Distance Joint", create = distance_joint_create, controls = distance_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Filter", create = filter_joint_create})
    b3o.RegisterSample({category = "Joints", name = "Motor Joint", create = motor_joint_create, step = motor_joint_step, render = motor_joint_render, controls = motor_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Top Down Friction", create = top_down_friction_create, render = top_down_friction_render, controls = top_down_friction_controls})
    b3o.RegisterSample({category = "Joints", name = "Prismatic", create = prismatic_joint_create, controls = prismatic_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Spherical", create = spherical_joint_create, controls = spherical_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Spherical Motor Frame", create = spherical_motor_frame_create, render = spherical_motor_frame_render, controls = spherical_motor_frame_controls})
    b3o.RegisterSample({category = "Joints", name = "Parallel Spring", create = parallel_joint_create, controls = parallel_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Revolute", create = revolute_joint_create, render = revolute_joint_render, controls = revolute_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Weld", create = weld_joint_create, controls = weld_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Wheel", create = wheel_joint_create, render = wheel_joint_render, controls = wheel_joint_controls})
    b3o.RegisterSample({category = "Joints", name = "Ball and Chain", create = ball_and_chain_create})
    b3o.RegisterSample({category = "Joints", name = "Door", create = door_create, render = door_render, controls = door_controls, mouse_down = door_mouse_down})
    b3o.RegisterSample({category = "Joints", name = "Bridge", create = bridge_create, controls = bridge_controls})
    b3o.RegisterSample({category = "Joints", name = "Fold Out", create = fold_out_create})
    b3o.RegisterSample({category = "Joints", name = "Locked Joints", create = locked_joints_create, step = locked_joints_step, controls = locked_joints_controls})
    b3o.RegisterSample({category = "Joints", name = "Motion Lock Joint", create = motion_lock_joint_create, step = motion_lock_joint_step, render = motion_lock_joint_render})
    b3o.RegisterSample({category = "Joints", name = "Driving", create = driving_create, step = driving_step, render = driving_render, controls = driving_controls, keyboard = driving_keyboard, destroy = driving_destroy})
    b3o.RegisterSample({category = "Joints", name = "Gear Lift", create = gear_lift_create, controls = gear_lift_controls, destroy = gear_lift_destroy})
}

// ------------------------------------------------------------------------------------------------
// Distance Joint: test the distance joint and all options
// ------------------------------------------------------------------------------------------------

DISTANCE_MAX_COUNT :: 20

@(private="file")
DistanceJointSample :: struct {
    ground_id: b3.BodyId,
    body_ids: [DISTANCE_MAX_COUNT]b3.BodyId,
    joint_ids: [DISTANCE_MAX_COUNT]b3.JointId,
    count: i32,
    hertz: f32,
    damping_ratio: f32,
    length: f32,
    tension_force: f32,
    compression_force: f32,
    min_length: f32,
    max_length: f32,
    enable_spring: bool,
    enable_limit: bool,
}

@(private="file")
distance_sample: DistanceJointSample

distance_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 0, 40, {0, 10, 0})
    }
    b3o.AddGroundBox(ctx, 20)

    distance_sample = {}
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    distance_sample.ground_id = b3.CreateBody(ctx.world, body_def)

    distance_sample.count = 0
    distance_sample.hertz = 5
    distance_sample.damping_ratio = 0.5
    distance_sample.length = 1
    distance_sample.min_length = distance_sample.length
    distance_sample.max_length = distance_sample.length
    distance_sample.tension_force = 2000
    distance_sample.compression_force = 100
    distance_sample.enable_spring = false
    distance_sample.enable_limit = false

    for i in 0 ..< DISTANCE_MAX_COUNT {
        distance_sample.body_ids[i] = b3.nullBodyId
        distance_sample.joint_ids[i] = b3.nullJointId
    }

    distance_joint_create_scene(ctx, 1)
}

@(private="file")
distance_joint_create_scene :: proc(ctx: ^b3o.SampleContext, new_count: i32) {
    s: ^DistanceJointSample = &distance_sample
    for i in 0 ..< s.count {
        b3.DestroyJoint(s.joint_ids[i], false)
        s.joint_ids[i] = b3.nullJointId
    }
    for i in 0 ..< s.count {
        b3.DestroyBody(s.body_ids[i])
        s.body_ids[i] = b3.nullBodyId
    }

    s.count = new_count

    radius: f32 = 0.25
    sphere: b3.Sphere = {{0, 0, 0}, radius}

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 20

    y_offset: f32 = 20

    joint_def: b3.DistanceJointDef = b3.DefaultDistanceJointDef()
    joint_def.hertz = s.hertz
    joint_def.dampingRatio = s.damping_ratio
    joint_def.length = s.length
    joint_def.lowerSpringForce = -s.tension_force
    joint_def.upperSpringForce = s.compression_force
    joint_def.minLength = s.min_length
    joint_def.maxLength = s.max_length
    joint_def.enableSpring = s.enable_spring
    joint_def.enableLimit = s.enable_limit

    prev_body_id: b3.BodyId = s.ground_id
    for i in 0 ..< s.count {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.angularDamping = 1
        body_def.position = {s.length * (f32(i) + 1), y_offset, 0}
        s.body_ids[i] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateSphereShape(s.body_ids[i], shape_def, &sphere)

        pivot_a: b3.Pos = {s.length * f32(i), y_offset, 0}
        pivot_b: b3.Pos = {s.length * (f32(i) + 1), y_offset, 0}
        joint_def.base.bodyIdA = prev_body_id
        joint_def.base.bodyIdB = s.body_ids[i]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(prev_body_id, pivot_a)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(s.body_ids[i], pivot_b)
        s.joint_ids[i] = b3.CreateDistanceJoint(ctx.world, joint_def)

        prev_body_id = s.body_ids[i]
    }
}

distance_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^DistanceJointSample = &distance_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiSlider(ui, "Length", &s.length, 0.1, 4) {
        for i in 0 ..< s.count {
            b3.DistanceJoint_SetLength(s.joint_ids[i], s.length)
            b3.Joint_WakeBodies(s.joint_ids[i])
        }
    }

    if b3o.UiCheckbox(ui, "Spring", &s.enable_spring) {
        for i in 0 ..< s.count {
            b3.DistanceJoint_EnableSpring(s.joint_ids[i], s.enable_spring)
            b3.Joint_WakeBodies(s.joint_ids[i])
        }
    }

    if s.enable_spring {
        force_changed: bool = b3o.UiSlider(ui, "Tension", &s.tension_force, 0, 4000)
        force_changed = b3o.UiSlider(ui, "Compression", &s.compression_force, 0, 200) || force_changed
        if force_changed {
            for i in 0 ..< s.count {
                b3.DistanceJoint_SetSpringForceRange(s.joint_ids[i], -s.tension_force, s.compression_force)
                b3.Joint_WakeBodies(s.joint_ids[i])
            }
        }

        if b3o.UiSlider(ui, "Spring Hertz", &s.hertz, 0, 15) {
            for i in 0 ..< s.count {
                b3.DistanceJoint_SetSpringHertz(s.joint_ids[i], s.hertz)
                b3.Joint_WakeBodies(s.joint_ids[i])
            }
        }

        if b3o.UiSlider(ui, "Spring Damping", &s.damping_ratio, 0, 4) {
            for i in 0 ..< s.count {
                b3.DistanceJoint_SetSpringDampingRatio(s.joint_ids[i], s.damping_ratio)
                b3.Joint_WakeBodies(s.joint_ids[i])
            }
        }

        b3o.UiSpace(ui)
    }

    if b3o.UiCheckbox(ui, "Limit", &s.enable_limit) {
        for i in 0 ..< s.count {
            b3.DistanceJoint_EnableLimit(s.joint_ids[i], s.enable_limit)
            b3.Joint_WakeBodies(s.joint_ids[i])
        }
    }

    if s.enable_limit {
        range_changed: bool = b3o.UiSlider(ui, "Min Limit", &s.min_length, 0.1, 4)
        range_changed = b3o.UiSlider(ui, "Max Limit", &s.max_length, 0.1, 4) || range_changed
        if range_changed {
            for i in 0 ..< s.count {
                b3.DistanceJoint_SetLengthRange(s.joint_ids[i], s.min_length, s.max_length)
                b3.Joint_WakeBodies(s.joint_ids[i])
            }
        }

        b3o.UiSpace(ui)
    }

    count: i32 = s.count
    if b3o.UiSliderInt(ui, "Count", &count, 1, DISTANCE_MAX_COUNT) {
        distance_joint_create_scene(ctx, count)
    }
}

// ------------------------------------------------------------------------------------------------
// Filter
// ------------------------------------------------------------------------------------------------

filter_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }
    b3o.AddGroundBox(ctx, 20)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {2, 4, 0}
    body_id1: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
    _ = b3.CreateHullShape(body_id1, shape_def, &box.base)

    body_def.position = {-2, 4, 0}
    body_id2: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(body_id2, shape_def, &box.base)

    joint_def: b3.FilterJointDef = b3.DefaultFilterJointDef()
    joint_def.base.bodyIdA = body_id1
    joint_def.base.bodyIdB = body_id2
    _ = b3.CreateFilterJoint(ctx.world, joint_def)
}

// ------------------------------------------------------------------------------------------------
// Motor Joint: animate a dynamic body. With finite motor forces the body can be blocked by collision with other bodies.
// ------------------------------------------------------------------------------------------------

@(private="file")
MotorJointSample :: struct {
    target_id: b3.BodyId,
    body_id: b3.BodyId,
    joint_id: b3.JointId,
    transform: b3.Transform,
    time: f32,
    speed: f32,
    max_force: f32,
    max_torque: f32,
}

@(private="file")
motor_sample: MotorJointSample

motor_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 0, 25, {0, 8, 0})
    }
    b3o.AddGroundBox(ctx, 20)
    motor_sample = {}
    s: ^MotorJointSample = &motor_sample

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position.y = -1
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    s.transform = {p = {0, 10, 0}, q = b3.Quat_identity}

    // Define a target body
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .kinematicBody
        body_def.position = s.transform.p
        s.target_id = b3.CreateBody(ctx.world, body_def)
    }

    // Define motorized body
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = s.transform.p
        s.body_id = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(1, 0.25, 0.25)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(s.body_id, shape_def, &box.base)

        s.max_force = 400000
        s.max_torque = 500000

        joint_def: b3.MotorJointDef = b3.DefaultMotorJointDef()
        joint_def.base.bodyIdA = s.target_id
        joint_def.base.bodyIdB = s.body_id
        joint_def.linearHertz = 4
        joint_def.linearDampingRatio = 0.7
        joint_def.angularHertz = 4
        joint_def.angularDampingRatio = 0.7
        joint_def.maxSpringForce = s.max_force
        joint_def.maxSpringTorque = s.max_torque

        s.joint_id = b3.CreateMotorJoint(ctx.world, joint_def)
    }

    // Define spring body
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-2, 2, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        joint_def: b3.MotorJointDef = b3.DefaultMotorJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = {-1.75, 3.25, 0}
        joint_def.base.localFrameB.p = {0.25, 0.25, 0}
        joint_def.base.collideConnected = true
        joint_def.linearHertz = 7.5
        joint_def.linearDampingRatio = 0.7
        joint_def.angularHertz = 7.5
        joint_def.angularDampingRatio = 0.7
        joint_def.maxSpringForce = 200000
        joint_def.maxSpringTorque = 10000

        _ = b3.CreateMotorJoint(ctx.world, joint_def)
    }

    s.speed = 0
    s.time = 0
}

motor_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^MotorJointSample = &motor_sample
    ui: ^b3o.Ui = ctx.ui

    _ = b3o.UiSlider(ui, "Speed", &s.speed, -5, 5)

    if b3o.UiSlider(ui, "Max Force", &s.max_force, 0, 1000000) {
        b3.MotorJoint_SetMaxSpringForce(s.joint_id, s.max_force)
    }

    if b3o.UiSlider(ui, "Max Torque", &s.max_torque, 0, 1000000) {
        b3.MotorJoint_SetMaxSpringTorque(s.joint_id, s.max_torque)
    }

    if b3o.UiButton(ui, "Apply Impulse") {
        b3.Body_ApplyLinearImpulseToCenter(s.body_id, {100000, 0, 0}, true)
    }
}

// The C++ Step: the target moves before the world is stepped (the base Step is the host's)
motor_joint_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    s: ^MotorJointSample = &motor_sample

    if dt > 0 {
        s.time += s.speed * dt

        linear_offset: b3.Pos
        linear_offset.x = 6 * math.sin(2 * s.time)
        linear_offset.y = 10 + 4 * math.sin(1 * s.time)
        linear_offset.z = 0

        angular_offset: f32 = 2 * s.time
        s.transform = {linear_offset, b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, angular_offset)}

        b3.Body_SetTargetTransform(s.target_id, b3o.WorldTf(s.transform), dt, true)
    }

    b3o.DrawAxes(s.transform, 1)
}

motor_joint_render :: proc(ctx: ^b3o.SampleContext) {
    s: ^MotorJointSample = &motor_sample
    force: b3.Vec3 = b3.Joint_GetConstraintForce(s.joint_id)
    torque: b3.Vec3 = b3.Joint_GetConstraintTorque(s.joint_id)
    b3o.DrawTextLine(ctx, "force = %3.0f, torque = %3.0f", b3.Length(force), b3.Length(torque))
}

// ------------------------------------------------------------------------------------------------
// Top Down Friction
// ------------------------------------------------------------------------------------------------

@(private="file")
top_down_flash: bool

top_down_friction_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 0, 26, {0, 10, 0})
    }
    top_down_flash = false

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        box: b3.BoxHull = b3.MakeTransformedBoxHull(10, 0.5, 4, {b3.Vec3_zero, b3.Quat_identity})
        _ = b3.CreateHullShape(ground_id, shape_def, &box.base)

        box = b3.MakeTransformedBoxHull(0.5, 10, 4, {{-10, 10, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(ground_id, shape_def, &box.base)

        box = b3.MakeTransformedBoxHull(0.5, 10, 4, {{10, 10, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(ground_id, shape_def, &box.base)

        box = b3.MakeTransformedBoxHull(10, 0.5, 4, {{0, 20, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(ground_id, shape_def, &box.base)
    }

    joint_def: b3.MotorJointDef = b3.DefaultMotorJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.collideConnected = true
    joint_def.maxVelocityForce = 1000
    joint_def.maxVelocityTorque = 1000

    capsule: b3.Capsule = {{-0.25, 0, 0}, {0.25, 0, 0}, 0.25}
    sphere: b3.Sphere = {{0, 0, 0}, 0.35}
    cube: b3.BoxHull = b3.MakeBoxHull(0.35, 0.35, 0.35)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.gravityScale = 0
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.restitution = 0.8

    n: int = 10
    x: f32 = -5
    y: f32 = 15
    for i in 0 ..< n {
        for j in 0 ..< n {
            body_def.position = {x, y, 0}
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

            remainder: int = (n * i + j) % 4
            if remainder == 0 {
                _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
            } else if remainder == 1 {
                _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
            } else {
                _ = b3.CreateHullShape(body_id, shape_def, &cube.base)
            }

            joint_def.base.bodyIdB = body_id
            _ = b3.CreateMotorJoint(ctx.world, joint_def)

            x += 1
        }

        x = -5
        y -= 1
    }
}

top_down_friction_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiButton(ctx.ui, "Explode") {
        def: b3.ExplosionDef = b3.DefaultExplosionDef()
        def.position = {0, 10, 0}
        def.radius = 10
        def.falloff = 5
        def.impulsePerArea = 10000
        b3.World_Explode(ctx.world, def)

        // the controls run after the frame was drawn: the white sphere of the C++ is drawn by the next render
        top_down_flash = true
    }
}

top_down_friction_render :: proc(ctx: ^b3o.SampleContext) {
    if top_down_flash {
        top_down_flash = false
        sphere: b3.Sphere = {{0, 10, 0}, 10}
        b3o.DrawSolidSphere(b3.Transform_identity, sphere, b3o.MakeColor(.White))
    }
}

// ------------------------------------------------------------------------------------------------
// Prismatic
// ------------------------------------------------------------------------------------------------

@(private="file")
PrismaticJointSample :: struct {
    body_id: b3.BodyId,
    joint_id: b3.JointId,
    target_translation: f32,
    motor_speed: f32,
    motor_force: f32,
    hertz: f32,
    damping_ratio: f32,
    lower_translation: f32,
    upper_translation: f32,
    enable_spring: bool,
    enable_motor: bool,
    enable_limit: bool,
}

@(private="file")
prismatic_sample: PrismaticJointSample

prismatic_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }
    s: ^PrismaticJointSample = &prismatic_sample
    s^ = {}

    s.target_translation = 0
    s.motor_speed = 0
    s.motor_force = 20
    s.hertz = 2
    s.damping_ratio = 0.7
    s.lower_translation = -1
    s.upper_translation = 1
    s.enable_spring = true
    s.enable_motor = false
    s.enable_limit = false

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

    joint_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.bodyIdB = s.body_id
    joint_def.base.localFrameA.p = {0, 6.5, 0}
    joint_def.base.localFrameB.p = {0, 1.5, 0}
    joint_def.base.constraintHertz = 120
    joint_def.enableLimit = s.enable_limit
    joint_def.lowerTranslation = s.lower_translation
    joint_def.upperTranslation = s.upper_translation
    joint_def.enableSpring = s.enable_spring
    joint_def.hertz = s.hertz
    joint_def.dampingRatio = s.damping_ratio
    joint_def.targetTranslation = s.target_translation
    joint_def.enableMotor = s.enable_motor
    joint_def.maxMotorForce = s.motor_force
    joint_def.motorSpeed = s.motor_speed

    s.joint_id = b3.CreatePrismaticJoint(ctx.world, joint_def)
}

prismatic_joint_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^PrismaticJointSample = &prismatic_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiCheckbox(ui, "Limit", &s.enable_limit) {
        b3.PrismaticJoint_EnableLimit(s.joint_id, s.enable_limit)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_limit {
        if b3o.UiSlider(ui, "Lower Translation", &s.lower_translation, -10, 10) {
            s.lower_translation = min(s.lower_translation, s.upper_translation)
            b3.PrismaticJoint_SetLimits(s.joint_id, s.lower_translation, s.upper_translation)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Upper Translation", &s.upper_translation, -10, 10) {
            s.upper_translation = max(s.upper_translation, s.lower_translation)
            b3.PrismaticJoint_SetLimits(s.joint_id, s.lower_translation, s.upper_translation)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Motor", &s.enable_motor) {
        b3.PrismaticJoint_EnableMotor(s.joint_id, s.enable_motor)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_motor {
        if b3o.UiSlider(ui, "Max Force", &s.motor_force, 0, 100000) {
            b3.PrismaticJoint_SetMaxMotorForce(s.joint_id, s.motor_force)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Speed", &s.motor_speed, -10, 10) {
            b3.PrismaticJoint_SetMotorSpeed(s.joint_id, s.motor_speed)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }

    b3o.UiSpace(ui)

    if b3o.UiCheckbox(ui, "Spring", &s.enable_spring) {
        b3.PrismaticJoint_EnableSpring(s.joint_id, s.enable_spring)
        b3.Joint_WakeBodies(s.joint_id)
    }

    if s.enable_spring {
        if b3o.UiSlider(ui, "Hertz", &s.hertz, 0, 10) {
            b3.PrismaticJoint_SetSpringHertz(s.joint_id, s.hertz)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Damping", &s.damping_ratio, 0, 2) {
            b3.PrismaticJoint_SetSpringDampingRatio(s.joint_id, s.damping_ratio)
            b3.Joint_WakeBodies(s.joint_id)
        }

        if b3o.UiSlider(ui, "Translation", &s.target_translation, -20, 20) {
            b3.PrismaticJoint_SetTargetTranslation(s.joint_id, s.target_translation)
            b3.Joint_WakeBodies(s.joint_id)
        }
    }
}
