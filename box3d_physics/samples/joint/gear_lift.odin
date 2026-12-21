// Port of box3d/samples/sample_joint.cpp (gear lift)
package box3d_sample_joint

import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"
import "core:math"

GEAR_RADIUS :: f32(1.0)
GEAR_HALF_DEPTH :: f32(0.125)   // 25 cm gear depth
GEAR_Z :: f32(1.5)              // near and far gear planes
AXLE_RADIUS :: f32(0.2)
TOOTH_HALF_WIDTH :: f32(0.11)
TOOTH_HALF_HEIGHT :: f32(0.09)
TOOTH_RADIUS :: f32(0.03)
LINK_HALF_LENGTH :: f32(0.07)
LINK_RADIUS :: f32(0.05)
LINK_COUNT :: 40
DOOR_HALF_HEIGHT :: f32(1.5)
DOOR_HALF_DEPTH :: f32(1.95)
GEAR_SIDES :: 24
AXLE_SIDES :: 12
ROCK_RADIUS :: f32(0.3)

GEAR_POINT_COUNT :: 32
GEAR_MESH_INDEX_CAPACITY :: 3 * (2 * GEAR_POINT_COUNT + 2 * (GEAR_POINT_COUNT - 2))
// every ring point and each split of the ring needs a node
GEAR_EARCUT_NODES :: 4 * GEAR_POINT_COUNT

@(private="file")
GearLiftSample :: struct {
    mesh: ^b3.MeshData,
    driver_id: b3.JointId,
    motor_torque: f32,
    motor_speed: f32,
    enable_motor: bool,
}

@(private="file")
gear_sample: GearLiftSample

gear_lift_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 18, 12, 17, {-1.5, 4.5, 0})
    }
    s: ^GearLiftSample = &gear_sample
    s^ = {}

    b3o.AddGroundBox(ctx, 20)

    ground_id: b3.BodyId
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id = b3.CreateBody(ctx.world, body_def)
    }

    gear_lift_create_mesh(ctx, ground_id)

    // Gear cores shared by both shafts: a disk at each depth with an axle bridging
    // them, all cylinders along z so the gears spin about z.
    disk_near: ^b3.HullData = gear_lift_make_z_cylinder(GEAR_RADIUS, -GEAR_Z - GEAR_HALF_DEPTH, -GEAR_Z + GEAR_HALF_DEPTH, GEAR_SIDES)
    disk_far: ^b3.HullData = gear_lift_make_z_cylinder(GEAR_RADIUS, GEAR_Z - GEAR_HALF_DEPTH, GEAR_Z + GEAR_HALF_DEPTH, GEAR_SIDES)
    axle: ^b3.HullData = gear_lift_make_z_cylinder(AXLE_RADIUS, -GEAR_Z, GEAR_Z, AXLE_SIDES)

    s.motor_torque = 30000
    s.motor_speed = -0.3
    s.enable_motor = true

    gear_position1: b3.Pos = {-4.25, 9.75, 0}
    gear_position2: b3.Pos = {-2.25, 10.75, 0}

    driver_id: b3.BodyId = gear_lift_build_gear_body(ctx, gear_position1, GEAR_RADIUS + TOOTH_HALF_HEIGHT, disk_near, disk_far, axle)
    follower_id: b3.BodyId = gear_lift_build_gear_body(ctx, gear_position2, GEAR_RADIUS + TOOTH_HALF_WIDTH, disk_near, disk_far, axle)

    b3.DestroyHull(disk_near)
    b3.DestroyHull(disk_far)
    b3.DestroyHull(axle)

    // Driver shaft, motorized
    {
        revolute_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        revolute_def.base.bodyIdA = ground_id
        revolute_def.base.bodyIdB = driver_id
        revolute_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, gear_position1)
        revolute_def.base.localFrameB.p = {0, 0, 0}
        revolute_def.enableMotor = s.enable_motor
        revolute_def.maxMotorTorque = s.motor_torque
        revolute_def.motorSpeed = s.motor_speed
        s.driver_id = b3.CreateRevoluteJoint(ctx.world, revolute_def)
    }

    // Follower shaft, swept between angle limits
    {
        revolute_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        revolute_def.base.bodyIdA = ground_id
        revolute_def.base.bodyIdB = follower_id
        revolute_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, gear_position2)
        revolute_def.base.localFrameA.q = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.25 * b3.PI)
        revolute_def.base.localFrameB.p = {0, 0, 0}
        revolute_def.enableMotor = true
        revolute_def.maxMotorTorque = 0.5
        revolute_def.lowerAngle = -0.3 * b3.PI
        revolute_def.upperAngle = 0.8 * b3.PI
        revolute_def.enableLimit = true
        _ = b3.CreateRevoluteJoint(ctx.world, revolute_def)
    }

    // One chain hangs from the follower rim at each depth and both lift the gate.
    link_attach: b3.Pos = {gear_position2.x + GEAR_RADIUS + 2 * TOOTH_HALF_WIDTH + TOOTH_RADIUS, gear_position2.y, 0}
    door_position: b3.Pos = {link_attach.x, link_attach.y - (2 * LINK_COUNT * LINK_HALF_LENGTH + DOOR_HALF_HEIGHT), 0}

    near_link: b3.BodyId = gear_lift_create_chain(ctx, follower_id, {link_attach.x, link_attach.y, -GEAR_Z})
    far_link: b3.BodyId = gear_lift_create_chain(ctx, follower_id, {link_attach.x, link_attach.y, GEAR_Z})

    gear_lift_create_door(ctx, ground_id, door_position, near_link, far_link)

    gear_lift_create_debris(ctx)
}

gear_lift_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(gear_sample.mesh)
    gear_sample.mesh = nil
}

@(private="file")
gear_lift_create_mesh :: proc(ctx: ^b3o.SampleContext, ground_id: b3.BodyId) {
    s: ^GearLiftSample = &gear_sample

    // Silhouette of the Box2D stairwell traced as a closed loop. It is extruded
    // four meters along z into a single triangle mesh, the 3D analogue of a
    // b2Chain loop. The solid is inside the loop, so the windings face outward
    // to put the collision normals on the open basin side where the debris sits.
    points: [GEAR_POINT_COUNT]b3.Vec2 = {
        {-11.3000, -0.2167}, {9.3375, -0.2167}, {9.3375, 7.1917}, {8.8083, 7.1917},
        {8.8083, 0.3125}, {0.3417, 0.3125}, {0.3417, 0.8417}, {-0.1875, 0.8417},
        {-0.1875, 1.3708}, {-0.7167, 1.3708}, {-0.7167, 1.9000}, {-1.2458, 1.9000},
        {-1.2458, 2.4292}, {-1.7750, 2.4292}, {-1.7750, 2.9583}, {-2.3042, 2.9583},
        {-2.3042, 3.4875}, {-2.8333, 3.4875}, {-2.8333, 4.0167}, {-3.3625, 4.0167},
        {-3.3625, 4.5458}, {-3.8917, 4.5458}, {-3.8917, 5.0750}, {-4.4208, 5.0750},
        {-4.4208, 5.6042}, {-4.9500, 5.6042}, {-4.9500, 6.1333}, {-5.4792, 6.1333},
        {-5.4792, 6.6625}, {-6.0083, 6.6625}, {-6.0083, 7.1917}, {-11.3000, 7.1917},
    }

    z_min: f32 = -2 // four meters across z
    z_max: f32 = 2

    // Two vertices per silhouette point, one at each depth.
    vertices: [2 * GEAR_POINT_COUNT]b3.Vec3
    for i in 0 ..< GEAR_POINT_COUNT {
        vertices[2 * i + 0] = {points[i].x, points[i].y, z_min}
        vertices[2 * i + 1] = {points[i].x, points[i].y, z_max}
    }

    indices: [GEAR_MESH_INDEX_CAPACITY]i32
    index_count: int = 0

    // Side walls: two triangles per silhouette edge, wound so the normal faces
    // the open basin. The lo ring sits at zMin, the hi ring at zMax.
    for i in 0 ..< GEAR_POINT_COUNT {
        j: int = (i + 1) % GEAR_POINT_COUNT
        a_lo: i32 = i32(2 * i)
        a_hi: i32 = i32(2 * i + 1)
        b_lo: i32 = i32(2 * j)
        b_hi: i32 = i32(2 * j + 1)

        indices[index_count + 0] = a_lo
        indices[index_count + 1] = b_lo
        indices[index_count + 2] = b_hi

        indices[index_count + 3] = a_lo
        indices[index_count + 4] = b_hi
        indices[index_count + 5] = a_hi
        index_count += 6
    }

    // End caps close the prism into a watertight manifold with no boundary edges.
    // The non convex silhouette is triangulated with earcut, then each triangle is
    // wound so the cap normal points out of the solid: the zMin cap faces -z and
    // the zMax cap faces +z. The two ring edges each gain a second owner this way.
    ring: [GEAR_POINT_COUNT][2]f64
    for i in 0 ..< GEAR_POINT_COUNT {
        ring[i] = {f64(points[i].x), f64(points[i].y)}
    }
    nodes: [GEAR_EARCUT_NODES]shared.EarcutNode
    cap: [3 * (GEAR_POINT_COUNT - 2)]u32
    cap_count: int = shared.Earcut(ring[:], nodes[:], cap[:])

    for k := 0; k + 3 <= cap_count; k += 3 {
        r0: int = int(cap[k])
        r1: int = int(cap[k + 1])
        r2: int = int(cap[k + 2])
        gear_lift_push_cap(indices[:], &index_count, points[:], r0, r1, r2, 1, true)  // zMax cap, +z out
        gear_lift_push_cap(indices[:], &index_count, points[:], r0, r1, r2, 0, false) // zMin cap, -z out
    }

    def: b3.MeshDef
    def.vertices = raw_data(vertices[:])
    def.vertexCount = i32(len(vertices))
    def.indices = raw_data(indices[:])
    def.triangleCount = i32(index_count / 3)
    def.identifyEdges = true

    s.mesh = b3.CreateMesh(def, nil, 0)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.customColor = u32(b3.HexColor.DarkSeaGreen)
    material: b3.SurfaceMaterial = shape_def.baseMaterial
    shape_def.materials = &material
    shape_def.materialCount = 1
    _ = b3.CreateMeshShape(ground_id, shape_def, s.mesh, b3.Vec3_one)

    // Back wall: a 0.1 m thick box closing the far side over the full mesh extent.
    lower: b3.Vec2 = points[0]
    upper: b3.Vec2 = points[0]
    for i in 1 ..< GEAR_POINT_COUNT {
        lower.x = min(lower.x, points[i].x)
        lower.y = min(lower.y, points[i].y)
        upper.x = max(upper.x, points[i].x)
        upper.y = max(upper.y, points[i].y)
    }

    wall_half_thick: f32 = 0.05
    wall_center: b3.Vec3 = {0.5 * (lower.x + upper.x), 0.5 * (lower.y + upper.y), -z_max - wall_half_thick}
    wall: b3.BoxHull = b3.MakeOffsetBoxHull(0.5 * (upper.x - lower.x), 0.5 * (upper.y - lower.y), wall_half_thick, wall_center)
    _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
}

// Push one cap triangle, flipping the winding so its z-normal has the wanted sign.
@(private="file")
gear_lift_push_cap :: proc(indices: []i32, index_count: ^int, poly: []b3.Vec2, r0, r1, r2: int, v_offset: int, want_positive_z: bool) {
    cross: f32 = (poly[r1].x - poly[r0].x) * (poly[r2].y - poly[r0].y) - (poly[r1].y - poly[r0].y) * (poly[r2].x - poly[r0].x)
    positive: bool = cross > 0

    v0: i32 = i32(2 * r0 + v_offset)
    v1: i32 = i32(2 * r1 + v_offset)
    v2: i32 = i32(2 * r2 + v_offset)

    indices[index_count^] = v0
    if positive == want_positive_z {
        indices[index_count^ + 1] = v1
        indices[index_count^ + 2] = v2
    } else {
        indices[index_count^ + 1] = v2
        indices[index_count^ + 2] = v1
    }
    index_count^ += 3
}

// A cylinder built directly along z (depth) so it needs no reorientation.
@(private="file")
gear_lift_make_z_cylinder :: proc(radius: f32, z_min: f32, z_max: f32, sides: int) -> ^b3.HullData {
    points: [64]b3.Vec3
    for i in 0 ..< sides {
        angle: f32 = (2 * b3.PI * f32(i)) / f32(sides)
        c: f32 = math.cos(angle)
        s: f32 = math.sin(angle)
        points[2 * i + 0] = {radius * c, radius * s, z_min}
        points[2 * i + 1] = {radius * c, radius * s, z_max}
    }

    return b3.CreateHull(raw_data(points[:]), i32(2 * sides), i32(2 * sides))
}

// One gear shaft: a disk and tooth ring at each depth joined by an axle, all on
// one rigid body so the two depth gears share an angle and read as a clean gear.
@(private="file")
gear_lift_build_gear_body :: proc(ctx: ^b3o.SampleContext, position: b3.Pos, tooth_center_radius: f32, disk_near: ^b3.HullData, disk_far: ^b3.HullData, axle: ^b3.HullData) -> b3.BodyId {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = position
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.1
    shape_def.baseMaterial.customColor = u32(b3.HexColor.SaddleBrown)
    _ = b3.CreateHullShape(body_id, shape_def, disk_near)
    _ = b3.CreateHullShape(body_id, shape_def, disk_far)

    shape_def.baseMaterial.customColor = u32(b3.HexColor.SlateGray)
    _ = b3.CreateHullShape(body_id, shape_def, axle)

    gear_lift_add_teeth(body_id, tooth_center_radius, -GEAR_Z)
    gear_lift_add_teeth(body_id, tooth_center_radius, GEAR_Z)

    return body_id
}

// Chain of capsule links hanging from a body down to the gate. Returns the last link.
@(private="file")
gear_lift_create_chain :: proc(ctx: ^b3o.SampleContext, top_body_id: b3.BodyId, attach: b3.Pos) -> b3.BodyId {
    capsule: b3.Capsule = {{0, -LINK_HALF_LENGTH, 0}, {0, LINK_HALF_LENGTH, 0}, LINK_RADIUS}

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.customColor = u32(b3.HexColor.LightSteelBlue)

    joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
    joint_def.maxMotorTorque = 0.05
    joint_def.enableMotor = true
    joint_def.base.drawScale = 0.2

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    position: b3.Pos = {attach.x, attach.y - LINK_HALF_LENGTH, attach.z}

    prev_body_id: b3.BodyId = top_body_id
    for _ in 0 ..< LINK_COUNT {
        body_def.position = position
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(body_id, shape_def, capsule)

        pivot: b3.Pos = {position.x, position.y + LINK_HALF_LENGTH, attach.z}
        joint_def.base.bodyIdA = prev_body_id
        joint_def.base.bodyIdB = body_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(prev_body_id, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(body_id, pivot)
        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)

        position.y -= 2 * LINK_HALF_LENGTH
        prev_body_id = body_id
    }

    return prev_body_id
}

// A single gate box raised by both chains and held upright sliding along y.
@(private="file")
gear_lift_create_door :: proc(ctx: ^b3o.SampleContext, ground_id: b3.BodyId, door_position: b3.Pos, near_link: b3.BodyId, far_link: b3.BodyId) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = door_position
    door_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density *= 0.5
    shape_def.baseMaterial.friction = 0.1
    shape_def.baseMaterial.customColor = b3.MakeDebugColor(.DarkCyan, .debugMaterialMetallic)
    box: b3.BoxHull = b3.MakeBoxHull(0.05, DOOR_HALF_HEIGHT, DOOR_HALF_DEPTH)
    _ = b3.CreateHullShape(door_id, shape_def, &box.base)

    // Hinge the gate to each chain at its depth.
    links: [2]b3.BodyId = {near_link, far_link}
    depths: [2]f32 = {-GEAR_Z, GEAR_Z}
    for i in 0 ..< 2 {
        pivot: b3.Pos = {door_position.x, door_position.y + DOOR_HALF_HEIGHT, depths[i]}
        hinge_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        hinge_def.base.bodyIdA = links[i]
        hinge_def.base.bodyIdB = door_id
        hinge_def.base.localFrameA.p = b3.Body_GetLocalPoint(links[i], pivot)
        hinge_def.base.localFrameB.p = {0, DOOR_HALF_HEIGHT, depths[i]}
        hinge_def.enableMotor = true
        hinge_def.maxMotorTorque = 50
        _ = b3.CreateRevoluteJoint(ctx.world, hinge_def)
    }

    // Prismatic axis is frame A local x, so rotate it onto world y.
    slide_axis: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisX, b3.Vec3_axisY)
    joint_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
    joint_def.base.bodyIdA = ground_id
    joint_def.base.bodyIdB = door_id
    joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, door_position)
    joint_def.base.localFrameA.q = slide_axis
    joint_def.base.localFrameB.p = {0, 0, 0}
    joint_def.base.localFrameB.q = slide_axis
    joint_def.maxMotorForce = 200
    joint_def.enableMotor = true
    joint_def.base.collideConnected = true
    _ = b3.CreatePrismaticJoint(ctx.world, joint_def)
}

// Ring of 16 teeth around the gear rim at depth zCenter, in the body frame. Box3D
// has no rounded hulls, so each tooth tapers tangentially toward the tip to clear
// the meshing teeth the way Box2D's rounded teeth do.
@(private="file")
gear_lift_add_teeth :: proc(body_id: b3.BodyId, center_radius: f32, z_center: f32) {
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.1
    shape_def.baseMaterial.customColor = u32(b3.HexColor.Gray)

    count: int = 16
    delta_angle: f32 = 2 * b3.PI / f32(count)

    hx: f32 = TOOTH_HALF_WIDTH                  // radial half extent
    hz: f32 = GEAR_HALF_DEPTH                   // depth half extent
    base_half: f32 = TOOTH_HALF_HEIGHT          // tangential half width at the base
    tip_half: f32 = TOOTH_HALF_HEIGHT - TOOTH_RADIUS // narrower at the tip

    for i in 0 ..< count {
        q: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, f32(i) * delta_angle)
        center: b3.Vec3 = b3.RotateVector(q, {center_radius, 0, 0})
        center.z = z_center

        // Base at the inner radius, narrower tip at the outer radius.
        local: [8]b3.Vec3 = {
            {-hx, -base_half, -hz}, {-hx, base_half, -hz}, {-hx, base_half, hz}, {-hx, -base_half, hz},
            {hx, -tip_half, -hz}, {hx, tip_half, -hz}, {hx, tip_half, hz}, {hx, -tip_half, hz},
        }

        points: [8]b3.Vec3
        for k in 0 ..< 8 {
            points[k] = center + b3.RotateVector(q, local[k])
        }

        tooth: ^b3.HullData = b3.CreateHull(raw_data(points[:]), 8, 8)
        _ = b3.CreateHullShape(body_id, shape_def, tooth)
        b3.DestroyHull(tooth)
    }
}

@(private="file")
gear_lift_create_debris :: proc(ctx: ^b3o.SampleContext) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.3

    colors: [5]b3.HexColor = {.Gray, .Gainsboro, .LightGray, .LightSlateGray, .DarkGray}

    rock_hull: ^b3.HullData = b3.CreateRock(ROCK_RADIUS)

    x: f32 = -5
    x_count: int = 12
    y_count: int = 10
    for i in 0 ..< x_count {
        y: f32 = 6.5 - 0.25 * f32(i)
        for _ in 0 ..< y_count {
            // Spread the debris across the depth of the stairwell.
            body_def.position = {x, y, b3o.RandomFloatRange(-1.65, 0.35)}
            body_def.rotation = b3o.RandomQuat()
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

            shape_def.baseMaterial.customColor = u32(colors[b3o.RandomIntRange(0, 4)])
            _ = b3.CreateHullShape(body_id, shape_def, rock_hull)

            y += 0.2
        }
        x += 0.3
    }

    b3.DestroyHull(rock_hull)
}

@(private="file")
gear_lift_set_motor_speed :: proc(speed: f32) {
    b3.RevoluteJoint_SetMotorSpeed(gear_sample.driver_id, speed)
    b3.Joint_WakeBodies(gear_sample.driver_id)
}

gear_lift_controls :: proc(ctx: ^b3o.SampleContext) {
    s: ^GearLiftSample = &gear_sample
    ui: ^b3o.Ui = ctx.ui

    if b3o.UiCheckbox(ui, "Motor", &s.enable_motor) {
        b3.RevoluteJoint_EnableMotor(s.driver_id, s.enable_motor)
        b3.Joint_WakeBodies(s.driver_id)
    }

    if b3o.UiSlider(ui, "Max Torque", &s.motor_torque, 0, 100000) {
        b3.RevoluteJoint_SetMaxMotorTorque(s.driver_id, s.motor_torque)
        b3.Joint_WakeBodies(s.driver_id)
    }

    if b3o.UiSlider(ui, "Speed", &s.motor_speed, -0.3, 0.3) {
        gear_lift_set_motor_speed(s.motor_speed)
    }
}
