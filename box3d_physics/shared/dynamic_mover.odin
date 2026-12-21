// Port of box3d/samples/dynamic_mover.h and dynamic_mover.cpp
package box3d_shared

import "core:math"
import "core:sync"
import "core:testing"
import b3 "../box3d"
import b3o ".."

// Dynamic character mover. The capsule is a rigid body with locked rotation, so it
// collides and is pushed like everything else in the world. A mover joint drives it to
// the target velocity and a pogo joint holds it above the ground so it can climb
// steps without touching the capsule.
//
// This system is inspired by Tom Waterson's presentation:
// https://www.youtube.com/watch?v=_jRLlTDqoGI

DYNAMIC_MOVER_SKIRT_COUNT :: 8
DYNAMIC_MOVER_PROBE_CAPACITY :: DYNAMIC_MOVER_SKIRT_COUNT + 1

DynamicMoverDef :: struct {
    position:              b3.Pos,
    capsule:               b3.Capsule,
    density:               f32,
    filter:                b3.Filter,
    jumpSpeed:             f32,
    maxSpeed:              f32,
    minSpeed:              f32,
    stopSpeed:             f32,
    accelerate:            f32,
    airSteer:              f32,
    friction:              f32,
    gravityScale:          f32,
    maxGroundForce:        f32,
    maxAirForce:           f32,
    pogoRestLength:        f32,
    pogoHertz:             f32,
    pogoDampingRatio:      f32,
    pogoCompressionScale:  f32,
    pogoTensionScale:      f32,
    platformMaterialId:    u64,
    enableSkirtPogo:       bool,
    enablePreSolveEvents:  bool,
    enableSensorEvents:    bool,
}

DynamicMoverCastResult :: struct {
    point:          b3.Pos,
    normal:         b3.Vec3,
    bodyId:         b3.BodyId,
    userMaterialId: u64,
    fraction:       f32,
    hit:            bool,
}

DynamicMoverProbe :: struct {
    origin:      b3.Pos,
    translation: b3.Vec3,
    fraction:    f32,
    hit:         bool,
}

DynamicMover :: struct {
    jumpSpeed:            f32,
    maxSpeed:             f32,
    minSpeed:             f32,
    stopSpeed:            f32,
    accelerate:           f32,

    // Fraction of the ground acceleration available in the air.
    airSteer:             f32,

    // Ground friction in units of 1/time.
    friction:             f32,

    // A character usually wants to fall faster than the rest of the world.
    gravityScale:         f32,

    // Force budget the mover joint has for reaching the target velocity. The air value
    // is small so the character keeps its momentum while jumping.
    maxGroundForce:       f32,
    maxAirForce:          f32,

    pogoRestLength:       f32,
    pogoHertz:            f32,
    pogoDampingRatio:     f32,

    // Pogo force limits as a multiple of the mover weight.
    pogoCompressionScale: f32,
    pogoTensionScale:     f32,

    // Casts an octagon skirt of rays around the capsule when the central ray misses or
    // lands on a surface too steep to walk, so the mover can stand on a ledge or a thin
    // rail, or step off the foot of a steep slope.
    enableSkirtPogo:      bool,

    // Used for the pogo to detect moving platforms.
    platformMaterialId:   u64,

    // Surfaces steeper than this are not ground.
    minGroundNormalY:     f32,

    capsule:              b3.Capsule,
    filter:               b3.Filter,

    worldId:              b3.WorldId,
    groundId:             b3.BodyId,
    moverId:              b3.BodyId,
    surfaceBodyId:        b3.BodyId,
    moverJointId:         b3.JointId,
    pogoJointId:          b3.JointId,

    castResult:           DynamicMoverCastResult,

    velocity:             b3.Vec3,
    timeSliding:          f32,
    slideDuration:        f32,
    onGround:             bool,
    walkable:             bool,
    jumping:              bool,
    jumpTicks:            i32,

    // Pogo joint state, carried across the joint being recreated each update.
    pogoImpulse:          f32,
    pogoVelocity:         f32,
    pogoLength:           f32,

    // Pogo ray cast results for drawing.
    probes:               [DYNAMIC_MOVER_PROBE_CAPACITY]DynamicMoverProbe,
    probeCount:           i32,
    selectedProbe:        i32,
}

@(private = "file")
CastContext :: struct {
    result:  DynamicMoverCastResult,
    moverId: b3.BodyId,
}

@(private = "file")
CastCallback :: proc "c" (shapeId: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, userMaterialId: u64, triangleIndex: i32, childIndex: i32, ctx: rawptr) -> f32 {
    castContext: ^CastContext = cast(^CastContext)ctx
    bodyId: b3.BodyId = b3.Shape_GetBody(shapeId)

    // The probes start inside or on the capsule. Sensors can't hold up the mover.
    if b3.ID_EQUALS(bodyId, castContext.moverId) || b3.Shape_IsSensor(shapeId) {
        return -1
    }

    castContext.result = {
        point          = point,
        normal         = normal,
        bodyId         = bodyId,
        userMaterialId = userMaterialId,
        fraction       = fraction,
        hit            = true,
    }
    return fraction
}

DefaultDynamicMoverDef :: proc() -> DynamicMoverDef {
    return {
        capsule              = {{0, -0.5, 0}, {0, 0.5, 0}, 0.3},
        density              = 200,
        filter               = b3.DefaultFilter(),
        jumpSpeed            = 7,
        maxSpeed             = 6,
        minSpeed             = 0.1,
        stopSpeed            = 3,
        accelerate           = 20,
        airSteer             = 0.25,
        friction             = 8,
        gravityScale         = 1.5,
        maxGroundForce       = 6000,
        maxAirForce          = 1500,
        pogoRestLength       = 0.9,
        pogoHertz            = 3,
        pogoDampingRatio     = 0.8,
        pogoCompressionScale = 100,
        pogoTensionScale     = 100,
        enableSkirtPogo      = true,
    }
}

// The constructor of the C++ class: defaults, no bodies yet
DynamicMoverInit :: proc(m: ^DynamicMover) {
    def: DynamicMoverDef = DefaultDynamicMoverDef()
    m^ = {}
    DynamicMoverApplyDef(m, &def)
    m.minGroundNormalY = 0.7
    m.worldId = b3.nullWorldId
    m.groundId = b3.nullBodyId
    m.moverId = b3.nullBodyId
    m.surfaceBodyId = b3.nullBodyId
    m.moverJointId = b3.nullJointId
    m.pogoJointId = b3.nullJointId
    m.slideDuration = 0.2
    for &probe in m.probes {
        probe = {b3.Pos_zero, b3.Vec3_zero, 1, false}
    }
}

@(private = "file")
DynamicMoverApplyDef :: proc(m: ^DynamicMover, def: ^DynamicMoverDef) {
    m.capsule = def.capsule
    m.filter = def.filter
    m.jumpSpeed = def.jumpSpeed
    m.maxSpeed = def.maxSpeed
    m.minSpeed = def.minSpeed
    m.stopSpeed = def.stopSpeed
    m.accelerate = def.accelerate
    m.airSteer = def.airSteer
    m.friction = def.friction
    m.gravityScale = def.gravityScale
    m.maxGroundForce = def.maxGroundForce
    m.maxAirForce = def.maxAirForce
    m.pogoRestLength = def.pogoRestLength
    m.pogoHertz = def.pogoHertz
    m.pogoDampingRatio = def.pogoDampingRatio
    m.pogoCompressionScale = def.pogoCompressionScale
    m.pogoTensionScale = def.pogoTensionScale
    m.enableSkirtPogo = def.enableSkirtPogo
    m.platformMaterialId = def.platformMaterialId
}

DynamicMoverCreate :: proc(m: ^DynamicMover, worldId: b3.WorldId, def: ^DynamicMoverDef) {
    DynamicMoverApplyDef(m, def)

    m.worldId = worldId
    m.velocity = b3.Vec3_zero
    m.onGround = false
    m.walkable = false
    m.jumping = false
    m.jumpTicks = 0
    m.pogoImpulse = 0
    m.pogoVelocity = 0
    m.pogoLength = 0
    m.pogoJointId = b3.nullJointId

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    m.groundId = b3.CreateBody(worldId, body_def)

    // Position is the center of the capsule.
    body_def.type = .dynamicBody
    body_def.position = def.position
    body_def.gravityScale = m.gravityScale
    body_def.fixedRotation = true
    body_def.enableSleep = false
    body_def.name = "mover"

    m.moverId = b3.CreateBody(worldId, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = def.density

    // The mover joint and the pogo joint handle all the movement, surface friction would fight them.
    shape_def.baseMaterial.friction = 0
    shape_def.baseMaterial.restitution = 0
    shape_def.baseMaterial.customColor = u32(b3.HexColor.DodgerBlue)
    shape_def.filter = def.filter
    shape_def.enablePreSolveEvents = def.enablePreSolveEvents
    shape_def.enableSensorEvents = def.enableSensorEvents

    _ = b3.CreateCapsuleShape(m.moverId, shape_def, m.capsule)

    DynamicMoverCreateMoverJoint(m, m.groundId)
}

@(private = "file")
DynamicMoverCreateMoverJoint :: proc(m: ^DynamicMover, baseId: b3.BodyId) {
    mover_def: b3.MoverJointDef = b3.DefaultMoverJointDef()
    mover_def.linearVelocity = m.velocity
    mover_def.maxForce = m.maxGroundForce
    mover_def.base.bodyIdA = baseId
    mover_def.base.bodyIdB = m.moverId
    mover_def.base.collideConnected = true

    m.moverJointId = b3.CreateMoverJoint(m.worldId, mover_def)
}

DynamicMoverDestroy :: proc(m: ^DynamicMover) {
    if b3.IS_NON_NULL(m.moverId) {
        b3.DestroyBody(m.moverId)
    }
    if b3.IS_NON_NULL(m.groundId) {
        b3.DestroyBody(m.groundId)
    }

    m.groundId = b3.nullBodyId
    m.moverId = b3.nullBodyId

    // Joints are implicitly destroyed.
    m.moverJointId = b3.nullJointId
    m.pogoJointId = b3.nullJointId
}

DynamicMoverGetBodyId :: proc(m: ^DynamicMover) -> b3.BodyId {
    return m.moverId
}

DynamicMoverSetGravityScale :: proc(m: ^DynamicMover, gravityScale: f32) {
    m.gravityScale = gravityScale
    if b3.IS_NON_NULL(m.moverId) {
        b3.Body_SetGravityScale(m.moverId, gravityScale)
    }
}

// Jump if grounded. Returns false when airborne.
DynamicMoverJump :: proc(m: ^DynamicMover) -> bool {
    if !m.onGround || !m.walkable {
        return false
    }

    surface_velocity: f32 = 0
    if b3.Body_IsValid(m.castResult.bodyId) {
        v: b3.Vec3 = b3.Body_GetWorldPointVelocity(m.castResult.bodyId, m.castResult.point)
        surface_velocity = v.y
    }

    mass: f32 = b3.Body_GetMass(m.moverId)
    vy: f32 = b3.Body_GetLinearVelocity(m.moverId).y

    // Remove the pogo constraint velocity but add the surface velocity.
    dv: f32 = max(0, m.jumpSpeed - vy) + surface_velocity
    b3.Body_ApplyLinearImpulseToCenter(m.moverId, {0, mass * dv, 0}, true)

    DynamicMoverLaunch(m)
    return true
}

// Release the ground so an external impulse can carry the mover into the air. Otherwise the
// pogo pulls it back down.
DynamicMoverLaunch :: proc(m: ^DynamicMover) {
    // This removes the pogo step down on the next update.
    m.onGround = false
    m.walkable = false
    m.jumping = true
    m.jumpTicks = 0
}

// Movement follows the Quake ground and air model:
// https://github.com/id-Software/Quake/blob/master/QW/client/pmove.c#L390
//
// onGround - controls friction, mover max force, and pogo step-down extension
// walkable - controls air steer
// jumping - blocks the pogo from pulling down
//
// Throttle is the input along the forward and right directions on [-1, 1].
DynamicMoverUpdate :: proc(m: ^DynamicMover, timeStep: f32, forward, right: b3.Vec3, throttle: [2]f32, speedScale: f32) {
    // Reach further while grounded so the spring can find the ground over a step
    step_down_length: f32 = m.pogoRestLength
    ray_length: f32 = m.onGround ? m.pogoRestLength + step_down_length : m.pogoRestLength
    translation: b3.Vec3 = {0, -ray_length, 0}

    position: b3.Pos = b3.Body_GetPosition(m.moverId)
    origin: b3.Pos = position + m.capsule.center1

    query_filter: b3.QueryFilter = {
        categoryBits = m.filter.categoryBits,
        maskBits     = m.filter.maskBits,
        id           = 0,
        name         = "dynamic_mover_pogo",
    }

    cast_context: CastContext = {{}, m.moverId}
    _ = b3.World_CastRay(m.worldId, origin, translation, query_filter, CastCallback, &cast_context)
    m.castResult = cast_context.result

    m.probes[0] = {origin, translation, m.castResult.hit ? m.castResult.fraction : 1, m.castResult.hit}
    m.probeCount = 1
    m.selectedProbe = 0

    pogo_offset: b3.Vec3 = b3.Vec3_zero

    center_walkable: bool = m.castResult.hit && m.castResult.normal.y >= m.minGroundNormalY
    if !center_walkable && m.enableSkirtPogo {
        // The skirt turns with the direction of travel so ties go to the leading probe
        mover_velocity: b3.Vec3 = b3.Body_GetLinearVelocity(m.moverId)
        heading: b3.Vec3 = {mover_velocity.x, 0, mover_velocity.z}
        if b3.LengthSquared(heading) < math.F32_EPSILON {
            heading = b3.Vec3_axisX
        }

        heading = b3.Normalize(heading)
        side: b3.Vec3 = {-heading.z, 0, heading.x}

        best_displacement: f32 = math.F32_MAX
        for i in 0 ..< DYNAMIC_MOVER_SKIRT_COUNT {
            cs: b3.CosSin = b3.ComputeCosSin(2 * b3.PI * f32(i) / DYNAMIC_MOVER_SKIRT_COUNT)
            offset: b3.Vec3 = m.capsule.radius * (cs.cosine * heading + cs.sine * side)

            skirt_origin: b3.Pos = origin + offset
            skirt_context: CastContext = {{}, m.moverId}
            _ = b3.World_CastRay(m.worldId, skirt_origin, translation, query_filter, CastCallback, &skirt_context)
            result: DynamicMoverCastResult = skirt_context.result

            m.probes[m.probeCount] = {skirt_origin, translation, result.hit ? result.fraction : 1, result.hit}

            // Use the walkable result that causes the least movement. With none the mover keeps
            // the central hit and slides off the steep surface.
            if result.hit && result.normal.y >= m.minGroundNormalY {
                displacement: f32 = abs(result.fraction * ray_length - m.pogoRestLength)
                if displacement < best_displacement {
                    best_displacement = displacement
                    m.castResult = result
                    m.selectedProbe = m.probeCount
                    pogo_offset = offset
                }
            }

            m.probeCount += 1
        }
    }

    // Should jumping end?
    if m.jumping {
        m.jumpTicks += 1

        // Jump ticks allow time for the jump to leave the ground. Otherwise jumping ends
        // when the character approaches the current ground.
        if m.jumpTicks > 2 && m.castResult.hit && b3.Dot(m.velocity, m.castResult.normal) <= 0 {
            m.jumping = false
        }
    }

    if m.castResult.hit {
        // Is the ground too steep to walk?
        m.walkable = m.castResult.normal.y >= m.minGroundNormalY

        // The cast can still hit while jumping.
        m.onGround = !m.jumping

        if m.onGround {
            if m.walkable {
                m.timeSliding = max(m.timeSliding - timeStep, 0)
            } else {
                m.timeSliding = min(m.timeSliding + timeStep, m.slideDuration)
            }
        }
    } else {
        m.onGround = false
        m.walkable = false
        m.timeSliding = max(m.timeSliding - timeStep, 0)
    }

    // Connect the mover joint to platform. Acts like friction.
    base_id: b3.BodyId = m.groundId
    if m.castResult.hit && m.platformMaterialId != 0 && m.castResult.userMaterialId == m.platformMaterialId && b3.Body_GetType(m.castResult.bodyId) == .kinematicBody {
        base_id = m.castResult.bodyId
    }

    // The mover joint can be destroyed if attached to a platform that gets destroyed.
    mover_joint_valid: bool = b3.Joint_IsValid(m.moverJointId)

    if !mover_joint_valid || !b3.ID_EQUALS(b3.Joint_GetBodyA(m.moverJointId), base_id) {
        if mover_joint_valid {
            b3.DestroyJoint(m.moverJointId, false)
        }
        DynamicMoverCreateMoverJoint(m, base_id)
    }

    m.velocity = b3.Body_GetLinearVelocity(m.moverId) - b3.Body_GetLinearVelocity(base_id)

    // Friction acts in the horizontal plane. The pogo owns the vertical motion.
    if m.onGround {
        speed: f32 = math.sqrt(m.velocity.x * m.velocity.x + m.velocity.z * m.velocity.z)
        if speed < m.minSpeed {
            m.velocity.x = 0
            m.velocity.z = 0
        } else {
            // Linear damping above stopSpeed and fixed reduction below stopSpeed
            control: f32 = speed < m.stopSpeed ? m.stopSpeed : speed

            // friction has units of 1/time
            drop: f32 = control * m.friction * timeStep
            new_speed: f32 = max(0, speed - drop)
            ratio: f32 = new_speed / speed
            m.velocity.x *= ratio
            m.velocity.z *= ratio
        }
    }

    // Mover force
    max_force: f32
    if m.onGround {
        if m.slideDuration > 0 {
            scale: f32 = clamp(1 - m.timeSliding / m.slideDuration, 0, 1)
            max_force = scale * m.maxGroundForce
        } else {
            max_force = m.walkable ? m.maxGroundForce : 0
        }
    } else {
        max_force = m.maxAirForce
    }

    b3.MoverJoint_SetMaxVelocityForce(m.moverJointId, max_force)

    max_speed: f32 = speedScale * m.maxSpeed
    desired_velocity: b3.Vec3 = max_speed * throttle.x * forward + max_speed * throttle.y * right
    desired_velocity.y = 0

    desired_speed, desired_direction := b3.GetLengthAndNormalize(desired_velocity)

    if desired_speed > max_speed {
        desired_speed = max_speed
    }

    // Accelerate
    current_speed: f32 = b3.Dot(m.velocity, desired_direction)
    add_speed: f32 = desired_speed - current_speed
    if add_speed > 0 {
        steer: f32 = m.walkable ? 1 : m.airSteer
        accel_speed: f32 = steer * m.accelerate * max_speed * timeStep
        if accel_speed > add_speed {
            accel_speed = add_speed
        }

        m.velocity.x += accel_speed * desired_direction.x
        m.velocity.z += accel_speed * desired_direction.z
    }

    if m.castResult.hit && b3.IsNormalized(m.castResult.normal) {
        m.pogoLength = m.castResult.fraction * ray_length

        mover_mass: f32 = b3.Body_GetMass(m.moverId)
        gravity: f32 = b3.Length(b3.World_GetGravity(m.worldId))
        mover_weight: f32 = m.gravityScale * gravity * mover_mass

        pogo_joint_valid: bool = b3.Joint_IsValid(m.pogoJointId)

        // Create or recreate the pogo joint as needed.
        if !b3.ID_EQUALS(m.castResult.bodyId, m.surfaceBodyId) || !pogo_joint_valid {
            if pogo_joint_valid {
                m.pogoImpulse = b3.PogoJoint_GetImpulse(m.pogoJointId)
                m.pogoVelocity = b3.PogoJoint_GetCurrentSpeed(m.pogoJointId)

                b3.DestroyJoint(m.pogoJointId, false)
                m.pogoJointId = b3.nullJointId
            }

            m.surfaceBodyId = m.castResult.bodyId

            pogo_def: b3.PogoJointDef = b3.DefaultPogoJointDef()
            pogo_def.base.localFrameA.p = b3.Body_GetLocalPoint(m.surfaceBodyId, m.castResult.point)
            pogo_def.base.localFrameB.p = m.capsule.center1 + pogo_offset
            pogo_def.normal = m.castResult.normal
            pogo_def.base.bodyIdA = m.surfaceBodyId
            pogo_def.base.bodyIdB = m.moverId
            pogo_def.base.collideConnected = true
            pogo_def.restLength = m.pogoRestLength
            pogo_def.hertz = m.pogoHertz
            pogo_def.dampingRatio = m.pogoDampingRatio
            pogo_def.maxCompressionForce = m.pogoCompressionScale * mover_weight

            // Warm start from the joint that was just destroyed
            pogo_def.impulse = m.pogoImpulse
            pogo_def.velocity = m.pogoVelocity

            if m.jumping {
                // Don't allow the pogo to pull down
                pogo_def.maxTensionForce = 0
            } else {
                // The pogo can pull down at a multiple of the gravity force.
                pogo_def.maxTensionForce = m.pogoTensionScale * mover_weight
            }

            m.pogoJointId = b3.CreatePogoJoint(m.worldId, pogo_def)
        } else {
            // Preserve the joint, improving performance.
            local_frame_a: b3.Transform
            local_frame_a.p = b3.Body_GetLocalPoint(m.surfaceBodyId, m.castResult.point)
            local_frame_a.q = b3.Quat_identity
            b3.Joint_SetLocalFrameA(m.pogoJointId, local_frame_a)

            local_frame_b: b3.Transform
            local_frame_b.p = m.capsule.center1 + pogo_offset
            local_frame_b.q = b3.Quat_identity
            b3.Joint_SetLocalFrameB(m.pogoJointId, local_frame_b)

            b3.PogoJoint_SetNormal(m.pogoJointId, m.castResult.normal)

            if m.jumping {
                // Don't allow the pogo to pull down
                b3.PogoJoint_SetMaxTensionForce(m.pogoJointId, 0)
            } else {
                // The pogo can pull down at a multiple of the gravity force.
                b3.PogoJoint_SetMaxTensionForce(m.pogoJointId, m.pogoTensionScale * mover_weight)
            }

            b3.PogoJoint_SetMaxCompressionForce(m.pogoJointId, m.pogoCompressionScale * mover_weight)

            b3.PogoJoint_SetSpringHertz(m.pogoJointId, m.pogoHertz)
            b3.PogoJoint_SetSpringDampingRatio(m.pogoJointId, m.pogoDampingRatio)
        }
    } else {
        if b3.Joint_IsValid(m.pogoJointId) {
            b3.DestroyJoint(m.pogoJointId, false)
            m.pogoJointId = b3.nullJointId
        }

        m.surfaceBodyId = b3.nullBodyId
        m.pogoImpulse = 0
        m.pogoVelocity = 0
        m.pogoLength = 0
    }

    b3.MoverJoint_SetLinearVelocity(m.moverJointId, m.velocity)
}

DynamicMoverDraw :: proc(m: ^DynamicMover) {
    for i in 0 ..< int(m.probeCount) {
        probe: DynamicMoverProbe = m.probes[i]
        end: b3.Pos = b3.OffsetPos(probe.origin, probe.fraction * probe.translation)

        if !probe.hit {
            b3o.DrawLine(probe.origin, end, b3o.MakeColor(.Gray))
            continue
        }

        color: b3.HexColor = i == int(m.selectedProbe) ? .Green : .Yellow
        b3o.DrawLine(probe.origin, end, b3o.MakeColor(color))
        b3o.DrawPoint(end, 6, b3o.MakeColor(color))
    }
}

// Box3D world creation is not thread safe and the test runner is multi threaded: the mover tests take turns
mover_test_lock: sync.Mutex

@(test)
DynamicMoverTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(world_def)
    defer b3.DestroyWorld(world)

    // the top of the ground is at y = 0
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, -1, 0}
    ground: b3.BodyId = b3.CreateBody(world, body_def)
    box: b3.BoxHull = b3.MakeBoxHull(10, 1, 10)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(ground, shape_def, &box.base)

    mover: DynamicMover
    DynamicMoverInit(&mover)
    def: DynamicMoverDef = DefaultDynamicMoverDef()
    def.position = {0, 2, 0}
    DynamicMoverCreate(&mover, world, &def)

    camera: b3o.Camera
    b3o.CameraInit(&camera, {1280, 720})
    b3o.DrawBegin(&camera)
    defer b3o.DrawBegin(nil)

    for _ in 0 ..< 60 {
        DynamicMoverUpdate(&mover, 1.0 / 60, {0, 0, -1}, {1, 0, 0}, {0, 0}, 1)
        b3.World_Step(world, 1.0 / 60, 4)
    }
    DynamicMoverDraw(&mover)

    y: f32 = b3.Body_GetPosition(DynamicMoverGetBodyId(&mover)).y
    testing.expectf(t, y > 0.8, "the mover stays above the ground: %v", y)
    testing.expect(t, mover.onGround, "the mover stands on the ground")
    DynamicMoverDestroy(&mover)
}
