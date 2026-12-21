// Port of box3d/samples/sample_joint.cpp (ball and chain, door, bridge, fold out, locked joints, motion lock joint)
package box3d_sample_joint

import b3 "../../box3d"
import b3o "../.."

// ------------------------------------------------------------------------------------------------
// Ball and Chain
// ------------------------------------------------------------------------------------------------

ball_and_chain_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 180, 15, 50, {0, -20, 0})
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    link_radius: f32 = 0.125
    link_extent: f32 = 0.5
    capsule: b3.Capsule = {{-link_extent, 0, 0}, {link_extent, 0, 0}, link_radius}
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    link_count: int = 32

    body_def.type = .dynamicBody
    parent: b3.BodyId = ground_body
    joint_def: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
    joint_def.base.localFrameA = b3.Transform_identity
    joint_def.base.localFrameB = {{-link_extent, 0, 0}, b3.Quat_identity}
    joint_def.enableMotor = true
    joint_def.maxMotorTorque = 10

    for i in 0 ..< link_count {
        body_def.position = {(1 + 2 * f32(i)) * link_extent, 0, 0}
        child_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        _ = b3.CreateCapsuleShape(child_id, shape_def, capsule)

        joint_def.base.bodyIdA = parent
        joint_def.base.bodyIdB = child_id
        _ = b3.CreateSphericalJoint(ctx.world, joint_def)

        joint_def.base.localFrameA = {{link_extent, 0, 0}, b3.Quat_identity}
        parent = child_id
    }

    sphere_radius: f32 = 2
    sphere: b3.Sphere = {{0, 0, 0}, sphere_radius}

    body_def.position = {(1 + 2 * f32(link_count)) * link_extent + sphere_radius - link_extent, 0, 0}

    child_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    _ = b3.CreateSphereShape(child_id, shape_def, sphere)
    joint_def.base.bodyIdA = parent
    joint_def.base.bodyIdB = child_id
    joint_def.base.localFrameB = {{-sphere_radius, 0, 0}, b3.Quat_identity}
    _ = b3.CreateSphericalJoint(ctx.world, joint_def)
}

// ------------------------------------------------------------------------------------------------
// Door
// ------------------------------------------------------------------------------------------------

@(private="file")
DoorSample :: struct {
    ground_id: b3.BodyId,
    door_id: b3.BodyId,
    joint_id1: b3.JointId,
    joint_id2: b3.JointId,
    magnitude: f32,
    translation_error1: f32,
    translation_error2: f32,
    constraint_hertz: f32,
    constraint_damping_ratio: f32,
    enable_limit: bool,
    two_joints: bool,
}

@(private="file")
door_sample: DoorSample

door_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 15, {0, 2, 0})
    }
    s: ^DoorSample = &door_sample
    // the C++ leaves the limit flag unset; the joints are made with the limit on, so the checkbox starts checked
    s^ = {
        joint_id1 = b3.nullJointId,
        joint_id2 = b3.nullJointId,
        enable_limit = true,
    }

    s.ground_id = b3o.AddGroundBox(ctx, 20)

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, 1.5, 0}
        body_def.gravityScale = 2
        s.door_id = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 1000

        box: b3.BoxHull = b3.MakeBoxHull(0.75, 1.5, 0.1)
        _ = b3.CreateHullShape(s.door_id, shape_def, &box.base)
    }

    s.magnitude = 50000
    s.two_joints = true
    s.constraint_hertz = 120
    s.constraint_damping_ratio = 0

    door_create_joints(ctx)
}

@(private="file")
door_create_joints :: proc(ctx: ^b3o.SampleContext) {
    s: ^DoorSample = &door_sample
    if b3.Joint_IsValid(s.joint_id1) {
        b3.DestroyJoint(s.joint_id1, false)
        s.joint_id1 = b3.nullJointId
    }

    if b3.Joint_IsValid(s.joint_id2) {
        b3.DestroyJoint(s.joint_id2, false)
        s.joint_id2 = b3.nullJointId
    }

    axis_quat: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)

    {
        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = s.ground_id
        joint_def.base.bodyIdB = s.door_id
        joint_def.base.localFrameA.p = {-0.75, 1, 0}
        joint_def.base.localFrameA.q = axis_quat
        joint_def.base.localFrameB.p = {-0.75, -1.5, 0}
        joint_def.base.localFrameB.q = axis_quat
        joint_def.base.constraintHertz = s.constraint_hertz
        joint_def.base.constraintDampingRatio = s.constraint_damping_ratio
        joint_def.enableLimit = true
        joint_def.lowerAngle = b3.DEG_TO_RAD * -90
        joint_def.upperAngle = b3.DEG_TO_RAD * 90
        joint_def.enableSpring = true
        joint_def.hertz = 1
        joint_def.dampingRatio = 0.5
        joint_def.enableMotor = false
        joint_def.maxMotorTorque = 100
        joint_def.motorSpeed = 0
        joint_def.base.drawScale = 2

        s.joint_id1 = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    if s.two_joints {
        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = s.ground_id
        joint_def.base.bodyIdB = s.door_id
        joint_def.base.localFrameA.p = {-0.75, 4, 0}
        joint_def.base.localFrameA.q = axis_quat
        joint_def.base.localFrameB.p = {-0.75, 1.5, 0}
        joint_def.base.localFrameB.q = axis_quat
        joint_def.base.constraintHertz = s.constraint_hertz
        joint_def.base.constraintDampingRatio = s.constraint_damping_ratio
        joint_def.enableLimit = true
        joint_def.lowerAngle = b3.DEG_TO_RAD * -90
        joint_def.upperAngle = b3.DEG_TO_RAD * 90
        joint_def.enableSpring = true
        joint_def.hertz = 1
        joint_def.dampingRatio = 0.5
        joint_def.enableMotor = false
        joint_def.maxMotorTorque = 100
        joint_def.motorSpeed = 0
        joint_def.base.drawScale = 2

        s.joint_id2 = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }
}

// Ctrl + left click pushes the shape under the cursor. The host also starts the mouse grab on the same click (the C++ skips the base
// MouseDown for this case): see the report.
door_mouse_down :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2, button: b3o.MouseButton) {
    s: ^DoorSample = &door_sample
    if button == .LEFT && b3o.InputControl(ctx.input) {
        origin, direction := b3o.CameraPickRay(&ctx.camera, point)

        filter: b3.QueryFilter = b3.DefaultQueryFilter()
        result: b3.RayResult = b3.World_CastRayClosest(ctx.world, origin, direction * 2000, filter)

        if result.hit {
            body_id: b3.BodyId = b3.Shape_GetBody(result.shapeId)

            impulse: b3.Vec3 = s.magnitude * b3.Normalize(direction)
            b3.Body_ApplyLinearImpulse(body_id, impulse, result.point, true)
        }
    }
}

door_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^DoorSample = &door_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiButton(ui, "Impulse") {
        p: b3.Pos = b3.Body_GetWorldPoint(s.door_id, {0.75, 0, 0})
        b3.Body_ApplyLinearImpulse(s.door_id, {0, 0, -s.magnitude}, p, true)
        s.translation_error1 = 0
        s.translation_error2 = 0
    }

    _ = b3o.UiSlider(ui, "Magnitude", &s.magnitude, 1000, 100000)

    if b3o.UiCheckbox(ui, "Limit", &s.enable_limit) {
        b3.RevoluteJoint_EnableLimit(s.joint_id1, s.enable_limit)

        if b3.Joint_IsValid(s.joint_id2) {
            b3.RevoluteJoint_EnableLimit(s.joint_id2, s.enable_limit)
        }
    }

    if b3o.UiCheckbox(ui, "Two joints", &s.two_joints) {
        door_create_joints(ctx)
    }

    if b3o.UiSlider(ui, "Hertz", &s.constraint_hertz, 15, 240) {
        b3.Joint_SetConstraintTuning(s.joint_id1, s.constraint_hertz, s.constraint_damping_ratio)

        if b3.IS_NON_NULL(s.joint_id2) {
            b3.Joint_SetConstraintTuning(s.joint_id2, s.constraint_hertz, s.constraint_damping_ratio)
        }
    }

    if b3o.UiSlider(ui, "Damping", &s.constraint_damping_ratio, 0, 10) {
        b3.Joint_SetConstraintTuning(s.joint_id1, s.constraint_hertz, s.constraint_damping_ratio)

        if b3.IS_NON_NULL(s.joint_id2) {
            b3.Joint_SetConstraintTuning(s.joint_id2, s.constraint_hertz, s.constraint_damping_ratio)
        }
    }
}

door_render :: proc(ctx: ^b3o.SampleContext) {
    s: ^DoorSample = &door_sample

    p: b3.Pos = b3.Body_GetWorldPoint(s.door_id, {0.75, 0, 0})
    b3o.DrawPoint(p, 10, b3o.MakeColor(.DarkKhaki))

    translation_error1: f32 = b3.Joint_GetLinearSeparation(s.joint_id1)
    s.translation_error1 = max(s.translation_error1, translation_error1)
    b3o.DrawTextLine(ctx, "translation error 1 = %g", s.translation_error1)

    if b3.IS_NON_NULL(s.joint_id2) {
        translation_error2: f32 = b3.Joint_GetLinearSeparation(s.joint_id2)
        s.translation_error2 = max(s.translation_error2, translation_error2)
        b3o.DrawTextLine(ctx, "translation error 2 = %g", s.translation_error2)
    }
}

// ------------------------------------------------------------------------------------------------
// Bridge: a suspension bridge
// ------------------------------------------------------------------------------------------------

BRIDGE_COUNT :: 150

@(private="file")
BridgeSample :: struct {
    body_ids: [BRIDGE_COUNT]b3.BodyId,
    gravity_scale: f32,
}

@(private="file")
bridge_sample: BridgeSample

bridge_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 20, 35, {0, 10, 0})
    }
    s: ^BridgeSample = &bridge_sample
    s^ = {}

    b3o.AddGroundBox(ctx, 60)

    ground_id: b3.BodyId = b3.nullBodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    {
        a: f32 = 0.125

        box: b3.BoxHull = b3.MakeBoxHull(a, 0.125, 0.5)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 20

        joint_def: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
        joint_def.base.constraintHertz = 1000
        joint_def.enableSpring = true
        joint_def.hertz = 2
        joint_def.dampingRatio = 1

        s.gravity_scale = 1

        xbase: f32 = -160 * a

        prev_body_id: b3.BodyId = ground_id
        for i in 0 ..< BRIDGE_COUNT {
            body_def: b3.BodyDef = b3.DefaultBodyDef()
            body_def.type = .dynamicBody
            body_def.position = {xbase + a * (1 + 2 * f32(i)), 20, 0}
            body_def.linearDamping = 0.1
            body_def.angularDamping = 0.1
            s.body_ids[i] = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(s.body_ids[i], shape_def, &box.base)

            {
                pivot: b3.Pos = {xbase + 2 * a * f32(i), 20, -0.5}
                joint_def.base.bodyIdA = prev_body_id
                joint_def.base.bodyIdB = s.body_ids[i]
                joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
                joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
                _ = b3.CreateSphericalJoint(ctx.world, joint_def)
            }

            {
                pivot: b3.Pos = {xbase + 2 * a * f32(i), 20, 0.5}
                joint_def.base.bodyIdA = prev_body_id
                joint_def.base.bodyIdB = s.body_ids[i]
                joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
                joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
                _ = b3.CreateSphericalJoint(ctx.world, joint_def)
            }

            prev_body_id = s.body_ids[i]
        }

        {
            pivot: b3.Pos = {xbase + 2 * a * BRIDGE_COUNT, 20, -0.5}
            joint_def.base.bodyIdA = prev_body_id
            joint_def.base.bodyIdB = ground_id
            joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
            joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
            _ = b3.CreateSphericalJoint(ctx.world, joint_def)
        }

        {
            pivot: b3.Pos = {xbase + 2 * a * BRIDGE_COUNT, 20, 0.5}
            joint_def.base.bodyIdA = prev_body_id
            joint_def.base.bodyIdB = ground_id
            joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
            joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
            _ = b3.CreateSphericalJoint(ctx.world, joint_def)
        }
    }
}

bridge_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^BridgeSample = &bridge_sample
    if b3o.UiSlider(ctx.ui, "Gravity scale", &s.gravity_scale, -1, 1) {
        for i in 0 ..< BRIDGE_COUNT {
            b3.Body_SetGravityScale(s.body_ids[i], s.gravity_scale)
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Fold Out
// ------------------------------------------------------------------------------------------------

fold_out_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 28, {0, 7, 0})
    }

    half_length: f32 = 2
    spacing: f32 = 1

    box: b3.BoxHull = b3.MakeBoxHull(half_length, 0.1, 0.25)

    axis_quat: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)

    joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
    joint_def.base.localFrameA.p = {-half_length, 1, 0}
    joint_def.base.localFrameA.q = axis_quat
    joint_def.base.localFrameB.q = axis_quat
    joint_def.base.drawScale = 0.5
    joint_def.base.constraintHertz = 240
    joint_def.enableMotor = true
    joint_def.maxMotorTorque = 1000

    prev_body_id: b3.BodyId = b3o.AddGroundBox(ctx, 20)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position.y = 0.5 * spacing
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density *= 2

    for i in 0 ..< 6 {
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        x: f32 = half_length if (i & 1) != 0 else -half_length

        joint_def.base.bodyIdA = prev_body_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameB.p = {x, -0.5 * spacing, 0}
        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)

        body_def.position.y += spacing
        joint_def.base.localFrameA.p = {-x, 0.5 * spacing, 0}
        prev_body_id = body_id
    }
}

// ------------------------------------------------------------------------------------------------
// Locked Joints: this test ensures joints work correctly with bodies that have motion locks
// ------------------------------------------------------------------------------------------------

LOCKED_CAPACITY :: 7

@(private="file")
LockedJointsSample :: struct {
    body_ids: [LOCKED_CAPACITY]b3.BodyId,
    lock_ids: [LOCKED_CAPACITY]b3.JointId,
    count: int,
    flags: b3o.MotionLockFlags,
    rotation: i32,
}

@(private="file")
locked_sample: LockedJointsSample

locked_joints_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 40, {0, 5, 0})
    }
    s: ^LockedJointsSample = &locked_sample
    s^ = {}

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    s.flags = {linear_x = true, linear_y = true, linear_z = true}
    s.rotation = i32(b3o.MotionRotation.FREE_ROTATION)

    for i in 0 ..< LOCKED_CAPACITY {
        s.body_ids[i] = b3.nullBodyId
        s.lock_ids[i] = b3.nullJointId
    }

    position: b3.Pos = {-12.5, 10, 0}
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.enableSleep = false

    box: b3.BoxHull = b3.MakeBoxHull(1, 1, 0.5)

    s.count = 0

    force_threshold: f32 = 20000
    torque_threshold: f32 = 10000

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1

    // distance joint
    {
        assert(s.count < LOCKED_CAPACITY)

        body_def.name = "distance"
        body_def.position = position
        body_def.angularDamping = 0.5

        s.body_ids[s.count] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(s.body_ids[s.count], shape_def, &box.base)

        length: f32 = 2
        pivot1: b3.Pos = {position.x, position.y + 1 + length, 0}
        pivot2: b3.Pos = {position.x, position.y + 1, 0}
        joint_def: b3.DistanceJointDef = b3.DefaultDistanceJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = s.body_ids[s.count]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot1)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot2)
        joint_def.length = length
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(s.count))
        _ = b3.CreateDistanceJoint(ctx.world, joint_def)
    }

    position.x += 5
    s.count += 1

    // motor joint
    {
        assert(s.count < LOCKED_CAPACITY)

        body_def.name = "motor"
        body_def.position = position
        s.body_ids[s.count] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(s.body_ids[s.count], shape_def, &box.base)

        joint_def: b3.MotorJointDef = b3.DefaultMotorJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = s.body_ids[s.count]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, position)
        joint_def.maxSpringForce = 1000
        joint_def.maxSpringTorque = 20
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(s.count))
        _ = b3.CreateMotorJoint(ctx.world, joint_def)
    }

    position.x += 5
    s.count += 1

    // prismatic joint
    {
        assert(s.count < LOCKED_CAPACITY)

        body_def.name = "prismatic"
        body_def.position = position
        s.body_ids[s.count] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(s.body_ids[s.count], shape_def, &box.base)

        pivot: b3.Pos = {position.x - 1, position.y, 0}
        joint_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = s.body_ids[s.count]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(s.count))
        _ = b3.CreatePrismaticJoint(ctx.world, joint_def)
    }

    position.x += 5
    s.count += 1

    // revolute joint
    {
        assert(s.count < LOCKED_CAPACITY)

        body_def.name = "revolute"
        body_def.position = position
        s.body_ids[s.count] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(s.body_ids[s.count], shape_def, &box.base)

        pivot: b3.Pos = {position.x - 1, position.y, 0}
        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = s.body_ids[s.count]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(s.count))
        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    position.x += 5
    s.count += 1

    // weld joint
    {
        assert(s.count < LOCKED_CAPACITY)

        body_def.name = "weld"
        body_def.position = position
        s.body_ids[s.count] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(s.body_ids[s.count], shape_def, &box.base)

        pivot: b3.Pos = {position.x - 1, position.y, 0}
        joint_def: b3.WeldJointDef = b3.DefaultWeldJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = s.body_ids[s.count]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
        joint_def.angularHertz = 2
        joint_def.angularDampingRatio = 0.5
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(s.count))
        _ = b3.CreateWeldJoint(ctx.world, joint_def)
    }

    position.x += 5
    s.count += 1

    // wheel joint
    {
        assert(s.count < LOCKED_CAPACITY)

        body_def.name = "wheel"
        body_def.position = position
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
        s.body_ids[s.count] = body_id

        pivot: b3.Pos = {position.x - 1, position.y, 0}
        joint_def: b3.WheelJointDef = b3.DefaultWheelJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
        joint_def.suspensionHertz = 1
        joint_def.suspensionDampingRatio = 0.7
        joint_def.lowerSuspensionLimit = -1
        joint_def.upperSuspensionLimit = 1
        joint_def.enableSuspensionLimit = true
        joint_def.enableSpinMotor = true
        joint_def.maxSpinTorque = 10
        joint_def.spinSpeed = 1
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(s.count))
        _ = b3.CreateWheelJoint(ctx.world, joint_def)
    }

    position.x += 5
    s.count += 1

    locked_joints_apply_locks(ctx)
}

@(private="file")
locked_joints_apply_locks :: proc(ctx: ^b3o.SampleContext) {
    s: ^LockedJointsSample = &locked_sample
    flags: b3o.MotionLockFlags = s.flags
    flags.rotation = b3o.MotionRotation(s.rotation)

    for i in 0 ..< s.count {
        if b3.IS_NON_NULL(s.lock_ids[i]) {
            b3.DestroyJoint(s.lock_ids[i], true)
        }

        s.lock_ids[i] = b3o.LockMotion(ctx, s.body_ids[i], flags)
        b3.Body_SetAwake(s.body_ids[i], true)
    }
}

locked_joints_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^LockedJointsSample = &locked_sample
    ui: ^b3o.Ui = ctx.ui

    changed: bool = false
    changed = b3o.UiCheckbox(ui, "Lock Linear X", &s.flags.linear_x) || changed
    changed = b3o.UiCheckbox(ui, "Lock Linear Y", &s.flags.linear_y) || changed
    changed = b3o.UiCheckbox(ui, "Lock Linear Z", &s.flags.linear_z) || changed

    rotations: []string = {"free", "spin x", "spin y", "spin z", "fixed"}
    changed = b3o.UiCombo(ui, "Rotation", &s.rotation, rotations) || changed

    if changed {
        locked_joints_apply_locks(ctx)
    }
}

// The C++ polls the L key inside DrawControls; here it works with the panels hidden too
locked_joints_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if ctx.input.key_down[.L] {
        b3.Body_ApplyLinearImpulseToCenter(locked_sample.body_ids[0], {100, 0, 0}, true)
    }
}

// ------------------------------------------------------------------------------------------------
// Motion Lock Joint
// ------------------------------------------------------------------------------------------------

MOTION_LOCK_COUNT :: 4

@(private="file")
MotionLockJointSample :: struct {
    body_ids: [MOTION_LOCK_COUNT]b3.BodyId,
    joint_ids: [MOTION_LOCK_COUNT]b3.JointId,
    sphere_id: b3.BodyId,
}

@(private="file")
motion_lock_sample: MotionLockJointSample

motion_lock_joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 20, 30, {0, 3, 0})
    }
    s: ^MotionLockJointSample = &motion_lock_sample
    s^ = {}

    ground_id: b3.BodyId = b3o.AddGroundBox(ctx, 20)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(1, 0.5, 0.25)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.enableSleep = false

    Preset :: struct {
        name: cstring,
        x, y, z, rotation: bool,
    }

    presets: [MOTION_LOCK_COUNT]Preset = {
        {"point-point", true, true, true, false},
        {"point-line x", false, true, true, false},
        {"point-plane xz", false, true, false, false},
        {"planar xy", false, false, true, true},
    }

    for i in 0 ..< MOTION_LOCK_COUNT {
        position: b3.Pos = {-9 + 6 * f32(i), 4, 0}
        body_def.name = presets[i].name
        body_def.position = position
        s.body_ids[i] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(s.body_ids[i], shape_def, &box.base)

        joint_def: b3.MotionLockJointDef = b3.DefaultMotionLockJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = s.body_ids[i]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, position)
        joint_def.base.collideConnected = true
        joint_def.lockLinearX = presets[i].x
        joint_def.lockLinearY = presets[i].y
        joint_def.lockLinearZ = presets[i].z
        joint_def.lockAngularXY = presets[i].rotation
        s.joint_ids[i] = b3.CreateMotionLockJoint(ctx.world, joint_def)
    }

    {
        position: b3.Pos = {0, 8, 6}
        body_def.name = "spin z"
        body_def.position = position
        platform_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        platform: b3.BoxHull = b3.MakeBoxHull(2, 0.05, 0.5)
        _ = b3.CreateHullShape(platform_id, shape_def, &platform.base)

        mass_data: b3.MassData = b3.Body_GetMassData(platform_id)
        mass_data.inertia = b3.MulSM(1 / mass_data.mass, mass_data.inertia)
        mass_data.mass = 1
        b3.Body_SetMassData(platform_id, mass_data)

        joint_def: b3.MotionLockJointDef = b3.DefaultMotionLockJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = platform_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, position)
        joint_def.lockLinearX = true
        joint_def.lockLinearY = true
        joint_def.lockLinearZ = true
        joint_def.lockAngularXY = true
        _ = b3.CreateMotionLockJoint(ctx.world, joint_def)

        body_def.name = nil
        body_def.position = {0, 9, 6}
        s.sphere_id = b3.CreateBody(ctx.world, body_def)
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(s.sphere_id, shape_def, sphere)

        mass_data = b3.Body_GetMassData(s.sphere_id)
        mass_data.inertia = b3.MulSM(10 / mass_data.mass, mass_data.inertia)
        mass_data.mass = 10
        b3.Body_SetMassData(s.sphere_id, mass_data)
    }
}

motion_lock_joint_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    s: ^MotionLockJointSample = &motion_lock_sample
    if ctx.input.key_down[.L] {
        for i in 0 ..< MOTION_LOCK_COUNT {
            b3.Body_ApplyLinearImpulseToCenter(s.body_ids[i], {5, 5, 5}, true)
            b3.Body_ApplyAngularImpulse(s.body_ids[i], {2, 2, 2}, true)
        }
    }
}

motion_lock_joint_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "Line, plane, point, planar. Press L to push.")
    b3o.DrawTextLine(ctx, "10 kg sphere on a 1 kg locked platform: gap = %.3f m", b3.Body_GetPosition(motion_lock_sample.sphere_id).y - 8.55)
}
