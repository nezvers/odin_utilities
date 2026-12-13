package box2d_odin

// Box2D bodies, shapes and joints as plain data that can be saved and loaded (a chunk of a serial file, see ../binary_serialization), and created
// in a world. A level editor works on a PhysicsDesc: it edits the arrays, saves them, and the game creates the bodies from the
// loaded description. Characters, props and level geometry are all the same: a body, shapes on it, `user_id` to link it back to
// the entity (a prefab instance of a scene level) it belongs to.
//
// Descriptions are values (no pointers, no ids of a world), so they survive saving, hot reload and being created in several worlds.
// Reading a file validates everything (finite numbers, ranges, indices, counts) before a world sees it, so a bad file fails to
// load instead of corrupting a simulation. Loading fills the slices the user provides, nothing allocates.

import "core:math"
import b2 "vendor:box2d"
import serial "../binary_serialization"

PHYSICS_CHUNK_VERSION :: u16(1)
PHYSICS_MAX_POLYGON :: b2.MAX_POLYGON_VERTICES
PHYSICS_MAX_CHAIN :: 64
// What a file may claim, so bad data cannot ask for an absurd amount
PHYSICS_MAX_BODIES :: 1 << 14
PHYSICS_MAX_SHAPES :: 1 << 15
PHYSICS_MAX_JOINTS :: 1 << 13
// The smallest size of one item in the file: the reader checks that the data left can hold the claimed count
PHYSICS_BODY_BYTES :: 44
PHYSICS_SHAPE_MIN_BYTES :: 83       // without any of its points
PHYSICS_JOINT_BYTES :: 39

PHYSICS_TAG :: #force_inline proc "contextless" () -> serial.Tag { return serial.MakeTag('P', 'H', 'Y', 'S') }

PhysicsBodyDesc :: struct {
    type: b2.BodyType,
    position: Vec2,
    angle: f32,                 // radians
    linear_velocity: Vec2,
    angular_velocity: f32,
    linear_damping: f32,
    angular_damping: f32,
    gravity_scale: f32,
    fixed_rotation: bool,       // a character that must not tip over
    bullet: bool,
    awake: bool,
    user_id: u32,               // the entity this body belongs to, 0 - none
}

PhysicsShapeKind :: enum u8 {
    CIRCLE,
    BOX,
    CAPSULE,
    POLYGON,
    SEGMENT,
    CHAIN,
}

PhysicsShapeDesc :: struct {
    kind: PhysicsShapeKind,
    body: u32,                  // index in PhysicsDesc.bodies
    a: Vec2,                    // circle and box: center. capsule and segment: first point
    b: Vec2,                    // capsule and segment: second point
    half: Vec2,                 // box: half width and half height
    angle: f32,                 // box: rotation
    radius: f32,                // circle, capsule, and the rounding of a polygon
    point_count: u8,            // polygon (3 to 8) and chain (2 to 64)
    points: [PHYSICS_MAX_CHAIN]Vec2,
    is_loop: bool,              // chain
    density: f32,
    friction: f32,
    restitution: f32,
    rolling_resistance: f32,
    category: u64,
    mask: u64,
    group: i32,
    sensor: bool,
    sensor_events: bool,
    contact_events: bool,
    hit_events: bool,
    user_id: u32,
}

// A revolute joint (a hinge). Bodies by index, the anchor in world coordinates like CreateRevoluteAt
PhysicsJointDesc :: struct {
    body_a: u32,
    body_b: u32,
    anchor: Vec2,
    enable_limit: bool,
    lower_angle: f32,
    upper_angle: f32,
    enable_motor: bool,
    motor_speed: f32,
    max_motor_torque: f32,
    collide_connected: bool,
    user_id: u32,
}

// The slices belong to the user. `*_count` is how much of each is used
PhysicsDesc :: struct {
    bodies: []PhysicsBodyDesc,
    body_count: int,
    shapes: []PhysicsShapeDesc,
    shape_count: int,
    joints: []PhysicsJointDesc,
    joint_count: int,
}

// --- Building descriptions (for the editor and for code) ---

PhysicsAddBody :: proc(desc: ^PhysicsDesc, type: b2.BodyType, position: Vec2, angle: f32 = 0, user_id: u32 = 0) -> (index: u32, ok: bool) {
    if desc.body_count >= len(desc.bodies) { return }
    index = u32(desc.body_count)
    desc.bodies[desc.body_count] = {type = type, position = position, angle = angle, gravity_scale = 1, awake = true, user_id = user_id}
    desc.body_count += 1
    return index, true
}

// A shape with the defaults of Box2D (density 1, friction 0.6, collides with everything), to adjust afterwards
@(private)
PhysicsNewShape :: proc(desc: ^PhysicsDesc, kind: PhysicsShapeKind, body: u32) -> ^PhysicsShapeDesc {
    if desc.shape_count >= len(desc.shapes) { return nil }
    defaults: b2.ShapeDef = b2.DefaultShapeDef()
    shape: ^PhysicsShapeDesc = &desc.shapes[desc.shape_count]
    shape^ = {
        kind = kind,
        body = body,
        density = defaults.density,
        friction = defaults.material.friction,
        restitution = defaults.material.restitution,
        rolling_resistance = defaults.material.rollingResistance,
        category = defaults.filter.categoryBits,
        mask = defaults.filter.maskBits,
        group = defaults.filter.groupIndex,
    }
    desc.shape_count += 1
    return shape
}

PhysicsAddCircle :: proc(desc: ^PhysicsDesc, body: u32, radius: f32, center: Vec2 = {}) -> ^PhysicsShapeDesc {
    shape: ^PhysicsShapeDesc = PhysicsNewShape(desc, .CIRCLE, body)
    if shape != nil { shape.radius = radius; shape.a = center }
    return shape
}

PhysicsAddBox :: proc(desc: ^PhysicsDesc, body: u32, half_width: f32, half_height: f32, center: Vec2 = {}, angle: f32 = 0) -> ^PhysicsShapeDesc {
    shape: ^PhysicsShapeDesc = PhysicsNewShape(desc, .BOX, body)
    if shape != nil { shape.half = {half_width, half_height}; shape.a = center; shape.angle = angle }
    return shape
}

PhysicsAddCapsule :: proc(desc: ^PhysicsDesc, body: u32, p1: Vec2, p2: Vec2, radius: f32) -> ^PhysicsShapeDesc {
    shape: ^PhysicsShapeDesc = PhysicsNewShape(desc, .CAPSULE, body)
    if shape != nil { shape.a = p1; shape.b = p2; shape.radius = radius }
    return shape
}

PhysicsAddSegment :: proc(desc: ^PhysicsDesc, body: u32, p1: Vec2, p2: Vec2) -> ^PhysicsShapeDesc {
    shape: ^PhysicsShapeDesc = PhysicsNewShape(desc, .SEGMENT, body)
    if shape != nil { shape.a = p1; shape.b = p2 }
    return shape
}

// A convex polygon of 3 to 8 points (the hull of them is made when the shape is created)
PhysicsAddPolygon :: proc(desc: ^PhysicsDesc, body: u32, points: []Vec2, radius: f32 = 0) -> ^PhysicsShapeDesc {
    if len(points) < 3 || len(points) > PHYSICS_MAX_POLYGON { return nil }
    shape: ^PhysicsShapeDesc = PhysicsNewShape(desc, .POLYGON, body)
    if shape != nil {
        shape.radius = radius
        shape.point_count = u8(len(points))
        copy(shape.points[:], points)
    }
    return shape
}

// A chain is solid on one side only: walking along the points, the solid side is on the right. For ground that is under the points,
// list them from right to left. A loop is solid on the outside when it winds clockwise.
PhysicsAddChain :: proc(desc: ^PhysicsDesc, body: u32, points: []Vec2, is_loop: bool = false) -> ^PhysicsShapeDesc {
    if len(points) < 2 || len(points) > PHYSICS_MAX_CHAIN { return nil }
    shape: ^PhysicsShapeDesc = PhysicsNewShape(desc, .CHAIN, body)
    if shape != nil {
        shape.point_count = u8(len(points))
        shape.is_loop = is_loop
        copy(shape.points[:], points)
    }
    return shape
}

PhysicsAddRevolute :: proc(desc: ^PhysicsDesc, body_a: u32, body_b: u32, anchor: Vec2) -> ^PhysicsJointDesc {
    if desc.joint_count >= len(desc.joints) { return nil }
    joint: ^PhysicsJointDesc = &desc.joints[desc.joint_count]
    joint^ = {body_a = body_a, body_b = body_b, anchor = anchor}
    desc.joint_count += 1
    return joint
}

// --- Saving ---

@(private)
WriteVec2 :: proc(writer: ^serial.Writer, value: Vec2) {
    serial.WriteF32(writer, value.x)
    serial.WriteF32(writer, value.y)
}

@(private)
ReadVec2 :: proc(reader: ^serial.Reader) -> Vec2 {
    return {serial.ReadF32(reader), serial.ReadF32(reader)}
}

// One chunk with everything of the description
PhysicsDescWrite :: proc(writer: ^serial.Writer, desc: PhysicsDesc) {
    serial.ChunkBegin(writer, PHYSICS_TAG(), PHYSICS_CHUNK_VERSION)

    serial.WriteU32(writer, u32(desc.body_count))
    for i in 0 ..< desc.body_count {
        body: PhysicsBodyDesc = desc.bodies[i]
        serial.WriteU8(writer, u8(body.type))
        WriteVec2(writer, body.position)
        serial.WriteF32(writer, body.angle)
        WriteVec2(writer, body.linear_velocity)
        serial.WriteF32(writer, body.angular_velocity)
        serial.WriteF32(writer, body.linear_damping)
        serial.WriteF32(writer, body.angular_damping)
        serial.WriteF32(writer, body.gravity_scale)
        serial.WriteBool(writer, body.fixed_rotation)
        serial.WriteBool(writer, body.bullet)
        serial.WriteBool(writer, body.awake)
        serial.WriteU32(writer, body.user_id)
    }

    serial.WriteU32(writer, u32(desc.shape_count))
    for i in 0 ..< desc.shape_count {
        shape: ^PhysicsShapeDesc = &desc.shapes[i]
        serial.WriteU8(writer, u8(shape.kind))
        serial.WriteU32(writer, shape.body)
        WriteVec2(writer, shape.a)
        WriteVec2(writer, shape.b)
        WriteVec2(writer, shape.half)
        serial.WriteF32(writer, shape.angle)
        serial.WriteF32(writer, shape.radius)
        serial.WriteU8(writer, shape.point_count)
        for p in 0 ..< int(shape.point_count) { WriteVec2(writer, shape.points[p]) }      // only the points in use
        serial.WriteBool(writer, shape.is_loop)
        serial.WriteF32(writer, shape.density)
        serial.WriteF32(writer, shape.friction)
        serial.WriteF32(writer, shape.restitution)
        serial.WriteF32(writer, shape.rolling_resistance)
        serial.WriteU64(writer, shape.category)
        serial.WriteU64(writer, shape.mask)
        serial.WriteI32(writer, shape.group)
        serial.WriteBool(writer, shape.sensor)
        serial.WriteBool(writer, shape.sensor_events)
        serial.WriteBool(writer, shape.contact_events)
        serial.WriteBool(writer, shape.hit_events)
        serial.WriteU32(writer, shape.user_id)
    }

    serial.WriteU32(writer, u32(desc.joint_count))
    for i in 0 ..< desc.joint_count {
        joint: PhysicsJointDesc = desc.joints[i]
        serial.WriteU32(writer, joint.body_a)
        serial.WriteU32(writer, joint.body_b)
        WriteVec2(writer, joint.anchor)
        serial.WriteBool(writer, joint.enable_limit)
        serial.WriteF32(writer, joint.lower_angle)
        serial.WriteF32(writer, joint.upper_angle)
        serial.WriteBool(writer, joint.enable_motor)
        serial.WriteF32(writer, joint.motor_speed)
        serial.WriteF32(writer, joint.max_motor_torque)
        serial.WriteBool(writer, joint.collide_connected)
        serial.WriteU32(writer, joint.user_id)
    }
    serial.ChunkEnd(writer)
}

// --- Loading ---

@(private)
Finite :: proc(value: f32) -> bool {
    return !math.is_nan(value) && !math.is_inf(value)
}

@(private)
FiniteVec2 :: proc(value: Vec2) -> bool {
    return Finite(value.x) && Finite(value.y)
}

// Read the description into the slices of `desc` (set them up first: the length of each is the capacity). Returns false for a
// file without the chunk or with anything that a simulation should not get. `desc` holds what was read before the problem.
PhysicsDescRead :: proc(file: serial.Reader, desc: ^PhysicsDesc) -> bool {
    version, payload, found := serial.ChunkFind(file, PHYSICS_TAG())
    if !found || version > PHYSICS_CHUNK_VERSION { return false }
    desc.body_count = 0
    desc.shape_count = 0
    desc.joint_count = 0

    body_count: int = serial.ReadCount(&payload, min(PHYSICS_MAX_BODIES, len(desc.bodies)), PHYSICS_BODY_BYTES)
    for _ in 0 ..< body_count {
        body: PhysicsBodyDesc
        type: u8 = serial.ReadU8(&payload)
        if type > u8(b2.BodyType.dynamicBody) { return false }
        body.type = b2.BodyType(type)
        body.position = ReadVec2(&payload)
        body.angle = serial.ReadF32(&payload)
        body.linear_velocity = ReadVec2(&payload)
        body.angular_velocity = serial.ReadF32(&payload)
        body.linear_damping = serial.ReadF32(&payload)
        body.angular_damping = serial.ReadF32(&payload)
        body.gravity_scale = serial.ReadF32(&payload)
        body.fixed_rotation = serial.ReadBool(&payload)
        body.bullet = serial.ReadBool(&payload)
        body.awake = serial.ReadBool(&payload)
        body.user_id = serial.ReadU32(&payload)
        if !serial.ReaderOk(&payload) { return false }
        finite: bool = FiniteVec2(body.position) && Finite(body.angle) && FiniteVec2(body.linear_velocity) && Finite(body.angular_velocity)
        finite &&= Finite(body.linear_damping) && Finite(body.angular_damping) && Finite(body.gravity_scale)
        if !finite || body.linear_damping < 0 || body.angular_damping < 0 { return false }
        desc.bodies[desc.body_count] = body
        desc.body_count += 1
    }

    shape_count: int = serial.ReadCount(&payload, min(PHYSICS_MAX_SHAPES, len(desc.shapes)), PHYSICS_SHAPE_MIN_BYTES)
    for _ in 0 ..< shape_count {
        shape: PhysicsShapeDesc
        kind: u8 = serial.ReadU8(&payload)
        if kind > u8(PhysicsShapeKind.CHAIN) { return false }
        shape.kind = PhysicsShapeKind(kind)
        shape.body = serial.ReadU32(&payload)
        shape.a = ReadVec2(&payload)
        shape.b = ReadVec2(&payload)
        shape.half = ReadVec2(&payload)
        shape.angle = serial.ReadF32(&payload)
        shape.radius = serial.ReadF32(&payload)
        shape.point_count = serial.ReadU8(&payload)
        if int(shape.point_count) > PHYSICS_MAX_CHAIN { return false }
        for p in 0 ..< int(shape.point_count) { shape.points[p] = ReadVec2(&payload) }
        shape.is_loop = serial.ReadBool(&payload)
        shape.density = serial.ReadF32(&payload)
        shape.friction = serial.ReadF32(&payload)
        shape.restitution = serial.ReadF32(&payload)
        shape.rolling_resistance = serial.ReadF32(&payload)
        shape.category = serial.ReadU64(&payload)
        shape.mask = serial.ReadU64(&payload)
        shape.group = serial.ReadI32(&payload)
        shape.sensor = serial.ReadBool(&payload)
        shape.sensor_events = serial.ReadBool(&payload)
        shape.contact_events = serial.ReadBool(&payload)
        shape.hit_events = serial.ReadBool(&payload)
        shape.user_id = serial.ReadU32(&payload)
        if !serial.ReaderOk(&payload) { return false }

        if int(shape.body) >= desc.body_count { return false }
        finite: bool = FiniteVec2(shape.a) && FiniteVec2(shape.b) && FiniteVec2(shape.half) && Finite(shape.angle) && Finite(shape.radius)
        finite &&= Finite(shape.density) && Finite(shape.friction) && Finite(shape.restitution) && Finite(shape.rolling_resistance)
        for p in 0 ..< int(shape.point_count) { finite &&= FiniteVec2(shape.points[p]) }
        if !finite || shape.radius < 0 || shape.density < 0 || shape.friction < 0 || shape.half.x < 0 || shape.half.y < 0 { return false }
        switch shape.kind {
        case .POLYGON:
            if shape.point_count < 3 || int(shape.point_count) > PHYSICS_MAX_POLYGON { return false }
        case .CHAIN:
            if shape.point_count < 2 || (shape.is_loop && shape.point_count < 3) { return false }
        case .CIRCLE, .BOX, .CAPSULE, .SEGMENT:
        }
        desc.shapes[desc.shape_count] = shape
        desc.shape_count += 1
    }

    joint_count: int = serial.ReadCount(&payload, min(PHYSICS_MAX_JOINTS, len(desc.joints)), PHYSICS_JOINT_BYTES)
    for _ in 0 ..< joint_count {
        joint: PhysicsJointDesc
        joint.body_a = serial.ReadU32(&payload)
        joint.body_b = serial.ReadU32(&payload)
        joint.anchor = ReadVec2(&payload)
        joint.enable_limit = serial.ReadBool(&payload)
        joint.lower_angle = serial.ReadF32(&payload)
        joint.upper_angle = serial.ReadF32(&payload)
        joint.enable_motor = serial.ReadBool(&payload)
        joint.motor_speed = serial.ReadF32(&payload)
        joint.max_motor_torque = serial.ReadF32(&payload)
        joint.collide_connected = serial.ReadBool(&payload)
        joint.user_id = serial.ReadU32(&payload)
        if !serial.ReaderOk(&payload) { return false }
        finite: bool = FiniteVec2(joint.anchor) && Finite(joint.lower_angle) && Finite(joint.upper_angle)
        finite &&= Finite(joint.motor_speed) && Finite(joint.max_motor_torque)
        if !finite || int(joint.body_a) >= desc.body_count || int(joint.body_b) >= desc.body_count || joint.body_a == joint.body_b { return false }
        if joint.enable_limit && joint.lower_angle > joint.upper_angle { return false }
        desc.joints[desc.joint_count] = joint
        desc.joint_count += 1
    }
    return serial.ReaderOk(&payload)
}

// --- Creating ---

// Create the bodies, shapes and joints in `world`. `bodies_out[i]` is the body of `desc.bodies[i]` (it has to hold body_count).
// Body and shape user data is the user_id as a pointer value. A shape that Box2D cannot make (a polygon whose points are in a line)
// is skipped and counted, the rest is created.
PhysicsCreate :: proc(world: b2.WorldId, desc: PhysicsDesc, bodies_out: []b2.BodyId) -> (skipped_shapes: int, ok: bool) {
    if len(bodies_out) < desc.body_count { return }

    for i in 0 ..< desc.body_count {
        body: PhysicsBodyDesc = desc.bodies[i]
        def: b2.BodyDef = b2.DefaultBodyDef()
        def.type = body.type
        def.position = body.position
        def.rotation = b2.MakeRot(body.angle)
        def.linearVelocity = body.linear_velocity
        def.angularVelocity = body.angular_velocity
        def.linearDamping = body.linear_damping
        def.angularDamping = body.angular_damping
        def.gravityScale = body.gravity_scale
        def.motionLocks = {angularZ = body.fixed_rotation}
        def.isBullet = body.bullet
        def.isAwake = body.awake
        bodies_out[i] = b2.CreateBody(world, def)
        b2.Body_SetUserData(bodies_out[i], rawptr(uintptr(body.user_id)))
    }

    for i in 0 ..< desc.shape_count {
        shape: ^PhysicsShapeDesc = &desc.shapes[i]
        body: b2.BodyId = bodies_out[shape.body]
        def: b2.ShapeDef = b2.DefaultShapeDef()
        def.density = shape.density
        def.material.friction = shape.friction
        def.material.restitution = shape.restitution
        def.material.rollingResistance = shape.rolling_resistance
        def.filter = {categoryBits = shape.category, maskBits = shape.mask, groupIndex = shape.group}
        def.isSensor = shape.sensor
        def.enableSensorEvents = shape.sensor_events
        def.enableContactEvents = shape.contact_events
        def.enableHitEvents = shape.hit_events
        def.userData = rawptr(uintptr(shape.user_id))

        switch shape.kind {
        case .CIRCLE:
            _ = b2.CreateCircleShape(body, def, b2.Circle{center = shape.a, radius = shape.radius})
        case .BOX:
            _ = b2.CreatePolygonShape(body, def, b2.MakeOffsetBox(shape.half.x, shape.half.y, shape.a, b2.MakeRot(shape.angle)))
        case .CAPSULE:
            _ = b2.CreateCapsuleShape(body, def, b2.Capsule{center1 = shape.a, center2 = shape.b, radius = shape.radius})
        case .POLYGON:
            hull: b2.Hull = b2.ComputeHull(shape.points[:shape.point_count])
            if hull.count == 0 {
                skipped_shapes += 1
            } else {
                _ = b2.CreatePolygonShape(body, def, b2.MakePolygon(hull, shape.radius))
            }
        case .SEGMENT:
            _ = b2.CreateSegmentShape(body, def, b2.Segment{point1 = shape.a, point2 = shape.b})
        case .CHAIN:
            material: b2.SurfaceMaterial = def.material
            chain: b2.ChainDef = b2.DefaultChainDef()
            chain.points = raw_data(shape.points[:])
            chain.pointCount = i32(shape.point_count)
            chain.isLoop = shape.is_loop
            if !shape.is_loop {
                // an open chain needs its neighbours, they stop a body from catching on the ends: continue each end in its own direction
                last: int = int(shape.point_count) - 1
                chain.ghost1 = shape.points[0] + (shape.points[0] - shape.points[1])
                chain.ghost2 = shape.points[last] + (shape.points[last] - shape.points[last - 1])
            }
            chain.filter = def.filter
            chain.materials = &material
            chain.materialCount = 1
            _ = b2.CreateChain(body, chain)
        }
    }

    for i in 0 ..< desc.joint_count {
        joint: PhysicsJointDesc = desc.joints[i]
        def: b2.RevoluteJointDef = b2.DefaultRevoluteJointDef()
        def.enableLimit = joint.enable_limit
        def.lowerAngle = joint.lower_angle
        def.upperAngle = joint.upper_angle
        def.enableMotor = joint.enable_motor
        def.motorSpeed = joint.motor_speed
        def.maxMotorTorque = joint.max_motor_torque
        def.collideConnected = joint.collide_connected
        CreateRevoluteAt(world, bodies_out[joint.body_a], bodies_out[joint.body_b], joint.anchor, def)
    }
    return skipped_shapes, true
}

// Take the state of live bodies back into the description: position, angle and velocities. For an editor that lets the physics
// settle (props that fall into place) and saves the result.
PhysicsDescUpdateFromWorld :: proc(desc: ^PhysicsDesc, bodies: []b2.BodyId) {
    for i in 0 ..< min(desc.body_count, len(bodies)) {
        body: ^PhysicsBodyDesc = &desc.bodies[i]
        body.position = b2.Body_GetPosition(bodies[i])
        body.angle = b2.Rot_GetAngle(b2.Body_GetRotation(bodies[i]))
        body.linear_velocity = b2.Body_GetLinearVelocity(bodies[i])
        body.angular_velocity = b2.Body_GetAngularVelocity(bodies[i])
    }
}
