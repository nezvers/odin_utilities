// Port of box3d/shared/wagon.c and wagon.h (Erin Catto, MIT)
package box3d_shared

import "core:sync"
import "core:math"
import "core:testing"
import b3 "../box3d"

// A horse drawn four wheel wagon, shared by the Vehicle / Wagon sample and the vehicle unit tests.
// The wheels are not bodies. Each wheel is a shape cast and, while it finds ground, a tire joint
// between the ground body and the chassis. The front axle is a turntable: it turns about the kingbolt,
// so steering moves the front wheel mounts as well as turning the wheels. The horse's legs are not
// simulated. It stands on the ground between the shafts, which hinge at the front gear and rest on its
// back, and it pulls with a capped force at the kingbolt along the shafts.
//
// The horse collides through a capsule on its own body. Its legs are a lock to a static anchor that
// holds its height, pitch and roll where the hooves put them, so those loads go to the ground. The
// shafts are two locks to the chassis that only act across the ground plane, one at the kingbolt and
// one sideways at the tugs, so a tree that pushes the horse pushes the front gear and turns the wagon.
// The chassis is one hull over the wheels with its nose wedged into the horse. The horse and the
// hull have their own friction so they can slide past a trunk.
//
// Chassis frame: +x forward, +y up, +z to the right, the axles along z. A tire joint's frame B has
// its x axis along the suspension, pointing up into the chassis, and its z axis along the axle. The
// origin of frame B is the wheel mount, where the hub sits at full compression.

// Back is the horse walking backward, pushing through the breeching. Its speed is negative.
WagonGait :: enum {
    Back,
    Halt,
    Walk,
    Trot,
    Canter,
    Gallop,
}

WAGON_GAIT_NAMES :: [WagonGait]string{.Back = "back", .Halt = "halt", .Walk = "walk", .Trot = "trot", .Canter = "canter", .Gallop = "gallop"}

WagonWheelIndex :: enum {
    FrontLeft,
    FrontRight,
    RearLeft,
    RearRight,
}

WAGON_RING_COUNT :: 12

// Everything above the joint that a designer tunes. Forces are multiples of the wagon's weight so a
// heavier wagon keeps its handling.
WagonTuning :: struct {
    // Suspension travel from full compression to full extension, meters
    suspensionTravel: f32,

    // Spring length where the spring force is zero, measured like the travel
    suspensionRestLength: f32,

    suspensionHertz: f32,

    // Damping while the wheel extends and while it compresses
    suspensionDampingRatio: f32,
    bumpDampingRatio: f32,

    // Per wheel, as a multiple of the wagon weight
    maxSuspensionForce: f32,

    // Zero is a rigid stop at full compression
    bumpStopHertz: f32,
    bumpStopDampingRatio: f32,

    lateralFriction: f32,
    rollingFriction: f32,
    rollingResistance: f32,

    // Per braked wheel, as a multiple of the wagon weight
    brakeForce: f32,

    // Height above the contact where the tire friction acts on the chassis, meters
    tireForceHeight: f32,

    // Draft servo gain, 1/s
    draftGain: f32,

    // Draft and holdback caps as multiples of the wagon weight. Holdback is also the push when backing.
    draft: [WagonGait]f32,
    holdback: f32,

    // A horse pulling forward that is held below the strain speed digs in and pulls up to the strain
    // draft, a multiple of the wagon weight. It can keep that up for the strain duration and needs the
    // recovery time to get it all back. Speed in meters per second, times in seconds.
    strainDraft: f32,
    strainSpeed: f32,
    strainDuration: f32,
    strainRecovery: f32,

    gaitSpeed: [WagonGait]f32,

    // Front gear cramp limit and turn rate, radians and radians per second
    maxSteer: f32,
    steerRate: f32,

    // Hardest turn the horse will take, as a multiple of g. It narrows the cramp limit with speed.
    maxLateralAcceleration: f32,

    // Steeper cast hits are walls, not ground, radians from the chassis up axis
    maxGroundAngle: f32,

    // A soft parallel joint that holds the chassis level across the ground under its wheels, for a
    // wagon that should never tip over. The torque cap is a multiple of weight times half track,
    // the moment gravity already gives against tipping. Zero turns it off.
    rollHertz: f32,
    rollDampingRatio: f32,
    maxRollTorque: f32,

    // The horse's legs take up the ground, so the shaft and body pitch follow the hooves through a
    // spring rather than snapping to a step
    horsePitchHertz: f32,
    horsePitchDampingRatio: f32,

    // Shaft pitch limits above the level heading, radians. The shafts drop less than they rise, so a
    // horse stepping into a drop floats rather than tucking under the bed. How far they can drop
    // before the horse reaches the hull depends on the hull.
    minShaftPitch: f32,
    maxShaftPitch: f32,

    // Body pitch limits of the horse, radians. A hoof lower than these allow floats.
    minHorsePitch: f32,
    maxHorsePitch: f32,

    // Friction of the horse and the hull, low so they slide around trunks
    bumperFriction: f32,
}

GetDefaultWagonTuning :: proc() -> WagonTuning {
    tuning: WagonTuning

    // Enough travel that bumps land on the spring rather than the bump stop. The empty wagon rides
    // about a third of the way into it, leaving two thirds for compression.
    tuning.suspensionTravel = 0.2
    tuning.suspensionRestLength = 0.30
    tuning.suspensionHertz = 2.0

    // Light bump damping lets a wheel climb an edge without slamming the chassis up. Heavy rebound
    // damping keeps it from bouncing after.
    tuning.suspensionDampingRatio = 1.0
    tuning.bumpDampingRatio = 0.15
    tuning.maxSuspensionForce = 1.0

    // A wheel that bottoms out on a rock at speed sinks into it a little instead of throwing the
    // chassis.
    tuning.bumpStopHertz = 5.0
    tuning.bumpStopDampingRatio = 1.0

    // Iron tires on a dirt road. The wagon tips at half track over center of mass height, about 0.9 g,
    // so the tires slide well before that.
    tuning.lateralFriction = 0.55
    tuning.rollingFriction = 0.55
    tuning.rollingResistance = 0.02

    // Enough to lock the rear wheels, so the brake is limited by the tire grip
    tuning.brakeForce = 0.5
    tuning.tireForceHeight = 0.0

    tuning.draftGain = 5.0
    tuning.draft[.Back] = 0.1
    tuning.draft[.Halt] = 0.0
    tuning.draft[.Walk] = 0.1
    tuning.draft[.Trot] = 0.15
    tuning.draft[.Canter] = 0.2
    tuning.draft[.Gallop] = 0.25
    tuning.holdback = 0.15

    // A draft horse can briefly pull well over its working draft, enough to roll a wheel over a log
    // or start a stalled wagon up a steep pitch
    tuning.strainDraft = 0.6
    tuning.strainSpeed = 0.5
    tuning.strainDuration = 3.0
    tuning.strainRecovery = 6.0

    tuning.gaitSpeed[.Back] = -1.0
    tuning.gaitSpeed[.Halt] = 0.0
    tuning.gaitSpeed[.Walk] = 1.6
    tuning.gaitSpeed[.Trot] = 4.0
    tuning.gaitSpeed[.Canter] = 7.0
    tuning.gaitSpeed[.Gallop] = 12.0

    tuning.maxSteer = 0.25 * b3.PI

    // A horse will not take a turn harder than this, so the cramp angle closes as the speed rises
    tuning.maxLateralAcceleration = 0.35

    // A horse at the end of 2.5 m shafts sidesteps about 1.3 m/s at this rate
    tuning.steerRate = b3.PI / 6.0

    // A wheel first touches a log as tall as its hub at a normal near level. Rejecting that lets the
    // wheel sink in until the normal is shallow, and then the bump stop kicks.
    tuning.maxGroundAngle = 85.0 * b3.PI / 180.0

    tuning.rollHertz = 1.0
    tuning.rollDampingRatio = 1.0
    tuning.maxRollTorque = 1.0

    tuning.horsePitchHertz = 3.0
    tuning.horsePitchDampingRatio = 1.0

    // Steep enough to climb any hill the draft can, and a drop shallow enough that the horse stays clear
    // of the default hull
    tuning.minShaftPitch = -25.0 * b3.PI / 180.0
    tuning.maxShaftPitch = 0.25 * b3.PI
    tuning.minHorsePitch = -25.0 * b3.PI / 180.0
    tuning.maxHorsePitch = 35.0 * b3.PI / 180.0

    tuning.bumperFriction = 0.1
    return tuning
}

// The chassis collision hull in the chassis frame, meters. From the side it is a box from the floor
// to the top with its lower front cut away up to the nose. From above it is full width back of the
// shoulder and narrows to a point at the nose. Fixed at creation.
WagonHull :: struct {
    // Back face, behind the rear wheel rims
    rear: f32,

    // Where the sides start to narrow, ahead of the front wheel rims
    shoulder: f32,

    // The point of the wedge, inside the tail of the horse capsule
    nose: f32,

    // Outside the wheels
    halfWidth: f32,

    // Floor height, kept below the wheel mounts
    bottom: f32,

    top: f32,

    // The nose edge runs from here up to the top. Above the shoulder floor, so the lower front slopes
    // back from the horse to the front wheels.
    noseBottom: f32,
}

// Covers the wheels from above with the floor about at the hubs, and reaches the horse's tail cap
// when the front gear is near straight
GetDefaultWagonHull :: proc() -> WagonHull {
    hull: WagonHull
    hull.rear = -1.6
    hull.shoulder = 1.25
    hull.nose = 3.00
    hull.halfWidth = 0.8
    hull.bottom = 0.57
    hull.top = 1.75
    hull.noseBottom = 1.2
    return hull
}

WagonDef :: struct {
    position: b3.Pos,
    rotation: b3.Quat,

    // Chassis mass, kilograms
    mass: f32,

    // Mass of the horse body, kilograms. Its legs carry it, so it only adds to the wagon's inertia
    // across the ground and decides how hard a collision shoves it. Light keeps the tuned handling.
    horseMass: f32,

    // Category of the wagon's own shapes, which the wheel casts skip
    categoryBits: u64,

    hull: WagonHull,

    tuning: WagonTuning,
}

GetDefaultWagonDef :: proc() -> WagonDef {
    def: WagonDef
    def.position = {0, 0, 0}
    def.rotation = b3.Quat_identity
    def.mass = 700.0
    def.horseMass = 100.0
    def.categoryBits = 0x4000000000000000
    def.hull = GetDefaultWagonHull()
    def.tuning = GetDefaultWagonTuning()
    return def
}

WagonInput :: struct {
    gait: WagonGait,

    // Target front gear angle, radians, positive turns left
    steer: f32,

    brake: bool,
}

WagonWheel :: struct {
    radius: f32,
    halfWidth: f32,
    steered: bool,
    braked: bool,

    // Mount with the front gear straight
    baseMount: b3.Vec3,

    jointId: b3.JointId,
    groundId: b3.BodyId,

    // The steer angle and brake the joint was last given, so an unchanged wheel records nothing
    jointSteer: f32,
    jointBrake: f32,

    grounded: bool,
    contactPoint: b3.Pos,
    contactNormal: b3.Vec3,

    // Hub distance below the mount, clamped to the travel
    suspensionLength: f32,

    normalForce: f32,
    lateralForce: f32,
    rollingForce: f32,
    saturated: bool,

    // Rotation about the axle, for drawing only
    spinAngle: f32,
    spinSpeed: f32,
}

Wagon :: struct {
    worldId: b3.WorldId,
    chassisId: b3.BodyId,
    categoryBits: u64,

    tuning: WagonTuning,
    tuningChanged: bool,

    mass: f32,
    weight: f32,

    // Local position of the king bolt.
    kingbolt: b3.Vec3,
    halfTrack: f32,
    wheelbase: f32,
    shaftLength: f32,

    // Horse geometry along the shafts. The shafts rest in the tugs on the horse's back, the tug
    // distance from the kingbolt and the tug height above the ground under the hooves.
    tugDistance: f32,
    tugHeight: f32,
    halfStride: f32,

    wheels: [WagonWheelIndex]WagonWheel,

    // Anti roll joint to a static anchor and the up axis it last aimed for
    rollAnchorId: b3.BodyId,
    rollJointId: b3.JointId,
    rollUp: b3.Vec3,
    rollTorque: f32,

    gait: WagonGait,
    brake: bool,
    steer: f32,

    // Cramp limit at the current speed
    steerLimit: f32,

    speed: f32,
    draftForce: f32,

    // How far the horse has dug in, 0 to 1, and the strain time used. A spent horse cannot strain
    // again until it has fully recovered.
    strain: f32,
    strainTime: f32,
    strainSpent: bool,

    // Wheel casts that started inside the ground and fell back to a ray
    overlapCastCount: int,

    // Shaft pitch above the horizontal heading and the shaft direction the draft acts along. The pitch
    // springs toward the target where the tugs sit over the hooves.
    shaftPitch: f32,
    shaftPitchRate: f32,
    targetShaftPitch: f32,
    shaftDirection: b3.Vec3,

    horsePitch: f32,
    horsePitchRate: f32,

    // Horse root on the ground under the tugs, x forward and y up, pitched to its fore and hind hooves.
    // Hooves 0 and 1 are fore and hind. A hoof that found no ground takes the other's height.
    horseTransform: b3.WorldTransform,
    hooves: [2]b3.Pos,
    hoofGrounded: [2]bool,

    // Horse body, its legs on a static anchor and its shafts on the chassis. The capsule is in the
    // horse body frame, whose origin is the horse root. The frames are the joint frames last set, so
    // an unchanged frame records nothing.
    horseId: b3.BodyId,
    horseAnchorId: b3.BodyId,
    legJointId: b3.JointId,
    shaftJointId: b3.JointId,
    tugJointId: b3.JointId,
    horseShapeId: b3.ShapeId,
    horseCapsule: b3.Capsule,
    legFrameA: b3.Transform,
    legFrameB: b3.Transform,
    shaftFrameB: b3.Transform,
    tugFrameA: b3.Transform,
    tugFrameB: b3.Transform,

    chassisShapeId: b3.ShapeId,

    // How far the shafts give at the kingbolt and the horse's heading off the front gear, meters and
    // radians, and the horse's touching contacts
    horseOffset: f32,
    horseOffsetAngle: f32,
    horseContactCount: int,
}

@(private = "file")
GetKingbolt :: proc(wagon: ^Wagon) -> b3.Pos {
    return b3.Body_GetWorldPoint(wagon.chassisId, wagon.kingbolt)
}

// Horizontal heading of the front gear
@(private = "file")
GetHeading :: proc(wagon: ^Wagon) -> b3.Vec3 {
    q: b3.Quat = b3.Body_GetRotation(wagon.chassisId)
    heading: b3.Vec3 = b3.RotateVector(b3.MulQuat(q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, wagon.steer)), b3.Vec3_axisX)
    heading.y = 0
    return b3.Normalize(heading)
}

// The ground under a hoof, straight down along up
@(private = "file")
CastHoof :: proc(wagon: ^Wagon, point: b3.Pos, up: b3.Vec3) -> (hoof: b3.Pos, hit: bool) {
    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    filter.categoryBits = wagon.categoryBits
    filter.maskBits = ~wagon.categoryBits

    // Start well above the tugs so a hoof on a rising slope begins outside the ground
    above: f32 = 2.0 * wagon.tugHeight
    below: f32 = 2.0 * wagon.tugHeight + wagon.tugDistance
    origin: b3.Pos = b3.OffsetPos(point, (above * up))
    ray: b3.RayResult = b3.World_CastRayClosest(wagon.worldId, origin, ((-(above + below)) * up), filter)
    if ray.hit == false || ray.fraction <= 0.0 {
        return {}, false
    }
    return ray.point, true
}

// Implicit Euler on a damped spring, stable at any step. A zero step snaps to the target.
@(private = "file")
SpringToward :: proc(value, rate: ^f32, target, hertz, damping_ratio, time_step: f32) {
    if time_step == 0.0 || hertz <= 0.0 {
        value^ = target
        rate^ = 0.0
        return
    }

    omega: f32 = 2.0 * b3.PI * hertz
    h: f32 = time_step
    rate^ = (rate^ + h * omega * omega * (target - value^)) / (1.0 + 2.0 * damping_ratio * omega * h + omega * omega * h * h)
    value^ += h * rate^
}

// The shafts hinge at the front gear and rest on the horse, so their pitch is where the tugs sit at the
// horse's back height over the ground under its hooves. The hooves move as the pitch changes, so this
// iterates. The horse stays upright and does not roll with a camber.
@(private = "file")
UpdateHorse :: proc(wagon: ^Wagon, time_step: f32) {
    up: b3.Vec3 = b3.Normalize(-(b3.World_GetGravity(wagon.worldId)))
    kingbolt: b3.Pos = GetKingbolt(wagon)
    heading: b3.Vec3 = GetHeading(wagon)
    tuning: ^WagonTuning = &wagon.tuning
    min_sine: f32 = math.sin(tuning.minShaftPitch)
    max_sine: f32 = math.sin(tuning.maxShaftPitch)
    stride: f32 = 2.0 * wagon.halfStride
    min_rise: f32 = stride * math.tan(tuning.minHorsePitch)
    max_rise: f32 = stride * math.tan(tuning.maxHorsePitch)

    pitch: f32 = wagon.targetShaftPitch
    ground_height: f32 = -wagon.tugHeight
    fore: f32 = ground_height
    hind: f32 = ground_height
    hooves: [2]b3.Pos
    grounded: [2]bool

    for _ in 0 ..< 3 {
        reach: f32 = wagon.tugDistance * math.cos(pitch)
        under: b3.Pos = b3.OffsetPos(kingbolt, (reach * heading))
        feet: [2]b3.Pos = {
            b3.OffsetPos(under, (wagon.halfStride * heading)),
            b3.OffsetPos(under, (-wagon.halfStride * heading)),
        }

        heights: [2]f32
        for i in 0 ..< 2 {
            hooves[i], grounded[i] = CastHoof(wagon, feet[i], up)
            heights[i] = b3.Dot(b3.SubPos(hooves[i], kingbolt), up) if grounded[i] else 0.0
        }

        if grounded[0] == false && grounded[1] == false {
            break
        }

        fore = heights[0] if grounded[0] else heights[1]
        hind = heights[1] if grounded[1] else heights[0]

        // A hoof further down than the body can pitch has stepped into a drop. It floats rather than
        // tipping the horse onto its nose.
        rise: f32 = fore - hind
        if rise < min_rise {
            fore = hind + min_rise
        } else if rise > max_rise {
            hind = fore - max_rise
        }

        ground_height = 0.5 * (fore + hind)

        sine: f32 = clamp((ground_height + wagon.tugHeight) / wagon.tugDistance, min_sine, max_sine)
        pitch = math.asin(sine)
    }

    wagon.targetShaftPitch = pitch
    SpringToward(&wagon.shaftPitch, &wagon.shaftPitchRate, pitch, tuning.horsePitchHertz, tuning.horsePitchDampingRatio, time_step)
    pitch = clamp(wagon.shaftPitch, tuning.minShaftPitch, tuning.maxShaftPitch)
    wagon.shaftDirection = b3.Blend2(math.cos(pitch), heading, math.sin(pitch), up)

    // The body hangs from the sprung tugs and the legs reach the hooves
    reach: f32 = wagon.tugDistance * math.cos(pitch)
    root_height: f32 = wagon.tugDistance * math.sin(pitch) - wagon.tugHeight
    root: b3.Pos = b3.OffsetPos(kingbolt, ((reach * heading) + root_height * up))

    // Yaw about y to the heading, then pitch the body to its hooves
    yaw: f32 = math.atan2(-heading.z, heading.x)
    body_pitch: f32 = math.atan2(fore - hind, stride)
    SpringToward(&wagon.horsePitch, &wagon.horsePitchRate, body_pitch, tuning.horsePitchHertz, tuning.horsePitchDampingRatio, time_step)
    q: b3.Quat = b3.MulQuat(b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, yaw), b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, wagon.horsePitch))
    wagon.horseTransform = {root, q}

    for i in 0 ..< 2 {
        side: f32 = 1.0 if i == 0 else -1.0
        height: f32 = fore if i == 0 else hind
        wagon.hooves[i] = b3.OffsetPos(kingbolt, (((reach + side * wagon.halfStride) * heading) + height * up))
        wagon.hoofGrounded[i] = grounded[i]
    }
}

// Frame B of a wheel joint, x up the suspension and z along the axle, turned by the front gear
@(private = "file")
MakeWheelFrame :: proc(steer: f32) -> b3.Quat {
    upright: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.5 * b3.PI)
    return b3.MulQuat(b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, steer), upright)
}

@(private = "file")
GetWheelMount :: proc(wagon: ^Wagon, wheel: ^WagonWheel, steer: f32) -> b3.Vec3 {
    if wheel.steered == false {
        return wheel.baseMount
    }

    // The turntable swings the whole front axle about the kingbolt
    arm: b3.Vec3 = wheel.baseMount - wagon.kingbolt
    arm.y = 0
    turned: b3.Vec3 = b3.RotateVector(b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, steer), arm)
    return {wagon.kingbolt.x + turned.x, wheel.baseMount.y, wagon.kingbolt.z + turned.z}
}

// Joint frames that hold the horse body at the pose the hooves give it
@(private = "file")
HorseFrames :: struct {
    legA: b3.Transform,
    legB: b3.Transform,
    shaftB: b3.Transform,
    tugA: b3.Transform,
    tugB: b3.Transform,
}

// The leg lock turns only about frame z, so the leg frames put z on the chassis up axis
@(private = "file")
GetHorseUpright :: proc() -> b3.Quat {
    return b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -0.5 * b3.PI)
}

@(private = "file")
ComputeHorseFrames :: proc(wagon: ^Wagon) -> HorseFrames {
    horse: b3.WorldTransform = wagon.horseTransform
    chassis: b3.WorldTransform = b3.Body_GetTransform(wagon.chassisId)
    anchor: b3.WorldTransform = b3.Body_GetTransform(wagon.horseAnchorId)

    // The legs hold the horse along the chassis up axis, the one direction the shafts leave free, so the
    // two never fight over the horse. Along the pitched body axis they would hold the horse back when it
    // pitches into a drop and drag on the wagon. Along world up they would fight the shafts on a hill.
    // Frame B on the horse carries the body pitch.
    frames: HorseFrames
    steer: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, wagon.steer)
    leg_q: b3.Quat = b3.MulQuat(b3.MulQuat(chassis.q, steer), GetHorseUpright())
    frames.legA = b3.InvMulWorldTransforms(anchor, b3.WorldTransform{horse.p, leg_q})
    frames.legB = {b3.Vec3_zero, b3.InvMulQuat(horse.q, leg_q)}
    frames.shaftB = {b3.InvTransformWorldPoint(horse, GetKingbolt(wagon)), b3.Quat_identity}

    // A push across the shafts at the tugs turns the front gear, and with it the wagon
    tug: b3.Vec3 = (wagon.kingbolt + wagon.tugDistance * (b3.RotateVector(steer, b3.Vec3_axisX)))
    frames.tugA = {tug, steer}
    frames.tugB = {b3.InvTransformWorldPoint(horse, b3.TransformWorldPoint(chassis, tug)), b3.Quat_identity}
    return frames
}

@(private = "file")
CreateHorse :: proc(wagon: ^Wagon, horse_mass: f32) {
    // The barrel from nose to tail. The radius covers the shafts.
    radius: f32 = 0.4
    height: f32 = 1.55
    nose: f32 = 1.1
    tail: f32 = 1.1
    wagon.horseCapsule = {{radius - tail, height, 0}, {nose - radius, height, 0}, radius}

    // The legs carry the horse, so gravity would only load the leg lock
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = wagon.horseTransform.p
    body_def.rotation = wagon.horseTransform.q
    body_def.linearVelocity = b3.Body_GetWorldPointVelocity(wagon.chassisId, wagon.horseTransform.p)
    body_def.angularVelocity = b3.Body_GetAngularVelocity(wagon.chassisId)
    body_def.gravityScale = 0.0
    body_def.name = "horse"
    wagon.horseId = b3.CreateBody(wagon.worldId, body_def)

    volume: f32 = b3.ComputeCapsuleMass(wagon.horseCapsule, 1.0).mass
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = horse_mass / volume
    shape_def.filter.categoryBits = wagon.categoryBits
    shape_def.baseMaterial.friction = wagon.tuning.bumperFriction
    wagon.horseShapeId = b3.CreateCapsuleShape(wagon.horseId, shape_def, wagon.horseCapsule)

    anchor_def: b3.BodyDef = b3.DefaultBodyDef()
    anchor_def.position = wagon.horseTransform.p
    anchor_def.name = "horse anchor"
    wagon.horseAnchorId = b3.CreateBody(wagon.worldId, anchor_def)

    frames: HorseFrames = ComputeHorseFrames(wagon)
    wagon.legFrameA = frames.legA
    wagon.legFrameB = frames.legB
    wagon.shaftFrameB = frames.shaftB
    wagon.tugFrameA = frames.tugA
    wagon.tugFrameB = frames.tugB

    // The legs hold the height, pitch and roll the hooves give, leaving the horse free to move across
    // the ground and turn about its up axis.
    // This is a planar joint on the ground with normal along the horse up direction.
    leg_def: b3.MotionLockJointDef = b3.DefaultMotionLockJointDef()
    leg_def.base.bodyIdA = wagon.horseAnchorId
    leg_def.base.bodyIdB = wagon.horseId
    leg_def.base.localFrameA = frames.legA
    leg_def.base.localFrameB = frames.legB
    leg_def.lockLinearZ = true
    leg_def.lockAngularXY = true
    wagon.legJointId = b3.CreateMotionLockJoint(wagon.worldId, leg_def)

    // The shafts only act across the ground plane, so the horse never holds the chassis up or down.
    // The capsule reaches over the bed.
    // This is a point-to-line constraint. Constrains a point on the horse to the king bolt axis.
    shaft_def: b3.MotionLockJointDef = b3.DefaultMotionLockJointDef()
    shaft_def.base.bodyIdA = wagon.chassisId
    shaft_def.base.bodyIdB = wagon.horseId
    shaft_def.base.localFrameA = {wagon.kingbolt, b3.Quat_identity}
    shaft_def.base.localFrameB = frames.shaftB
    shaft_def.base.collideConnected = false
    shaft_def.lockLinearX = true
    shaft_def.lockLinearZ = true
    wagon.shaftJointId = b3.CreateMotionLockJoint(wagon.worldId, shaft_def)

    // This creates the yaw angle between the chassis and the horse. It creates a point-on-plane
    // constraint where the plane normal is the front axle as it steers and it passes through the king bolt.
    // The horse is constrained at the tug point.
    tug_def: b3.MotionLockJointDef = b3.DefaultMotionLockJointDef()
    tug_def.base.bodyIdA = wagon.chassisId
    tug_def.base.bodyIdB = wagon.horseId
    tug_def.base.localFrameA = frames.tugA
    tug_def.base.localFrameB = frames.tugB
    tug_def.base.collideConnected = false
    tug_def.lockLinearZ = true
    wagon.tugJointId = b3.CreateMotionLockJoint(wagon.worldId, tug_def)
}

CreateWagon :: proc(world_id: b3.WorldId, def: ^WagonDef) -> Wagon {
    wagon: Wagon
    wagon.worldId = world_id
    wagon.categoryBits = def.categoryBits
    wagon.tuning = def.tuning
    wagon.halfTrack = 0.725
    wagon.shaftLength = 2.75

    // A draft horse about 16 hands, the saddle tug a little below the withers
    wagon.tugDistance = 1.65
    wagon.tugHeight = 1.1
    wagon.halfStride = 0.7
    wagon.gait = .Halt
    wagon.brake = true

    rear_radius: f32 = 0.55
    front_radius: f32 = 0.45
    half_width: f32 = 0.04
    travel: f32 = def.tuning.suspensionTravel

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = def.position
    body_def.rotation = def.rotation
    body_def.name = "wagon"
    wagon.chassisId = b3.CreateBody(world_id, body_def)
    wagon.rollAnchorId = b3.nullBodyId
    wagon.rollJointId = b3.nullJointId

    // One hull over the wheels, its nose wedged into the horse so a trunk cannot catch between them.
    // The floor stays below the wheel mounts, so a tipped or bottomed wagon keeps every cast origin
    // inside the hull and clear of the ground. The front wheels swing outside it on the turntable.
    {
        hull: ^WagonHull = &def.hull
        bottom: f32 = min(hull.bottom, front_radius + travel - 0.05)
        w: f32 = hull.halfWidth
        points: [10]b3.Vec3 = {
            {hull.rear, bottom, -w},
            {hull.rear, bottom, w},
            {hull.rear, hull.top, -w},
            {hull.rear, hull.top, w},
            {hull.shoulder, bottom, -w},
            {hull.shoulder, bottom, w},
            {hull.shoulder, hull.top, -w},
            {hull.shoulder, hull.top, w},
            {hull.nose, hull.noseBottom, 0},
            {hull.nose, hull.top, 0},
        }

        hull_data: ^b3.HullData = b3.CreateHull(&points[0], len(points), len(points))

        // Massless, the mass comes from the running gear below
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 0.0
        shape_def.filter.categoryBits = def.categoryBits
        shape_def.baseMaterial.friction = def.tuning.bumperFriction

        if hull_data != nil {
            wagon.chassisShapeId = b3.CreateHullShape(wagon.chassisId, shape_def, hull_data)
            b3.DestroyHull(hull_data)
        } else {
            // The hull sliders can make a degenerate point set. Fall back to a bed sized box with its
            // floor below the wheel mounts.
            box_bottom: f32 = front_radius + travel - 0.05
            box_half_height: f32 = 0.3
            center: b3.Vec3 = {0, box_bottom + box_half_height, 0}
            box: b3.BoxHull = b3.MakeOffsetBoxHull(1.6, box_half_height, 0.6, center)
            wagon.chassisShapeId = b3.CreateHullShape(wagon.chassisId, shape_def, &box.base)
        }
    }

    // The mass and inertia of a bed, with the center pulled low by the axles, wheels and running gear.
    // Independent of the collision hull, so reshaping the hull keeps the handling.
    {
        bed_half_length: f32 = 1.6
        bed_half_height: f32 = 0.2
        bed_half_width: f32 = 0.6
        bed: b3.BoxHull = b3.MakeOffsetBoxHull(bed_half_length, bed_half_height, bed_half_width, b3.Vec3_zero)
        volume: f32 = 8.0 * bed_half_length * bed_half_height * bed_half_width
        mass_data: b3.MassData = b3.ComputeHullMass(&bed.base, def.mass / volume)
        mass_data.center = {-0.1, 0.8, 0.0}
        b3.Body_SetMassData(wagon.chassisId, mass_data)
    }

    wagon.mass = b3.Body_GetMass(wagon.chassisId)
    gravity: b3.Vec3 = b3.World_GetGravity(world_id)
    wagon.weight = wagon.mass * b3.Length(gravity)

    // The body origin is on the ground between the axles when every spring is at full extension
    wagon.kingbolt = {1.0, front_radius + travel, 0.0}
    rear_axle: f32 = -1.0
    wagon.wheelbase = wagon.kingbolt.x - rear_axle

    for index in WagonWheelIndex {
        wheel: ^WagonWheel = &wagon.wheels[index]
        front: bool = index == .FrontLeft || index == .FrontRight
        side: f32 = -1.0 if (index == .FrontLeft || index == .RearLeft) else 1.0
        wheel.radius = front_radius if front else rear_radius
        wheel.halfWidth = half_width
        wheel.steered = front
        wheel.braked = front == false
        x: f32 = wagon.kingbolt.x if front else rear_axle
        wheel.baseMount = {x, wheel.radius + travel, side * wagon.halfTrack}
        wheel.jointId = b3.nullJointId
        wheel.groundId = b3.nullBodyId
        wheel.suspensionLength = travel
    }

    UpdateHorse(&wagon, 0.0)
    CreateHorse(&wagon, def.horseMass)

    return wagon
}

@(private = "file")
DestroyRollJoint :: proc(wagon: ^Wagon) {
    if b3.Body_IsValid(wagon.rollAnchorId) {
        b3.DestroyBody(wagon.rollAnchorId)
    }

    wagon.rollAnchorId = b3.nullBodyId
    wagon.rollJointId = b3.nullJointId
    wagon.rollTorque = 0.0
}

DestroyWagon :: proc(wagon: ^Wagon) {
    DestroyRollJoint(wagon)

    if b3.Body_IsValid(wagon.horseId) {
        b3.DestroyBody(wagon.horseId)
    }

    if b3.Body_IsValid(wagon.horseAnchorId) {
        b3.DestroyBody(wagon.horseAnchorId)
    }

    if b3.Body_IsValid(wagon.chassisId) {
        b3.DestroyBody(wagon.chassisId)
    }

    wagon^ = {}
}

// Takes effect on the next update. The joints are rebuilt, carrying their impulses.
SetWagonTuning :: proc(wagon: ^Wagon, tuning: ^WagonTuning) {
    wagon.tuning = tuning^
    wagon.tuningChanged = true
}

// Front gear heading in the horizontal plane
GetWagonHeading :: proc(wagon: ^Wagon) -> b3.Vec3 {
    return GetHeading(wagon)
}

GetWagonKingbolt :: proc(wagon: ^Wagon) -> b3.Pos {
    return GetKingbolt(wagon)
}

// Where the shafts rest on the horse, from the kingbolt along the shaft direction
GetWagonTug :: proc(wagon: ^Wagon) -> b3.Pos {
    return b3.OffsetPos(GetKingbolt(wagon), (wagon.tugDistance * wagon.shaftDirection))
}

@(private = "file")
WheelCastContext :: struct {
    shapeId: b3.ShapeId,
    point: b3.Pos,
    normal: b3.Vec3,
    fraction: f32,
    up: b3.Vec3,
    minUpDot: f32,
    hit: bool,
}

@(private = "file")
WheelCastFcn :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, user_material_id: u64, triangle_index: i32, child_index: i32, ctx: rawptr) -> f32 {
    // Keep the closest hit whatever its slope. Skipping a steep hit would skip its whole shape, and
    // on a mesh that drops the ground beside it.
    wheel_context: ^WheelCastContext = cast(^WheelCastContext)ctx
    wheel_context.shapeId = shape_id
    wheel_context.point = point
    wheel_context.normal = normal
    wheel_context.fraction = fraction
    wheel_context.hit = true
    return fraction
}

@(private = "file")
WheelContact :: struct {
    hit: bool,

    // The disc began inside the ground and a ray found the surface instead
    overlapped: bool,
    groundId: b3.BodyId,
    point: b3.Pos,
    normal: b3.Vec3,
}

@(private = "file")
CastWheel :: proc(wagon: ^Wagon, wheel: ^WagonWheel, transform: b3.WorldTransform, steer: f32) -> WheelContact {
    up: b3.Vec3 = b3.RotateVector(transform.q, b3.Vec3_axisY)
    wheel_rotation: b3.Quat = b3.MulQuat(transform.q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, steer))
    forward: b3.Vec3 = b3.RotateVector(wheel_rotation, b3.Vec3_axisX)

    // A disc in the wheel plane, rounded by the tire half width. It finds a curb or rock ahead of the
    // hub with a tilted normal, so the wheel climbs it instead of snapping up.
    ring_radius: f32 = wheel.radius - wheel.halfWidth
    points: [WAGON_RING_COUNT]b3.Vec3

    delta_angle: f32 = 2.0 * b3.PI / f32(WAGON_RING_COUNT)

    // Compute the trig once here instead of in the loop.
    cs: b3.CosSin = b3.ComputeCosSin(delta_angle)
    radial: [2]f32 = {ring_radius, 0}

    for i in 0 ..< WAGON_RING_COUNT {
        points[i] = b3.Blend2(radial.x, up, radial.y, forward)

        // Rotate the frame for the next iteration.
        radial = {
            cs.cosine * radial.x - cs.sine * radial.y,
            cs.sine * radial.x + cs.cosine * radial.y,
        }
    }

    proxy: b3.ShapeProxy = {&points[0], WAGON_RING_COUNT, wheel.halfWidth}

    // Start above the mount so a wheel pressed past full compression still begins outside the ground,
    // and reach a little past full extension so a landing wheel gets its joint a step early
    lift: f32 = 0.5 * wheel.radius
    travel: f32 = wagon.tuning.suspensionTravel
    reach: f32 = lift + travel + 0.05

    mount: b3.Vec3 = GetWheelMount(wagon, wheel, steer)
    origin: b3.Pos = b3.TransformWorldPoint(transform, (mount + lift * b3.Vec3_axisY))

    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    filter.categoryBits = wagon.categoryBits
    filter.maskBits = ~wagon.categoryBits

    cast_context: WheelCastContext
    cast_context.up = up
    cast_context.minUpDot = math.cos(wagon.tuning.maxGroundAngle)
    cast_context.fraction = 1.0

    _ = b3.World_CastShape(wagon.worldId, origin, proxy, (-reach * up), filter, WheelCastFcn, &cast_context)

    contact: WheelContact

    if cast_context.hit == false {
        return contact
    }

    // A steep hit is the wheel meeting a log or curb face. It is ground, so the contact starts at first
    // touch and the wheel climbs. Past the limit it is a wall the chassis should hit instead.
    overlapped: bool = cast_context.fraction <= 0.0

    // The ring is a polygon, so on an edge the cast normal snaps to the facet that touched, 15 or 45
    // degrees for 12 sides, and the facet sits inside the wheel radius. The joint treats the wheel as
    // round. A round wheel's normal runs from the contact to the hub, so rebuild it in the wheel plane
    // and keep the sideways lean of the cast normal.
    //
    // The joint takes the wheel as the cast shape, a ring rounded by the tire half width, so a leaning
    // normal meets the wheel closer to the hub than its radius. Placing the contact at that distance
    // makes the wheel just touch at the cast pose, so the joint sees no false compression.
    normal: b3.Vec3 = cast_context.normal
    point: b3.Pos = cast_context.point
    if overlapped == false {
        axle: b3.Vec3 = b3.Cross(forward, up)
        hub: b3.Pos = b3.OffsetPos(origin, ((-cast_context.fraction * reach) * up))
        to_hub: b3.Vec3 = b3.SubPos(hub, point)
        to_hub = (to_hub - (b3.Dot(to_hub, axle)) * axle)
        distance, in_plane := b3.GetLengthAndNormalize(to_hub)
        lean: f32 = b3.Dot(normal, axle)
        upright: f32 = math.sqrt(max(0.0, 1.0 - lean * lean))
        if distance > 0.5 * wheel.radius {
            normal = b3.Blend2(upright, in_plane, lean, axle)
        }

        contact_radius: f32 = ring_radius * upright + wheel.halfWidth
        point = b3.OffsetPos(hub, (-contact_radius * normal))
    }

    wall: bool = b3.Dot(normal, up) < cast_context.minUpDot
    if overlapped == false && wall == false {
        contact.hit = true
        contact.groundId = b3.Shape_GetBody(cast_context.shapeId)
        contact.point = point
        contact.normal = normal
        return contact
    }

    contact.overlapped = overlapped

    // The disc started inside something or brushed a wall, so its normal is no use. A ray from higher up
    // finds the surface under the hub. The joint clamps the wheel to full compression and the bump stop
    // pushes the chassis out.
    ray_origin: b3.Pos = b3.TransformWorldPoint(transform, (mount + (lift + wheel.radius) * b3.Vec3_axisY))
    ray_translation: b3.Vec3 = ((-(reach + 2.0 * wheel.radius)) * up)
    ray: b3.RayResult = b3.World_CastRayClosest(wagon.worldId, ray_origin, ray_translation, filter)
    if ray.hit && ray.fraction > 0.0 && b3.Dot(ray.normal, up) >= cast_context.minUpDot {
        contact.hit = true
        contact.groundId = b3.Shape_GetBody(ray.shapeId)
        contact.point = ray.point
        contact.normal = ray.normal
    }

    return contact
}

@(private = "file")
DestroyWheelJoint :: proc(wheel: ^WagonWheel) {
    if b3.Joint_IsValid(wheel.jointId) {
        b3.DestroyJoint(wheel.jointId, false)
    }

    wheel.jointId = b3.nullJointId
    wheel.groundId = b3.nullBodyId
}

@(private = "file")
UpdateWheelJoint :: proc(wagon: ^Wagon, wheel: ^WagonWheel, contact: WheelContact, steer: f32, brake_force: f32) {
    valid: bool = b3.Joint_IsValid(wheel.jointId)
    if valid && wagon.tuningChanged == false && b3.ID_EQUALS(wheel.groundId, contact.groundId) {
        local_point: b3.Vec3 = b3.Body_GetLocalPoint(contact.groundId, contact.point)
        b3.TireJoint_SetContact(wheel.jointId, local_point, contact.normal)

        if wheel.steered && wheel.jointSteer != steer {
            frame_b: b3.Transform = {GetWheelMount(wagon, wheel, steer), MakeWheelFrame(steer)}
            b3.Joint_SetLocalFrameB(wheel.jointId, frame_b)
            wheel.jointSteer = steer
        }

        if wheel.jointBrake != brake_force {
            b3.TireJoint_SetBrakeForce(wheel.jointId, brake_force)
            wheel.jointBrake = brake_force
        }

        return
    }

    // A new ground body needs a new joint. The impulses carry over so the wheel does not drop.
    def: b3.TireJointDef = b3.DefaultTireJointDef()
    if valid {
        def.suspensionImpulse = b3.TireJoint_GetSuspensionImpulse(wheel.jointId)
        def.stopImpulse = b3.TireJoint_GetStopImpulse(wheel.jointId)
        def.lateralImpulse = b3.TireJoint_GetLateralImpulse(wheel.jointId)
        def.rollingImpulse = b3.TireJoint_GetRollingImpulse(wheel.jointId)
        DestroyWheelJoint(wheel)
    }

    tuning: ^WagonTuning = &wagon.tuning
    def.base.bodyIdA = contact.groundId
    def.base.bodyIdB = wagon.chassisId
    def.base.localFrameA.p = b3.Body_GetLocalPoint(contact.groundId, contact.point)
    def.base.localFrameB = {GetWheelMount(wagon, wheel, steer), MakeWheelFrame(steer)}

    // The chassis still collides with the ground under it
    def.base.collideConnected = true
    def.normal = contact.normal
    def.radius = wheel.radius
    def.halfWidth = wheel.halfWidth
    def.maxSuspensionLength = tuning.suspensionTravel
    def.restLength = tuning.suspensionRestLength
    def.suspensionHertz = tuning.suspensionHertz
    def.suspensionDampingRatio = tuning.suspensionDampingRatio
    def.bumpDampingRatio = tuning.bumpDampingRatio
    def.maxSuspensionForce = tuning.maxSuspensionForce * wagon.weight
    def.bumpStopHertz = tuning.bumpStopHertz
    def.bumpStopDampingRatio = tuning.bumpStopDampingRatio
    def.lateralFriction = tuning.lateralFriction
    def.rollingFriction = tuning.rollingFriction
    def.rollingResistance = tuning.rollingResistance
    def.brakeForce = brake_force
    def.tireForceHeight = tuning.tireForceHeight

    wheel.jointId = b3.CreateTireJoint(wagon.worldId, def)
    wheel.groundId = contact.groundId
    wheel.jointSteer = steer
    wheel.jointBrake = brake_force
}

// The target up is the ground normal with its component along the chassis forward axis removed. That
// leaves pitch free, so the wagon still follows a hill, and it holds the wagon level across a camber
// rather than toward world up, which would load the downhill wheels and help it tip.
@(private = "file")
UpdateRollJoint :: proc(wagon: ^Wagon, transform: b3.WorldTransform) {
    tuning: ^WagonTuning = &wagon.tuning
    if tuning.maxRollTorque <= 0.0 || tuning.rollHertz <= 0.0 {
        DestroyRollJoint(wagon)
        return
    }

    ground_up: b3.Vec3 = b3.Vec3_zero
    for &wheel in wagon.wheels {
        if wheel.grounded {
            ground_up += wheel.contactNormal
        }
    }

    // A wagon lying on its side has no wheel on the ground, so it rights toward world up
    if b3.LengthSquared(ground_up) == 0.0 {
        ground_up = -(b3.World_GetGravity(wagon.worldId))
    }

    forward: b3.Vec3 = b3.RotateVector(transform.q, b3.Vec3_axisX)
    length, up := b3.GetLengthAndNormalize((ground_up - (b3.Dot(ground_up, forward)) * forward))
    if length < 0.1 {
        // Pointing straight up or down a cliff, roll is undefined
        up = wagon.rollUp
    }

    max_torque: f32 = tuning.maxRollTorque * wagon.weight * wagon.halfTrack

    if b3.Joint_IsValid(wagon.rollJointId) == false {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = transform.p
        body_def.name = "wagon roll anchor"
        wagon.rollAnchorId = b3.CreateBody(wagon.worldId, body_def)

        // The joint holds frame A's z axis on frame B's, so frame B turns z onto the chassis up axis
        def: b3.ParallelJointDef = b3.DefaultParallelJointDef()
        def.base.bodyIdA = wagon.rollAnchorId
        def.base.bodyIdB = wagon.chassisId
        def.base.localFrameA.q = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, up)
        def.base.localFrameB.p = b3.Body_GetMassData(wagon.chassisId).center
        def.base.localFrameB.q = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -0.5 * b3.PI)
        def.hertz = tuning.rollHertz
        def.dampingRatio = tuning.rollDampingRatio
        def.maxTorque = max_torque
        wagon.rollJointId = b3.CreateParallelJoint(wagon.worldId, def)
        wagon.rollUp = up
        return
    }

    if wagon.tuningChanged {
        b3.ParallelJoint_SetSpringHertz(wagon.rollJointId, tuning.rollHertz)
        b3.ParallelJoint_SetSpringDampingRatio(wagon.rollJointId, tuning.rollDampingRatio)
        b3.ParallelJoint_SetMaxTorque(wagon.rollJointId, max_torque)
    }

    // Skip tiny changes so a wagon on flat ground records nothing
    if b3.Dot(up, wagon.rollUp) < 0.99999 {
        frame_a: b3.Transform = {b3.Vec3_zero, b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, up)}
        b3.Joint_SetLocalFrameA(wagon.rollJointId, frame_a)
        wagon.rollUp = up
    }
}

// Small enough to keep the horse on its pose, large enough that a wagon settling on flat ground
// records nothing and can sleep
@(private = "file")
FrameChanged :: proc(a, b: b3.Transform) -> bool {
    return b3.Length(a.p - b.p) > 1.0e-3 || abs(b3.DotQuat(a.q, b.q)) < 1.0 - 1.0e-6
}

@(private = "file")
UpdateHorseJoints :: proc(wagon: ^Wagon) {
    if wagon.tuningChanged {
        friction: f32 = wagon.tuning.bumperFriction
        b3.Shape_SetFriction(wagon.horseShapeId, friction)
        b3.Shape_SetFriction(wagon.chassisShapeId, friction)
    }

    // The leg frame on the anchor is a float offset to the horse, so it loses precision as the wagon
    // travels. Bring the anchor along. The joint holds the same world frame, so the horse never feels it.
    anchor: b3.Pos = b3.Body_GetPosition(wagon.horseAnchorId)
    if b3.Length(b3.SubPos(wagon.horseTransform.p, anchor)) > 10.0 {
        b3.Body_SetTransform(wagon.horseAnchorId, wagon.horseTransform.p, b3.Quat_identity)
    }

    frames: HorseFrames = ComputeHorseFrames(wagon)
    if FrameChanged(frames.legA, wagon.legFrameA) {
        b3.Joint_SetLocalFrameA(wagon.legJointId, frames.legA)
        wagon.legFrameA = frames.legA
    }

    if FrameChanged(frames.legB, wagon.legFrameB) {
        b3.Joint_SetLocalFrameB(wagon.legJointId, frames.legB)
        wagon.legFrameB = frames.legB
    }

    if FrameChanged(frames.shaftB, wagon.shaftFrameB) && b3.IS_NON_NULL(wagon.shaftJointId) {
        b3.Joint_SetLocalFrameB(wagon.shaftJointId, frames.shaftB)
        wagon.shaftFrameB = frames.shaftB
    }

    if FrameChanged(frames.tugA, wagon.tugFrameA) && b3.IS_NON_NULL(wagon.tugJointId) {
        b3.Joint_SetLocalFrameA(wagon.tugJointId, frames.tugA)
        wagon.tugFrameA = frames.tugA
    }

    if FrameChanged(frames.tugB, wagon.tugFrameB) && b3.IS_NON_NULL(wagon.tugJointId) {
        b3.Joint_SetLocalFrameB(wagon.tugJointId, frames.tugB)
        wagon.tugFrameB = frames.tugB
    }
}

// Call before stepping the world. Casts the wheels, keeps the tire joints in step with the ground and
// applies the draft. A sleeping wagon is skipped unless the input asks it to move.
UpdateWagon :: proc(wagon: ^Wagon, input: WagonInput, time_step: f32) {
    tuning: ^WagonTuning = &wagon.tuning

    // Turn radius is about wheelbase over tan(steer), so v^2 tan(steer) / wheelbase is the lateral
    // acceleration the steer asks for
    forward: b3.Vec3 = b3.RotateVector(b3.Body_GetRotation(wagon.chassisId), b3.Vec3_axisX)
    forward_speed: f32 = b3.Dot(b3.Body_GetLinearVelocity(wagon.chassisId), forward)
    lateral_limit: f32 = tuning.maxLateralAcceleration * b3.Length(b3.World_GetGravity(wagon.worldId))
    max_steer: f32 = tuning.maxSteer
    speed_squared: f32 = forward_speed * forward_speed
    if speed_squared * math.tan(max_steer) > wagon.wheelbase * lateral_limit {
        max_steer = math.atan(wagon.wheelbase * lateral_limit / speed_squared)
    }
    wagon.steerLimit = max_steer

    target_steer: f32 = clamp(input.steer, -max_steer, max_steer)
    max_turn: f32 = tuning.steerRate * time_step
    steer: f32 = wagon.steer + clamp(target_steer - wagon.steer, -max_turn, max_turn)

    moving: bool = input.gait != .Halt
    steering: bool = steer != wagon.steer
    braking: bool = input.brake

    if b3.Body_IsAwake(wagon.chassisId) == false {
        // A parked wagon costs nothing. Only driver input wakes it.
        if moving == false && steering == false && braking == wagon.brake && wagon.tuningChanged == false {
            wagon.gait = input.gait
            return
        }

        b3.Body_SetAwake(wagon.chassisId, true)
    }

    wagon.gait = input.gait
    wagon.brake = braking
    wagon.steer = steer

    transform: b3.WorldTransform = b3.Body_GetTransform(wagon.chassisId)

    for index in WagonWheelIndex {
        wheel: ^WagonWheel = &wagon.wheels[index]
        wheel_steer: f32 = steer if wheel.steered else 0.0
        brake_force: f32 = tuning.brakeForce * wagon.weight if braking && wheel.braked else 0.0

        contact: WheelContact = CastWheel(wagon, wheel, transform, wheel_steer)
        wheel.grounded = contact.hit
        wagon.overlapCastCount += 1 if contact.overlapped else 0

        if contact.hit == false {
            DestroyWheelJoint(wheel)
            continue
        }

        wheel.contactPoint = contact.point
        wheel.contactNormal = contact.normal
        UpdateWheelJoint(wagon, wheel, contact, wheel_steer, brake_force)
    }

    UpdateRollJoint(wagon, transform)
    UpdateHorse(wagon, time_step)
    UpdateHorseJoints(wagon)

    wagon.tuningChanged = false

    // The horse pulls along the shafts, so it lifts the front gear up a rise and presses it down a dip
    heading: b3.Vec3 = wagon.shaftDirection
    kingbolt: b3.Pos = GetKingbolt(wagon)
    wagon.speed = b3.Dot(b3.Body_GetWorldPointVelocity(wagon.chassisId, kingbolt), heading)
    wagon.draftForce = 0.0

    target: f32 = tuning.gaitSpeed[input.gait]
    stalled: bool = moving && target > 0.0 && wagon.speed < tuning.strainSpeed
    straining: bool = stalled && wagon.strainSpent == false && tuning.strainDuration > 0.0
    if straining {
        wagon.strainTime += time_step
        wagon.strainSpent = wagon.strainTime >= tuning.strainDuration
    } else {
        recovery_rate: f32 = tuning.strainDuration / tuning.strainRecovery if tuning.strainRecovery > 0.0 else math.F32_MAX
        wagon.strainTime = max(wagon.strainTime - recovery_rate * time_step, 0.0)
        wagon.strainSpent = wagon.strainSpent && wagon.strainTime > 0.0
    }

    // The horse takes half a second to dig in or ease off, so the pull does not step
    strain_rate: f32 = 2.0 * time_step
    strain_target: f32 = 1.0 if straining else 0.0
    wagon.strain += clamp(strain_target - wagon.strain, -strain_rate, strain_rate)

    if moving {
        draft: f32 = tuning.draft[input.gait]
        draft += wagon.strain * max(tuning.strainDraft - draft, 0.0)
        force: f32 = wagon.mass * tuning.draftGain * (target - wagon.speed)
        force = clamp(force, -tuning.holdback * wagon.weight, draft * wagon.weight)
        wagon.draftForce = force
        b3.Body_ApplyForce(wagon.chassisId, (force * heading), kingbolt, true)
    }
}

// Call after stepping the world. Reads the joint forces and advances the wheel spin.
UpdateWagonResults :: proc(wagon: ^Wagon, time_step: f32) {
    awake: bool = b3.Body_IsAwake(wagon.chassisId)
    transform: b3.WorldTransform = b3.Body_GetTransform(wagon.chassisId)

    wagon.rollTorque = 0.0
    if b3.Joint_IsValid(wagon.rollJointId) {
        wagon.rollTorque = b3.Length(b3.Joint_GetConstraintTorque(wagon.rollJointId))
    }

    {
        // How far the shafts give, at the kingbolt across the ground plane and in heading against the
        // front gear
        horse: b3.WorldTransform = b3.Body_GetTransform(wagon.horseId)
        up: b3.Vec3 = b3.RotateVector(transform.q, b3.Vec3_axisY)
        stray: b3.Vec3 = b3.SubPos(b3.TransformWorldPoint(horse, wagon.shaftFrameB.p), GetKingbolt(wagon))
        wagon.horseOffset = b3.Length((stray - (b3.Dot(stray, up)) * up))
        forward: b3.Vec3 = b3.RotateVector(horse.q, b3.Vec3_axisX)
        forward.y = 0
        cosine: f32 = b3.Dot(b3.Normalize(forward), GetHeading(wagon))
        wagon.horseOffsetAngle = math.acos(clamp(cosine, -1.0, 1.0))

        contacts: [8]b3.ContactData
        wagon.horseContactCount = int(b3.Body_GetContactData(wagon.horseId, &contacts[0], 8))
    }

    for &wheel in wagon.wheels {
        if b3.Joint_IsValid(wheel.jointId) == false {
            wheel.jointId = b3.nullJointId
            wheel.groundId = b3.nullBodyId
            wheel.grounded = false
            wheel.normalForce = 0.0
            wheel.lateralForce = 0.0
            wheel.rollingForce = 0.0
            wheel.saturated = false
            wheel.suspensionLength = wagon.tuning.suspensionTravel
            wheel.spinAngle = b3.UnwindAngle(wheel.spinAngle + wheel.spinSpeed * time_step)
            continue
        }

        length: f32 = b3.TireJoint_GetSuspensionLength(wheel.jointId)
        wheel.suspensionLength = clamp(length, 0.0, wagon.tuning.suspensionTravel)
        wheel.normalForce = b3.TireJoint_GetNormalForce(wheel.jointId)
        wheel.lateralForce = b3.TireJoint_GetLateralForce(wheel.jointId)
        wheel.rollingForce = b3.TireJoint_GetRollingForce(wheel.jointId)
        wheel.saturated = b3.TireJoint_IsSaturated(wheel.jointId)

        if awake == false {
            wheel.spinSpeed = 0.0
            continue
        }

        // The wheel turns at the ground speed under its hub. A locked wheel slides instead.
        steer: f32 = wagon.steer if wheel.steered else 0.0
        mount: b3.Vec3 = GetWheelMount(wagon, &wheel, steer)
        hub: b3.Pos = b3.TransformWorldPoint(transform, (mount - wheel.suspensionLength * b3.Vec3_axisY))
        wheel_rotation: b3.Quat = b3.MulQuat(transform.q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, steer))
        forward: b3.Vec3 = b3.RotateVector(wheel_rotation, b3.Vec3_axisX)
        ground_speed: f32 = b3.Dot(b3.Body_GetWorldPointVelocity(wagon.chassisId, hub), forward)

        locked: bool = wheel.saturated && wagon.brake && wheel.braked
        wheel.spinSpeed = 0.0 if locked else -ground_speed / wheel.radius
        wheel.spinAngle = b3.UnwindAngle(wheel.spinAngle + wheel.spinSpeed * time_step)
    }
}

// Hub transform for drawing. The rotation carries steering and spin, its y axis along the axle.
GetWagonWheelTransform :: proc(wagon: ^Wagon, wheel_index: WagonWheelIndex) -> b3.WorldTransform {
    wheel: ^WagonWheel = &wagon.wheels[wheel_index]
    transform: b3.WorldTransform = b3.Body_GetTransform(wagon.chassisId)
    steer: f32 = wagon.steer if wheel.steered else 0.0
    mount: b3.Vec3 = GetWheelMount(wagon, wheel, steer)
    hub: b3.Vec3 = (mount - wheel.suspensionLength * b3.Vec3_axisY)

    q: b3.Quat = b3.MulQuat(transform.q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, steer))
    q = b3.MulQuat(q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, wheel.spinAngle))
    q = b3.MulQuat(q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.5 * b3.PI))

    return {b3.TransformWorldPoint(transform, hub), q}
}

// ------------------------------------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------------------------------------

// The wagon settles on flat ground with its wheels on it, then the horse pulls it forward
@(test)
WagonDriveTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(world_def)
    defer b3.DestroyWorld(world)

    ground_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_def.position = {0, -1, 0}
    ground: b3.BodyId = b3.CreateBody(world, ground_def)
    ground_box: b3.BoxHull = b3.MakeBoxHull(100, 1, 100)
    _ = b3.CreateHullShape(ground, b3.DefaultShapeDef(), &ground_box.base)

    def: WagonDef = GetDefaultWagonDef()
    def.position = {0, 0.1, 0}
    wagon: Wagon = CreateWagon(world, &def)
    defer DestroyWagon(&wagon)

    time_step: f32 = 1.0 / 60.0
    halt: WagonInput = {gait = .Halt, brake = true}
    for _ in 0 ..< 120 {
        UpdateWagon(&wagon, halt, time_step)
        b3.World_Step(world, time_step, 4)
        UpdateWagonResults(&wagon, time_step)
    }

    for wheel in wagon.wheels {
        testing.expect(t, wheel.grounded, "every wheel finds the ground")
    }
    start: b3.Vec3 = b3.Body_GetPosition(wagon.chassisId)
    testing.expectf(t, start.y > -0.2 && start.y < 0.3, "the chassis origin rides near the ground: %v", start)

    walk: WagonInput = {gait = .Walk, brake = false}
    for _ in 0 ..< 240 {
        UpdateWagon(&wagon, walk, time_step)
        b3.World_Step(world, time_step, 4)
        UpdateWagonResults(&wagon, time_step)
    }

    end: b3.Vec3 = b3.Body_GetPosition(wagon.chassisId)
    testing.expectf(t, end.x - start.x > 2.0, "the wagon is pulled forward: %v to %v", start, end)
    testing.expectf(t, wagon.speed > 0.5, "the wagon moves at a walk: %v", wagon.speed)
}
