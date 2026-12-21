// Port of the RaycastVehicle and StaticLoad samples of box3d/samples/sample_issues.cpp
package box3d_sample_issues

import "core:math"
import b3 "../../box3d"
import b3o "../.."

// ------------------------------------------------------------------------------------------------
// Raycast Vehicle
// ------------------------------------------------------------------------------------------------
// A car made of one dynamic box (the chassis) and four ray cast 'wheels'. There are no wheel bodies and no joints.
// W/S to drive, A/D to steer and Space to brake. T toggles a camera that follows the car.
//
// Each step every wheel casts a ray down the chassis' own down axis. Where a ray hits the ground the wheel applies two forces to the
// chassis at the contact point: a spring and damper force along the contact normal, which holds the chassis up, and a tyre force in the
// contact plane, which drives, brakes and stops the wheel sliding sideways. The tyre force is limited by friction times the spring force.

VEHICLE_WHEEL_COUNT :: 4
VEHICLE_BIT :: u64(0x2)

@(private = "file")
Wheel :: struct {
    local_mount: b3.Vec3,
    steered: bool,

    // Distance from the mount down to the wheel's center
    suspension_length: f32,
    grounded: bool,

    // Rotation about the axle, for drawing only
    spin_angle: f32,
    spin_speed: f32,
}

@(private = "file") vehicle_chassis: b3.BodyId
@(private = "file") vehicle_wheels: [VEHICLE_WHEEL_COUNT]Wheel
@(private = "file") vehicle_wheel_hull: ^b3.HullData
@(private = "file") vehicle_suspension_hertz: f32
@(private = "file") vehicle_suspension_damping_ratio: f32
@(private = "file") vehicle_friction: f32
@(private = "file") vehicle_wheel_radius: f32
@(private = "file") vehicle_suspension_travel: f32
@(private = "file") vehicle_engine_acceleration: f32
@(private = "file") vehicle_brake_deceleration: f32
@(private = "file") vehicle_max_steering_angle: f32
@(private = "file") vehicle_steering_angle: f32

raycast_vehicle_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 25, 20, 12, {0, 1, 0})
    }

    vehicle_suspension_hertz = 1.5
    vehicle_suspension_damping_ratio = 0.45
    vehicle_friction = 1
    vehicle_wheel_radius = 0.35
    vehicle_suspension_travel = 0.3
    vehicle_engine_acceleration = 5
    vehicle_brake_deceleration = 8
    vehicle_max_steering_angle = 0.15 * b3.PI
    vehicle_steering_angle = 0

    b3o.AddGroundBox(ctx, 100)

    // A ramp to show the suspension working
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {15, -0.5, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.1)
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        box: b3.BoxHull = b3.MakeBoxHull(6, 0.5, 4)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }

    // The chassis is the only body. Its shape has its own category so the wheel rays can skip it.
    half_length: f32 = 2.2
    half_height: f32 = 0.7
    half_width: f32 = 0.9
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, 1.2, 0}
        vehicle_chassis = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = 130
        shape_def.filter.categoryBits = VEHICLE_BIT
        box: b3.BoxHull = b3.MakeBoxHull(half_length, half_height, half_width)
        _ = b3.CreateHullShape(vehicle_chassis, shape_def, &box.base)

        // A car tips over when its lateral acceleration exceeds half the track width divided by the height of its center of mass. At
        // the middle of this box the center of mass would be about as high as the half track, and the car would roll before its tyres
        // slide. Lower it to near the floor, where the heavy parts of a car are.
        mass_data: b3.MassData = b3.Body_GetMassData(vehicle_chassis)
        mass_data.center = {0, -0.45, 0}
        b3.Body_SetMassData(vehicle_chassis, mass_data)
    }

    // The mounts are the top of each wheel's travel, inside the chassis at the sides. +x is forward.
    axle: f32 = 0.75 * half_length
    mount_height: f32 = -0.3
    vehicle_wheels[0] = {local_mount = {axle, mount_height, half_width}, steered = true, suspension_length = vehicle_suspension_travel}
    vehicle_wheels[1] = {local_mount = {axle, mount_height, -half_width}, steered = true, suspension_length = vehicle_suspension_travel}
    vehicle_wheels[2] = {local_mount = {-axle, mount_height, half_width}, steered = false, suspension_length = vehicle_suspension_travel}
    vehicle_wheels[3] = {local_mount = {-axle, mount_height, -half_width}, steered = false, suspension_length = vehicle_suspension_travel}

    // A cylinder along its y axis, centered, for drawing the wheels
    wheel_width: f32 = 0.25
    vehicle_wheel_hull = b3.CreateCylinder(wheel_width, vehicle_wheel_radius, -0.5 * wheel_width, 12)
}

raycast_vehicle_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(vehicle_wheel_hull)
    vehicle_wheel_hull = nil

    // the third person camera is the host's: only the flag is ours
    ctx.third_person = false
}

raycast_vehicle_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .T {
        b3o.ToggleThirdPerson(ctx)
    }
}

raycast_vehicle_controls :: proc(ctx: ^b3o.SampleContext) {
    _ = b3o.UiSlider(ctx.ui, "Suspension Hertz", &vehicle_suspension_hertz, 0.5, 5)
    _ = b3o.UiSlider(ctx.ui, "Suspension Damping", &vehicle_suspension_damping_ratio, 0, 2)
    _ = b3o.UiSlider(ctx.ui, "Tyre Friction", &vehicle_friction, 0, 2)

    third_person: bool = ctx.third_person
    if b3o.UiCheckbox(ctx.ui, "Third Person (T)", &third_person) {
        b3o.ToggleThirdPerson(ctx)
    }
}

// Apply the forces of every wheel to the chassis for the coming step
@(private = "file")
vehicle_update_wheels :: proc(ctx: ^b3o.SampleContext, time_step, throttle, brake, steer: f32) {
    transform: b3.WorldTransform = b3.Body_GetTransform(vehicle_chassis)
    forward: b3.Vec3 = b3.RotateVector(transform.q, b3.Vec3_axisX)

    // The acceleration the driver asks for along the chassis' nose. The brake opposes the chassis' motion and is capped at what stops
    // it this step, so it never drives it backwards.
    speed: f32 = b3.Dot(b3.Body_GetLinearVelocity(vehicle_chassis), forward)
    acceleration: f32 = vehicle_engine_acceleration * throttle
    stopping: f32 = min(vehicle_brake_deceleration * brake, abs(speed) / time_step)
    acceleration -= stopping if speed > 0 else -stopping

    for i in 0 ..< VEHICLE_WHEEL_COUNT {
        vehicle_update_wheel(ctx, &vehicle_wheels[i], transform, time_step, acceleration, steer)
    }
}

// Cast one wheel's ray and apply its suspension and tyre forces to the chassis
@(private = "file")
vehicle_update_wheel :: proc(ctx: ^b3o.SampleContext, wheel: ^Wheel, transform: b3.WorldTransform, time_step, acceleration, steer: f32) {
    up: b3.Vec3 = b3.RotateVector(transform.q, b3.Vec3_axisY)
    forward: b3.Vec3 = b3.RotateVector(transform.q, b3.Vec3_axisX)

    // The ray reaches from the mount down through the spring's travel and the wheel's radius
    reach: f32 = vehicle_suspension_travel + vehicle_wheel_radius
    translation: b3.Vec3 = -reach * up

    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    filter.categoryBits = VEHICLE_BIT
    filter.maskBits = ~VEHICLE_BIT

    mount: b3.Pos = b3.TransformWorldPoint(transform, wheel.local_mount)
    hit: b3.RayResult = b3.World_CastRayClosest(ctx.world, mount, translation, filter)
    wheel.grounded = hit.hit
    fraction: f32 = hit.fraction if hit.hit else 1
    wheel.suspension_length = fraction * reach - vehicle_wheel_radius

    // A wheel turns at the speed of the ground under it, and keeps that speed in the air
    wheel.spin_angle = b3.UnwindAngle(wheel.spin_angle + wheel.spin_speed * time_step)

    if !hit.hit {
        return
    }

    // Each wheel carries an equal share of the mass. The spring rate gives that share the requested natural frequency.
    share: f32 = b3.Body_GetMass(vehicle_chassis) / VEHICLE_WHEEL_COUNT
    omega: f32 = 2 * b3.PI * vehicle_suspension_hertz
    stiffness: f32 = share * omega * omega
    damping: f32 = 2 * vehicle_suspension_damping_ratio * share * omega

    // Suspension. A spring only pushes: a negative load would pull the chassis onto the ground and hold it there through a jump.
    compression: f32 = (1 - hit.fraction) * reach
    compression_speed: f32 = -b3.Dot(b3.Body_GetWorldPointVelocity(vehicle_chassis, mount), up)
    load: f32 = max(stiffness * compression + damping * compression_speed, 0)
    b3.Body_ApplyForce(vehicle_chassis, load * hit.normal, hit.point, true)

    // The wheel's rolling direction in the contact plane, and the direction across it
    heading: b3.Vec3 = forward
    if wheel.steered {
        heading = b3.RotateVector(b3.MakeQuatFromAxisAngle(up, steer), forward)
    }
    rolling: b3.Vec3 = b3.Normalize(heading - b3.Dot(heading, hit.normal) * hit.normal)
    lateral: b3.Vec3 = b3.Cross(hit.normal, rolling)

    // The lateral force cancels the contact point's sideways sliding in one step. The rolling force gives this wheel's share of the
    // mass the requested acceleration, resolved onto the wheel, so a steered wheel puts less of it into the nose direction.
    contact_velocity: b3.Vec3 = b3.Body_GetWorldPointVelocity(vehicle_chassis, hit.point)
    lateral_force: f32 = -share * b3.Dot(contact_velocity, lateral) / time_step
    rolling_force: f32 = share * acceleration * b3.Dot(forward, rolling)

    // Rolling forward along +x turns the wheel backwards about its axle, the chassis' +z
    wheel.spin_speed = -b3.Dot(contact_velocity, rolling) / vehicle_wheel_radius

    // Friction circle: the tyre cannot give more than friction times the load on it
    max_force: f32 = vehicle_friction * load
    magnitude: f32 = math.sqrt(lateral_force * lateral_force + rolling_force * rolling_force)
    if magnitude > max_force {
        lateral_force *= max_force / magnitude
        rolling_force *= max_force / magnitude
    }

    tyre_force: b3.Vec3 = rolling_force * rolling + lateral_force * lateral
    b3.Body_ApplyForce(vehicle_chassis, tyre_force, hit.point, true)
}

raycast_vehicle_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    input: ^b3o.Input = ctx.input
    throttle: f32 = 0
    throttle += 1 if input.key_down[.W] else 0
    throttle -= 1 if input.key_down[.S] else 0
    brake: f32 = 1 if input.key_down[.SPACE] else 0

    vehicle_steering_angle = 0
    vehicle_steering_angle += vehicle_max_steering_angle if input.key_down[.A] else 0
    vehicle_steering_angle -= vehicle_max_steering_angle if input.key_down[.D] else 0

    // Forces accumulate until the world steps, so apply them only on a step that runs
    stepping: bool = !ctx.pause || ctx.single_step > 0
    if stepping && ctx.hertz > 0 {
        vehicle_update_wheels(ctx, 1 / ctx.hertz, throttle, brake, vehicle_steering_angle)
    }

    if ctx.third_person {
        ctx.camera.pivot = b3.Body_GetPosition(vehicle_chassis)
        b3o.CameraUpdate(&ctx.camera)
    }
}

raycast_vehicle_render :: proc(ctx: ^b3o.SampleContext) {
    transform: b3.WorldTransform = b3.Body_GetTransform(vehicle_chassis)
    down: b3.Vec3 = b3.RotateVector(transform.q, -b3.Vec3_axisY)

    // The wheel cylinder is along y. This turns it onto the axle, the chassis' z.
    cylinder_to_axle: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.5 * b3.PI)

    for i in 0 ..< VEHICLE_WHEEL_COUNT {
        wheel: Wheel = vehicle_wheels[i]
        mount: b3.Pos = b3.TransformWorldPoint(transform, wheel.local_mount)
        center: b3.Pos = b3.OffsetPos(mount, wheel.suspension_length * down)

        steer: f32 = vehicle_steering_angle if wheel.steered else 0
        q: b3.Quat = b3.MulQuat(transform.q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, steer))
        q = b3.MulQuat(q, b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, wheel.spin_angle))
        q = b3.MulQuat(q, cylinder_to_axle)

        color: b3.HexColor = .Green if wheel.grounded else .Red
        b3o.DrawLine(mount, center, b3o.MakeColor(color))
        b3o.DrawHull({center, q}, vehicle_wheel_hull, b3o.MakeColor(.Gray))
    }

    forward: b3.Vec3 = b3.RotateVector(b3.Body_GetRotation(vehicle_chassis), b3.Vec3_axisX)
    speed: f32 = b3.Dot(b3.Body_GetLinearVelocity(vehicle_chassis), forward)
    b3o.DrawTextLine(ctx, "speed = %.1f m/s", speed)
}

// ------------------------------------------------------------------------------------------------
// Static Load
// ------------------------------------------------------------------------------------------------
// A user wants the load on a static body C when a box A lands on it, sometimes through a thin sleeping plate B. Hit events report approach
// speed, and a resting plate has none against C, so C gets no hit event when B is in the middle. Summing the contact impulses on C each
// step gives the load either way.

LOAD_BOX_HALF :: 1.0
LOAD_TABLE_TOP :: 3.0
LOAD_DROP_X :: 1.5
LOAD_SETTLE_STEPS :: 10
LOAD_HISTORY_CAPACITY :: 240
LOAD_MAX_HITS :: 12
// The C++ file grows a vector to the contact capacity of the shape; the load of the table has a handful of contacts
LOAD_CONTACT_BUFFER :: 64

@(private = "file")
HitRecord :: struct {
    event: b3.ContactHitEvent,
    impulse: f32,
    step: int,
}

@(private = "file") load_contact_data: [LOAD_CONTACT_BUFFER]b3.ContactData

@(private = "file") load_body_a: b3.BodyId
@(private = "file") load_body_b: b3.BodyId
@(private = "file") load_body_c: b3.BodyId
@(private = "file") load_shape_a: b3.ShapeId
@(private = "file") load_shape_b: b3.ShapeId
@(private = "file") load_shape_c: b3.ShapeId

@(private = "file") load_hits: [LOAD_MAX_HITS]HitRecord
@(private = "file") load_history_c: [LOAD_HISTORY_CAPACITY]f32
@(private = "file") load_history_ab: [LOAD_HISTORY_CAPACITY]f32

@(private = "file") load_drop_height: f32
@(private = "file") load_plate_half_height: f32
@(private = "file") load_density_a: f32
@(private = "file") load_density_b: f32
@(private = "file") load_mass_a: f32
@(private = "file") load_mass_b: f32
@(private = "file") load_resting_weight: f32
@(private = "file") load_impact_speed: f32
@(private = "file") load_excess_impulse: f32
@(private = "file") load_step_impulse_c: f32
@(private = "file") load_step_impulse_ab: f32
@(private = "file") load_step_impulse_ac: f32
@(private = "file") load_step_impulse_bc: f32
@(private = "file") load_peak_force_c: f32
@(private = "file") load_peak_force_ab: f32
@(private = "file") load_peak_force_ac: f32
@(private = "file") load_peak_force_bc: f32

@(private = "file") load_reset_step: int
@(private = "file") load_last_step: int
@(private = "file") load_impact_step: int
@(private = "file") load_peak_step: int
@(private = "file") load_hit_count_c: int
@(private = "file") load_hit_count_b: int
@(private = "file") load_hit_count: int
@(private = "file") load_history_count: int
@(private = "file") load_history_index: int

@(private = "file") load_include_b: bool
@(private = "file") load_sleep_b: bool
@(private = "file") load_pause_on_impact: bool
@(private = "file") load_dropped: bool

@(private = "file") load_velocity_a: b3.Vec3

static_load_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 15, 22, {0, 5, 0})
    }

    // the member initializers of the C++ class
    load_body_a = {}
    load_body_b = {}
    load_body_c = {}
    load_shape_a = {}
    load_shape_b = {}
    load_shape_c = {}
    load_hits = {}
    load_history_c = {}
    load_history_ab = {}
    load_drop_height = 3
    load_plate_half_height = 0.15
    load_density_a = 1000
    load_density_b = 1000
    load_mass_a = 0
    load_mass_b = 0
    load_resting_weight = 0
    load_impact_speed = 0
    load_excess_impulse = 0
    load_step_impulse_c = 0
    load_step_impulse_ab = 0
    load_step_impulse_ac = 0
    load_step_impulse_bc = 0
    load_peak_force_c = 0
    load_peak_force_ab = 0
    load_peak_force_ac = 0
    load_peak_force_bc = 0
    load_reset_step = 0
    load_last_step = 0
    load_impact_step = -1
    load_peak_step = -1
    load_hit_count_c = 0
    load_hit_count_b = 0
    load_hit_count = 0
    load_history_count = 0
    load_history_index = 0
    load_include_b = true
    load_sleep_b = true
    load_pause_on_impact = false
    load_dropped = false
    load_velocity_a = {}

    // The weld to the wall lives in game code, so Box3D only sees two static bodies
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "wall"
        body_def.position = {-4.25, 4, 0}
        wall_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(0.25, 4, 3)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(wall_id, shape_def, &box.base)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "C"
        body_def.position = {0, LOAD_TABLE_TOP - 1, 0}
        load_body_c = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(4, 1, 2)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.enableHitEvents = true
        load_shape_c = b3.CreateHullShape(load_body_c, shape_def, &box.base)
    }

    static_load_reset(ctx)
}

@(private = "file")
static_load_reset :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(load_body_a) {
        b3.DestroyBody(load_body_a)
    }

    if b3.IS_NON_NULL(load_body_b) {
        b3.DestroyBody(load_body_b)
    }

    load_body_a = b3.nullBodyId
    load_body_b = b3.nullBodyId
    load_shape_a = b3.nullShapeId
    load_shape_b = b3.nullShapeId

    load_reset_step = ctx.step_count
    load_last_step = ctx.step_count
    load_dropped = false
    load_mass_a = 0
    load_mass_b = 0
    load_impact_step = -1
    load_impact_speed = 0
    load_excess_impulse = 0
    load_step_impulse_c = 0
    load_step_impulse_ab = 0
    load_step_impulse_ac = 0
    load_step_impulse_bc = 0
    load_peak_force_c = 0
    load_peak_force_ab = 0
    load_peak_force_ac = 0
    load_peak_force_bc = 0
    load_peak_step = -1
    load_hit_count_c = 0
    load_hit_count_b = 0
    load_hit_count = 0
    load_history_count = 0
    load_history_index = 0

    if load_include_b {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.name = "B"
        body_def.position = {LOAD_DROP_X, LOAD_TABLE_TOP + load_plate_half_height, 0}
        load_body_b = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(1.5, load_plate_half_height, 1)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.density = load_density_b
        shape_def.enableHitEvents = true
        load_shape_b = b3.CreateHullShape(load_body_b, shape_def, &box.base)
    } else {
        static_load_drop_a(ctx)
    }
}

// B rests on C long enough to build its contact, then sleeps the way a settled game object would
@(private = "file")
static_load_drop_a :: proc(ctx: ^b3o.SampleContext) {
    base_y: f32 = LOAD_TABLE_TOP
    if load_include_b {
        if load_sleep_b {
            b3.Body_SetAwake(load_body_b, false)
        }

        base_y += 2 * load_plate_half_height
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.name = "A"
    body_def.position = {LOAD_DROP_X, base_y + load_drop_height + LOAD_BOX_HALF, 0}
    load_body_a = b3.CreateBody(ctx.world, body_def)

    box: b3.BoxHull = b3.MakeBoxHull(LOAD_BOX_HALF, LOAD_BOX_HALF, LOAD_BOX_HALF)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = load_density_a
    shape_def.enableHitEvents = true
    load_shape_a = b3.CreateHullShape(load_body_a, shape_def, &box.base)

    load_mass_a = b3.Body_GetMass(load_body_a)
    load_mass_b = b3.Body_GetMass(load_body_b) if load_include_b else 0
    load_dropped = true
}

@(private = "file")
static_load_label :: proc(shape_id: b3.ShapeId) -> string {
    if b3.ID_EQUALS(shape_id, load_shape_a) {
        return "A"
    }

    if b3.ID_EQUALS(shape_id, load_shape_b) {
        return "B"
    }

    if b3.ID_EQUALS(shape_id, load_shape_c) {
        return "C"
    }

    return "?"
}

// Total normal impulse a contact applied over the step, sub-steps and restitution included. A speculative point that never pushed
// contributes zero.
@(private = "file")
static_load_contact_impulse :: proc(data: b3.ContactData) -> f32 {
    impulse: f32 = 0
    for i in 0 ..< int(data.manifoldCount) {
        manifold: ^b3.Manifold = &data.manifolds[i]
        for j in 0 ..< int(manifold.pointCount) {
            impulse += manifold.points[j].totalNormalImpulse
        }
    }

    return impulse
}

// Sum the impulse on a shape from every touching contact, or only the one against a given shape
@(private = "file")
static_load_shape_impulse :: proc(ctx: ^b3o.SampleContext, shape_id: b3.ShapeId, other_id: b3.ShapeId, draw_arrows: bool) -> f32 {
    if b3.IS_NULL(shape_id) {
        return 0
    }

    capacity: i32 = min(b3.Shape_GetContactCapacity(shape_id), LOAD_CONTACT_BUFFER)
    count: i32 = b3.Shape_GetContactData(shape_id, raw_data(load_contact_data[:]), capacity)

    hertz: f32 = ctx.hertz
    arrow_scale: f32 = 1 / load_resting_weight if load_resting_weight > 0 else 0

    impulse: f32 = 0
    for i in 0 ..< int(count) {
        data: b3.ContactData = load_contact_data[i]
        is_shape_a: bool = b3.ID_EQUALS(data.shapeIdA, shape_id)
        other: b3.ShapeId = data.shapeIdB if is_shape_a else data.shapeIdA
        if b3.IS_NON_NULL(other_id) && !b3.ID_EQUALS(other, other_id) {
            continue
        }

        impulse += static_load_contact_impulse(data)

        if !draw_arrows {
            continue
        }

        // The normal points from shape A to shape B, so it pushes on B and pulls on A
        center: b3.Pos = b3.Body_GetWorldCenter(b3.Shape_GetBody(data.shapeIdA))
        for j in 0 ..< int(data.manifoldCount) {
            manifold: ^b3.Manifold = &data.manifolds[j]
            direction: b3.Vec3 = -manifold.normal if is_shape_a else manifold.normal
            for k in 0 ..< int(manifold.pointCount) {
                mp: ^b3.ManifoldPoint = &manifold.points[k]
                if mp.totalNormalImpulse <= 0 {
                    continue
                }

                // One meter per resting weight, clamped so an impact spike stays on screen
                length: f32 = min(mp.totalNormalImpulse * hertz * arrow_scale, 4)
                p: b3.Pos = b3.OffsetPos(center, mp.anchorA)
                b3o.DrawArrow(b3.OffsetPos(p, -length * direction), p, b3o.MakeColor(.Red))
            }
        }
    }

    return impulse
}

static_load_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    load_velocity_a = b3.Body_GetLinearVelocity(load_body_a) if b3.IS_NON_NULL(load_body_a) else b3.Vec3_zero
}

static_load_render :: proc(ctx: ^b3o.SampleContext) {
    gravity: f32 = -b3.World_GetGravity(ctx.world).y
    load_resting_weight = (load_mass_a + load_mass_b) * gravity

    // A thin B leaves A within speculative reach of C, so part of the load can skip B entirely
    load_step_impulse_c = static_load_shape_impulse(ctx, load_shape_c, b3.nullShapeId, true)
    load_step_impulse_ac = static_load_shape_impulse(ctx, load_shape_c, load_shape_a, false)
    load_step_impulse_bc = static_load_shape_impulse(ctx, load_shape_c, load_shape_b, false)
    load_step_impulse_ab = static_load_shape_impulse(ctx, load_shape_a, load_shape_b, false)
    impulse_a: f32 = static_load_shape_impulse(ctx, load_shape_a, b3.nullShapeId, false)

    // Pausing keeps the last step's events, so only consume a step once
    if ctx.step_count != load_last_step {
        load_last_step = ctx.step_count
        static_load_process_step(ctx, impulse_a, load_velocity_a)
    }

    static_load_draw_hits()
    static_load_draw_stats(ctx)
}

@(private = "file")
static_load_process_step :: proc(ctx: ^b3o.SampleContext, impulse_a: f32, velocity_a: b3.Vec3) {
    if !load_dropped {
        if ctx.step_count - load_reset_step >= LOAD_SETTLE_STEPS {
            static_load_drop_a(ctx)
        }
        return
    }

    hertz: f32 = ctx.hertz
    time_step: f32 = 1 / hertz if hertz > 0 else 0

    if load_impact_step < 0 && impulse_a > 0 {
        load_impact_step = ctx.step_count
        load_impact_speed = -velocity_a.y

        if load_pause_on_impact {
            ctx.pause = true
        }
    }

    // From impact on, the impulse on C beyond the resting weight removes the momentum A brought in
    if load_impact_step >= 0 {
        load_excess_impulse += load_step_impulse_c - load_resting_weight * time_step
    }

    force_c: f32 = load_step_impulse_c * hertz
    force_ab: f32 = load_step_impulse_ab * hertz
    if force_c > load_peak_force_c {
        load_peak_force_c = force_c
        load_peak_step = ctx.step_count
    }

    load_peak_force_ab = max(load_peak_force_ab, force_ab)
    load_peak_force_ac = max(load_peak_force_ac, load_step_impulse_ac * hertz)
    load_peak_force_bc = max(load_peak_force_bc, load_step_impulse_bc * hertz)

    load_history_c[load_history_index] = force_c
    load_history_ab[load_history_index] = force_ab
    load_history_index = (load_history_index + 1) % LOAD_HISTORY_CAPACITY
    load_history_count = min(load_history_count + 1, LOAD_HISTORY_CAPACITY)

    events: b3.ContactEvents = b3.World_GetContactEvents(ctx.world)
    for i in 0 ..< int(events.hitCount) {
        event: b3.ContactHitEvent = events.hitEvents[i]
        touches_c: bool = b3.ID_EQUALS(event.shapeIdA, load_shape_c) || b3.ID_EQUALS(event.shapeIdB, load_shape_c)
        touches_b: bool = b3.ID_EQUALS(event.shapeIdA, load_shape_b) || b3.ID_EQUALS(event.shapeIdB, load_shape_b)
        load_hit_count_c += 1 if touches_c else 0
        load_hit_count_b += 1 if touches_b else 0

        record: HitRecord
        record.event = event
        record.step = ctx.step_count
        if b3.Contact_IsValid(event.contactId) {
            record.impulse = static_load_contact_impulse(b3.Contact_GetData(event.contactId))
        }

        // Newest first, dropping the oldest when full
        count: int = min(load_hit_count, LOAD_MAX_HITS - 1)
        for j := count; j > 0; j -= 1 {
            load_hits[j] = load_hits[j - 1]
        }

        load_hits[0] = record
        load_hit_count = count + 1
    }
}

@(private = "file")
static_load_draw_hits :: proc() {
    for i in 0 ..< load_hit_count {
        event: b3.ContactHitEvent = load_hits[i].event
        p1: b3.Pos = event.point
        p2: b3.Pos = b3.OffsetPos(p1, -event.approachSpeed * event.normal)
        b3o.DrawPoint(p1, 10, b3o.MakeColor(.Yellow))
        b3o.DrawLine(p1, p2, b3o.MakeColor(.Yellow))
        b3o.DrawString3D(p1, b3o.MakeColor(.White), "%s-%s %.1f m/s", static_load_label(event.shapeIdA), static_load_label(event.shapeIdB), event.approachSpeed)
    }
}

@(private = "file")
static_load_draw_stats :: proc(ctx: ^b3o.SampleContext) {
    hertz: f32 = ctx.hertz

    if !load_dropped {
        b3o.DrawTextLine(ctx, "B settling on C")
        return
    }

    b3o.DrawTextLine(ctx, "mass A = %.2f kg, mass B = %.2f kg, resting weight on C = %.1f N", load_mass_a, load_mass_b, load_resting_weight)

    if load_include_b {
        b3o.DrawTextLine(ctx, "B is %s", "awake" if b3.Body_IsAwake(load_body_b) else "asleep")
    }

    if load_impact_step < 0 {
        b3o.DrawTextLine(ctx, "A falling")
        return
    }

    momentum: f32 = load_mass_a * load_impact_speed
    b3o.DrawTextLine(ctx, "impact at step %d, speed %.2f m/s, momentum %.1f N*s", load_impact_step - load_reset_step, load_impact_speed, momentum)

    // No continuous collision between dynamic bodies, so A can sink a full step of travel into B before they get a contact. If that
    // reaches within speculative distance of C, A loads C directly.
    if load_include_b {
        b3o.DrawTextLine(ctx, "A travels %.2f m per step, B is %.2f m thick", load_impact_speed / hertz, 2 * load_plate_half_height)
    }
    b3o.DrawTextLine(ctx, "step load on C = %.1f N (impulse %.3f N*s)", load_step_impulse_c * hertz, load_step_impulse_c)
    b3o.DrawTextLine(ctx, "peak load on C = %.1f N at step %d, %.1fx resting weight", load_peak_force_c, load_peak_step - load_reset_step,
                     load_peak_force_c / load_resting_weight if load_resting_weight > 0 else 0)

    if load_include_b {
        b3o.DrawTextLine(ctx, "  from B = %.1f N, peak %.1f N", load_step_impulse_bc * hertz, load_peak_force_bc)
        b3o.DrawTextLine(ctx, "  from A directly = %.1f N, peak %.1f N", load_step_impulse_ac * hertz, load_peak_force_ac)
        b3o.DrawTextLine(ctx, "load A on B = %.1f N, peak %.1f N", load_step_impulse_ab * hertz, load_peak_force_ab)
    }

    b3o.DrawTextLine(ctx, "impulse on C beyond resting weight = %.1f N*s (A brought %.1f N*s)", load_excess_impulse, momentum)
    b3o.DrawTextLine(ctx, "hit events touching C = %d, touching B = %d", load_hit_count_c, load_hit_count_b)

    for i in 0 ..< load_hit_count {
        record: HitRecord = load_hits[i]
        b3o.DrawTextLine(ctx, "  step %d: %s-%s approach %.2f m/s, contact impulse %.3f N*s", record.step - load_reset_step,
                         static_load_label(record.event.shapeIdA), static_load_label(record.event.shapeIdB), record.event.approachSpeed, record.impulse)
    }
}

static_load_controls :: proc(ctx: ^b3o.SampleContext) {
    // The density sliders are logarithmic in the C++ file; here they are linear
    reset: bool = false
    reset = b3o.UiCheckbox(ctx.ui, "Include B", &load_include_b) || reset
    reset = b3o.UiCheckbox(ctx.ui, "B Asleep", &load_sleep_b) || reset
    reset = b3o.UiSlider(ctx.ui, "B Half Thickness (m)", &load_plate_half_height, 0.02, 0.5) || reset
    reset = b3o.UiSlider(ctx.ui, "B Density (kg/m^3)", &load_density_b, 100, 10000) || reset
    reset = b3o.UiSlider(ctx.ui, "A Density (kg/m^3)", &load_density_a, 100, 10000) || reset
    reset = b3o.UiSlider(ctx.ui, "Drop Height (m)", &load_drop_height, 0, 10) || reset

    threshold: f32 = b3.World_GetHitEventThreshold(ctx.world)
    if b3o.UiSlider(ctx.ui, "Hit Threshold (m/s)", &threshold, 0, 5) {
        b3.World_SetHitEventThreshold(ctx.world, threshold)
    }

    _ = b3o.UiCheckbox(ctx.ui, "Pause On Impact", &load_pause_on_impact)

    if b3o.UiButton(ctx.ui, "Drop Again") {
        reset = true
    }

    if reset {
        static_load_reset(ctx)
    }

    peak: f32 = 1
    for i in 0 ..< load_history_count {
        peak = max(peak, load_history_c[i], load_history_ab[i])
    }
    b3o.UiLabel(ctx.ui, "load on C (N)")
    b3o.UiPlot(ctx.ui, load_history_c[:], load_history_count, load_history_index, 0, peak, 50)
    b3o.UiLabel(ctx.ui, "load on A and B (N)")
    b3o.UiPlot(ctx.ui, load_history_ab[:], load_history_count, load_history_index, 0, peak, 50)
}
