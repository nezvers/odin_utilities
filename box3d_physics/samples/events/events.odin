// Port of box3d/samples/sample_events.cpp
//
// The C++ Step() overrides read the events after Sample::Step(): here that code is the `render` callback of the frame (after the world was
// stepped), the code before Sample::Step() is `step`.
package box3d_sample_events

import b3 "vendor:box3d"
import b3o "../.."

@(init)
register_events :: proc "contextless" () {
    b3o.RegisterSample({category = "Events", name = "Sensor Visit", create = visit_create, render = visit_render})
    b3o.RegisterSample({category = "Events", name = "Hit", create = hit_create, render = hit_render, destroy = hit_destroy})
    b3o.RegisterSample({category = "Events", name = "Move", create = move_create, render = move_render})
    b3o.RegisterSample({category = "Events", name = "Joint", create = joint_create, render = joint_render})
    b3o.RegisterSample({category = "Events", name = "Contact", create = contact_create, step = contact_step, render = contact_render, controls = contact_controls})
    b3o.RegisterSample({category = "Events", name = "Persistent Contact", create = persistent_create, render = persistent_render, destroy = persistent_destroy})
    b3o.RegisterSample({category = "Events", name = "Sensor Hits", create = hits_create, step = hits_step, render = hits_render, controls = hits_controls, destroy = hits_destroy})
    b3o.RegisterSample({category = "Events", name = "Shatter", create = shatter_create, step = shatter_step, render = shatter_render, controls = shatter_controls})
}

// ------------------------------------------------------------------------------------------------
// Sensor Visit
// ------------------------------------------------------------------------------------------------

@(private = "file")
visit_sensor_shape_id: b3.ShapeId

visit_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 20, {0, 5, 0})
    }

    // Visitor
    dynamic_box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 12.5, 0}
    dynamic_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.enableSensorEvents = true
    _ = b3.CreateHullShape(dynamic_body, shape_def, &dynamic_box.base)

    // Sensor
    sensor_box: b3.BoxHull = b3.MakeBoxHull(2, 2, 2)

    body_def.type = .kinematicBody
    body_def.position = {0, 2, 0}
    sensor_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    shape_def.isSensor = true
    shape_def.enableSensorEvents = true
    visit_sensor_shape_id = b3.CreateHullShape(sensor_body, shape_def, &sensor_box.base)
}

visit_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)

    events: b3.SensorEvents = b3.World_GetSensorEvents(ctx.world)

    for i in 0 ..< int(events.beginCount) {
        event: ^b3.SensorBeginTouchEvent = &events.beginEvents[i]
        if b3.ID_EQUALS(event.sensorShapeId, visit_sensor_shape_id) {
            body_id: b3.BodyId = b3.Shape_GetBody(event.visitorShapeId)
            b3.DestroyBody(body_id)
            break
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Hit
// ------------------------------------------------------------------------------------------------

HIT_MAX_EVENTS :: 32

@(private = "file")
hit_grid_mesh: ^b3.MeshData
@(private = "file")
hit_events: [HIT_MAX_EVENTS]b3.ContactHitEvent
@(private = "file")
hit_event_count: int

hit_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 100, {0, 5, 0})
    }

    hit_events = {}

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        MATERIAL_COUNT :: 6
        hit_grid_mesh = b3.CreateGridMesh(20, 20, 8, MATERIAL_COUNT, true)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        materials: [MATERIAL_COUNT]b3.SurfaceMaterial
        for i in 0 ..< MATERIAL_COUNT {
            materials[i] = b3.DefaultSurfaceMaterial()
            materials[i].userMaterialId = u64(i + 1)
        }

        shape_def.materials = raw_data(materials[:])
        shape_def.materialCount = MATERIAL_COUNT

        // the shape copies the materials, the array may go out of scope
        _ = b3.CreateMeshShape(ground_id, shape_def, hit_grid_mesh, b3.Vec3_one)
    }

    joint_def: b3.WeldJointDef = b3.DefaultWeldJointDef()
    joint_def.angularHertz = 10
    joint_def.angularDampingRatio = 2

    r: f32 = 0.75
    y: f32 = r
    l: f32 = 1.5
    offset: f32 = 0.05

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.enableHitEvents = true
    shape_def.baseMaterial.rollingResistance = 0.2
    shape_def.baseMaterial.userMaterialId = 42
    shape_def.updateBodyMass = false

    origin: b3.Vec3 = {0, 0, 0}

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = origin

    prev_body_id: b3.BodyId = {}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    shape_count: int = 22
    velocity_scale: f32 = 0.5
    shapes_per_body: int = 3

    for i in 0 ..< shape_count {
        capsule: b3.Capsule = {{offset, y, 0}, {0, y + l, -offset}, r}
        _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)

        if (i + 1) % shapes_per_body == 0 || i == shape_count - 1 {
            b3.Body_ApplyMassFromShapes(body_id)

            center: b3.Vec3 = b3.Body_GetWorldCenter(body_id)
            omega: b3.Vec3 = {0, 0, -1 * velocity_scale}
            v: b3.Vec3 = b3.Cross(omega, center - origin)
            b3.Body_SetAngularVelocity(body_id, omega)
            b3.Body_SetLinearVelocity(body_id, v)

            if i < shape_count - 1 {
                prev_body_id = body_id

                body_id = b3.CreateBody(ctx.world, body_def)

                if b3.IS_NON_NULL(prev_body_id) {
                    joint_def.base.bodyIdA = prev_body_id
                    joint_def.base.bodyIdB = body_id
                    joint_def.base.localFrameA.p = {0, y + l + r, 0}
                    joint_def.base.localFrameB.p = {0, y + l + r, 0}

                    _ = b3.CreateWeldJoint(ctx.world, joint_def)
                }

                velocity_scale *= 0.75
            }
        }

        y += l + 2 * r
        r = 0.95 * r
        offset = -offset
    }

    hit_event_count = 0
}

hit_destroy :: proc(ctx: ^b3o.SampleContext) {
    if hit_grid_mesh != nil {
        b3.DestroyMesh(hit_grid_mesh)
        hit_grid_mesh = nil
    }
}

hit_render :: proc(ctx: ^b3o.SampleContext) {
    events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
    for i in 0 ..< int(events.hitCount) {
        if hit_event_count >= HIT_MAX_EVENTS {
            break
        }
        hit_events[hit_event_count] = events.hitEvents[i]
        hit_event_count += 1
    }

    transform: b3.Transform = {{0, 0.1, 0}, b3.Quat_identity}
    b3o.DrawAxes(transform, 4)

    for i in 0 ..< hit_event_count {
        p1: b3.Vec3 = hit_events[i].point
        p2: b3.Vec3 = p1 - hit_events[i].approachSpeed * hit_events[i].normal

        b3o.DrawPoint(p1, 10, b3o.MakeColor(.Yellow))
        b3o.DrawLine(p1, p2, b3o.MakeColor(.Yellow))
        b3o.DrawString3D(p1, b3o.MakeColor(.White), "%.1f, %d", hit_events[i].approachSpeed, int(hit_events[i].userMaterialIdA))
    }

    b3o.DrawTextLine(ctx, "event count = %d", hit_event_count)
}

// ------------------------------------------------------------------------------------------------
// Move
// ------------------------------------------------------------------------------------------------

@(private = "file")
move_body_id: b3.BodyId
@(private = "file")
move_local_pivot: b3.Vec3

move_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 40, {0, 5, 0})
    }

    b3o.AddGroundBox(ctx, 40)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    pivot: b3.Vec3 = {0, 1, 0}
    body_def.type = .dynamicBody
    body_def.position = pivot
    body_def.name = "big box"
    move_body_id = b3.CreateBody(ctx.world, body_def)

    move_local_pivot = b3.Body_GetLocalPoint(move_body_id, pivot)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.enableHitEvents = true
    dynamic_box: b3.BoxHull = b3.MakeTransformedBoxHull(0.5, 10, 0.5, {{0, 10, 0}, b3.Quat_identity})
    _ = b3.CreateHullShape(move_body_id, shape_def, &dynamic_box.base)

    center: b3.Vec3 = b3.Body_GetWorldCenter(move_body_id)

    r: b3.Vec3 = pivot - center
    rr: f32 = b3.Dot(r, r)
    if rr > 0 {
        v: b3.Vec3 = {-10, 0, 0}
        omega: b3.Vec3 = (1 / rr) * b3.Cross(v, r)
        b3.Body_SetAngularVelocity(move_body_id, omega)
        b3.Body_SetLinearVelocity(move_body_id, v)
    }
}

move_render :: proc(ctx: ^b3o.SampleContext) {
    move_events: b3.BodyEvents = b3.World_GetBodyEvents(ctx.world)
    for i in 0 ..< int(move_events.moveCount) {
        body: b3.BodyId = move_events.moveEvents[i].bodyId
        if move_events.moveEvents[i].fellAsleep {
            b3o.DrawTextLine(ctx, "%s fell asleep", b3.Body_GetName(body))
        } else {
            b3o.DrawTextLine(ctx, "%s moved", b3.Body_GetName(body))
        }
    }

    vp: b3.Vec3 = b3.Body_GetLocalPointVelocity(move_body_id, move_local_pivot)
    v: b3.Vec3 = b3.Body_GetLinearVelocity(move_body_id)
    omega: b3.Vec3 = b3.Body_GetAngularVelocity(move_body_id)

    b3o.DrawTextLine(ctx, "vp = [%.2f, %.2f, %.2f], v = [%.2f, %.2f, %.2f], w = [%.2f, %.2f, %.2f]", vp.x, vp.y, vp.z, v.x, v.y, v.z, omega.x, omega.y, omega.z)
}

// ------------------------------------------------------------------------------------------------
// Joint: breaks joints when the internal reaction force becomes large, by events instead of polling
// ------------------------------------------------------------------------------------------------

JOINT_COUNT :: 6

@(private = "file")
joint_ids: [JOINT_COUNT]b3.JointId

joint_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 40, {0, 5, 0})
    }

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    for i in 0 ..< JOINT_COUNT {
        joint_ids[i] = b3.nullJointId
    }

    position: b3.Vec3 = {-12.5, 10, 0}
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.enableSleep = false

    box: b3.BoxHull = b3.MakeBoxHull(1, 1, 0.5)

    index: int = 0

    force_threshold: f32 = 3000
    torque_threshold: f32 = 10000

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1

    // distance joint
    {
        assert(index < JOINT_COUNT)

        body_def.position = position
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        length: f32 = 2
        pivot1: b3.Vec3 = {position.x, position.y + 1 + length, 0}
        pivot2: b3.Vec3 = {position.x, position.y + 1, 0}
        joint_def: b3.DistanceJointDef = b3.DefaultDistanceJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot1)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot2)
        joint_def.length = length
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(index))
        joint_ids[index] = b3.CreateDistanceJoint(ctx.world, joint_def)
    }

    position.x += 5
    index += 1

    // motor joint: disabled in the C++ (#if 0)
    joint_ids[index] = {}

    position.x += 5
    index += 1

    // prismatic joint
    {
        assert(index < JOINT_COUNT)

        body_def.position = position
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        pivot: b3.Vec3 = {position.x - 1, position.y, 0}
        joint_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(index))
        joint_ids[index] = b3.CreatePrismaticJoint(ctx.world, joint_def)
    }

    position.x += 5
    index += 1

    // revolute joint
    {
        assert(index < JOINT_COUNT)

        body_def.position = position
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        pivot: b3.Vec3 = {position.x - 1, position.y, 0}
        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(index))
        joint_ids[index] = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    position.x += 5
    index += 1

    // weld joint
    {
        assert(index < JOINT_COUNT)

        body_def.position = position
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

        pivot: b3.Vec3 = {position.x - 1, position.y, 0}
        joint_def: b3.WeldJointDef = b3.DefaultWeldJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdA, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(joint_def.base.bodyIdB, pivot)
        joint_def.angularHertz = 2
        joint_def.angularDampingRatio = 0.5
        joint_def.base.forceThreshold = force_threshold
        joint_def.base.torqueThreshold = torque_threshold
        joint_def.base.collideConnected = true
        joint_def.base.userData = rawptr(uintptr(index))
        joint_ids[index] = b3.CreateWeldJoint(ctx.world, joint_def)
    }

    position.x += 5
    index += 1

    // wheel joint: disabled in the C++ (#if 0)
    joint_ids[index] = {}
}

joint_render :: proc(ctx: ^b3o.SampleContext) {
    // Process joint events
    events: b3.JointEvents = b3.World_GetJointEvents(ctx.world)
    for i in 0 ..< int(events.count) {
        // Destroy the joint if it is still valid
        event: ^b3.JointEvent = &events.jointEvents[i]

        if b3.Joint_IsValid(event.jointId) {
            index: int = int(uintptr(event.userData))
            assert(0 <= index && index < JOINT_COUNT)
            b3.DestroyJoint(event.jointId, true)
            joint_ids[index] = b3.nullJointId
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Contact: contact events transfer shapes from one body to another
// ------------------------------------------------------------------------------------------------

CONTACT_CAPACITY :: 200

@(private = "file")
contact_player_id: b3.BodyId
@(private = "file")
contact_motor_id: b3.JointId
@(private = "file")
contact_walls_id: b3.BodyId
@(private = "file")
contact_core_shape_id: b3.ShapeId
@(private = "file")
contact_debris_ids: [CONTACT_CAPACITY]b3.BodyId
// The body user data of a debris body points at its slot of this array (BodyUserData of the C++)
@(private = "file")
contact_body_user_data: [CONTACT_CAPACITY]int
@(private = "file")
contact_ground_extent, contact_mass_extent, contact_torque, contact_wait: f32

contact_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 35, 60, b3.Vec3_zero)
    }

    contact_ground_extent = 80
    ground_id: b3.BodyId = b3o.AddGroundBox(ctx, contact_ground_extent)

    // The walls live on their own body so a contact can be told apart from the floor. The player rides on the floor at all times, so
    // treating every non-debris body as a wall would strip each pickup the moment it dragged along the ground.
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "walls"
        contact_walls_id = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        extent: f32 = contact_ground_extent + 0.5
        height: f32 = 5
        thickness: f32 = 0.5

        wall: b3.BoxHull = b3.MakeTransformedBoxHull(thickness, height, extent, {{extent, height, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(contact_walls_id, shape_def, &wall.base)

        wall = b3.MakeTransformedBoxHull(thickness, height, extent, {{-extent, height, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(contact_walls_id, shape_def, &wall.base)

        wall = b3.MakeTransformedBoxHull(extent, height, thickness, {{0, height, extent}, b3.Quat_identity})
        _ = b3.CreateHullShape(contact_walls_id, shape_def, &wall.base)

        wall = b3.MakeTransformedBoxHull(extent, height, thickness, {{0, height, -extent}, b3.Quat_identity})
        _ = b3.CreateHullShape(contact_walls_id, shape_def, &wall.base)
    }

    // Player
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.name = "player"
        body_def.position = {0, 1, 0}
        body_def.angularDamping = 0.1
        body_def.enableSleep = false
        contact_player_id = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        // Contact events fire when either shape enables them, so opting in the player alone still reports every collision it has while
        // debris hitting debris stays silent.
        shape_def.enableContactEvents = true

        // Friction is what turns the drive torque into motion
        shape_def.baseMaterial.friction = 0.6
        shape_def.baseMaterial.rollingResistance = 0.1
        shape_def.baseMaterial.customColor = b3.MakeDebugColor(.Plum, .Metallic)

        sphere: b3.Sphere = {b3.Vec3_zero, 1}
        contact_core_shape_id = b3.CreateSphereShape(contact_player_id, shape_def, &sphere)

        contact_torque = 30000

        joint_def: b3.MotorJointDef = b3.DefaultMotorJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = contact_player_id
        joint_def.base.collideConnected = true
        joint_def.maxVelocityTorque = contact_torque
        contact_motor_id = b3.CreateMotorJoint(ctx.world, joint_def)
    }

    for i in 0 ..< CONTACT_CAPACITY {
        contact_debris_ids[i] = b3.nullBodyId
        contact_body_user_data[i] = i
    }

    bounds: b3.AABB = b3.Body_ComputeAABB(contact_player_id)
    extents: b3.Vec3 = b3.AABB_Extents(bounds)
    mass: f32 = b3.Body_GetMass(contact_player_id)
    contact_mass_extent = (mass / 3) * (extents.x + extents.y + extents.z)
    contact_wait = 0.5
}

@(private = "file")
contact_spawn_debris :: proc(ctx: ^b3o.SampleContext) {
    index: int = -1
    for i in 0 ..< CONTACT_CAPACITY {
        if b3.IS_NULL(contact_debris_ids[i]) {
            index = i
            break
        }
    }

    if index == -1 {
        return
    }

    a: f32 = contact_ground_extent - 2
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = b3o.RandomVec3({-a, 1, -a}, {a, 6, a})
    body_def.rotation = b3o.RandomQuat()
    body_def.linearVelocity = b3o.RandomVec3Uniform(-2, 2)
    body_def.angularVelocity = b3o.RandomVec3Uniform(-1, 1)
    body_def.userData = &contact_body_user_data[index]
    contact_debris_ids[index] = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.restitution = 0.3

    if (index + 1) % 3 == 0 {
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(contact_debris_ids[index], shape_def, &sphere)
    } else if (index + 1) % 2 == 0 {
        capsule: b3.Capsule = {{0, -0.25, 0}, {0, 0.25, 0}, 0.25}
        _ = b3.CreateCapsuleShape(contact_debris_ids[index], shape_def, &capsule)
    } else {
        box: b3.BoxHull = b3.MakeBoxHull(0.4, 0.6, 0.5)
        _ = b3.CreateHullShape(contact_debris_ids[index], shape_def, &box.base)
    }
}

// Rebuild a debris shape in the player frame and destroy the body it came from
@(private = "file")
contact_attach_debris :: proc(index: int) {
    debris_id: b3.BodyId = contact_debris_ids[index]
    if b3.IS_NULL(debris_id) {
        return
    }

    player_transform: b3.WorldTransform = b3.Body_GetTransform(contact_player_id)
    debris_transform: b3.WorldTransform = b3.Body_GetTransform(debris_id)
    relative_transform: b3.Transform = b3.InvMulWorldTransforms(player_transform, debris_transform)

    shape_id: b3.ShapeId
    if b3.Body_GetShapes(debris_id, &shape_id, 1) == 0 {
        return
    }

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.enableContactEvents = true
    shape_def.baseMaterial.customColor = u32(b3.HexColor.Gold)

    // Several shapes may land in one step, so take the mass update once at the end
    shape_def.updateBodyMass = false

    #partial switch b3.Shape_GetType(shape_id) {
    case .sphereShape:
        sphere: b3.Sphere = b3.Shape_GetSphere(shape_id)
        sphere.center = b3.TransformPoint(relative_transform, sphere.center)

        _ = b3.CreateSphereShape(contact_player_id, shape_def, &sphere)

    case .capsuleShape:
        capsule: b3.Capsule = b3.Shape_GetCapsule(shape_id)
        capsule.center1 = b3.TransformPoint(relative_transform, capsule.center1)
        capsule.center2 = b3.TransformPoint(relative_transform, capsule.center2)

        _ = b3.CreateCapsuleShape(contact_player_id, shape_def, &capsule)

    case .hullShape:
        // The hull is cloned and baked, so the source body can go away right after
        hull: ^b3.HullData = b3.Shape_GetHull(shape_id)
        _ = b3.CreateTransformedHullShape(contact_player_id, shape_def, hull, relative_transform, b3.Vec3_one)

    case:
        assert(false)
    }

    b3.DestroyBody(debris_id)
    contact_debris_ids[index] = b3.nullBodyId
}

contact_controls :: proc(ctx: ^b3o.SampleContext) {
    _ = b3o.UiSlider(ctx.ui, "torque", &contact_torque, 0, 60000)
}

contact_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // Drive relative to the camera so the controls hold up as the view orbits
    throttle: b3.Vec2 = {0, 0}

    if ctx.input.key_down[.W] { throttle.x += 1 }
    if ctx.input.key_down[.S] { throttle.x -= 1 }
    if ctx.input.key_down[.A] { throttle.y -= 1 }
    if ctx.input.key_down[.D] { throttle.y += 1 }

    forward: b3.Vec3 = -ctx.camera.forward
    forward.y = 0
    forward = b3.Normalize(forward)

    right: b3.Vec3 = ctx.camera.right
    right.y = 0
    right = b3.Normalize(right)

    direction: b3.Vec3 = throttle.x * forward + throttle.y * right
    if b3.Dot(direction, direction) > 0 {
        bounds: b3.AABB = b3.Body_ComputeAABB(contact_player_id)
        extents: b3.Vec3 = b3.AABB_Extents(bounds)
        mass: f32 = b3.Body_GetMass(contact_player_id)
        mass_extent: f32 = (mass / 3) * (extents.x + extents.y + extents.z)
        scale: f32 = mass_extent / contact_mass_extent

        // Rolling without slipping spins about up cross velocity
        axis: b3.Vec3 = b3.Cross(b3.Vec3_axisY, b3.Normalize(direction))
        speed: f32 = 5
        b3.MotorJoint_SetMaxVelocityTorque(contact_motor_id, scale * contact_torque)
        b3.MotorJoint_SetAngularVelocity(contact_motor_id, speed * axis)
    } else {
        b3.MotorJoint_SetAngularVelocity(contact_motor_id, b3.Vec3_zero)
    }
}

contact_render :: proc(ctx: ^b3o.SampleContext) {
    debris_to_attach: [CONTACT_CAPACITY]int
    shapes_to_destroy: [CONTACT_CAPACITY]b3.ShapeId
    attach_count: int = 0
    destroy_count: int = 0

    contact_events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
    for i in 0 ..< int(contact_events.beginCount) {
        event: b3.ContactBeginTouchEvent = contact_events.beginEvents[i]

        player_shape_id: b3.ShapeId = event.shapeIdA
        other_shape_id: b3.ShapeId = event.shapeIdB
        if !b3.ID_EQUALS(b3.Shape_GetBody(player_shape_id), contact_player_id) {
            player_shape_id = event.shapeIdB
            other_shape_id = event.shapeIdA
        }

        // Only the player enables contact events, so one side is always the player
        assert(b3.ID_EQUALS(b3.Shape_GetBody(player_shape_id), contact_player_id))

        other_body_id: b3.BodyId = b3.Shape_GetBody(other_shape_id)
        user_data: ^int = cast(^int)b3.Body_GetUserData(other_body_id)

        if user_data != nil {
            if attach_count < CONTACT_CAPACITY {
                debris_to_attach[attach_count] = user_data^
                attach_count += 1
            }
        } else if b3.ID_EQUALS(other_body_id, contact_walls_id) && !b3.ID_EQUALS(player_shape_id, contact_core_shape_id) {
            // An accreted shape scraped a wall. The core is exempt or the player would dissolve.
            found: bool = false
            for j in 0 ..< destroy_count {
                if b3.ID_EQUALS(player_shape_id, shapes_to_destroy[j]) {
                    found = true
                    break
                }
            }

            // Avoid double deletion
            if !found && destroy_count < CONTACT_CAPACITY {
                shapes_to_destroy[destroy_count] = player_shape_id
                destroy_count += 1
            }
        }
    }

    for i in 0 ..< attach_count {
        contact_attach_debris(debris_to_attach[i])
    }

    for i in 0 ..< destroy_count {
        update_mass: bool = false
        b3.DestroyShape(shapes_to_destroy[i], update_mass)
    }

    if attach_count > 0 || destroy_count > 0 {
        b3.Body_ApplyMassFromShapes(contact_player_id)
    }

    if ctx.hertz > 0 && !ctx.pause {
        contact_wait -= 1 / ctx.hertz
        if contact_wait < 0 {
            contact_spawn_debris(ctx)
            contact_wait += 0.5
        }
    }

    b3o.DrawTextLine(ctx, "move using WASD")
    b3o.DrawTextLine(ctx, "player shape count = %d", b3.Body_GetShapeCount(contact_player_id))
}

// ------------------------------------------------------------------------------------------------
// Persistent Contact
// ------------------------------------------------------------------------------------------------

@(private = "file")
persistent_contact_id: b3.ContactId
@(private = "file")
persistent_mesh_data: ^b3.MeshData

persistent_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 40, {0, 5, 0})
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        persistent_mesh_data = b3.CreateGridMesh(20, 20, 2, 2, true)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateMeshShape(ground_id, shape_def, persistent_mesh_data, b3.Vec3_one)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-18, 1, 0.5}
        body_def.linearVelocity = {4, 0, 0}

        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 20
        shape_def.enableContactEvents = true
        shape_def.baseMaterial.rollingResistance = 0.01
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
    }

    persistent_contact_id = b3.nullContactId
}

persistent_destroy :: proc(ctx: ^b3o.SampleContext) {
    if persistent_mesh_data != nil {
        b3.DestroyMesh(persistent_mesh_data)
        persistent_mesh_data = nil
    }
}

persistent_render :: proc(ctx: ^b3o.SampleContext) {
    events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
    for i in 0 ..< min(int(events.beginCount), 1) {
        persistent_contact_id = events.beginEvents[i].contactId
    }

    for i in 0 ..< int(events.endCount) {
        if b3.ID_EQUALS(persistent_contact_id, events.endEvents[i].contactId) {
            persistent_contact_id = b3.nullContactId
            break
        }
    }

    if b3.IS_NON_NULL(persistent_contact_id) && b3.Contact_IsValid(persistent_contact_id) {
        data: b3.ContactData = b3.Contact_GetData(persistent_contact_id)
        center_of_mass: b3.Vec3 = b3.Body_GetWorldCenter(b3.Shape_GetBody(data.shapeIdA))

        for i in 0 ..< int(data.manifoldCount) {
            manifold: ^b3.Manifold = &data.manifolds[i]
            normal: b3.Vec3 = manifold.normal
            for j in 0 ..< int(manifold.pointCount) {
                manifold_point: ^b3.ManifoldPoint = &manifold.points[j]
                p1: b3.Vec3 = center_of_mass + manifold_point.anchorA
                p2: b3.Vec3 = p1 + manifold_point.totalNormalImpulse * normal
                b3o.DrawLine(p1, p2, b3o.MakeColor(.Crimson))
                b3o.DrawPoint(p1, 6, b3o.MakeColor(.Crimson))
                b3o.DrawString3D(p1, b3o.MakeColor(.Gray), "%.2f", manifold_point.totalNormalImpulse)
            }
        }
    } else {
        persistent_contact_id = b3.nullContactId
    }
}

// ------------------------------------------------------------------------------------------------
// Sensor Hits
// ------------------------------------------------------------------------------------------------

HITS_TRANSFORM_CAPACITY :: 20

@(private = "file")
hits_grid_mesh: ^b3.MeshData
@(private = "file")
hits_static_sensor_id, hits_kinematic_sensor_id, hits_dynamic_sensor_id: b3.ShapeId
@(private = "file")
hits_kinematic_body_id, hits_dynamic_body_id: b3.BodyId
@(private = "file")
hits_joint_id: b3.JointId
@(private = "file")
hits_body_id: b3.BodyId
@(private = "file")
hits_shape_id: b3.ShapeId
@(private = "file")
hits_transform_count: int
@(private = "file")
hits_transforms: [HITS_TRANSFORM_CAPACITY]b3.WorldTransform
@(private = "file")
hits_is_bullet: bool
@(private = "file")
hits_begin_count, hits_end_count: int

hits_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 40, {0, 5, 0})
    }

    hits_transforms = {}

    b3o.AddGroundBox(ctx, 10)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "ground"

        ground_id = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(0.1, 5, 5, {{10, 5, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall_box.base)
    }

    hits_grid_mesh = b3.CreateGridMesh(2, 2, 5, 0, true)

    // Static sensor
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "static sensor"
        body_def.position = {-4, 6, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.5 * b3.PI)

        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.isSensor = true
        shape_def.enableSensorEvents = true

        hits_static_sensor_id = b3.CreateMeshShape(body_id, shape_def, hits_grid_mesh, b3.Vec3_one)
    }

    // Kinematic sensor
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "kinematic sensor"
        body_def.type = .kinematicBody
        body_def.position = {0, 6, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.5 * b3.PI)
        body_def.linearVelocity = {0.5, 0, 0}

        hits_kinematic_body_id = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.isSensor = true
        shape_def.enableSensorEvents = true

        hits_kinematic_sensor_id = b3.CreateMeshShape(hits_kinematic_body_id, shape_def, hits_grid_mesh, b3.Vec3_one)
    }

    // Dynamic sensor
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "dynamic sensor"
        body_def.type = .dynamicBody
        body_def.position = {4, 1, 0}

        hits_dynamic_body_id = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.isSensor = true
        shape_def.enableSensorEvents = true

        capsule: b3.Capsule = {{0, 1, 0}, {0, 9, 0}, 0.1}
        hits_dynamic_sensor_id = b3.CreateCapsuleShape(hits_dynamic_body_id, shape_def, &capsule)

        pivot: b3.Vec3 = body_def.position + b3.Vec3{0, 6, 0}
        joint_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = hits_dynamic_body_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(hits_dynamic_body_id, pivot)
        joint_def.enableMotor = true
        joint_def.maxMotorForce = 1000
        joint_def.motorSpeed = 0.5

        hits_joint_id = b3.CreatePrismaticJoint(ctx.world, joint_def)
    }

    hits_begin_count = 0
    hits_end_count = 0
    hits_body_id = {}
    hits_shape_id = {}
    hits_transform_count = 0
    hits_is_bullet = true

    hits_launch(ctx)
}

hits_destroy :: proc(ctx: ^b3o.SampleContext) {
    if hits_grid_mesh != nil {
        b3.DestroyMesh(hits_grid_mesh)
        hits_grid_mesh = nil
    }
}

@(private = "file")
hits_launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(hits_body_id) {
        b3.DestroyBody(hits_body_id)
    }

    hits_transform_count = 0
    hits_begin_count = 0
    hits_end_count = 0

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {-26.7, 6, 0}
    speed: f32 = b3o.RandomFloatRange(200, 300)
    body_def.linearVelocity = {speed, 0, 0}
    body_def.isBullet = hits_is_bullet
    hits_body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.enableSensorEvents = true
    shape_def.baseMaterial.friction = 0.8
    shape_def.baseMaterial.rollingResistance = 0.01
    sphere: b3.Sphere = {{0, 0, 0}, 0.25}
    hits_shape_id = b3.CreateSphereShape(hits_body_id, shape_def, &sphere)
}

hits_controls :: proc(ctx: ^b3o.SampleContext) {
    _ = b3o.UiCheckbox(ctx.ui, "Bullet", &hits_is_bullet)

    if b3o.UiButton(ctx.ui, "Launch") || ctx.input.key_down[.B] {
        hits_launch(ctx)
    }
}

@(private = "file")
hits_collect_transforms :: proc(sensor_shape_id: b3.ShapeId) {
    CAPACITY :: 5
    visitor_ids: [CAPACITY]b3.ShapeId
    count: int = int(b3.Shape_GetSensorData(sensor_shape_id, raw_data(visitor_ids[:]), CAPACITY))

    for i := 0; i < count && hits_transform_count < HITS_TRANSFORM_CAPACITY; i += 1 {
        sensor_body_id: b3.BodyId = b3.Shape_GetBody(sensor_shape_id)
        t: b3.WorldTransform = b3.Body_GetTransform(sensor_body_id)
        t.p = b3.Body_GetWorldCenter(sensor_body_id)
        hits_transforms[hits_transform_count] = t
        hits_transform_count += 1
    }
}

hits_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    p: b3.Vec3 = b3.Body_GetPosition(hits_kinematic_body_id)
    if p.x > 1 {
        b3.Body_SetLinearVelocity(hits_kinematic_body_id, {-0.5, 0, 0})
    } else if p.x < -1 {
        b3.Body_SetLinearVelocity(hits_kinematic_body_id, {0.5, 0, 0})
    }

    x: f32 = b3.PrismaticJoint_GetTranslation(hits_joint_id)
    if x > 1 {
        b3.PrismaticJoint_SetMotorSpeed(hits_joint_id, -0.5)
    } else if x < -1 {
        b3.PrismaticJoint_SetMotorSpeed(hits_joint_id, 0.5)
    }
}

hits_render :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< hits_transform_count {
        b3o.DrawAxes(b3o.Tf(hits_transforms[i]), 0.1)
    }

    sensor_events: b3.SensorEvents = b3.World_GetSensorEvents(ctx.world)
    hits_begin_count += int(sensor_events.beginCount)
    hits_end_count += int(sensor_events.endCount)

    for i in 0 ..< int(sensor_events.beginCount) {
        event: ^b3.SensorBeginTouchEvent = &sensor_events.beginEvents[i]
        hits_collect_transforms(event.sensorShapeId)
    }

    b3o.DrawTextLine(ctx, "begin touch count = %d", hits_begin_count)
    b3o.DrawTextLine(ctx, "end touch count = %d", hits_end_count)
}

// ------------------------------------------------------------------------------------------------
// Shatter: a multi-shape body flies into a vertical pole at high speed and shatters on impact. Hit events report each body's velocity
// from before the solver resolved the collision, so the detached pieces carry the pre-hit motion past the pole.
// ------------------------------------------------------------------------------------------------

SHATTER_COLUMNS :: 7
SHATTER_ROWS :: 3
SHATTER_PIECE_CAPACITY :: SHATTER_COLUMNS * SHATTER_ROWS
SHATTER_POLE_RADIUS :: 0.35

@(private = "file")
shatter_pole_id, shatter_body_id: b3.BodyId
@(private = "file")
shatter_piece_ids: [SHATTER_PIECE_CAPACITY]b3.BodyId
@(private = "file")
shatter_piece_count: int
@(private = "file")
shatter_speed, shatter_spin, shatter_velocity_fraction: f32
@(private = "file")
shatter_shattered: bool
@(private = "file")
shatter_hit_point: b3.Vec3
@(private = "file")
shatter_approach_speed: f32
@(private = "file")
shatter_before_linear_velocity, shatter_before_angular_velocity, shatter_pre_linear_velocity, shatter_pre_angular_velocity, shatter_post_linear_velocity, shatter_post_angular_velocity: b3.Vec3

shatter_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 25, 22, 28, {2, 3, 0})
    }

    shatter_piece_ids = {}

    b3o.AddGroundBox(ctx, 40)

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "pole"
        shatter_pole_id = b3.CreateBody(ctx.world, body_def)

        pole_hull: ^b3.HullData = b3.CreateCylinder(8, SHATTER_POLE_RADIUS, 0, 16)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = b3.MakeDebugColor(.SlateGray, .Metallic)
        _ = b3.CreateHullShape(shatter_pole_id, shape_def, pole_hull)
        b3.DestroyHull(pole_hull)
    }

    b3.World_SetHitEventThreshold(ctx.world, 5)

    shatter_body_id = b3.nullBodyId
    shatter_piece_count = 0
    shatter_speed = 30
    shatter_spin = 2

    // 50% of the pre-hit velocity so the impact is not totally ignored.
    shatter_velocity_fraction = 0.5

    shatter_shattered = false
    shatter_hit_point = b3.Vec3_zero
    shatter_approach_speed = 0
    shatter_pre_linear_velocity = b3.Vec3_zero
    shatter_pre_angular_velocity = b3.Vec3_zero
    shatter_before_linear_velocity = b3.Vec3_zero
    shatter_before_angular_velocity = b3.Vec3_zero
    shatter_post_linear_velocity = b3.Vec3_zero
    shatter_post_angular_velocity = b3.Vec3_zero

    shatter_launch(ctx)
}

@(private = "file")
shatter_launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(shatter_body_id) && b3.Body_IsValid(shatter_body_id) {
        b3.DestroyBody(shatter_body_id)
    }
    shatter_body_id = b3.nullBodyId

    for i in 0 ..< shatter_piece_count {
        if b3.IS_NON_NULL(shatter_piece_ids[i]) && b3.Body_IsValid(shatter_piece_ids[i]) {
            b3.DestroyBody(shatter_piece_ids[i])
        }
        shatter_piece_ids[i] = b3.nullBodyId
    }
    shatter_piece_count = 0
    shatter_shattered = false

    hx: f32 = 0.25
    hy: f32 = 0.3
    hz: f32 = 0.35

    launch_x: f32 = -25
    launch_y: f32 = 6
    distance: f32 = -launch_x - SHATTER_POLE_RADIUS - hx
    travel_time: f32 = distance / shatter_speed
    gravity: b3.Vec3 = b3.World_GetGravity(ctx.world)
    vy: f32 = -0.5 * gravity.y * travel_time

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.name = "panel"
    body_def.position = {launch_x, launch_y, 0}
    // Pre-rotate so the panel arrives level at the pole while spinning
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -shatter_spin * travel_time)
    body_def.linearVelocity = {shatter_speed, vy, 0}
    body_def.angularVelocity = {shatter_spin, 0, 0}
    shatter_body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.enableHitEvents = true
    shape_def.updateBodyMass = false
    shape_def.baseMaterial.friction = 0.5

    for row in 0 ..< SHATTER_ROWS {
        y: f32 = (f32(row) - 0.5 * f32(SHATTER_ROWS - 1)) * (2 * hy)
        for col in 0 ..< SHATTER_COLUMNS {
            z: f32 = (f32(col) - 0.5 * f32(SHATTER_COLUMNS - 1)) * (2 * hz)
            shape_def.baseMaterial.customColor = u32(b3.HexColor.Peru) if (row + col) % 2 == 0 else u32(b3.HexColor.Tan)

            box: b3.BoxHull = b3.MakeOffsetBoxHull(hx, hy, hz, {0, y, z})
            _ = b3.CreateHullShape(shatter_body_id, shape_def, &box.base)
        }
    }

    b3.Body_ApplyMassFromShapes(shatter_body_id)
}

@(private = "file")
shatter_body :: proc(ctx: ^b3o.SampleContext, linear_velocity: b3.Vec3, angular_velocity: b3.Vec3) {
    body_transform: b3.WorldTransform = b3.Body_GetTransform(shatter_body_id)
    body_center: b3.Vec3 = b3.Body_GetWorldCenter(shatter_body_id)

    shape_ids: [SHATTER_PIECE_CAPACITY]b3.ShapeId
    shape_count: int = int(b3.Body_GetShapes(shatter_body_id, raw_data(shape_ids[:]), SHATTER_PIECE_CAPACITY))

    for i in 0 ..< shape_count {
        hull: ^b3.HullData = b3.Shape_GetHull(shape_ids[i])
        piece_center: b3.Vec3 = b3.TransformWorldPoint(body_transform, hull.center)
        r: b3.Vec3 = piece_center - body_center

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = piece_center
        body_def.rotation = body_transform.q
        body_def.linearVelocity = linear_velocity + b3.Cross(angular_velocity, r)
        body_def.angularVelocity = angular_velocity

        piece_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = b3.Shape_GetDensity(shape_ids[i])
        shape_def.baseMaterial = b3.Shape_GetSurfaceMaterial(shape_ids[i])

        local_shift: b3.Transform = {-hull.center, b3.Quat_identity}
        _ = b3.CreateTransformedHullShape(piece_id, shape_def, hull, local_shift, b3.Vec3_one)

        shatter_piece_ids[shatter_piece_count] = piece_id
        shatter_piece_count += 1
    }

    b3.DestroyBody(shatter_body_id)
    shatter_body_id = b3.nullBodyId
    shatter_shattered = true
}

shatter_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    _ = b3o.UiSlider(ui, "Speed (m/s)", &shatter_speed, 10, 60)
    _ = b3o.UiSlider(ui, "Spin (rad/s)", &shatter_spin, -8, 8)
    _ = b3o.UiSlider(ui, "Fraction", &shatter_velocity_fraction, 0, 1)

    if b3o.UiButton(ui, "Launch") {
        shatter_launch(ctx)
    }
}

// vendor: ContactHitEvent of this Box3D has no pre-impact velocities, so the body velocity is read before each world step: the hit of a
// step then finds the velocity the body had when it arrived
shatter_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if b3.IS_NON_NULL(shatter_body_id) {
        shatter_before_linear_velocity = b3.Body_GetLinearVelocity(shatter_body_id)
        shatter_before_angular_velocity = b3.Body_GetAngularVelocity(shatter_body_id)
    }
}

shatter_render :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(shatter_body_id) {
        events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
        for i in 0 ..< int(events.hitCount) {
            event: ^b3.ContactHitEvent = &events.hitEvents[i]
            body_id_a: b3.BodyId = b3.Shape_GetBody(event.shapeIdA)
            body_id_b: b3.BodyId = b3.Shape_GetBody(event.shapeIdB)

            is_a: bool = b3.ID_EQUALS(body_id_a, shatter_body_id)
            is_b: bool = b3.ID_EQUALS(body_id_b, shatter_body_id)
            if !is_a && !is_b {
                continue
            }

            shatter_hit_point = event.point
            shatter_approach_speed = event.approachSpeed

            shatter_pre_linear_velocity = shatter_before_linear_velocity
            shatter_pre_angular_velocity = shatter_before_angular_velocity

            shatter_post_linear_velocity = b3.Body_GetLinearVelocity(shatter_body_id)
            shatter_post_angular_velocity = b3.Body_GetAngularVelocity(shatter_body_id)

            alpha: f32 = clamp(shatter_velocity_fraction, 0, 1)
            linear_velocity: b3.Vec3 = b3.Lerp(shatter_post_linear_velocity, shatter_pre_linear_velocity, alpha)
            angular_velocity: b3.Vec3 = b3.Lerp(shatter_post_angular_velocity, shatter_pre_angular_velocity, alpha)
            shatter_body(ctx, linear_velocity, angular_velocity)

            break
        }
    }

    if shatter_shattered {
        b3o.DrawPoint(shatter_hit_point, 10, b3o.MakeColor(.Yellow))
        b3o.DrawLine(shatter_hit_point, shatter_hit_point + 0.1 * shatter_pre_linear_velocity, b3o.MakeColor(.Yellow))

        b3o.DrawTextLine(ctx, "approach speed = %.2f m/s", shatter_approach_speed)
        b3o.DrawTextLine(ctx, "pre-hit  v = [%.2f, %.2f, %.2f], w = [%.2f, %.2f, %.2f]", shatter_pre_linear_velocity.x, shatter_pre_linear_velocity.y, shatter_pre_linear_velocity.z, shatter_pre_angular_velocity.x, shatter_pre_angular_velocity.y, shatter_pre_angular_velocity.z)
        b3o.DrawTextLine(ctx, "post-hit v = [%.2f, %.2f, %.2f], w = [%.2f, %.2f, %.2f]", shatter_post_linear_velocity.x, shatter_post_linear_velocity.y, shatter_post_linear_velocity.z, shatter_post_angular_velocity.x, shatter_post_angular_velocity.y, shatter_post_angular_velocity.z)
    }
}
