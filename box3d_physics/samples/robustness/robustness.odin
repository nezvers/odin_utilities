// Port of box3d/samples/sample_robustness.cpp
package box3d_sample_robustness

import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_robustness :: proc "contextless" () {
    b3o.RegisterSample({category = "Robustness", name = "HighMassRatio1", create = high_mass_ratio_create})
    b3o.RegisterSample({category = "Robustness", name = "Tiny Pyramid", create = tiny_pyramid_create, render = tiny_pyramid_render})
    b3o.RegisterSample({category = "Robustness", name = "Overlap Recovery", create = overlap_create, controls = overlap_controls})
    b3o.RegisterSample({category = "Robustness", name = "Overflow Color Pile", create = overflow_create, render = overflow_render})
    b3o.RegisterSample({category = "Robustness", name = "Hinge Joint Motors", create = hinge_create, render = hinge_render, controls = hinge_controls})
    b3o.RegisterSample({category = "Robustness", name = "Bricard Linkage", create = bricard_create, render = bricard_render})
}

// ------------------------------------------------------------------------------------------------
// HighMassRatio1: pyramid with heavy box on top
// ------------------------------------------------------------------------------------------------

high_mass_ratio_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 15, 70, b3.Vec3_zero)
    }
    b3o.AddGroundBox(ctx, 50)

    extent: f32 = 1
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    box: b3.BoxHull = b3.MakeBoxHull(extent, extent, extent)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    for j in 0 ..< 3 {
        count: int = 10
        offset: f32 = -20 * extent + 2 * (f32(count) + 1) * extent * f32(j)
        y: f32 = extent
        for count > 0 {
            for i in 0 ..< count {
                coeff: f32 = f32(i) - 0.5 * f32(count)

                yy: f32 = y + 2 if count == 1 else y
                body_def.position = {2 * coeff * extent + offset, yy, 0}
                body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

                shape_def.density = (f32(j) + 1) * 100 if count == 1 else 1
                _ = b3.CreateHullShape(body_id, shape_def, &box.base)
            }
            count -= 1
            y += 2 * extent
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Tiny Pyramid: 5cm boxes, the AABB margin and linear slop are close to the shape size
// ------------------------------------------------------------------------------------------------

@(private = "file")
tiny_extent: f32

tiny_pyramid_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -30, 20, 10, {0, 0.5, 0})
    }
    b3o.AddGroundBox(ctx, 20)

    tiny_extent = 0.025
    base_count: int = 30

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(tiny_extent, tiny_extent, tiny_extent)

    for i in 0 ..< base_count {
        y: f32 = (2 * f32(i) + 1) * tiny_extent
        for j in i ..< base_count {
            x: f32 = (f32(i) + 1) * tiny_extent + 2 * f32(j - i) * tiny_extent - f32(base_count) * tiny_extent
            body_def.position = {x, y, 0}
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, &box.base)
        }
    }
}

tiny_pyramid_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "%.1fcm boxes", 200 * tiny_extent)
}

// ------------------------------------------------------------------------------------------------
// Overlap Recovery
// ------------------------------------------------------------------------------------------------

OVERLAP_MAX_BASE :: 10
OVERLAP_MAX_BODIES :: OVERLAP_MAX_BASE * (OVERLAP_MAX_BASE + 1) / 2

@(private = "file")
overlap_body_ids: [OVERLAP_MAX_BODIES]b3.BodyId
@(private = "file")
overlap_body_count: int
@(private = "file")
overlap_base_count: i32
@(private = "file")
overlap_overlap, overlap_extent, overlap_speed, overlap_hertz, overlap_damping_ratio: f32

overlap_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 20, 15, b3.Vec3_zero)
    }

    overlap_body_ids = {}
    overlap_body_count = 0
    overlap_base_count = 4
    overlap_overlap = 0.25
    overlap_extent = 0.5
    overlap_speed = 3
    overlap_hertz = 30
    overlap_damping_ratio = 10

    b3o.AddGroundBox(ctx, 20)
    overlap_create_scene(ctx)
}

@(private = "file")
overlap_create_scene :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< overlap_body_count {
        b3.DestroyBody(overlap_body_ids[i])
    }

    b3.World_SetContactTuning(ctx.world, overlap_hertz, overlap_damping_ratio, overlap_speed)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    box: b3.BoxHull = b3.MakeBoxHull(overlap_extent, overlap_extent, overlap_extent)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1

    base_count: int = int(overlap_base_count)
    overlap_body_count = base_count * (base_count + 1) / 2

    body_index: int = 0
    fraction: f32 = 1 - overlap_overlap
    y: f32 = overlap_extent
    for i in 0 ..< base_count {
        x: f32 = fraction * overlap_extent * f32(i - base_count)
        for _ in i ..< base_count {
            body_def.position = {x, y, 0}
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, &box.base)

            overlap_body_ids[body_index] = body_id
            body_index += 1

            x += 2 * fraction * overlap_extent
        }
        y += 2 * fraction * overlap_extent
    }

    assert(body_index == overlap_body_count)
}

overlap_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    changed: bool = false
    changed = changed || b3o.UiSlider(ui, "Extent", &overlap_extent, 0.1, 1)
    changed = changed || b3o.UiSliderInt(ui, "Base Count", &overlap_base_count, 1, OVERLAP_MAX_BASE)
    changed = changed || b3o.UiSlider(ui, "Overlap", &overlap_overlap, 0, 1)
    changed = changed || b3o.UiSlider(ui, "Speed", &overlap_speed, 0, 10)
    changed = changed || b3o.UiSlider(ui, "Hertz", &overlap_hertz, 0, 240)
    changed = changed || b3o.UiSlider(ui, "Damping Ratio", &overlap_damping_ratio, 0, 20)
    changed = changed || b3o.UiButton(ui, "Reset Scene")

    if changed {
        overlap_create_scene(ctx)
    }
}

// ------------------------------------------------------------------------------------------------
// Overflow Color Pile: forces a constraint graph color overflow
// ------------------------------------------------------------------------------------------------

@(private = "file")
overflow_data: shared.OverflowColorPileData

overflow_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 35, 15, b3.Vec3_zero)
    }

    overflow_data = shared.CreateOverflowColorPile(ctx.world)
    // not ported: SetGroundShape (selection highlight of the ground shape)
}

overflow_render :: proc(ctx: ^b3o.SampleContext) {
    counters: b3.Counters = b3.World_GetCounters(ctx.world)
    overflow_contacts: i32 = counters.colorCounts[b3.GRAPH_COLOR_COUNT - 1]

    b3o.DrawTextLine(ctx, "neighbors = %d", overflow_data.neighbor_count)
    b3o.DrawTextLine(ctx, "overflow contacts = %d", overflow_contacts)
    b3o.DrawTextLine(ctx, "total contacts = %d", counters.contactCount)
}

// ------------------------------------------------------------------------------------------------
// Hinge Joint Motors: from APE, following HingeJointMotors in PEEL. Zero gravity, each box 50% longer than the previous
// ------------------------------------------------------------------------------------------------

HINGE_MAX_COUNT :: 10

@(private = "file")
hinge_ground_id: b3.BodyId
@(private = "file")
hinge_body_ids: [HINGE_MAX_COUNT]b3.BodyId
@(private = "file")
hinge_joint_ids: [HINGE_MAX_COUNT]b3.JointId
@(private = "file")
hinge_count: i32
@(private = "file")
hinge_motor_speed, hinge_motor_torque: f32

hinge_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 22, 31, {4.5, 1, 13})
        // Using 16 substeps allows a joint stiffness of 240Hz.
        ctx.sub_steps = 16
    }

    b3.World_SetGravity(ctx.world, b3.Vec3_zero)

    hinge_count = 5
    hinge_motor_speed = 1
    hinge_motor_torque = 1000000

    for i in 0 ..< HINGE_MAX_COUNT {
        hinge_body_ids[i] = b3.nullBodyId
        hinge_joint_ids[i] = b3.nullJointId
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 1, 0}
        hinge_ground_id = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        box: b3.BoxHull = b3.MakeBoxHull(1, 1, 1)
        _ = b3.CreateHullShape(hinge_ground_id, shape_def, &box.base)
    }

    hinge_create_chain(ctx)
}

@(private = "file")
hinge_create_chain :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< HINGE_MAX_COUNT {
        if b3.Body_IsValid(hinge_body_ids[i]) {
            b3.DestroyBody(hinge_body_ids[i])
            hinge_body_ids[i] = b3.nullBodyId
        }
        hinge_joint_ids[i] = b3.nullJointId
    }

    axis_quat: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, b3.Vec3_axisX)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    ex: f32 = 1
    ey: f32 = 1
    ez: f32 = 1
    x: f32 = 0
    y: f32 = 1
    z: f32 = 0

    prev_id: b3.BodyId = hinge_ground_id

    for i in 0 ..< int(hinge_count) {
        x += 2 * ex
        z += ez

        anchor_a: b3.Vec3 = {ex, 0, ez}

        ez *= 1.5
        z += ez

        body_def.position = {x, y, z}
        hinge_body_ids[i] = b3.CreateBody(ctx.world, body_def)

        // PEEL assigns mass i + 1
        shape_def.density = 100 * (f32(i) + 1) / (8 * ex * ey * ez)
        box: b3.BoxHull = b3.MakeBoxHull(ex, ey, ez)
        _ = b3.CreateHullShape(hinge_body_ids[i], shape_def, &box.base)

        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = prev_id
        joint_def.base.bodyIdB = hinge_body_ids[i]
        joint_def.base.localFrameA.p = anchor_a
        joint_def.base.localFrameA.q = axis_quat
        joint_def.base.localFrameB.p = {-ex, 0, -ez}
        joint_def.base.localFrameB.q = axis_quat
        joint_def.base.drawScale = 2

        // Make it stiffer. Internally this is clamped to maintain stability. By using 16 sub-steps at 60Hz this is not clamped:
        // final_hz = min(hz, 0.25 * subStepCount / timeStep) = min(240, 0.25 * 16 * 60) = 240
        joint_def.base.constraintHertz = 240

        joint_def.enableMotor = true
        joint_def.maxMotorTorque = hinge_motor_torque
        joint_def.motorSpeed = hinge_motor_speed
        hinge_joint_ids[i] = b3.CreateRevoluteJoint(ctx.world, joint_def)

        prev_id = hinge_body_ids[i]
    }
}

hinge_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    if b3o.UiSliderInt(ui, "Count", &hinge_count, 1, HINGE_MAX_COUNT) {
        hinge_create_chain(ctx)
    }

    changed: bool = false
    changed = b3o.UiSlider(ui, "Speed", &hinge_motor_speed, -5, 5) || changed
    changed = b3o.UiSlider(ui, "Torque", &hinge_motor_torque, 0, 10000000) || changed

    if changed {
        for i in 0 ..< int(hinge_count) {
            b3.RevoluteJoint_SetMotorSpeed(hinge_joint_ids[i], hinge_motor_speed)
            b3.RevoluteJoint_SetMaxMotorTorque(hinge_joint_ids[i], hinge_motor_torque)
            b3.Joint_WakeBodies(hinge_joint_ids[i])
        }
    }

    if b3o.UiButton(ui, "Reset") {
        hinge_create_chain(ctx)
    }
}

hinge_render :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< int(hinge_count) {
        w: b3.Vec3 = b3.Body_GetAngularVelocity(hinge_body_ids[i])
        b3o.DrawTextLine(ctx, "w%d = (%.2f, %.2f, %.2f)", i, w.x, w.y, w.z)
    }
}

// ------------------------------------------------------------------------------------------------
// Bricard Linkage: six bars in a closed loop joined by six hinges (redundant constraints), one bar is static
// ------------------------------------------------------------------------------------------------

@(private = "file")
bricard_body_ids: [6]b3.BodyId
@(private = "file")
bricard_joint_ids: [6]b3.JointId

bricard_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 35, 25, 12, {0, 3, 0})
        ctx.sub_steps = 16
    }

    bricard_body_ids = {}
    bricard_joint_ids = {}

    b3o.AddGroundBox(ctx, 20)

    a: f32 = 2
    h: f32 = 0.1
    origin: b3.Vec3 = {-0.5 * a, 4, -0.5 * a}

    vertices: [6]b3.Vec3 = {{0, 0, 0}, {a, 0, 0}, {a, a, 0}, {a, a, a}, {0, a, a}, {0, 0, a}}
    axes: [6]b3.Vec3 = {b3.Vec3_axisY, b3.Vec3_axisZ, b3.Vec3_axisX, b3.Vec3_axisY, b3.Vec3_axisZ, b3.Vec3_axisX}

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.filter.groupIndex = -1

    centers: [6]b3.Vec3
    for i in 0 ..< 6 {
        p1: b3.Vec3 = vertices[i]
        p2: b3.Vec3 = vertices[(i + 1) % 6]
        centers[i] = 0.5 * (p1 + p2)

        d: b3.Vec3 = p2 - p1
        extents: b3.Vec3 = {
            0.5 * a + h if d.x != 0 else h,
            0.5 * a + h if d.y != 0 else h,
            0.5 * a + h if d.z != 0 else h,
        }

        body_def.type = .staticBody if i == 0 else .dynamicBody
        body_def.position = origin + centers[i]
        bricard_body_ids[i] = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(extents.x, extents.y, extents.z)
        _ = b3.CreateHullShape(bricard_body_ids[i], shape_def, &box.base)
    }

    // Hinge i sits at vertex i between the bar ending there and the bar starting there
    for i in 0 ..< 6 {
        prev: int = (i + 5) % 6
        q: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisZ, axes[i])

        joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        joint_def.base.bodyIdA = bricard_body_ids[prev]
        joint_def.base.bodyIdB = bricard_body_ids[i]
        joint_def.base.localFrameA.p = vertices[i] - centers[prev]
        joint_def.base.localFrameA.q = q
        joint_def.base.localFrameB.p = vertices[i] - centers[i]
        joint_def.base.localFrameB.q = q
        joint_def.base.drawScale = 0.5
        joint_def.base.constraintHertz = 240
        joint_def.enableMotor = false
        joint_def.maxMotorTorque = 1000
        bricard_joint_ids[i] = b3.CreateRevoluteJoint(ctx.world, joint_def)
    }
}

bricard_render :: proc(ctx: ^b3o.SampleContext) {
    linear: f32 = 0
    angular: f32 = 0
    for i in 0 ..< 6 {
        linear = max(linear, b3.Joint_GetLinearSeparation(bricard_joint_ids[i]))
        angular = max(angular, b3.Joint_GetAngularSeparation(bricard_joint_ids[i]))
    }

    b3o.DrawTextLine(ctx, "angle = %.1f deg", b3.RAD_TO_DEG * b3.RevoluteJoint_GetAngle(bricard_joint_ids[1]))
    b3o.DrawTextLine(ctx, "max separation: linear = %.4f, angular = %.4f", linear, angular)
}
