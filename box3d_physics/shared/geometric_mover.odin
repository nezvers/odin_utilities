// Port of box3d/samples/geometric_mover.h and geometric_mover.cpp
package box3d_shared

import "core:c"
import "core:math"
import "core:sync"
import "core:testing"
import b3 "vendor:box3d"
import b3o ".."

// Geometric character mover. The capsule is moved by casting and by solving collision
// planes, so the game keeps full control of the motion.
//
// A pogo spring holds the capsule above the ground so it can move up steps.

GEOMETRIC_MOVER_PLANE_CAPACITY :: 8

GeometricMoverDef :: struct {
    position:         b3.Pos,
    capsule:          b3.Capsule,
    jumpSpeed:        f32,
    maxSpeed:         f32,
    minSpeed:         f32,
    stopSpeed:        f32,
    accelerate:       f32,
    friction:         f32,
    gravity:          f32,
    pogoRestLength:   f32,
    pogoHertz:        f32,
    pogoDampingRatio: f32,
}

// Optional shape user data (b3.ShapeDef.userData points at one) read by GeometricMover when it gathers
// collision planes. Shapes without user data are treated as rigid, fully clipping, and pushable.
MoverShapeUserData :: struct {
    // Distance limit on the push this surface may apply to the mover. F32_MAX is rigid.
    maxPush:       f32,

    // False keeps the velocity along this surface, which is what soft collision needs.
    clipVelocity:  bool,

    // False stops the mover from shoving this body.
    canMoverPush:  bool,
}

// Extra data kept alongside each collision plane so the mover can push rigid bodies.
PlaneExtra :: struct {
    point:   b3.Pos,
    shapeId: b3.ShapeId,
}

GeometricMover :: struct {
    jumpSpeed:        f32,
    maxSpeed:         f32,
    minSpeed:         f32,
    stopSpeed:        f32,
    accelerate:       f32,

    // Friction in units of 1/time.
    friction:         f32,

    // The mover is not simulated so it needs its own gravity.
    gravity:          f32,

    pogoRestLength:   f32,
    pogoHertz:        f32,
    pogoDampingRatio: f32,

    // The clipper avoids picking up velocity from soft collision depenetration. Otherwise the
    // velocity comes from the position delta, which is more intuitive in some cases.
    clipVelocity:     bool,

    // Shapes the mover passes through. Set before calling Update.
    ignoreShapeIds:   []b3.ShapeId,

    // The capsule is relative to the mover position.
    capsule:          b3.Capsule,

    worldId:          b3.WorldId,

    position:         b3.Pos,
    velocity:         b3.Vec3,
    pogoVelocity:     f32,
    onGround:         bool,

    // Planes from the last solve, kept for debug drawing.
    planes:           [GEOMETRIC_MOVER_PLANE_CAPACITY]b3.CollisionPlane,
    planeExtras:      [GEOMETRIC_MOVER_PLANE_CAPACITY]PlaneExtra,
    planeCount:       i32,
    totalIterations:  i32,

    pogoOrigin:       b3.Pos,
    pogoTranslation:  b3.Vec3,
    pogoPoint:        b3.Pos,
    pogoHit:          bool,
}

DefaultGeometricMoverDef :: proc() -> GeometricMoverDef {
    return {
        capsule          = {{0, -0.5, 0}, {0, 0.5, 0}, 0.3},
        jumpSpeed        = 5,
        maxSpeed         = 6,
        minSpeed         = 0.01,
        stopSpeed        = 1,
        accelerate       = 30,
        friction         = 4,
        gravity          = 15,
        pogoRestLength   = 0.9,
        pogoHertz        = 4,
        pogoDampingRatio = 0.7,
    }
}

@(private = "file")
GeometricMoverApplyDef :: proc(m: ^GeometricMover, def: ^GeometricMoverDef) {
    m.capsule = def.capsule
    m.jumpSpeed = def.jumpSpeed
    m.maxSpeed = def.maxSpeed
    m.minSpeed = def.minSpeed
    m.stopSpeed = def.stopSpeed
    m.accelerate = def.accelerate
    m.friction = def.friction
    m.gravity = def.gravity
    m.pogoRestLength = def.pogoRestLength
    m.pogoHertz = def.pogoHertz
    m.pogoDampingRatio = def.pogoDampingRatio
    m.position = def.position
}

// The constructor of the C++ class: defaults, no world yet
GeometricMoverInit :: proc(m: ^GeometricMover) {
    def: GeometricMoverDef = DefaultGeometricMoverDef()
    m^ = {}
    GeometricMoverApplyDef(m, &def)
    m.clipVelocity = true
    m.worldId = b3.nullWorldId
}

GeometricMoverCreate :: proc(m: ^GeometricMover, worldId: b3.WorldId, def: ^GeometricMoverDef) {
    GeometricMoverApplyDef(m, def)

    m.worldId = worldId
    m.velocity = b3.Vec3_zero
    m.pogoVelocity = 0
    m.onGround = false
    m.planeCount = 0
    m.totalIterations = 0
    m.pogoHit = false
}

@(private = "file")
MoverFilterCallback :: proc "c" (shapeId: b3.ShapeId, ctx: rawptr) -> bool {
    self: ^GeometricMover = cast(^GeometricMover)ctx
    for id in self.ignoreShapeIds {
        if b3.ID_EQUALS(shapeId, id) {
            return false
        }
    }
    return true
}

// vendor: b3.SpringDamper is not in vendor:box3d; same formula as math_functions.h
@(private = "file")
SpringDamper :: proc(hertz, dampingRatio, position, velocity, timeStep: f32) -> f32 {
    omega: f32 = 2 * b3.PI * hertz
    omegaH: f32 = omega * timeStep
    return (velocity - omega * omegaH * position) / (1 + 2 * dampingRatio * omegaH + omegaH * omegaH)
}

@(private = "file")
PlaneResultFcn :: proc "c" (shapeId: b3.ShapeId, planeResults: [^]b3.PlaneResult, planeCount: c.int, ctx: rawptr) -> bool {
    if !MoverFilterCallback(shapeId, ctx) {
        // ignore these planes but continue looking for more
        return true
    }

    self: ^GeometricMover = cast(^GeometricMover)ctx
    maxPush: f32 = math.F32_MAX
    clipVelocity: bool = true
    userData: ^MoverShapeUserData = cast(^MoverShapeUserData)b3.Shape_GetUserData(shapeId)
    if userData != nil {
        maxPush = userData.maxPush
        clipVelocity = userData.clipVelocity
    }

    results: [^]b3.PlaneResult = planeResults
    for i in 0 ..< int(planeCount) {
        if self.planeCount >= GEOMETRIC_MOVER_PLANE_CAPACITY {
            break
        }
        assert_contextless(b3.IsValidPlane(results[i].plane))
        self.planes[self.planeCount] = {
            plane        = results[i].plane,
            pushLimit    = maxPush,
            push         = 0,
            clipVelocity = clipVelocity,
        }

        // The plane point is relative to the origin passed to the collide call
        self.planeExtras[self.planeCount] = {
            point   = b3.OffsetPos(self.position, results[i].point),
            shapeId = shapeId,
        }
        self.planeCount += 1
    }

    return true
}

// Jump if grounded. Returns false when airborne.
GeometricMoverJump :: proc(m: ^GeometricMover) -> bool {
    if !m.onGround {
        return false
    }

    m.velocity.y = m.jumpSpeed
    m.onGround = false
    return true
}

// Solve a normal constraint between the mover and each touched rigid body. This is the
// same velocity constraint the solver uses for a contact, except the mover is treated as
// having infinite mass, so all of the impulse lands on the body.
@(private = "file")
GeometricMoverPushBodies :: proc(m: ^GeometricMover) {
    for i in 0 ..< int(m.planeCount) {
        bodyId: b3.BodyId = b3.Shape_GetBody(m.planeExtras[i].shapeId)
        if b3.Body_GetType(bodyId) != .dynamicBody {
            continue
        }

        userData: ^MoverShapeUserData = cast(^MoverShapeUserData)b3.Shape_GetUserData(m.planeExtras[i].shapeId)
        if userData != nil && !userData.canMoverPush {
            continue
        }

        // Plane normals point at the mover
        point: b3.Pos = m.planeExtras[i].point
        normal: b3.Vec3 = -m.planes[i].plane.normal

        invMassA: f32 = 0
        invMassB: f32 = b3.Body_GetInverseMass(bodyId)
        invIB: b3.Matrix3 = b3.Body_GetWorldInverseRotationalInertia(bodyId)

        centerB: b3.Pos = b3.Body_GetWorldCenter(bodyId)
        rB: b3.Vec3 = b3o.PosToVec3(point - centerB)

        rnB: b3.Vec3 = b3.Cross(rB, normal)
        kNormal: f32 = invMassA + invMassB + b3.Dot(rnB, (invIB * rnB))
        normalMass: f32 = kNormal > 0 ? 1 / kNormal : 0

        vB: b3.Vec3 = b3.Body_GetLinearVelocity(bodyId)
        omegaB: b3.Vec3 = b3.Body_GetAngularVelocity(bodyId)
        vrB: b3.Vec3 = vB + b3.Cross(omegaB, rB)
        vn: f32 = b3.Dot(vrB - m.velocity, normal)

        // Push only, a separating body is left alone
        impulse: f32 = max(-normalMass * vn, 0)

        P: b3.Vec3 = impulse * normal
        m.velocity = m.velocity - invMassA * P

        b3.Body_ApplyLinearImpulse(bodyId, P, point, true)
    }
}

// Movement follows the Quake ground and air model:
// https://github.com/id-Software/Quake/blob/master/QW/client/pmove.c#L390
//
// Throttle is the input along the forward and right directions on [-1, 1].
GeometricMoverUpdate :: proc(m: ^GeometricMover, timeStep: f32, forward, right: b3.Vec3, throttle: [2]f32, speedScale: f32) {
    // Friction
    speed: f32 = b3.Length(m.velocity)
    if speed < m.minSpeed {
        m.velocity.x = 0
        m.velocity.z = 0
    } else {
        // Linear damping above stopSpeed and fixed reduction below stopSpeed
        control: f32 = speed < m.stopSpeed ? m.stopSpeed : speed

        // friction has units of 1/time
        drop: f32 = control * m.friction * timeStep
        newSpeed: f32 = max(0, speed - drop)
        ratio: f32 = newSpeed / speed
        m.velocity.x *= ratio
        m.velocity.z *= ratio
    }

    maxSpeed: f32 = speedScale * m.maxSpeed

    desiredVelocity: b3.Vec3 = maxSpeed * throttle.x * forward + maxSpeed * throttle.y * right
    desiredSpeed, desiredDirection := b3.GetLengthAndNormalize(desiredVelocity)

    if desiredSpeed > maxSpeed {
        desiredSpeed = maxSpeed
    }

    if m.onGround {
        m.velocity.y = 0
    }

    // Accelerate
    currentSpeed: f32 = b3.Dot(m.velocity, desiredDirection)
    addSpeed: f32 = desiredSpeed - currentSpeed
    if addSpeed > 0 {
        accelSpeed: f32 = m.accelerate * maxSpeed * timeStep
        if accelSpeed > addSpeed {
            accelSpeed = addSpeed
        }

        m.velocity += accelSpeed * desiredDirection
    }

    m.velocity.y -= m.gravity * timeStep

    // The probe reaches past the rest length so the spring can be stretched
    rayLength: f32 = m.pogoRestLength + m.capsule.radius
    rayOrigin: b3.Pos = m.position + m.capsule.center1
    rayTranslation: b3.Vec3 = -rayLength * b3.Vec3_axisY
    pogoFilter: b3.QueryFilter = {1, ~u64(2), 0, "pogo"}
    rayResult: b3.RayResult = b3.World_CastRayClosest(m.worldId, rayOrigin, rayTranslation, pogoFilter)

    m.pogoOrigin = rayOrigin
    m.pogoTranslation = rayTranslation
    m.pogoPoint = rayResult.point

    // After gravity was applied, disable pogo when still moving up.
    // Avoids getting pulled back to the ground when jumping.
    suppressPogo: bool = m.velocity.y > 0

    if !rayResult.hit || suppressPogo {
        m.onGround = false
        m.pogoVelocity = 0
    } else {
        m.onGround = true
        pogoCurrentLength: f32 = rayResult.fraction * rayLength
        offset: f32 = pogoCurrentLength - m.pogoRestLength
        m.pogoVelocity = SpringDamper(m.pogoHertz, m.pogoDampingRatio, offset, m.pogoVelocity, timeStep)
    }

    m.pogoHit = m.onGround

    startPosition: b3.Pos = m.position
    target: b3.Pos = m.position + timeStep * m.velocity + timeStep * m.pogoVelocity * b3.Vec3_axisY

    // Want the mover to collide with allies
    moverFilter: b3.QueryFilter = {categoryBits = 1, maskBits = ~u64(0), id = 1, name = "mover_collide"}

    // The cast should ignore allies
    castFilter: b3.QueryFilter = {categoryBits = 1, maskBits = ~u64(2), id = 1, name = "mover_cast"}

    m.totalIterations = 0
    tolerance: f32 = 0.01

    for _ in 0 ..< 5 {
        m.planeCount = 0

        b3.World_CollideMover(m.worldId, m.position, m.capsule, moverFilter, PlaneResultFcn, m)

        targetDelta: b3.Vec3 = target - m.position
        result: b3.PlaneSolverResult = b3.SolvePlanes(targetDelta, raw_data(m.planes[:]), m.planeCount)

        m.totalIterations += result.iterationCount

        fraction: f32 = b3.World_CastMover(m.worldId, m.position, m.capsule, result.delta, castFilter, MoverFilterCallback, m)

        delta: b3.Vec3 = fraction * result.delta
        m.position = m.position + delta

        if b3.LengthSquared(delta) < tolerance * tolerance {
            break
        }
    }

    GeometricMoverPushBodies(m)

    if m.clipVelocity {
        // Stop pushing into surfaces so speed can't accumulate against a wall
        m.velocity = b3.ClipVector(m.velocity, raw_data(m.planes[:]), m.planeCount)
    } else if timeStep > 0 {
        m.velocity = (1 / timeStep) * (m.position - startPosition)
    }
}

GeometricMoverDraw :: proc(m: ^GeometricMover) {
    if m.pogoHit {
        b3o.DrawLine(m.pogoOrigin, m.pogoPoint, b3o.MakeColor(.Green))
    } else {
        b3o.DrawLine(m.pogoOrigin, b3.OffsetPos(m.pogoOrigin, m.pogoTranslation), b3o.MakeColor(.Gray))
    }

    for i in 0 ..< int(m.planeCount) {
        plane: b3.Plane = m.planes[i].plane
        p1: b3.Pos = m.position + (plane.offset - m.capsule.radius) * plane.normal
        p2: b3.Pos = p1 + 0.1 * plane.normal
        b3o.DrawPoint(p1, 5, b3o.MakeColor(.Yellow))
        b3o.DrawLine(p1, p2, b3o.MakeColor(.Yellow))
    }

    b3o.DrawSolidCapsule({m.position, b3.Quat_identity}, m.capsule, b3o.MakeColor(.Blue))
    b3o.DrawLine(m.position, m.position + m.velocity, b3o.MakeColor(.Purple))
}

@(test)
GeometricMoverTest :: proc(t: ^testing.T) {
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

    mover: GeometricMover
    GeometricMoverInit(&mover)
    def: GeometricMoverDef = DefaultGeometricMoverDef()
    def.position = {0, 2, 0}
    GeometricMoverCreate(&mover, world, &def)

    camera: b3o.Camera
    b3o.CameraInit(&camera, {1280, 720})
    b3o.DrawBegin(&camera)
    defer b3o.DrawBegin(nil)

    for _ in 0 ..< 60 {
        GeometricMoverUpdate(&mover, 1.0 / 60, {0, 0, -1}, {1, 0, 0}, {0, 0}, 1)
        b3.World_Step(world, 1.0 / 60, 4)
    }
    GeometricMoverDraw(&mover)

    testing.expectf(t, mover.position.y > 0.8, "the mover stays above the ground: %v", mover.position.y)
    testing.expect(t, mover.onGround, "the mover stands on the ground")
    testing.expect(t, GeometricMoverJump(&mover), "a grounded mover jumps")
}
