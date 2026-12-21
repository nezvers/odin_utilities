// Port of DynamicMoverSample of box3d/samples/sample_character.cpp
package box3d_sample_character

import "core:math"
import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"

DM_STATIC_BIT :: u64(0x1)
DM_MOVER_BIT :: u64(0x2)
DM_GEM_BIT :: u64(0x4)
DM_DYNAMIC_BIT :: u64(0x10)
DM_PROJECTILE_BIT :: u64(0x20)
DM_DEBRIS_BIT :: u64(0x40)
DM_ALL_BITS :: ~u64(0)

DM_BALL_CAPACITY :: 50

DM_LAUNCHER_RADIUS :: f32(0.03)
DM_LAUNCHER_BACK :: f32(0.05)
DM_LAUNCHER_FRONT :: f32(0.55)
DM_BALL_RADIUS :: f32(0.1)

DM_PLATFORM_MATERIAL :: u64(7)
DM_PLATFORM_COUNT :: 2
DM_PILLAR_COUNT :: 6
DM_GEM_COUNT :: 17
DM_SWEEPER_CENTER :: b3.Pos{0, 0, -16}
DM_PLATE_CENTER :: b3.Pos{0, 0.05, 26.5}
DM_PLATE_TRAVEL :: f32(0.1)

// The C++ builds a smaller pyramid in a debug build and no skittles
when ODIN_DEBUG {
    DM_PYRAMID_BASE_COUNT :: 20
    DM_SKITTLES :: false
} else {
    DM_PYRAMID_BASE_COUNT :: 100
    DM_SKITTLES :: true
}

@(private = "file")
dm_mover: shared.DynamicMover
@(private = "file")
dm_plate_joint_id: b3.JointId
@(private = "file")
dm_plate_armed: bool
@(private = "file")
dm_platform_ids: [DM_PLATFORM_COUNT]b3.BodyId
@(private = "file")
dm_gem_ids: [DM_GEM_COUNT]b3.BodyId
@(private = "file")
dm_time: f32
@(private = "file")
dm_jump_released: bool
@(private = "file")
dm_draw_probes: bool
@(private = "file")
dm_use_box: bool
@(private = "file")
dm_ball_ids: [DM_BALL_CAPACITY]b3.BodyId
@(private = "file")
dm_ball_index: int
@(private = "file")
dm_ball_speed: f32
@(private = "file")
dm_aiming: bool
@(private = "file")
dm_aim_blend: f32
@(private = "file")
dm_shoot_requested: bool

dynamic_mover_create :: proc(ctx: ^b3o.SampleContext) {
    start_position: b3.Pos = {0, 1.5, 0}

    if !ctx.restart {
        b3o.SetView(ctx, 180, 20, 6, start_position)
    }

    ground_id: b3.BodyId = b3o.AddGroundBox(ctx, 80)

    {
        def: shared.DynamicMoverDef = shared.DefaultDynamicMoverDef()
        def.position = start_position
        def.filter = {DM_MOVER_BIT, DM_ALL_BITS & ~DM_DEBRIS_BIT, 0}
        def.platformMaterialId = DM_PLATFORM_MATERIAL
        def.enableSensorEvents = true
        shared.DynamicMoverInit(&dm_mover)
        shared.DynamicMoverCreate(&dm_mover, ctx.world, &def)
    }

    // Stairs up to the bridge
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        stairs_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.OliveDrab)

        for i in 0 ..< 10 {
            half_height: f32 = 0.1 * f32(i + 1)
            transform: b3.Transform = {{-6, half_height, 3.3 + 0.6 * f32(i)}, b3.Quat_identity}
            box: b3.BoxHull = b3.MakeTransformedBoxHull(1.5, half_height, 0.3, transform)
            _ = b3.CreateHullShape(stairs_id, shape_def, &box.base)
        }
    }

    // Platforms next to the bridge
    tower_ids: [2]b3.BodyId
    for i in 0 ..< 2 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-6 if i == 0 else 6, 1, 11}
        tower_ids[i] = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.SlateGray)
        box: b3.BoxHull = b3.MakeBoxHull(1.5, 1, 2)
        _ = b3.CreateHullShape(tower_ids[i], shape_def, &box.base)
    }

    // Suspension bridge
    {
        plank_count: int = 18
        plank_length: f32 = 9 / f32(plank_count)
        x_base: f32 = -4.5
        y: f32 = 1.95
        z: f32 = 11

        plank_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        plank_shape_def.density = 300
        plank_shape_def.baseMaterial.customColor = u32(b3.HexColor.Burlywood)
        plank: b3.BoxHull = b3.MakeBoxHull(0.5 * plank_length - 0.01, 0.05, 0.75)

        // The hinge is the local z-axis, across the bridge
        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.enableMotor = true
        joint_def.maxMotorTorque = 50

        prev_id: b3.BodyId = tower_ids[0]
        for i in 0 ..< plank_count {
            body_def: b3.BodyDef = b3.DefaultBodyDef()
            body_def.type = .dynamicBody
            body_def.position = {x_base + plank_length * (f32(i) + 0.5), y, z}
            body_def.angularDamping = 0.5
            plank_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(plank_id, plank_shape_def, &plank.base)

            pivot: b3.Pos = {x_base + plank_length * f32(i), y, z}
            joint_def.base.bodyIdA = prev_id
            joint_def.base.bodyIdB = plank_id
            joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(prev_id, pivot)
            joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(plank_id, pivot)
            _ = b3.CreateRevoluteJoint(ctx.world, joint_def)

            prev_id = plank_id
        }

        pivot: b3.Pos = {x_base + plank_length * f32(plank_count), y, z}
        joint_def.base.bodyIdA = prev_id
        joint_def.base.bodyIdB = tower_ids[1]
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(prev_id, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(tower_ids[1], pivot)
        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    // Ramp to bridge.
    add_ramp(ctx, {6, 2, 9}, {6, 0, 3.5}, 1.5, .OliveDrab)

    // Wall
    add_ramp(ctx, {20, 3, -40}, {20, -0.5, -40}, 5, .LightSteelBlue)

    // Ramp
    add_ramp(ctx, {35, 3, -46}, {35, -0.5, -39.5}, 5, .LightSteelBlue)

    // Steep
    add_ramp(ctx, {50, 3, -42.5}, {50, -0.5, -39.5}, 5, .LightSteelBlue)

    // Curb
    add_ramp(ctx, {65, 0.25, -40}, {65, -0.5, -40}, 5, .LightSteelBlue)

    // Ledges
    for i in 0 ..< 2 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {18 if i == 0 else 32, 2, 0}
        ledge_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.DarkSlateGray)
        box: b3.BoxHull = b3.MakeBoxHull(2, 2, 2)
        _ = b3.CreateHullShape(ledge_id, shape_def, &box.base)
    }

    // Moving platforms
    for i in 0 ..< DM_PLATFORM_COUNT {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .kinematicBody
        body_def.position = get_platform_position(i, 0)
        dm_platform_ids[i] = b3.CreateBody(ctx.world, body_def)

        platform_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        platform_shape_def.filter.categoryBits = DM_DYNAMIC_BIT
        platform_shape_def.baseMaterial.userMaterialId = DM_PLATFORM_MATERIAL
        platform_shape_def.baseMaterial.customColor = u32(b3.HexColor.GoldenRod)
        box: b3.BoxHull = b3.MakeBoxHull(1.5, 0.1, 1.5)
        _ = b3.CreateHullShape(dm_platform_ids[i], platform_shape_def, &box.base)
    }

    // Seesaw
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-14, 0.4, 0}
        fulcrum_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.SlateGray)
        fulcrum: b3.BoxHull = b3.MakeBoxHull(0.25, 0.4, 0.75)
        _ = b3.CreateHullShape(fulcrum_id, shape_def, &fulcrum.base)

        body_def.type = .dynamicBody
        body_def.position = {-14, 0.9, 0}
        plank_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        plank_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        plank_shape_def.filter.categoryBits = DM_DYNAMIC_BIT
        plank_shape_def.density = 200
        plank_shape_def.baseMaterial.customColor = u32(b3.HexColor.Burlywood)
        plank: b3.BoxHull = b3.MakeBoxHull(3.5, 0.1, 0.8)
        _ = b3.CreateHullShape(plank_id, plank_shape_def, &plank.base)

        pivot: b3.Pos = {-14, 0.8, 0}
        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = fulcrum_id
        joint_def.base.bodyIdB = plank_id
        joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(fulcrum_id, pivot)
        joint_def.base.localFrameB.p = b3.Body_GetLocalPoint(plank_id, pivot)
        joint_def.enableLimit = true
        joint_def.lowerAngle = -0.3
        joint_def.upperAngle = 0.3
        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    // Large pyramid past the seesaw, standing in the yz plane
    {
        base_count: int = DM_PYRAMID_BASE_COUNT

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody

        box_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        box_shape_def.filter.categoryBits = DM_DYNAMIC_BIT
        box_shape_def.density = 50

        h: f32 = 0.25
        box: b3.BoxHull = b3.MakeCubeHull(h)

        for i in 0 ..< base_count {
            y: f32 = (2 * f32(i) + 1) * h

            for j in i ..< base_count {
                z: f32 = (f32(i) + 1) * h + 2 * f32(j - i) * h - h * f32(base_count)

                body_def.position = {-50, y, z}
                body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                _ = b3.CreateHullShape(body_id, box_shape_def, &box.base)
            }
        }
    }

    // Door
    {
        door_position: b3.Pos = {-10, 1.6, -8}
        door_half_width: f32 = 0.75
        door_half_height: f32 = 1.5

        // The door fits the frame tightly. The joint keeps the two from colliding.
        frame_def: b3.BodyDef = b3.DefaultBodyDef()
        frame_def.position = door_position
        frame_id: b3.BodyId = b3.CreateBody(ctx.world, frame_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.SlateGray)

        frame_half_width: f32 = 0.3
        post_bottom: f32 = -door_position.y
        post_half_height: f32 = 0.5 * (door_half_height - post_bottom)
        post_offset: f32 = door_half_width + frame_half_width

        sides: [2]f32 = {-1, 1}
        for side in sides {
            transform: b3.Transform = {{side * post_offset, post_bottom + post_half_height, 0}, b3.Quat_identity}
            post: b3.BoxHull = b3.MakeTransformedBoxHull(frame_half_width, post_half_height, 0.2, transform)
            _ = b3.CreateHullShape(frame_id, shape_def, &post.base)
        }

        transform: b3.Transform = {{0, door_half_height + frame_half_width, 0}, b3.Quat_identity}
        lintel: b3.BoxHull = b3.MakeTransformedBoxHull(post_offset + frame_half_width, frame_half_width, 0.2, transform)
        _ = b3.CreateHullShape(frame_id, shape_def, &lintel.base)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = door_position
        body_def.gravityScale = 2
        door_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        door_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        door_shape_def.filter.categoryBits = DM_DYNAMIC_BIT
        door_shape_def.density = 100
        door_shape_def.baseMaterial.customColor = u32(b3.HexColor.Peru)
        box: b3.BoxHull = b3.MakeBoxHull(door_half_width, door_half_height, 0.1)
        _ = b3.CreateHullShape(door_id, door_shape_def, &box.base)

        axis_quat: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisY)
        offset: b3.Vec3 = {-door_half_width, 0, 0}

        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = frame_id
        joint_def.base.bodyIdB = door_id
        joint_def.base.localFrameA = {offset, axis_quat}
        joint_def.base.localFrameB = {offset, axis_quat}
        joint_def.enableLimit = true
        joint_def.lowerAngle = b3.DEG_TO_RAD * -90
        joint_def.upperAngle = b3.DEG_TO_RAD * 90
        joint_def.enableSpring = true
        joint_def.hertz = 1
        joint_def.dampingRatio = 0.5
        joint_def.base.drawScale = 2
        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    // Ball pit
    {
        sphere_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        sphere_shape_def.density = 100
        sphere_shape_def.baseMaterial.friction = 0.2
        sphere_shape_def.baseMaterial.customColor = u32(b3.HexColor.LightSeaGreen)
        sphere_shape_def.filter.categoryBits = DM_DYNAMIC_BIT
        sphere: b3.Sphere = {b3.Vec3_zero, 0.35}

        joint_def: b3.WeldJointDef = b3.DefaultWeldJointDef()
        joint_def.linearHertz = 0.5
        joint_def.linearDampingRatio = 0.2
        joint_def.base.bodyIdA = ground_id
        joint_def.base.collideConnected = true

        grid_count: int = 20
        for i in 0 ..< grid_count {
            for j in 0 ..< grid_count {
                position: b3.Pos = {-9.5 + 1 * f32(i), 1.3, 17 + 1 * f32(j)}

                body_def: b3.BodyDef = b3.DefaultBodyDef()
                body_def.type = .dynamicBody
                body_def.position = position
                body_def.gravityScale = 0
                sphere_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                _ = b3.CreateSphereShape(sphere_id, sphere_shape_def, sphere)

                joint_def.base.bodyIdB = sphere_id
                joint_def.base.localFrameA.p = b3.Body_GetLocalPoint(ground_id, position)
                joint_def.base.localFrameB.p = b3.Vec3_zero
                _ = b3.CreateWeldJoint(ctx.world, joint_def)
            }
        }
    }

    // Pressure plate
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = DM_PLATE_CENTER
        plate_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        plate_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        plate_shape_def.density = 20
        plate_shape_def.baseMaterial.customColor = u32(b3.HexColor.FireBrick)
        // Only allow the mover to press this.
        plate_shape_def.filter = {DM_DYNAMIC_BIT, DM_MOVER_BIT, 0}
        plate_shape_def.explosionScale = 0

        plate: b3.BoxHull = b3.MakeBoxHull(1.5, 0.1, 1.5)
        _ = b3.CreateHullShape(plate_id, plate_shape_def, &plate.base)

        // The motor force works like a preloaded spring. The plate holds its own weight but sinks under the mover.
        gravity: f32 = b3.Length(b3.World_GetGravity(ctx.world))
        plate_weight: f32 = gravity * b3.Body_GetMass(plate_id)
        mover_weight: f32 = dm_mover.gravityScale * gravity * b3.Body_GetMass(shared.DynamicMoverGetBodyId(&dm_mover))

        // The prismatic axis is the local x-axis, so turn it upright
        upright: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.5 * b3.PI)

        joint_def: b3.PrismaticJointDef = b3.DefaultPrismaticJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = plate_id
        joint_def.base.localFrameA = {b3.Body_GetLocalPoint(ground_id, DM_PLATE_CENTER), upright}
        joint_def.base.localFrameB = {b3.Vec3_zero, upright}
        joint_def.enableLimit = true
        joint_def.lowerTranslation = -DM_PLATE_TRAVEL
        joint_def.upperTranslation = 0
        joint_def.enableMotor = true
        joint_def.motorSpeed = 0.5
        joint_def.maxMotorForce = plate_weight + 0.5 * mover_weight
        dm_plate_joint_id = b3.CreatePrismaticJoint(ctx.world, joint_def)
        dm_plate_armed = true
    }

    // Skittles
    when DM_SKITTLES {
      {
        box_shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        // Debris doesn't collide with the mover or other debris.
        box_shape_def.filter.categoryBits = DM_DEBRIS_BIT
        box_shape_def.filter.maskBits = DM_DEBRIS_BIT | DM_PROJECTILE_BIT | DM_DYNAMIC_BIT | DM_STATIC_BIT
        box_shape_def.density = 100
        box_shape_def.explosionScale = 0.05

        colors: [5]b3.HexColor = {.Crimson, .DarkOrange, .Gold, .LimeGreen, .RebeccaPurple}

        SIDES :: 6
        radius: f32 = 0.1
        half_height: f32 = 0.05
        bulge: f32 = 1.3
        points: [3 * SIDES]b3.Vec3
        for i in 0 ..< SIDES {
            cs: b3.CosSin = b3.ComputeCosSin(2 * b3.PI * f32(i) / SIDES)
            rim: b3.Vec3 = {radius * cs.cosine, 0, radius * cs.sine}
            points[3 * i + 0] = {rim.x, -half_height, rim.z}
            points[3 * i + 1] = {bulge * rim.x, 0, bulge * rim.z}
            points[3 * i + 2] = {rim.x, half_height, rim.z}
        }

        skittle: ^b3.HullData = b3.CreateHull(raw_data(points[:]), 3 * SIDES, 3 * SIDES)

        grid_count: int = 32
        layer_count: int = 3
        spacing: f32 = 0.5
        offset: f32 = -0.5 * spacing * f32(grid_count - 1)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.isAwake = false

        for layer in 0 ..< layer_count {
            for i in 0 ..< grid_count {
                for j in 0 ..< grid_count {
                    body_def.position = {
                        DM_PLATE_CENTER.x + offset + spacing * f32(i),
                        8 + spacing * f32(layer),
                        DM_PLATE_CENTER.z + offset + spacing * f32(j),
                    }
                    box_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                    box_shape_def.baseMaterial.customColor = u32(colors[(i + 3 * j) % 5])
                    _ = b3.CreateHullShape(box_id, box_shape_def, skittle)
                }
            }
        }

        b3.DestroyHull(skittle)
      }
    }

    // Big sphere
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {6, 1, -6}
        ball_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        ball_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        ball_shape_def.filter.categoryBits = DM_DYNAMIC_BIT
        ball_shape_def.density = 30
        ball_shape_def.baseMaterial.rollingResistance = 0.05
        ball_shape_def.baseMaterial.customColor = u32(b3.HexColor.Tomato)
        sphere: b3.Sphere = {b3.Vec3_zero, 1}
        _ = b3.CreateSphereShape(ball_id, ball_shape_def, sphere)
    }

    // Sweeper
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = DM_SWEEPER_CENTER
        sweeper_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.filter.categoryBits = DM_DYNAMIC_BIT
        shape_def.baseMaterial.customColor = u32(b3.HexColor.Crimson)

        post: b3.BoxHull = b3.MakeTransformedBoxHull(0.3, 0.6, 0.3, {{0, 0.6, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(sweeper_id, shape_def, &post.base)

        arm_x: b3.BoxHull = b3.MakeTransformedBoxHull(5, 0.25, 0.1, {{0, 1, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(sweeper_id, shape_def, &arm_x.base)

        arm_z: b3.BoxHull = b3.MakeTransformedBoxHull(0.1, 0.25, 5, {{0, 1, 0}, b3.Quat_identity})
        _ = b3.CreateHullShape(sweeper_id, shape_def, &arm_z.base)

        upright: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -0.5 * b3.PI)

        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = ground_id
        joint_def.base.bodyIdB = sweeper_id
        joint_def.base.localFrameA = {b3.Body_GetLocalPoint(ground_id, DM_SWEEPER_CENTER), upright}
        joint_def.base.localFrameB = {b3.Vec3_zero, upright}
        joint_def.enableMotor = true
        joint_def.motorSpeed = 1
        joint_def.maxMotorTorque = 3000

        _ = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }

    // Jump puzzle
    for i in 0 ..< DM_PILLAR_COUNT {
        top: b3.Pos = get_pillar_top(i)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {top.x, 0, top.z}
        pillar_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.customColor = u32(b3.HexColor.MediumPurple)
        pillar: ^b3.HullData = b3.CreateCylinder(top.y, 0.75, 0, 12)
        _ = b3.CreateHullShape(pillar_id, shape_def, pillar)
        b3.DestroyHull(pillar)
    }

    spawn_gems(ctx)

    ctx.third_person = true

    dm_jump_released = true
    dm_draw_probes = true
    dm_use_box = false

    for &id in dm_ball_ids {
        id = b3.nullBodyId
    }

    dm_ball_index = 0
    dm_ball_speed = 50
    dm_aiming = false
    dm_aim_blend = 0
    dm_shoot_requested = false

    dm_time = 0
}

dynamic_mover_destroy :: proc(ctx: ^b3o.SampleContext) {
    ctx.third_person = false
}

@(private = "file")
add_ramp :: proc(ctx: ^b3o.SampleContext, high: b3.Vec3, low: b3.Vec3, half_width: f32, color: b3.HexColor) {
    axis: b3.Vec3 = high - low
    length: f32 = b3.Length(axis)
    axis = (1 / length) * axis

    rotation: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, axis)
    normal: b3.Vec3 = b3.RotateVector(rotation, b3.Vec3_axisY)

    half_thickness: f32 = 0.1
    center: b3.Vec3 = b3.Lerp(low, high, 0.5) + (-half_thickness) * normal

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ramp_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.customColor = u32(color)
    box: b3.BoxHull = b3.MakeTransformedBoxHull(half_width, half_thickness, 0.5 * length, {center, rotation})
    _ = b3.CreateHullShape(ramp_id, shape_def, &box.base)
}

@(private = "file")
get_platform_position :: proc(index: int, time: f32) -> b3.Pos {
    if index == 0 {
        // Vertical
        y: f32 = 1.95 - 1.95 * math.cos(0.6 * time)
        return {14, y, 0}
    }

    // Horizontal
    x: f32 = 25 - 3.5 * math.cos(0.5 * time)
    return {x, 3.9, 0}
}

@(private = "file")
get_pillar_top :: proc(index: int) -> b3.Pos {
    return {-20, 0.5 + 0.6 * f32(index), -3 - 5 * f32(index)}
}

@(private = "file")
spawn_gems :: proc(ctx: ^b3o.SampleContext) {
    positions: [DM_GEM_COUNT]b3.Pos = {
        {0, 1.2, 5}, {-6, 2.2, 6}, {-6, 3.2, 11},
        {0, 3.2, 11}, {6, 3.2, 11}, {6, 2.2, 6},
        {18, 5.2, 0}, {25, 5.2, 0}, {32, 5.2, 0},
        {-17, 2.2, 0}, {-10, 4.4, -8}, {6, 1.2, -9.5},
        {3, 1.2, -16}, {-3, 1.2, -16}, {0, 1.2, -19},
        {0, 1.2, -13}, {-20, 0, 0},
    }

    positions[DM_GEM_COUNT - 1] = get_pillar_top(DM_PILLAR_COUNT - 1)
    positions[DM_GEM_COUNT - 1].y += 1.2

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.isSensor = true
    shape_def.enableSensorEvents = true
    shape_def.filter = {DM_GEM_BIT, DM_MOVER_BIT, 0}
    shape_def.baseMaterial.customColor = u32(b3.HexColor.Gold)

    tilt: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Normalize({1, 0, -1}), 0.9553)
    gem: b3.BoxHull = b3.MakeTransformedBoxHull(0.2, 0.2, 0.2, {b3.Vec3_zero, tilt})

    for i in 0 ..< DM_GEM_COUNT {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .kinematicBody
        body_def.position = positions[i]
        body_def.angularVelocity = {0, 2, 0}
        dm_gem_ids[i] = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(dm_gem_ids[i], shape_def, &gem.base)
    }
}

@(private = "file")
update_pressure_plate :: proc(ctx: ^b3o.SampleContext) {
    translation: f32 = b3.PrismaticJoint_GetTranslation(dm_plate_joint_id)

    if dm_plate_armed && translation < -DM_PLATE_TRAVEL + 0.01 {
        def: b3.ExplosionDef = b3.DefaultExplosionDef()
        def.position = b3.OffsetPos(DM_PLATE_CENTER, b3.Vec3{0, -0.1, 0})
        def.radius = 10
        def.falloff = 10
        def.impulsePerArea = 3000
        b3.World_Explode(ctx.world, def)

        shared.DynamicMoverLaunch(&dm_mover)
        dm_plate_armed = false
    } else if !dm_plate_armed && translation > -0.01 {
        dm_plate_armed = true
    }
}

@(private = "file")
collect_gems :: proc(ctx: ^b3o.SampleContext) {
    events: b3.SensorEvents = b3.World_GetSensorEvents(ctx.world)
    for i in 0 ..< int(events.beginCount) {
        event: b3.SensorBeginTouchEvent = events.beginEvents[i]
        if !b3.Shape_IsValid(event.visitorShapeId) || !b3.Shape_IsValid(event.sensorShapeId) {
            continue
        }

        visitor_id: b3.BodyId = b3.Shape_GetBody(event.visitorShapeId)
        if !b3.ID_EQUALS(visitor_id, shared.DynamicMoverGetBodyId(&dm_mover)) {
            continue
        }

        gem_id: b3.BodyId = b3.Shape_GetBody(event.sensorShapeId)
        for &id in dm_gem_ids {
            if b3.ID_EQUALS(id, gem_id) {
                b3.DestroyBody(id)
                id = b3.nullBodyId
                break
            }
        }
    }
}

@(private = "file")
swap_mover_shape :: proc() {
    body_id: b3.BodyId = shared.DynamicMoverGetBodyId(&dm_mover)

    shape_id: b3.ShapeId
    _ = b3.Body_GetShapes(body_id, &shape_id, 1)
    density: f32 = b3.Shape_GetDensity(shape_id)
    b3.DestroyShape(shape_id, false)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0
    shape_def.baseMaterial.restitution = 0
    shape_def.filter = {DM_MOVER_BIT, DM_ALL_BITS, 0}
    shape_def.enableSensorEvents = true

    capsule: b3.Capsule = dm_mover.capsule
    if dm_use_box {
        r: f32 = capsule.radius
        hy: f32 = 0.5 * b3.Length(capsule.center2 - capsule.center1) + r
        c: b3.Vec3 = b3.Lerp(capsule.center1, capsule.center2, 0.5)
        box: b3.BoxHull = b3.MakeOffsetBoxHull(r, hy, r, c)
        shape_def.density = density
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    } else {
        shape_def.density = density
        _ = b3.CreateCapsuleShape(body_id, shape_def, capsule)
    }
}

@(private = "file")
Aim :: struct {
    shoulder: b3.Pos,
    muzzle: b3.Pos,
    direction: b3.Vec3,
    right: b3.Vec3,
    velocity: b3.Vec3,
}

@(private = "file")
compute_aim :: proc(ctx: ^b3o.SampleContext) -> Aim {
    capsule: b3.Capsule = dm_mover.capsule

    right: b3.Vec3 = ctx.camera.right
    right.y = 0
    right = b3.Normalize(right)

    aim: Aim
    aim.right = right

    shoulder_offset: b3.Vec3 = capsule.center2 + (capsule.radius + DM_LAUNCHER_RADIUS) * right
    aim.shoulder = b3.Body_GetPosition(shared.DynamicMoverGetBodyId(&dm_mover)) + shoulder_offset
    aim.direction = -ctx.camera.forward
    aim.muzzle = aim.shoulder + (DM_LAUNCHER_FRONT + DM_LAUNCHER_RADIUS) * aim.direction
    aim.velocity = dm_ball_speed * aim.direction

    return aim
}

@(private = "file")
shoot_ball :: proc(ctx: ^b3o.SampleContext, aim: Aim, lead_time: f32) {
    ball_id: ^b3.BodyId = &dm_ball_ids[dm_ball_index]
    if b3.Body_IsValid(ball_id^) {
        b3.DestroyBody(ball_id^)
    }

    // Back up the spawn point so we see it drawn at the muzzle.
    back_distance: f32 = min(dm_ball_speed * lead_time, DM_LAUNCHER_FRONT + DM_LAUNCHER_RADIUS)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = aim.muzzle - back_distance * aim.direction
    body_def.linearVelocity = aim.velocity

    // This is good use case for the bullet setting because this is a fast projectile.
    body_def.isBullet = true
    body_def.name = "ball"
    ball_id^ = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 4000
    shape_def.baseMaterial.friction = 0.2
    shape_def.baseMaterial.restitution = 0.5
    shape_def.baseMaterial.rollingResistance = 0.1
    shape_def.baseMaterial.customColor = u32(b3.HexColor.OrangeRed)
    shape_def.filter = {DM_PROJECTILE_BIT, DM_ALL_BITS & ~DM_MOVER_BIT, 0}
    sphere: b3.Sphere = {b3.Vec3_zero, DM_BALL_RADIUS}
    _ = b3.CreateSphereShape(ball_id^, shape_def, sphere)

    dm_ball_index = (dm_ball_index + 1) % DM_BALL_CAPACITY
}

// not ported: the launcher is a mesh drawn with AppendMesh in the C++; here it is a dim capsule along the barrel
@(private = "file")
draw_weapon :: proc(aim: Aim) {
    back: b3.Pos = aim.shoulder - DM_LAUNCHER_BACK * aim.direction
    front: b3.Pos = aim.shoulder + (DM_LAUNCHER_FRONT + DM_LAUNCHER_RADIUS) * aim.direction
    capsule: b3.Capsule = {back, front, DM_LAUNCHER_RADIUS}
    b3o.DrawSolidCapsule({b3.Pos_zero, b3.Quat_identity}, capsule, b3o.MakeColor(.DimGray))
}

// Pull the boom in when the view to the mover is blocked
@(private = "file")
follow_mover :: proc(ctx: ^b3o.SampleContext, position: b3.Pos) {
    camera: ^b3o.Camera = &ctx.camera
    if !ctx.third_person {
        dm_aiming = false
        dm_aim_blend = 0
        // not ported: SetBodyAlpha (the framework has no per body fade)
        return
    }

    // Frame time so the blend still runs while paused (the host runs at 60 frames a second)
    blend_time: f32 = 0.2
    blend_step: f32 = (1.0 / 60) / blend_time
    dm_aim_blend = clamp(dm_aim_blend + (blend_step if dm_aiming else -blend_step), 0, 1)
    blend: f32 = dm_aim_blend * dm_aim_blend * (3 - 2 * dm_aim_blend)

    // The wheel zoom stays in the camera radius, aiming only overrides it for this frame
    saved_radius: f32 = camera.radius
    aim_radius: f32 = min(saved_radius, 0.8)
    camera.radius = saved_radius + blend * (aim_radius - saved_radius)

    camera.pivot = position
    b3o.CameraUpdate(camera)

    // Over the shoulder so the mover and launcher sit low and left of the crosshair
    if blend > 0 {
        shoulder: b3.Vec3 = 0.75 * b3.Vec3_axisY + 0.6 * camera.right
        camera.pivot = position + blend * shoulder
        b3o.CameraUpdate(camera)
    }

    translation: b3.Vec3 = b3.SubPos(camera.eye, position)
    distance: f32 = b3.Length(translation)
    if distance > 0.01 {
        filter: b3.QueryFilter = {DM_STATIC_BIT, DM_STATIC_BIT, 0, "camera"}
        result: b3.RayResult = b3.World_CastRayClosest(ctx.world, position, translation, filter)
        if result.hit {
            camera.radius = max(0.1, result.fraction * distance - 0.15)
            b3o.CameraUpdate(camera)
        }
    }

    camera.radius = saved_radius
}

dynamic_mover_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .T {
        b3o.ToggleThirdPerson(ctx)
    }

    // Align movement for video
    if key == .K {
        quarter_turn: f32 = 0.5 * b3.PI
        ctx.camera.yaw = quarter_turn * math.round(ctx.camera.yaw / quarter_turn)
        ctx.camera.pitch = 15 * b3.DEG_TO_RAD
        b3o.CameraUpdate(&ctx.camera)

        body_id: b3.BodyId = shared.DynamicMoverGetBodyId(&dm_mover)
        position: b3.Pos = b3.Body_GetPosition(body_id)
        position.x = math.round(position.x)
        position.z = math.round(position.z)
        b3.Body_SetTransform(body_id, position, b3.Body_GetRotation(body_id))
        b3.Body_SetLinearVelocity(body_id, b3.Vec3_zero)
    }
}

dynamic_mover_controls :: proc(ctx: ^b3o.SampleContext) {
    third_person: bool = ctx.third_person
    if b3o.UiCheckbox(ctx.ui, "Third Person (T)", &third_person) {
        b3o.ToggleThirdPerson(ctx)
    }

    _ = b3o.UiCheckbox(ctx.ui, "Skirt Pogo", &dm_mover.enableSkirtPogo)
    _ = b3o.UiCheckbox(ctx.ui, "Draw Probes", &dm_draw_probes)

    if b3o.UiCheckbox(ctx.ui, "Box Mover", &dm_use_box) {
        swap_mover_shape()
    }

    b3o.UiSpace(ctx.ui)

    _ = b3o.UiSlider(ctx.ui, "Jump Speed", &dm_mover.jumpSpeed, 0, 20)
    _ = b3o.UiSlider(ctx.ui, "Max Speed", &dm_mover.maxSpeed, 0, 20)
    _ = b3o.UiSlider(ctx.ui, "Accelerate", &dm_mover.accelerate, 0, 100)
    _ = b3o.UiSlider(ctx.ui, "Friction", &dm_mover.friction, 0, 20)
    _ = b3o.UiSlider(ctx.ui, "Air Steer", &dm_mover.airSteer, 0, 1)

    gravity_scale: f32 = dm_mover.gravityScale
    if b3o.UiSlider(ctx.ui, "Gravity Scale", &gravity_scale, 0, 4) {
        shared.DynamicMoverSetGravityScale(&dm_mover, gravity_scale)
    }

    _ = b3o.UiSlider(ctx.ui, "Pogo Hertz", &dm_mover.pogoHertz, 0, 30)
    _ = b3o.UiSlider(ctx.ui, "Pogo Damping", &dm_mover.pogoDampingRatio, 0, 4)
    _ = b3o.UiSlider(ctx.ui, "Ground Force", &dm_mover.maxGroundForce, 0, 20000)

    b3o.UiSpace(ctx.ui)

    _ = b3o.UiSlider(ctx.ui, "Ball Speed", &dm_ball_speed, 10, 200)
}

// The C++ Step() runs code on both sides of Sample::Step(), so this sample steps the world itself (SampleStep)
dynamic_mover_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // The mouse callbacks of the host are not called in third person, where the buttons aim (right) and shoot (left)
    if ctx.third_person {
        if ctx.input.mouse_pressed[.RIGHT] {
            dm_aiming = true
        } else if ctx.input.mouse_pressed[.LEFT] && dm_aiming {
            dm_shoot_requested = true
        }
    }
    if ctx.input.mouse_released[.RIGHT] {
        dm_aiming = false
    }

    pause: bool = ctx.pause && ctx.single_step == 0
    time_step: f32 = 1 / ctx.hertz if ctx.hertz > 0 else 0

    if !pause && time_step > 0 {
        dm_time += time_step

        for i in 0 ..< DM_PLATFORM_COUNT {
            target: b3.WorldTransform = {get_platform_position(i, dm_time), b3.Quat_identity}
            b3.Body_SetTargetTransform(dm_platform_ids[i], target, time_step, true)
        }

        input: b3o.MoverInput = b3o.GetMoverInput(ctx)

        // Jumping again needs a fresh press
        if input.jump {
            if dm_jump_released && shared.DynamicMoverJump(&dm_mover) {
                dm_jump_released = false
            }
        } else {
            dm_jump_released = true
        }

        speed_scale: f32 = 1
        if input.walk || dm_aiming {
            speed_scale = 0.25
        } else if input.sprint {
            speed_scale = 1.5
        }
        shared.DynamicMoverUpdate(&dm_mover, time_step, input.forward, input.right, input.throttle, speed_scale)
    }

    // The base step draws the world, so the camera has to be placed before it. Otherwise the world renders from the previous eye and the overlay from
    // the new one.
    follow_mover(ctx, b3.Body_GetPosition(shared.DynamicMoverGetBodyId(&dm_mover)))

    // Shoot before the step so the ball is in the world when it is drawn
    if dm_aiming && dm_shoot_requested {
        lead_time: f32 = time_step if !pause else 0
        shoot_ball(ctx, compute_aim(ctx), lead_time)
    }

    dm_shoot_requested = false

    b3o.SampleStep(ctx)

    if ctx.did_step {
        collect_gems(ctx)
        update_pressure_plate(ctx)
    }

    if dm_draw_probes {
        shared.DynamicMoverDraw(&dm_mover)
    }

    if dm_aiming {
        draw_weapon(compute_aim(ctx))
    }

    b3o.DrawTextLine(ctx, "WASD = move, Space = jump, Shift = sprint, Ctrl = walk")
    b3o.DrawTextLine(ctx, "T = camera, RMB = aim, LMB = shoot")

    normal_y: f32 = dm_mover.castResult.normal.y if dm_mover.castResult.hit else 0
    b3o.DrawTextLine(ctx, "on ground %d, walkable %d, normal y %.2f", int(dm_mover.onGround), int(dm_mover.walkable), normal_y)
    b3o.DrawTextLine(ctx, "pogo length %.2f / %.2f", dm_mover.pogoLength, dm_mover.pogoRestLength)

    b3o.DrawTextLine(ctx, "time sliding %.2f", dm_mover.timeSliding)
}
