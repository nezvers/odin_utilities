// Port of box3d/samples/sample_shapes.cpp
package box3d_sample_shapes

import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_shapes :: proc "contextless" () {
    b3o.RegisterSample({category = "Shapes", name = "Inclined Plane", create = inclined_plane_create})
    b3o.RegisterSample({category = "Shapes", name = "Rolling Resistance", create = rolling_resistance_create})
    b3o.RegisterSample({category = "Shapes", name = "High Resistance", create = high_resistance_create})
    b3o.RegisterSample({category = "Shapes", name = "Isotropic Friction", create = isotropic_friction_create})
    b3o.RegisterSample({category = "Shapes", name = "Slide Twist", create = slide_twist_create})
    b3o.RegisterSample({category = "Shapes", name = "Static Invoke", create = static_invoke_create, controls = static_invoke_controls, render = static_invoke_render})
    b3o.RegisterSample({category = "Shapes", name = "Conveyor Belt", create = conveyor_belt_create})
    b3o.RegisterSample({category = "Shapes", name = "Conveyor Mesh", create = conveyor_mesh_create, destroy = conveyor_mesh_destroy, render = conveyor_mesh_render})
    b3o.RegisterSample({category = "Shapes", name = "Wind", create = wind_create, controls = wind_controls, render = wind_render})
    b3o.RegisterSample({category = "Shapes", name = "Wind Drop", create = wind_drop_create, render = wind_drop_render})
    b3o.RegisterSample({category = "Shapes", name = "Wind Flap", create = wind_flap_create, render = wind_flap_render})
    b3o.RegisterSample({category = "Shapes", name = "Buoyancy", create = buoyancy_create, destroy = buoyancy_destroy, controls = buoyancy_controls, step = buoyancy_step, render = buoyancy_render})
    b3o.RegisterSample({category = "Shapes", name = "Single Buoyancy", create = single_buoyancy_create, controls = single_buoyancy_controls, step = single_buoyancy_step, render = single_buoyancy_render})
}

// not ported anywhere in this file: m_stepWhilePaused = false (the host has no such mode) and SetGroundShape (selection highlight)

// ------------------------------------------------------------------------------------------------
// Inclined Plane
// ------------------------------------------------------------------------------------------------

INCLINED_BOX_COUNT :: 5

inclined_plane_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -55, 30, 60, {0, 7.5, 0})
    }

    b3o.AddGroundBox(ctx, 50)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, 7.5, -5}
    body_def.rotation = b3.MakeQuatFromAxisAngle({1, 0, 0}, 40 * b3.DEG_TO_RAD)
    plane_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    plane_box: b3.BoxHull = b3.MakeBoxHull(16, 0.5, 10)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 1
    _ = b3.CreateHullShape(plane_body, shape_def, &plane_box.base)

    box: b3.BoxHull = b3.MakeBoxHull(1, 1, 1)
    body_def.type = .dynamicBody
    for index in 0 ..< INCLINED_BOX_COUNT {
        body_def.position = {-10 + 5 * f32(index), 14.25, -10.6}
        box_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        shape_def.baseMaterial.friction = f32((index + 1) * (index + 1)) * 0.04
        _ = b3.CreateHullShape(box_body, shape_def, &box.base)
    }
}

// ------------------------------------------------------------------------------------------------
// Rolling Resistance
// ------------------------------------------------------------------------------------------------

ROLLING_COUNT :: 5

rolling_resistance_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -140, 17, 60, {0, 7.5, 0})
    }

    b3o.AddGroundBox(ctx, 80)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    body_def.position = {0, 2, -20}
    body_def.rotation = b3.MakeQuatFromAxisAngle({1, 0, 0}, 10 * b3.DEG_TO_RAD)
    plane_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    plane: b3.BoxHull = b3.MakeBoxHull(32, 0.5, 15)
    _ = b3.CreateHullShape(plane_body, shape_def, &plane.base)

    sphere: b3.Sphere = {b3.Vec3_zero, 1}
    body_def.type = .dynamicBody
    for index in 0 ..< ROLLING_COUNT {
        body_def.position = {-25 + 5 * f32(index), 8, -24}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def.baseMaterial.rollingResistance = 0.05 * f32(index)
        _ = b3.CreateSphereShape(body, shape_def, &sphere)
    }

    capsule: b3.Capsule = {{-1, 0, 0}, {1, 0, 0}, 0.5}
    body_def.type = .dynamicBody
    for index in 0 ..< ROLLING_COUNT {
        body_def.position = {2 + 5 * f32(index), 8, -24}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def.baseMaterial.rollingResistance = 0.05 * f32(index)
        _ = b3.CreateCapsuleShape(body, shape_def, &capsule)
    }
}

// ------------------------------------------------------------------------------------------------
// High Resistance
// ------------------------------------------------------------------------------------------------

HIGH_RESISTANCE_COUNT :: 10

high_resistance_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 5, 40, {0, 7.5, 0})
    }

    b3o.AddGroundBox(ctx, 50)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    capsule: b3.Capsule = {{0, -1, 0}, {0, 1, 0}, 0.5}
    body_def.type = .dynamicBody
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, b3.DEG_TO_RAD * 30)
    for index in 0 ..< HIGH_RESISTANCE_COUNT {
        body_def.position = {-22 + 5 * f32(index), 1.5, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def.baseMaterial.rollingResistance = 0.2 * f32(index)
        _ = b3.CreateCapsuleShape(body, shape_def, &capsule)
    }
}

// ------------------------------------------------------------------------------------------------
// Isotropic Friction
// ------------------------------------------------------------------------------------------------

ISOTROPIC_BOX_COUNT :: 32

isotropic_friction_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 150, b3.Pos_zero)
    }

    b3o.AddGroundBox(ctx, 100)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    box: b3.BoxHull = b3.MakeBoxHull(1, 1, 1)
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.6
    for index in 0 ..< ISOTROPIC_BOX_COUNT {
        alpha: f32 = b3.PI / 16 * f32(index)
        cs: b3.CosSin = b3.ComputeCosSin(alpha)
        position: b3.Pos = {15 * cs.cosine, 1, 15 * cs.sine}
        orientation: b3.Quat = b3.MakeQuatFromAxisAngle({0, 1, 0}, -alpha)
        velocity: b3.Vec3 = {25 * cs.cosine, 0, 25 * cs.sine}

        body_def.position = position
        body_def.rotation = orientation
        body_def.linearVelocity = velocity
        box_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(box_body, shape_def, &box.base)
    }
}

// ------------------------------------------------------------------------------------------------
// Slide Twist
// todo of the C++: what is the point of this?
// ------------------------------------------------------------------------------------------------

slide_twist_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -30, 17, 30, {0, 5, 0})
    }

    b3o.AddGroundBox(ctx, 50)

    orientation: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 20 * b3.DEG_TO_RAD)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 1

    body_def.position = {0, 4, 0}
    body_def.rotation = orientation
    plane_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    plane: b3.BoxHull = b3.MakeBoxHull(10, 0.5, 10)
    shape_def.baseMaterial.friction = 0.6
    _ = b3.CreateHullShape(plane_body, shape_def, &plane.base)

    body_def.type = .dynamicBody
    body_def.position = {0, 5, 0}
    body_def.rotation = orientation
    body_def.angularVelocity = 25 * b3.RotateVector(orientation, b3.Vec3_axisY)
    box_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    box: b3.BoxHull = b3.MakeBoxHull(1, 0.5, 1)
    shape_def.baseMaterial.friction = 0.3
    _ = b3.CreateHullShape(box_body, shape_def, &box.base)
}

// ------------------------------------------------------------------------------------------------
// Static Invoke
// This shows an optimization when creating many static shapes you can skip having them invoke collision, assuming
// dynamic bodies are added after the static bodies.
// ------------------------------------------------------------------------------------------------

@(private = "file") static_invoke_body: b3.BodyId
@(private = "file") static_invoke_mode: i32 // 1 invoke, 0 passive

static_invoke_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 25, 10, {0, 1, 0})
    }

    b3o.AddGroundBox(ctx, 20)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0.25, 1, 0}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.2
    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
    _ = b3.CreateSphereShape(body_id, shape_def, &sphere)

    static_invoke_mode = 0
    static_invoke_body = {}
}

static_invoke_make_static :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(static_invoke_body) {
        b3.DestroyBody(static_invoke_body)
        static_invoke_body = b3.nullBodyId
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, 0.5, 0}
    static_invoke_body = b3.CreateBody(ctx.world, body_def)
    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.invokeContactCreation = static_invoke_mode == 1

    _ = b3.CreateSphereShape(static_invoke_body, shape_def, &sphere)
}

static_invoke_controls :: proc(ctx: ^b3o.SampleContext) {
    _ = b3o.UiRadio(ctx.ui, "Invoke", &static_invoke_mode, 1)
    _ = b3o.UiRadio(ctx.ui, "Passive", &static_invoke_mode, 0)

    if b3.IS_NULL(static_invoke_body) {
        if b3o.UiButton(ctx.ui, "Create") {
            static_invoke_make_static(ctx)
        }
    } else {
        if b3o.UiButton(ctx.ui, "Destroy") {
            b3.DestroyBody(static_invoke_body)
            static_invoke_body = {}
        }
    }
}

static_invoke_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.step_count == 20 {
        static_invoke_make_static(ctx)
    }
}

// ------------------------------------------------------------------------------------------------
// Conveyor Belt
// ------------------------------------------------------------------------------------------------

conveyor_belt_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 25, 40, {0, 1, 0})
    }

    b3o.AddGroundBox(ctx, 20)

    // Platform
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-5, 5, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, 0.2)
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        box: b3.BoxHull = b3.MakeBoxHull(10, 0.25, 2)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.friction = 0.8
        shape_def.baseMaterial.tangentVelocity = {2, 0, 0}
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }

    // Boxes
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    cube: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
    for i in 0 ..< 5 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-10 + 2 * f32(i), 7, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        _ = b3.CreateHullShape(body_id, shape_def, &cube.base)
    }
}

// ------------------------------------------------------------------------------------------------
// Conveyor Mesh
// ------------------------------------------------------------------------------------------------

@(private = "file") conveyor_mesh_transform: b3.WorldTransform
@(private = "file") conveyor_mesh_data: ^b3.MeshData
@(private = "file") conveyor_cylinder_hull: ^b3.HullData
@(private = "file") conveyor_velocities: [7]b3.Vec3

conveyor_mesh_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 65, 25, 28, {0, 1, 0})
    }

    b3o.AddGroundBox(ctx, 20)

    // Mesh
    path_buffer: [512]u8
    conveyor_mesh_data = shared.CreateMeshData(shared.MeshPath("conveyor.obj", path_buffer[:]), 1, false, true, true, true)
    conveyor_velocities = {}

    if conveyor_mesh_data != nil {
        triangle_count: int = int(conveyor_mesh_data.triangleCount)

        material_indices: [^]u8 = b3.GetMeshMaterialIndices(conveyor_mesh_data)

        for i in 0 ..< triangle_count {
            material_indices[i] = 0
        }
        conveyor_velocities[0] = {0, 0, 0}

        // +x -z
        material_indices[0] = 1
        material_indices[4] = 1
        conveyor_velocities[1] = {0.7, 0, -0.2}

        // +x +z
        material_indices[9] = 2
        material_indices[12] = 2
        conveyor_velocities[2] = {0.6, 0, 0.4}

        // +z
        material_indices[21] = 3
        material_indices[38] = 3
        conveyor_velocities[3] = {0, 0, 1.3}

        // -x +z
        material_indices[43] = 4
        material_indices[46] = 4
        conveyor_velocities[4] = {-0.6, 0, 0.4}

        // -x -z
        material_indices[30] = 5
        material_indices[33] = 5
        conveyor_velocities[5] = {-0.75, 0, -0.4}

        // -z
        material_indices[18] = 6
        material_indices[24] = 6
        conveyor_velocities[6] = {0, 0, -1.3}

        colors: [7]b3.HexColor = {.Green, .GreenYellow, .HoneyDew, .HotPink, .IndianRed, .Indigo, .Ivory}

        materials: [7]b3.SurfaceMaterial
        for i in 0 ..< 7 {
            materials[i] = b3.DefaultSurfaceMaterial()
            materials[i].friction = 0.8
            materials[i].tangentVelocity = 2 * conveyor_velocities[i]
            materials[i].customColor = u32(colors[i])
        }

        conveyor_mesh_transform.p = {0, 0.5, 6}
        conveyor_mesh_transform.q = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, 0.5 * b3.PI)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = conveyor_mesh_transform.p
        body_def.rotation = conveyor_mesh_transform.q
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.materials = &materials[0]
        shape_def.materialCount = 7
        _ = b3.CreateMeshShape(body_id, shape_def, conveyor_mesh_data, b3.Vec3_one)
    }

    // High number of sides to stress the collision code
    // Normally the number of sides should be 16 or less.
    conveyor_cylinder_hull = b3.CreateCylinder(0.3, 0.15, 0, 32)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    // Cylinders
    for i in 0 ..< 20 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-8.5 + 0.9 * f32(i), 1.5, -5.5}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        _ = b3.CreateHullShape(body_id, shape_def, conveyor_cylinder_hull)
    }
    // the two #if 0 blocks of the C++ (boxes, spheres, humans) are disabled there and not ported
}

conveyor_mesh_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyMeshData(conveyor_mesh_data)
    b3.DestroyHull(conveyor_cylinder_hull)
}

conveyor_mesh_render :: proc(ctx: ^b3o.SampleContext) {
    if conveyor_mesh_data == nil {
        return
    }

    triangle_count: int = int(conveyor_mesh_data.triangleCount)
    triangles: [^]b3.MeshTriangle = b3.GetMeshTriangles(conveyor_mesh_data)
    vertices: [^]b3.Vec3 = b3.GetMeshVertices(conveyor_mesh_data)
    material_indices: [^]u8 = b3.GetMeshMaterialIndices(conveyor_mesh_data)

    for i in 0 ..< triangle_count {
        t: b3.MeshTriangle = triangles[i]
        v1: b3.Vec3 = vertices[t.index1]
        v2: b3.Vec3 = vertices[t.index2]
        v3: b3.Vec3 = vertices[t.index3]

        n: b3.Vec3 = b3.Cross(v2 - v1, v3 - v1)
        n = b3.Normalize(n)

        if n.y < 0.9 {
            continue
        }

        p: b3.Pos = b3.TransformWorldPoint(conveyor_mesh_transform, (1.0 / 3.0) * (v1 + v2 + v3))

        b3o.DrawString3D(p, b3o.MakeColor(.Aqua), "%d", i)

        material_index: u8 = material_indices[i]

        v: b3.Vec3 = b3.RotateVector(conveyor_mesh_transform.q, conveyor_velocities[material_index])
        b3o.DrawLine(p, p + v, b3o.MakeColor(.BlueViolet))
    }

    b3o.DrawAxes(b3.WorldTransform_identity, 0.5)
}

// ------------------------------------------------------------------------------------------------
// Wind
// ------------------------------------------------------------------------------------------------

WindShapeType :: enum i32 {
    sphere,
    capsule,
    box,
}

WIND_MAX_COUNT :: 60

@(private = "file") wind_shape_type: WindShapeType
@(private = "file") wind_speed: b3.Vec3
@(private = "file") wind_drag: f32
@(private = "file") wind_lift: f32
@(private = "file") wind_noise: b3.Vec3
@(private = "file") wind_ground: b3.BodyId
@(private = "file") wind_body_ids: [WIND_MAX_COUNT]b3.BodyId
@(private = "file") wind_count: i32

wind_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 0, 5, {0, 1, 0})
    }

    wind_body_ids = {}

    b3o.AddGroundBox(ctx, 20)

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        wind_ground = b3.CreateBody(ctx.world, body_def)
    }

    wind_shape_type = .box
    wind_speed = {6, 0, 0}
    wind_drag = 1
    wind_lift = 0.75
    wind_count = 10
    wind_noise = {0, 0, 0}

    wind_scene(ctx)
}

wind_scene :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< WIND_MAX_COUNT {
        if b3.IS_NON_NULL(wind_body_ids[i]) {
            b3.DestroyBody(wind_body_ids[i])
            wind_body_ids[i] = b3.nullBodyId
        }
    }

    radius: f32 = 0.1
    vertical_offset: f32 = 2

    sphere: b3.Sphere = {{0, 0, 0}, radius}
    capsule: b3.Capsule = {{-radius, 0, 0}, {radius, 0, 0}, 0.5 * radius}
    box: b3.BoxHull = b3.MakeBoxHull(1.25 * radius, 0.75 * radius, 0.125 * radius)

    joint_def: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
    joint_def.base.bodyIdA = wind_ground
    joint_def.base.localFrameA.p = {0, vertical_offset, 0}
    joint_def.base.drawScale = 0.1

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 20

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.gravityScale = 0.5
    body_def.enableSleep = false

    for i in 0 ..< int(wind_count) {
        body_def.position = {(2 * f32(i) + 1) * radius, vertical_offset, 0}
        wind_body_ids[i] = b3.CreateBody(ctx.world, body_def)

        switch wind_shape_type {
        case .sphere:
            _ = b3.CreateSphereShape(wind_body_ids[i], shape_def, &sphere)
        case .capsule:
            _ = b3.CreateCapsuleShape(wind_body_ids[i], shape_def, &capsule)
        case .box:
            _ = b3.CreateHullShape(wind_body_ids[i], shape_def, &box.base)
        }

        joint_def.base.bodyIdB = wind_body_ids[i]
        joint_def.base.localFrameB.p = {-radius, 0, 0}
        _ = b3.CreateSphericalJoint(ctx.world, joint_def)

        joint_def.base.bodyIdA = wind_body_ids[i]
        joint_def.base.localFrameA.p = {radius, 0, 0}
    }
}

wind_controls :: proc(ctx: ^b3o.SampleContext) {
    shape_type: i32 = i32(wind_shape_type)
    if b3o.UiCombo(ctx.ui, "Shape", &shape_type, {"Circle", "Capsule", "Box"}) {
        wind_shape_type = WindShapeType(shape_type)
        wind_scene(ctx)
    }

    _ = b3o.UiSlider(ctx.ui, "Wind", &wind_speed.x, -50, 50)
    _ = b3o.UiSlider(ctx.ui, "Drag", &wind_drag, 0, 1)
    _ = b3o.UiSlider(ctx.ui, "Lift", &wind_lift, 0, 4)
    if b3o.UiSliderInt(ctx.ui, "Count", &wind_count, 1, WIND_MAX_COUNT) {
        wind_scene(ctx)
    }
}

// The C++ applies the wind after the base step, on the frames that stepped
wind_render :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.did_step {
        return
    }

    speed, direction := b3.GetLengthAndNormalize(wind_speed)
    wind: b3.Vec3 = speed * (direction + wind_noise)

    for i in 0 ..< int(wind_count) {
        shape_ids: [1]b3.ShapeId
        count: i32 = b3.Body_GetShapes(wind_body_ids[i], &shape_ids[0], 1)
        for j in 0 ..< int(count) {
            b3.Shape_ApplyWind(shape_ids[j], wind, wind_drag, wind_lift, true)
        }
    }

    rand: b3.Vec3 = b3o.RandomVec3({-0.3, -0.3, -0.3}, {0.3, 0.3, 0.3})
    wind_noise = b3.Lerp(wind_noise, rand, 0.05)

    p1: b3.Pos = {0, 0.5, 0}
    p2: b3.Pos = p1 + 0.2 * wind
    b3o.DrawArrow(p1, p2, b3o.MakeColor(.Fuchsia))
}

// ------------------------------------------------------------------------------------------------
// Wind Drop
// ------------------------------------------------------------------------------------------------

@(private = "file") wind_drop_drag: f32
@(private = "file") wind_drop_lift: f32
@(private = "file") wind_drop_shape: b3.ShapeId

wind_drop_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -45, 15, 20, {0, 5, 0})
    }

    b3o.AddGroundBox(ctx, 15)

    wind_drop_drag = 1
    wind_drop_lift = 4

    radius: f32 = 0.1
    box: b3.BoxHull = b3.MakeBoxHull(4 * radius, 0.1 * radius, 4 * radius)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 2

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.linearVelocity = {0, 0, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.25)
    body_def.gravityScale = 0.5

    body_def.position = {0, 10, 0}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    wind_drop_shape = b3.CreateHullShape(body_id, shape_def, &box.base)
}

wind_drop_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        b3.Shape_ApplyWind(wind_drop_shape, b3.Vec3_zero, wind_drop_drag, wind_drop_lift, true)
    }
}

// ------------------------------------------------------------------------------------------------
// Wind Flap
// ------------------------------------------------------------------------------------------------

@(private = "file") wind_flap_time: f32
@(private = "file") wind_flap_drag: f32
@(private = "file") wind_flap_lift: f32
@(private = "file") wind_flap_shape1: b3.ShapeId
@(private = "file") wind_flap_shape2: b3.ShapeId
@(private = "file") wind_flap_torso_shape: b3.ShapeId
@(private = "file") wind_flap_joint1: b3.JointId
@(private = "file") wind_flap_joint2: b3.JointId

wind_flap_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -35, 15, 65, {0, 5, 10})
    }

    b3o.AddGroundBox(ctx, 50)

    wind_flap_drag = 1
    wind_flap_lift = 2

    a: f32 = 0.4
    capsule: b3.Capsule = {{0, 0, -a}, {0, 0, a}, 0.25 * a}
    wing_transform1: b3.Transform = {b3.Vec3_zero, b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.1)}
    box1: b3.BoxHull = b3.MakeTransformedBoxHull(2 * a, 0.01, a, wing_transform1)
    wing_transform2: b3.Transform = {b3.Vec3_zero, b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.1)}
    box2: b3.BoxHull = b3.MakeTransformedBoxHull(2 * a, 0.01, a, wing_transform2)

    y: f32 = 20

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    shape_def.density = 5
    body_def.position = {-2 * a, y, 0}
    wing_body_id1: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    wind_flap_shape1 = b3.CreateHullShape(wing_body_id1, shape_def, &box1.base)

    body_def.position = {2 * a, y, 0}
    wing_body_id2: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    wind_flap_shape2 = b3.CreateHullShape(wing_body_id2, shape_def, &box2.base)

    body_def.position = {0, y, 0}
    torso_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def.density = 10
    wind_flap_torso_shape = b3.CreateCapsuleShape(torso_body_id, shape_def, &capsule)

    joint_def: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
    joint_def.base.drawScale = 0.1
    joint_def.base.bodyIdA = torso_body_id
    joint_def.base.localFrameA.p = {0, 0, 0}
    joint_def.base.bodyIdB = wing_body_id1
    joint_def.base.localFrameB.p = {2 * a, 0, 0}
    joint_def.enableSpring = true
    joint_def.hertz = 6
    joint_def.dampingRatio = 0.5
    joint_def.enableLimit = true
    joint_def.lowerAngle = -30 * b3.PI / 180
    joint_def.upperAngle = 30 * b3.PI / 180
    wind_flap_joint1 = b3.CreateRevoluteJoint(ctx.world, joint_def)

    joint_def.base.bodyIdB = wing_body_id2
    joint_def.base.localFrameB.p = {-2 * a, 0, 0}
    wind_flap_joint2 = b3.CreateRevoluteJoint(ctx.world, joint_def)

    filter_def: b3.FilterJointDef = b3.DefaultFilterJointDef()
    filter_def.base.bodyIdA = wing_body_id1
    filter_def.base.bodyIdB = wing_body_id2
    _ = b3.CreateFilterJoint(ctx.world, filter_def)

    wind_flap_time = 0
}

wind_flap_render :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.did_step {
        return
    }

    wake: bool = false
    b3.Shape_ApplyWind(wind_flap_shape1, b3.Vec3_zero, wind_flap_drag, wind_flap_lift, wake)
    b3.Shape_ApplyWind(wind_flap_shape2, b3.Vec3_zero, wind_flap_drag, wind_flap_lift, wake)

    angle: f32 = b3.ComputeCosSin(10 * wind_flap_time).sine
    b3.RevoluteJoint_SetTargetAngle(wind_flap_joint1, angle)
    b3.RevoluteJoint_SetTargetAngle(wind_flap_joint2, -angle)

    wind_flap_time += 1 / ctx.hertz if ctx.hertz > 0 else 0
}

// ------------------------------------------------------------------------------------------------
// Buoyancy
// Shapes of mixed density dropped into a tank. Each step applies buoyancy and drag from a water plane that can be
// raised and given a current. Bodies denser than the water sink. The boat is two hulls on one body, so its buoyancy is
// the sum over its shapes.
// ------------------------------------------------------------------------------------------------

BUOYANCY_MAX_COUNT :: 300
BUOYANCY_DROP_COUNT :: 30
BUOYANCY_ROCK_COUNT :: 3
BUOYANCY_HALF_WIDTH :: f32(10)
BUOYANCY_HEIGHT :: f32(4)

@(private = "file") buoyancy_body_ids: [BUOYANCY_MAX_COUNT]b3.BodyId
@(private = "file") buoyancy_cylinder_hull: ^b3.HullData
@(private = "file") buoyancy_rock_hulls: [BUOYANCY_ROCK_COUNT]^b3.HullData
@(private = "file") buoyancy_boat_hull: ^b3.HullData
@(private = "file") buoyancy_body_count: int
@(private = "file") buoyancy_water_level: f32
@(private = "file") buoyancy_water_density: f32
@(private = "file") buoyancy_current: f32
@(private = "file") buoyancy_linear_drag: f32
@(private = "file") buoyancy_angular_drag: f32
@(private = "file") buoyancy_wake: bool

buoyancy_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 25, 22, {0, 2, 0})
    }

    buoyancy_body_ids = {}

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()

        thickness: f32 = 0.25
        outer: f32 = BUOYANCY_HALF_WIDTH + thickness
        half_height: f32 = 0.5 * BUOYANCY_HEIGHT

        floor: b3.BoxHull = b3.MakeOffsetBoxHull(outer, thickness, outer, {0, -thickness, 0})
        _ = b3.CreateHullShape(ground_id, shape_def, &floor.base)

        wall: b3.BoxHull = b3.MakeOffsetBoxHull(thickness, half_height, outer, {outer, half_height, 0})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
        wall = b3.MakeOffsetBoxHull(thickness, half_height, outer, {-outer, half_height, 0})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
        wall = b3.MakeOffsetBoxHull(outer, half_height, thickness, {0, half_height, outer})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
        wall = b3.MakeOffsetBoxHull(outer, half_height, thickness, {0, half_height, -outer})
        _ = b3.CreateHullShape(ground_id, shape_def, &wall.base)
    }

    buoyancy_cylinder_hull = b3.CreateCylinder(1, 0.5, -0.5, 16)
    for i in 0 ..< BUOYANCY_ROCK_COUNT {
        buoyancy_rock_hulls[i] = b3.CreateRock(0.4 + 0.1 * f32(i))
    }

    // A V shaped boat hull with a raked bow
    {
        points: [11]b3.Vec3 = {
            {-1.2, 0.3, -0.6}, {-1.2, 0.3, 0.6}, {1.0, 0.3, -0.6}, {1.0, 0.3, 0.6},
            {1.7, 0.35, 0.0}, {-1.1, -0.1, -0.4}, {-1.1, -0.1, 0.4}, {0.8, -0.1, -0.35},
            {0.8, -0.1, 0.35}, {-1.0, -0.3, 0.0}, {0.7, -0.3, 0.0},
        }
        buoyancy_boat_hull = b3.CreateHull(&points[0], len(points), b3.MAX_HULL_VERTICES)
    }

    buoyancy_water_level = 3
    buoyancy_water_density = 2
    buoyancy_current = 0
    buoyancy_linear_drag = 4
    buoyancy_angular_drag = 4
    buoyancy_wake = true
    buoyancy_body_count = 0

    buoyancy_drop(ctx)
}

buoyancy_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(buoyancy_cylinder_hull)
    for i in 0 ..< BUOYANCY_ROCK_COUNT {
        b3.DestroyHull(buoyancy_rock_hulls[i])
    }
    b3.DestroyHull(buoyancy_boat_hull)
}

buoyancy_drop :: proc(ctx: ^b3o.SampleContext) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    // Relative to the default water density, so some float high, some float low, and some sink
    densities: [4]f32 = {0.5, 1.0, 1.5, 3.0}

    for _ in 0 ..< BUOYANCY_DROP_COUNT {
        if buoyancy_body_count >= BUOYANCY_MAX_COUNT {
            break
        }
        range: f32 = 0.8 * BUOYANCY_HALF_WIDTH
        body_def.position = {b3o.RandomFloatRange(-range, range), b3o.RandomFloatRange(6, 9), b3o.RandomFloatRange(-range, range)}
        axis: b3.Vec3 = b3o.RandomVec3({-1, -1, -1}, {1, 1, 1})
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Normalize(axis + b3.Vec3{0, 0.01, 0}), b3o.RandomFloatRange(-b3.PI, b3.PI))
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def.density = densities[int(b3o.RandomIntRange(0, 3))]

        type: int = int(b3o.RandomIntRange(0, 5))
        scale: f32 = b3o.RandomFloatRange(0.25, 0.5)
        switch type {
        case 0:
            sphere: b3.Sphere = {{0, 0, 0}, scale}
            _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
        case 1:
            capsule: b3.Capsule = {{-scale, 0, 0}, {scale, 0, 0}, 0.5 * scale}
            _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
        case 2:
            box: b3.BoxHull = b3.MakeBoxHull(2 * scale, 0.5 * scale, scale)
            _ = b3.CreateHullShape(body_id, shape_def, &box.base)
        case 3:
            _ = b3.CreateHullShape(body_id, shape_def, buoyancy_cylinder_hull)
        case 4:
            _ = b3.CreateHullShape(body_id, shape_def, buoyancy_rock_hulls[int(b3o.RandomIntRange(0, BUOYANCY_ROCK_COUNT - 1))])
        case:
            shape_def.density = 0.5
            _ = b3.CreateHullShape(body_id, shape_def, buoyancy_boat_hull)

            cabin: b3.BoxHull = b3.MakeOffsetBoxHull(0.4, 0.3, 0.4, {-0.4, 0.6, 0})
            shape_def.density = 0.1
            _ = b3.CreateHullShape(body_id, shape_def, &cabin.base)
        }

        buoyancy_body_ids[buoyancy_body_count] = body_id
        buoyancy_body_count += 1
    }
}

buoyancy_controls :: proc(ctx: ^b3o.SampleContext) {
    // Calm water lets bodies sleep, so changing the water wakes them
    if b3o.UiSlider(ctx.ui, "Level", &buoyancy_water_level, 0, 0.75 * BUOYANCY_HEIGHT) {
        buoyancy_wake = true
    }
    if b3o.UiSlider(ctx.ui, "Density", &buoyancy_water_density, 0, 5) {
        buoyancy_wake = true
    }
    if b3o.UiSlider(ctx.ui, "Current", &buoyancy_current, -5, 5) {
        buoyancy_wake = true
    }

    _ = b3o.UiSlider(ctx.ui, "Linear Drag", &buoyancy_linear_drag, 0, 5)
    _ = b3o.UiSlider(ctx.ui, "Angular Drag", &buoyancy_angular_drag, 0, 5)

    if b3o.UiButton(ctx.ui, "Drop") {
        buoyancy_drop(ctx)
    }
}

buoyancy_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if dt > 0 {
        water_position: b3.Pos = {0, buoyancy_water_level, 0}
        current: b3.Vec3 = {buoyancy_current, 0, 0}

        for i in 0 ..< buoyancy_body_count {
            shape_ids: [4]b3.ShapeId
            count: i32 = b3.Body_GetShapes(buoyancy_body_ids[i], &shape_ids[0], 4)
            for j in 0 ..< int(count) {
                b3.Shape_ApplyBuoyancy(shape_ids[j], b3.Vec3_axisY, water_position, buoyancy_water_density, current, buoyancy_linear_drag, buoyancy_angular_drag, buoyancy_wake)
            }
        }

        buoyancy_wake = false
    }
}

buoyancy_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "bodies %d / %d", buoyancy_body_count, BUOYANCY_MAX_COUNT)

    center: b3.Pos = {0, buoyancy_water_level, 0}
    b3o.DrawGrid(center, b3.Vec3_axisY, BUOYANCY_HALF_WIDTH, 20, b3o.MakeColorAlpha(.DodgerBlue, 0.6))
}

// ------------------------------------------------------------------------------------------------
// Single Buoyancy
// A single shape dropped into a fixed water plane
// ------------------------------------------------------------------------------------------------

@(private = "file") single_body: b3.BodyId
@(private = "file") single_shape_type: WindShapeType // sphere, capsule, box: the same three kinds as Wind

single_buoyancy_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 15, 8, {0, 0, 0})
    }

    single_shape_type = .box
    single_body = b3.nullBodyId

    single_buoyancy_make_body(ctx)
}

single_buoyancy_make_body :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(single_body) {
        b3.DestroyBody(single_body)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, -1, 0}
    body_def.type = .dynamicBody
    single_body = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 1

    switch single_shape_type {
    case .sphere:
        sphere: b3.Sphere = {{0, 0, 0}, 0.5}
        _ = b3.CreateSphereShape(single_body, shape_def, &sphere)
    case .capsule:
        capsule: b3.Capsule = {{-0.5, 0, 0}, {0.5, 0, 0}, 0.3}
        _ = b3.CreateCapsuleShape(single_body, shape_def, &capsule)
    case .box:
        box: b3.BoxHull = b3.MakeBoxHull(0.8, 0.3, 0.5)
        _ = b3.CreateHullShape(single_body, shape_def, &box.base)
    }
}

single_buoyancy_controls :: proc(ctx: ^b3o.SampleContext) {
    shape_type: i32 = i32(single_shape_type)
    if b3o.UiCombo(ctx.ui, "Shape", &shape_type, {"Sphere", "Capsule", "Box"}) {
        single_shape_type = WindShapeType(shape_type)
        single_buoyancy_make_body(ctx)
    }
}

single_buoyancy_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if dt > 0 {
        shape_id: b3.ShapeId
        _ = b3.Body_GetShapes(single_body, &shape_id, 1)
        b3.Shape_ApplyBuoyancy(shape_id, b3.Vec3_axisY, {0, 0, 0}, 2, b3.Vec3_zero, 1, 1, false)
    }
}

single_buoyancy_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGrid({0, 0, 0}, b3.Vec3_axisY, 5, 20, b3o.MakeColorAlpha(.DodgerBlue, 0.6))
}
