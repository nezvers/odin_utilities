// Port of GeometricMoverSample of box3d/samples/sample_character.cpp
package box3d_sample_character

import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

// What the mover was last struck with. Stays on screen until the next hit.
MoverImpact :: struct {
    point: b3.Pos,
    normal: b3.Vec3,
    speed: f32,
    valid: bool,
}

@(private = "file")
gm_mover: shared.GeometricMover
@(private = "file")
gm_enemy_shape: shared.MoverShapeUserData
@(private = "file")
gm_friendly_shape: shared.MoverShapeUserData
@(private = "file")
gm_tree_shape_user_data: shared.MoverShapeUserData
@(private = "file")
gm_level_mesh: ^b3.MeshData
@(private = "file")
gm_stairs: ^b3.MeshData
@(private = "file")
gm_torus: ^b3.MeshData
@(private = "file")
gm_height_field: ^b3.HeightFieldData
// The mover reads this through a slice
@(private = "file")
gm_ignore_shape_id: [1]b3.ShapeId
@(private = "file")
gm_falling_box_id: b3.BodyId
@(private = "file")
gm_tree_id: b3.BodyId
@(private = "file")
gm_impact_transform: b3.WorldTransform
@(private = "file")
gm_box_impact: MoverImpact
@(private = "file")
gm_tree_impact: MoverImpact
@(private = "file")
gm_tree_spawn: b3.Pos
@(private = "file")
gm_tree_spin: b3.Vec3
@(private = "file")
gm_tree_timer: f32
@(private = "file")
gm_falling_spawn: b3.Pos
@(private = "file")
gm_falling_extent: b3.Vec3
@(private = "file")
gm_falling_spin: b3.Vec3
@(private = "file")
gm_respawn_timer: f32

geometric_mover_create :: proc(ctx: ^b3o.SampleContext) {
    mover_position: b3.Pos = {7.5, 0.75, 9}

    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 5, mover_position)
    }

    gm_box_impact = {}
    gm_tree_impact = {}
    gm_impact_transform = {b3.Pos_zero, b3.Quat_identity}
    gm_tree_timer = 0
    gm_respawn_timer = 0

    mover_def: shared.GeometricMoverDef = shared.DefaultGeometricMoverDef()
    mover_def.position = mover_position
    shared.GeometricMoverInit(&gm_mover)
    shared.GeometricMoverCreate(&gm_mover, ctx.world, &mover_def)
    gm_ignore_shape_id[0] = b3.nullShapeId
    gm_mover.ignoreShapeIds = gm_ignore_shape_id[:]

    path_buffer: [256]u8

    {
        gm_level_mesh = shared.CreateMeshData(shared.MeshPath("test_map01.obj", path_buffer[:]), 1, false, false, true, true)
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        if gm_level_mesh != nil {
            _ = b3.CreateMeshShape(body, shape_def, gm_level_mesh, b3.Vec3_one)
        }

        {
            transform: b3.Transform = {{4, 1, 14}, b3.Quat_identity}
            box: b3.BoxHull = b3.MakeTransformedBoxHull(1, 1, 1, transform)
            _ = b3.CreateHullShape(body, shape_def, &box.base)
        }
        {
            transform: b3.Transform = {{4, 1, 13.95}, b3.Quat_identity}
            box: b3.BoxHull = b3.MakeTransformedBoxHull(1, 1, 1, transform)
            _ = b3.CreateHullShape(body, shape_def, &box.base)
        }
        {
            transform: b3.Transform = {{5.8, 1, 13.7}, b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, 0.1 * b3.PI)}
            box: b3.BoxHull = b3.MakeTransformedBoxHull(1, 1, 1, transform)
            _ = b3.CreateHullShape(body, shape_def, &box.base)
        }
    }

    {
        gm_stairs = shared.CreateMeshData(shared.MeshPath("stairs.obj", path_buffer[:]), 1, false, false, true, true)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-10, 0, 0}

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        if gm_stairs != nil {
            _ = b3.CreateMeshShape(body, shape_def, gm_stairs, {0.75, 0.75, -1.5})
        }
    }

    {
        gm_torus = b3.CreateTorusMesh(10, 12, 2, 1)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-10, 1, -8}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, 0.5 * b3.PI)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateMeshShape(body, shape_def, gm_torus, {-0.75, 1.5, 0.5})
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {20, 0, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        gm_height_field = b3.CreateWave(50, 50, b3.Vec3_one, 0.02, 0.04, true)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHeightFieldShape(body, shape_def, gm_height_field)
    }

    // The tree is longer than the height field is wide, so topple it along the diagonal.
    {
        axis: b3.Vec3 = {1, 0, -1}
        gm_tree_spin = 0.5 * b3.Normalize(axis)
        gm_tree_spawn = {22, 1.5, 2}
        gm_tree_timer = 0
        gm_tree_shape_user_data.maxPush = 10
        gm_tree_shape_user_data.clipVelocity = true
        gm_tree_shape_user_data.canMoverPush = false
        gm_tree_impact = {}
        create_falling_tree(ctx)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 1.4, 6}

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        gm_enemy_shape.maxPush = 1
        gm_enemy_shape.clipVelocity = true
        gm_enemy_shape.canMoverPush = false

        capsule: b3.Capsule = {{0, -0.5, 0}, {0, 0.5, 0}, 0.3}

        shape_def.userData = &gm_enemy_shape
        shape_def.baseMaterial.customColor = u32(b3.HexColor.MediumVioletRed)
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(body, shape_def, &capsule)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 1.4, 5}

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        gm_friendly_shape.maxPush = 0.01
        gm_friendly_shape.clipVelocity = false
        gm_friendly_shape.canMoverPush = false

        capsule: b3.Capsule = {{0, -0.5, 0}, {0, 0.5, 0}, 0.3}

        shape_def.filter = {2, max(u64) & 0xFFFFFFFF, 0}
        shape_def.userData = &gm_friendly_shape
        shape_def.baseMaterial.customColor = u32(b3.HexColor.LimeGreen)
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(body, shape_def, &capsule)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {7, 5, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(body, shape_def, &sphere)
    }

    // Falls through the mover start position on a loop to feed the mover time of impact.
    {
        gm_falling_extent = {1, 0.1, 1}
        gm_falling_spawn = {10.5, 30, 0}
        gm_falling_spin = {0, 0, 0}

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = gm_falling_spawn
        body_def.angularVelocity = gm_falling_spin
        gm_falling_box_id = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.Gold)
        box: b3.BoxHull = b3.MakeBoxHull(gm_falling_extent.x, gm_falling_extent.y, gm_falling_extent.z)
        _ = b3.CreateHullShape(gm_falling_box_id, shape_def, &box.base)

        gm_respawn_timer = 0
        gm_impact_transform = {b3.Pos_zero, b3.Quat_identity}
        gm_box_impact = {}
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {7, 2, -3}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.FloralWhite)
        box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.25, 0.5)
        gm_ignore_shape_id[0] = b3.CreateHullShape(body, shape_def, &box.base)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        body_def.type = .dynamicBody
        body_def.position = {-2, 1.6, 0}
        body_def.gravityScale = 2
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 1000

        box: b3.BoxHull = b3.MakeBoxHull(0.75, 1.5, 0.1)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        axis_quat: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
        offset: b3.Vec3 = {-0.75, 0, 0}

        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = body_def.position + offset
        joint_def.base.localFrameA.q = axis_quat
        joint_def.base.localFrameB.p = offset
        joint_def.base.localFrameB.q = axis_quat

        joint_def.enableLimit = true
        joint_def.lowerAngle = b3.DEG_TO_RAD * -90
        joint_def.upperAngle = b3.DEG_TO_RAD * 90
        joint_def.enableSpring = true
        joint_def.hertz = 1
        joint_def.dampingRatio = 0.5
        joint_def.enableMotor = false
        joint_def.maxMotorTorque = 100
        joint_def.base.drawScale = 2

        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    ctx.third_person = false
}

geometric_mover_destroy :: proc(ctx: ^b3o.SampleContext) {
    ctx.third_person = false
    shared.DestroyMeshData(gm_level_mesh)
    shared.DestroyMeshData(gm_stairs)
    shared.DestroyMeshData(gm_torus)
    b3.DestroyHeightField(gm_height_field)
    gm_level_mesh = nil
    gm_stairs = nil
    gm_torus = nil
    gm_height_field = nil
}

geometric_mover_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes({{0, 0, 0.02}, b3.Quat_identity}, 2)
}

geometric_mover_controls :: proc(ctx: ^b3o.SampleContext) {
    third_person: bool = ctx.third_person
    if b3o.UiCheckbox(ctx.ui, "Third Person (T)", &third_person) {
        b3o.ToggleThirdPerson(ctx)
    }

    _ = b3o.UiCheckbox(ctx.ui, "Clip Velocity", &gm_mover.clipVelocity)
}

geometric_mover_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .T {
        b3o.ToggleThirdPerson(ctx)
    }
}

@(private = "file")
create_falling_tree :: proc(ctx: ^b3o.SampleContext) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = gm_tree_spawn
    body_def.sleepThreshold = 0.2
    gm_tree_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.9
    shape_def.baseMaterial.rollingResistance = 0.05
    shape_def.updateBodyMass = false
    shape_def.userData = &gm_tree_shape_user_data

    y: f32 = 1
    r: f32 = 0.75
    l: f32 = 1.5
    for _ in 0 ..< 22 {
        hull: ^b3.HullData = b3.CreateCylinder(l + 2 * r, r, y - r, 6)
        _ = b3.CreateHullShape(gm_tree_id, shape_def, hull)
        b3.DestroyHull(hull)

        y += l + 2 * r
        r = 0.95 * r
    }

    b3.Body_ApplyMassFromShapes(gm_tree_id)

    center: b3.Pos = b3.Body_GetWorldCenter(gm_tree_id)
    b3.Body_SetAngularVelocity(gm_tree_id, gm_tree_spin)
    b3.Body_SetLinearVelocity(gm_tree_id, b3.Cross(gm_tree_spin, b3o.PosToVec3(center - gm_tree_spawn)))
}

// Spin about the base so the trunk sweeps down through anything standing in the fall line.
@(private = "file")
reset_falling_tree :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyBody(gm_tree_id)
    create_falling_tree(ctx)
}

BodyTOIResult :: struct {
    fraction: f32,
    point: b3.Pos,
    normal: b3.Vec3,
}

// vendor: Body_TimeOfImpactMover is not in vendor:box3d. Same query built from b3.TimeOfImpact: the mover capsule swept along its translation against
// every hull shape of the body swept from its start to its end pose; the earliest hit wins. Only hull shapes are swept (the box and the tree are hulls).
@(private = "file")
body_time_of_impact_mover :: proc(body_id: b3.BodyId, mover_origin: b3.Pos, mover: b3.Capsule, translation: b3.Vec3, filter: b3.QueryFilter,
    start: b3.WorldTransform, end: b3.WorldTransform) -> BodyTOIResult {
    result: BodyTOIResult = {fraction = 1}

    start_tf: b3.Transform = b3o.Tf(start)
    end_tf: b3.Transform = b3o.Tf(end)
    local_center: b3.Vec3 = b3.Body_GetLocalCenter(body_id)

    body_sweep: b3.Sweep = {
        localCenter = local_center,
        c1 = start_tf.p + b3.RotateVector(start_tf.q, local_center),
        c2 = end_tf.p + b3.RotateVector(end_tf.q, local_center),
        q1 = start_tf.q,
        q2 = end_tf.q,
    }

    origin: b3.Vec3 = b3o.PosToVec3(mover_origin)
    mover_sweep: b3.Sweep = {c1 = origin, c2 = origin + translation, q1 = b3.Quat_identity, q2 = b3.Quat_identity}
    mover_points: [2]b3.Vec3 = {mover.center1, mover.center2}
    mover_proxy: b3.ShapeProxy = {raw_data(mover_points[:]), 2, mover.radius}

    shape_ids: [64]b3.ShapeId
    count: i32 = b3.Body_GetShapes(body_id, raw_data(shape_ids[:]), len(shape_ids))
    for i in 0 ..< int(count) {
        hull: ^b3.HullData = b3.Shape_GetHull(shape_ids[i])
        if hull == nil { continue }
        points: Maybe(^b3.Vec3) = b3.GetHullPoints(hull)
        if points == nil { continue }

        input: b3.TOIInput = {
            proxyA = {cast([^]b3.Vec3)points.?, hull.vertexCount, 0},
            proxyB = mover_proxy,
            sweepA = body_sweep,
            sweepB = mover_sweep,
            maxFraction = result.fraction,
        }
        output: b3.TOIOutput = b3.TimeOfImpact(input)
        if output.state == .Hit && output.fraction < result.fraction {
            result.fraction = output.fraction
            result.point = b3.ToPos(output.point)
            result.normal = output.normal
        }
    }

    return result
}

// The normal points from the body to the mover, so approach gives a positive speed.
@(private = "file")
make_impact :: proc(body_id: b3.BodyId, toi: BodyTOIResult) -> MoverImpact {
    point_velocity: b3.Vec3 = b3.Body_GetWorldPointVelocity(body_id, toi.point)
    speed: f32 = b3.Dot(toi.normal, point_velocity - gm_mover.velocity)

    return {toi.point, toi.normal, speed, true}
}

@(private = "file")
draw_impact :: proc(impact: MoverImpact, hex_color: b3.HexColor) {
    if !impact.valid {
        return
    }

    color: b3o.Vec4 = b3o.MakeColor(hex_color)
    tip: b3.Pos = impact.point + 0.5 * impact.normal

    b3o.DrawPoint(impact.point, 6, color)
    b3o.DrawArrow(impact.point, tip, color)
    b3o.DrawString3D(tip, color, " %.1f m/s", impact.speed)
}

// True once the body has held still for a second.
@(private = "file")
settled_for_one_second :: proc(ctx: ^b3o.SampleContext, body_id: b3.BodyId, timer: ^f32) -> bool {
    if b3.Body_IsAwake(body_id) {
        timer^ = 0
        return false
    }

    timer^ += 1 / ctx.hertz if ctx.hertz > 0 else 0
    if timer^ < 1 {
        return false
    }

    timer^ = 0
    return true
}

// Same sweep as the box, but the tree reports what the character was struck with.
@(private = "file")
update_falling_tree :: proc(ctx: ^b3o.SampleContext, mover_start: b3.Pos, tree_start: b3.WorldTransform) {
    tree_end: b3.WorldTransform = b3.Body_GetTransform(gm_tree_id)
    mover_translation: b3.Vec3 = b3o.PosToVec3(gm_mover.position - mover_start)

    toi: BodyTOIResult = body_time_of_impact_mover(gm_tree_id, mover_start, gm_mover.capsule, mover_translation,
        b3.DefaultQueryFilter(), tree_start, tree_end)

    if toi.fraction < 1 {
        gm_tree_impact = make_impact(gm_tree_id, toi)
    }

    if settled_for_one_second(ctx, gm_tree_id, &gm_tree_timer) {
        reset_falling_tree(ctx)
    }
}

// Sweep the mover capsule against the box motion from this step and keep the box pose at first touch. Both sweeps cover the same interval, so the
// mover translation comes from this step too.
@(private = "file")
update_falling_box :: proc(ctx: ^b3o.SampleContext, mover_start: b3.Pos, box_start: b3.WorldTransform) {
    box_end: b3.WorldTransform = b3.Body_GetTransform(gm_falling_box_id)
    mover_translation: b3.Vec3 = b3o.PosToVec3(gm_mover.position - mover_start)

    toi: BodyTOIResult = body_time_of_impact_mover(gm_falling_box_id, mover_start, gm_mover.capsule,
        mover_translation, b3.DefaultQueryFilter(), box_start, box_end)

    if toi.fraction < 1 {
        gm_impact_transform.p = box_start.p + toi.fraction * b3o.PosToVec3(box_end.p - box_start.p)
        gm_impact_transform.q = b3.NLerp(box_start.q, box_end.q, toi.fraction)
        gm_box_impact = make_impact(gm_falling_box_id, toi)
    }

    if settled_for_one_second(ctx, gm_falling_box_id, &gm_respawn_timer) {
        respawn_falling_box()
    }
}

@(private = "file")
respawn_falling_box :: proc() {
    b3.Body_SetTransform(gm_falling_box_id, gm_falling_spawn, b3.Quat_identity)
    b3.Body_SetLinearVelocity(gm_falling_box_id, b3.Vec3_zero)
    b3.Body_SetAngularVelocity(gm_falling_box_id, gm_falling_spin)
    b3.Body_SetAwake(gm_falling_box_id, true)
}

// The C++ Step() runs code on both sides of Sample::Step(), so this sample steps the world itself (SampleStep)
geometric_mover_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    mover_start: b3.Pos = gm_mover.position
    box_start: b3.WorldTransform = b3.Body_GetTransform(gm_falling_box_id)
    tree_start: b3.WorldTransform = b3.Body_GetTransform(gm_tree_id)

    input: b3o.MoverInput = b3o.GetMoverInput(ctx)
    if input.jump {
        shared.GeometricMoverJump(&gm_mover)
    }

    speed_scale: f32 = 1
    if input.walk {
        speed_scale = 0.25
    } else if gm_mover.onGround && input.sprint {
        speed_scale = 1.5
    }
    time_step: f32 = 1 / ctx.hertz if ctx.hertz > 0 else 0
    shared.GeometricMoverUpdate(&gm_mover, time_step, input.forward, input.right, input.throttle, speed_scale)

    if ctx.third_person {
        ctx.camera.pivot = gm_mover.position
        b3o.CameraUpdate(&ctx.camera)
    }

    shared.GeometricMoverDraw(&gm_mover)

    b3o.DrawTextLine(ctx, "third person (T) = %d", int(ctx.third_person))
    b3o.DrawTextLine(ctx, "deltaX = %g, deltaY = %g", ctx.input.mouse_delta.x, ctx.input.mouse_delta.y)

    b3o.SampleStep(ctx)

    if ctx.did_step {
        update_falling_box(ctx, mover_start, box_start)
        update_falling_tree(ctx, mover_start, tree_start)
    }

    if gm_box_impact.valid {
        b3o.DrawCube(b3o.Tf(gm_impact_transform), 2 * gm_falling_extent, b3o.MakeColorAlpha(.Yellow, 0.4))
    }

    draw_impact(gm_box_impact, .Yellow)
    draw_impact(gm_tree_impact, .Cyan)
}
