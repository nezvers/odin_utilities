// Port of box3d/samples/sample_stacking.cpp
package box3d_sample_stacking

import "core:fmt"
import b3 "vendor:box3d"
import b3o "../.."

@(init)
register_stacking :: proc "contextless" () {
    b3o.RegisterSample({category = "Stacking", name = "Card House", create = card_house_create})
    b3o.RegisterSample({category = "Stacking", name = "Sphere Stack", create = sphere_stack_create})
    b3o.RegisterSample({category = "Stacking", name = "Capsule Stack", create = capsule_stack_create})
    b3o.RegisterSample({category = "Stacking", name = "Single Box", create = single_box_create, render = single_box_render})
    b3o.RegisterSample({category = "Stacking", name = "Cylinder", create = cylinder_create, destroy = cylinder_destroy})
    b3o.RegisterSample({category = "Stacking", name = "Cylinder Stack", create = cylinder_stack_create, destroy = cylinder_stack_destroy})
    b3o.RegisterSample({category = "Stacking", name = "Box Stack", create = box_stack_create})
    b3o.RegisterSample({category = "Stacking", name = "Jenga Stack", create = jenga_create, controls = jenga_controls})
    b3o.RegisterSample({category = "Stacking", name = "Dominoes", create = dominoes_create})
    b3o.RegisterSample({category = "Stacking", name = "Wedge", create = wedge_create, destroy = wedge_destroy})
    b3o.RegisterSample({category = "Stacking", name = "Arch", create = arch_create})
    b3o.RegisterSample({category = "Stacking", name = "Double Domino", create = double_domino_create})
    b3o.RegisterSample({category = "Stacking", name = "Pyramid2D", create = pyramid2d_create})
    b3o.RegisterSample({category = "Stacking", name = "Edge Crossing", create = edge_crossing_create})
}

// ------------------------------------------------------------------------------------------------
// Card House (from PEEL)
// ------------------------------------------------------------------------------------------------

card_house_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 30, 10, 3, {0.75, 1, 0.4})
    }
    b3o.AddGroundBox(ctx, 10)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.05
    shape_def.baseMaterial.friction = 0.7

    card_height: f32 = 0.2
    card_thickness: f32 = 0.001
    card_depth: f32 = 0.1

    angle0: f32 = 25 * b3.PI / 180
    angle1: f32 = -25 * b3.PI / 180
    angle2: f32 = 0.5 * b3.PI

    // todo box hull is limiting the minimum thickness, breaking this test
    card_box: b3.BoxHull = b3.MakeBoxHull(card_thickness, card_height, card_depth)
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    nb: int = 5
    z0: f32 = 0
    y: f32 = card_height - 0.02
    for nb > 0 {
        z: f32 = z0
        for i in 0 ..< nb {
            if i != nb - 1 {
                body_def.position = {z + 0.25, y + card_height - 0.015, 0}
                body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, angle2)
                body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                _ = b3.CreateHullShape(body_id, shape_def, &card_box.base)
            }

            body_def.position = {z, y, 0}
            body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, angle1)
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, &card_box.base)

            z += 0.175

            body_def.position = {z, y, 0}
            body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, angle0)
            body_id = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, &card_box.base)

            z += 0.175
        }
        y += card_height * 2 - 0.03
        z0 += 0.175
        nb -= 1
    }
}

// ------------------------------------------------------------------------------------------------
// Sphere Stack
// ------------------------------------------------------------------------------------------------

sphere_stack_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 50, {0, 10, 0})
    }
    b3o.AddGroundBox(ctx, 15)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    r: f32 = 0.5
    sphere: b3.Sphere = {b3.Vec3_zero, r}
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.1

    y: f32 = 1.5 * r
    for _ in 0 ..< 30 {
        body_def.name = "sphere"
        body_def.position.y = y
        body_def.angularVelocity = {0, 0, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
        y += 3 * r
    }
}

// ------------------------------------------------------------------------------------------------
// Capsule Stack
// ------------------------------------------------------------------------------------------------

capsule_stack_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 50, {0, 10, 0})
    }
    b3o.AddGroundBox(ctx, 40)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    r: f32 = 0.5
    capsule: b3.Capsule = {{-1, 0, 0}, {1, 0, 0}, r}
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    y: f32 = 1.5 * r

    for _ in 0 ..< 20 {
        body_def.position.y = y
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
        _ = b3o.LockMotion(ctx, body_id, {linear_z = true, rotation = .FIXED_ROTATION})

        y += 2 * r
    }
}

// ------------------------------------------------------------------------------------------------
// Single Box
// ------------------------------------------------------------------------------------------------

@(private="file") single_box_body_id: b3.BodyId

single_box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 25, 10, b3.Pos_zero)
    }
    b3o.AddGroundBox(ctx, 20)

    cube: b3.BoxHull = b3.MakeCubeHull(0.5)
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "cube"
    body_def.type = .dynamicBody
    body_def.position = {0, 0.5, 0}
    single_box_body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(single_box_body_id, shape_def, &cube.base)
}

single_box_render :: proc(ctx: ^b3o.SampleContext) {
    position: b3.Pos = b3.Body_GetPosition(single_box_body_id)
    b3o.DrawTextLine(ctx, "(x, y, z) = (%.2g, %.2g, %.2g)", position.x, position.y, position.z)
}

// ------------------------------------------------------------------------------------------------
// Cylinder
// ------------------------------------------------------------------------------------------------

@(private="file") cylinder_hull: ^b3.HullData

cylinder_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 10, b3.Pos_zero)
    }
    b3o.AddGroundBox(ctx, 10)

    cylinder_hull = b3.CreateCylinder(1, 0.25, 0, 12)
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "cylinder"
    body_def.type = .dynamicBody
    body_def.position = {0, 2, 0}
    body_def.linearVelocity = {0, 0, 0}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.05
    _ = b3.CreateHullShape(body_id, shape_def, cylinder_hull)

    // not ported: GetGuiDraw()->forceScale (scale of the joint force drawing, the framework draws none)
}

cylinder_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(cylinder_hull)
    cylinder_hull = nil
}

// ------------------------------------------------------------------------------------------------
// Cylinder Stack
// ------------------------------------------------------------------------------------------------

@(private="file") cylinder_stack_hull: ^b3.HullData

cylinder_stack_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 15, {0, 5, 0})
    }
    b3o.AddGroundBox(ctx, 10)

    cylinder_stack_hull = b3.CreateCylinder(1, 0.5, 0, 15)

    scales: [4]b3.Vec3 = {
        b3.Vec3_one,
        {-0.75, 1, 1},
        {1.2, 1, -0.9},
        {0.9, 0.9, 0.9},
    }

    for i in 0 ..< 10 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "cylinder"
        body_def.type = .dynamicBody
        body_def.position = {0, 0 + 1.1 * f32(i), 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateTransformedHullShape(body_id, shape_def, cylinder_stack_hull, b3.Transform_identity, scales[i % 4])
    }

    // not ported: GetGuiDraw()->forceScale
}

cylinder_stack_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(cylinder_stack_hull)
    cylinder_stack_hull = nil
}

// ------------------------------------------------------------------------------------------------
// Box Stack
// ------------------------------------------------------------------------------------------------

box_stack_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 40, 15, 50, {0, 20, 0})
    }
    b3o.AddGroundBox(ctx, 40)

    a: f32 = 0.5
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "cube"
    body_def.type = .dynamicBody

    cube: b3.BoxHull = b3.MakeBoxHull(a, a, a)

    name_buffer: [16]byte
    for i in 0 ..< 40 {
        body_def.position = {0, 1.5 * a + 2.5 * a * f32(i), 0}

        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.rollingResistance = 0.1
        name_buffer = {}
        _ = fmt.bprintf(name_buffer[:15], "box_%03d", i)
        shape_def.name = cstring(raw_data(name_buffer[:]))
        _ = b3.CreateHullShape(body_id, shape_def, &cube.base)
    }
}

// ------------------------------------------------------------------------------------------------
// Jenga Stack
// ------------------------------------------------------------------------------------------------

@(private="file") JENGA_CAPSULE :: 0
@(private="file") JENGA_HULL :: 1
@(private="file") jenga_shape_type: i32

@(private="file")
jenga_create_stack :: proc(ctx: ^b3o.SampleContext) {
    b3o.AddGroundBox(ctx, 20)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.1 if jenga_shape_type == JENGA_CAPSULE else 0.05
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    h: f32 = 1
    r: f32 = 0.1

    box: b3.BoxHull = b3.MakeBoxHull(h, r, r)
    capsule: b3.Capsule = {{-h, 0, 0}, {h, 0, 0}, r}
    count :: 30
    for i in 0 ..< count {
        alpha: f32 = 0 if (i & 1) == 1 else 0.5 * b3.PI

        x: f32 = h - 2 * r if (i & 1) == 0 else 0
        z: f32 = 0 if (i & 1) == 0 else h - 2 * r

        body_def.position = {x, (2.1 * f32(i) + 0.5) * r, z}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, alpha)
        box_body1: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        body_def.position = {-x, (2.1 * f32(i) + 0.5) * r, -z}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, alpha)
        box_body2: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        if jenga_shape_type == JENGA_CAPSULE {
            _ = b3.CreateCapsuleShape(box_body1, shape_def, &capsule)
            _ = b3.CreateCapsuleShape(box_body2, shape_def, &capsule)
        } else {
            _ = b3.CreateHullShape(box_body1, shape_def, &box.base)
            _ = b3.CreateHullShape(box_body2, shape_def, &box.base)
        }
    }
}

jenga_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 35, 15, 12, {0, 2, 0})
    }

    jenga_shape_type = JENGA_HULL
    jenga_create_stack(ctx)
}

jenga_controls :: proc(ctx: ^b3o.SampleContext) {
    capacity: b3.Capacity

    if b3o.UiRadio(ctx.ui, "Capsule", &jenga_shape_type, JENGA_CAPSULE) {
        b3o.SampleCreateWorld(ctx, &capacity)
        jenga_create_stack(ctx)
    }

    if b3o.UiRadio(ctx.ui, "Hull", &jenga_shape_type, JENGA_HULL) {
        b3o.SampleCreateWorld(ctx, &capacity)
        jenga_create_stack(ctx)
    }
}

// ------------------------------------------------------------------------------------------------
// Dominoes
// ------------------------------------------------------------------------------------------------

// Sample::m_isDebug is false in a release build of the C++ samples
@(private="file") DOMINOES_IS_DEBUG :: false

@(private="file")
dominoes_create_ring :: proc(ctx: ^b3o.SampleContext, radius: f32, box: ^b3.BoxHull) {
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    // the float accumulation of the C++ loop is kept: it decides the last domino at 360 degrees
    for alpha: f32 = 0; alpha <= 360; alpha += 2 {
        cs: b3.CosSin = b3.ComputeCosSin(b3.DEG_TO_RAD * alpha)
        position: b3.Pos = {radius * cs.cosine, 0.8, radius * cs.sine}
        normal: b3.Vec3 = {cs.cosine, 0, cs.sine}
        position = position - alpha / 630 * normal

        orientation: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, -b3.DEG_TO_RAD * alpha)

        body_def.position = position
        body_def.rotation = orientation
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body, shape_def, &box.base)

        if alpha == 0 {
            b3.Body_ApplyLinearImpulse(body, {0, 0, 25}, position + b3.Vec3{0, 0.8, 0}, true)
        }
    }
}

dominoes_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        if DOMINOES_IS_DEBUG {
            b3o.SetView(ctx, 0, 15, 25, b3.Pos_zero)
        } else {
            b3o.SetView(ctx, 0, 15, 75, b3.Pos_zero)
        }
    }
    b3o.AddGroundBox(ctx, 80)

    n: int = 2 if DOMINOES_IS_DEBUG else 30

    box: b3.BoxHull = b3.MakeBoxHull(0.2, 0.8, 0.05)
    for ring in 0 ..< n {
        radius: f32 = 7 + 1.1 * f32(ring)
        dominoes_create_ring(ctx, radius, &box)
    }
}

// ------------------------------------------------------------------------------------------------
// Wedge: this wedge shape can have an incorrect manifold if not handled correctly
// ------------------------------------------------------------------------------------------------

@(private="file") wedge_hull: ^b3.HullData

wedge_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 75, 10, 10, b3.Pos_zero)
    }
    b3o.AddGroundBox(ctx, 20)

    vertices: [6]b3.Vec3 = {
        {-1, 1, -0.1}, {1, 1, -0.1}, {-1, 1, 0.1},
        {1, 1, 0.1}, {-0.5, 0.5, 0}, {0.5, 0.5, 0},
    }

    wedge_hull = b3.CreateHull(raw_data(vertices[:]), 6, 6)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 1, 0}
    wedge_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(wedge_body, shape_def, wedge_hull)
}

wedge_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(wedge_hull)
    wedge_hull = nil
}

// ------------------------------------------------------------------------------------------------
// Arch
// ------------------------------------------------------------------------------------------------

arch_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 25, 10, 30, {0, 5, 0})
    }
    b3o.AddGroundBox(ctx, 40)

    ps1: [9]b3.Vec3 = {
        {16, 0, 0},
        {14.93803712795643, 5.133601056842984, 0},
        {13.79871746027416, 10.24928069555078, 0},
        {12.56252963284711, 15.34107019122473, 0},
        {11.20040987372525, 20.39856541571217, 0},
        {9.66521217819836, 25.40369899225096, 0},
        {7.87179930638133, 30.3179337000085, 0},
        {5.635199558196225, 35.03820717801641, 0},
        {2.405937953536585, 39.09554102558315, 0},
    }

    ps2: [9]b3.Vec3 = {
        {24, 0, 0},
        {22.33619528222415, 6.02299846205841, 0},
        {20.54936888969905, 12.00964361211476, 0},
        {18.60854610798073, 17.9470321677465, 0},
        {16.46769273811807, 23.81367936585418, 0},
        {14.05325025774858, 29.57079353071012, 0},
        {11.23551045834022, 35.13775818285372, 0},
        {7.752568160730571, 40.30450679009583, 0},
        {3.016931552701656, 44.28891593799322, 0},
    }

    scale: f32 = 0.25
    for i in 0 ..< 9 {
        ps1[i].x *= scale
        ps1[i].y *= scale
        ps2[i].x *= scale
        ps2[i].y *= scale
    }

    HALF_DEPTH :: 0.5

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density = 200

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    for i in 0 ..< 8 {
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        ps: [8]b3.Vec3 = {
            {ps1[i].x, ps1[i].y, -HALF_DEPTH}, {ps2[i].x, ps2[i].y, -HALF_DEPTH},
            {ps2[i + 1].x, ps2[i + 1].y, -HALF_DEPTH}, {ps1[i + 1].x, ps1[i + 1].y, -HALF_DEPTH},
            {ps1[i].x, ps1[i].y, HALF_DEPTH}, {ps2[i].x, ps2[i].y, HALF_DEPTH},
            {ps2[i + 1].x, ps2[i + 1].y, HALF_DEPTH}, {ps1[i + 1].x, ps1[i + 1].y, HALF_DEPTH},
        }
        hull: ^b3.HullData = b3.CreateHull(raw_data(ps[:]), 8, 8)
        _ = b3.CreateHullShape(body_id, shape_def, hull)
        b3.DestroyHull(hull)
    }

    for i in 0 ..< 8 {
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        ps: [8]b3.Vec3 = {
            {-ps2[i].x, ps2[i].y, -HALF_DEPTH}, {-ps1[i].x, ps1[i].y, -HALF_DEPTH},
            {-ps1[i + 1].x, ps1[i + 1].y, -HALF_DEPTH}, {-ps2[i + 1].x, ps2[i + 1].y, -HALF_DEPTH},
            {-ps2[i].x, ps2[i].y, HALF_DEPTH}, {-ps1[i].x, ps1[i].y, HALF_DEPTH},
            {-ps1[i + 1].x, ps1[i + 1].y, HALF_DEPTH}, {-ps2[i + 1].x, ps2[i + 1].y, HALF_DEPTH},
        }
        hull: ^b3.HullData = b3.CreateHull(raw_data(ps[:]), 8, 8)
        _ = b3.CreateHullShape(body_id, shape_def, hull)
        b3.DestroyHull(hull)
    }

    {
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        ps: [8]b3.Vec3 = {
            {ps1[8].x, ps1[8].y, -HALF_DEPTH}, {ps2[8].x, ps2[8].y, -HALF_DEPTH}, {-ps2[8].x, ps2[8].y, -HALF_DEPTH},
            {-ps1[8].x, ps1[8].y, -HALF_DEPTH}, {ps1[8].x, ps1[8].y, HALF_DEPTH}, {ps2[8].x, ps2[8].y, HALF_DEPTH},
            {-ps2[8].x, ps2[8].y, HALF_DEPTH}, {-ps1[8].x, ps1[8].y, HALF_DEPTH},
        }
        hull: ^b3.HullData = b3.CreateHull(raw_data(ps[:]), 8, 8)
        _ = b3.CreateHullShape(body_id, shape_def, hull)
        b3.DestroyHull(hull)
    }

    for i in 0 ..< 4 {
        box: b3.BoxHull = b3.MakeBoxHull(2, 0.5, HALF_DEPTH)
        body_def.position = {0, 0.5 + ps2[8].y + 1.0 * f32(i), 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }
}

// ------------------------------------------------------------------------------------------------
// Double Domino
// ------------------------------------------------------------------------------------------------

double_domino_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 15, {0, 0.5, 1})
    }
    b3o.AddGroundBox(ctx, 20)

    box: b3.BoxHull = b3.MakeBoxHull(0.125, 0.5, 0.25)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.6
    shape_def.density = 4

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    count :: 15
    x: f32 = -0.5 * count
    for i in 0 ..< count {
        body_def.position = {x, 0.5, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
        if i == 0 {
            b3.Body_ApplyLinearImpulse(body_id, {0.2, 0, 0}, {x, 1, 0}, true)
        }

        x += 1.01
    }
}

// ------------------------------------------------------------------------------------------------
// Pyramid2D
// ------------------------------------------------------------------------------------------------

pyramid2d_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 40, 15, 14, {0, 2, 0})
    }
    b3o.AddGroundBox(ctx, 1000)

    SIZE :: 12
    a: f32 = 0.25
    box: b3.BoxHull = b3.MakeBoxHull(a, a, a)
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    for row in 0 ..< SIZE {
        for column in 0 ..< SIZE - row {
            body_def.position = {(-10 + 2 * f32(column) + f32(row)) * a, (1.5 + 2.5 * f32(row)) * a, 0}
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

            _ = b3.CreateHullShape(body_id, shape_def, &box.base)
            _ = b3o.LockMotion(ctx, body_id, {linear_z = true, rotation = .SPIN_Z})
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Edge Crossing: this stresses the edge-edge handling.
// ------------------------------------------------------------------------------------------------

@(private="file")
edge_crossing_row :: proc(ctx: ^b3o.SampleContext, body_def: ^b3.BodyDef, shape_def: b3.ShapeDef, lower_y, upper_y: f32, lower_box, upper_box: ^b3.BoxHull, axis: b3.Vec3) {
    for angle: f32 = -b3.PI; angle < b3.PI + 0.001; angle += 0.1 * b3.PI {
        body_def.position.y = lower_y
        body_def.rotation = b3.Quat_identity
        body_id1: b3.BodyId = b3.CreateBody(ctx.world, body_def^)
        _ = b3.CreateHullShape(body_id1, shape_def, &lower_box.base)

        body_def.position.y = upper_y
        body_def.rotation = b3.MakeQuatFromAxisAngle(axis, angle)
        body_id2: b3.BodyId = b3.CreateBody(ctx.world, body_def^)
        _ = b3.CreateHullShape(body_id2, shape_def, &upper_box.base)

        body_def.position.x += 1
    }
}

edge_crossing_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 25, 10, b3.Pos_zero)
    }
    b3o.AddGroundBox(ctx, 40)

    h: b3.Vec3 = {0.2, 0.02, 0.04}
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    body_def.position.x = -10
    body_def.position.z = -2

    box1: b3.BoxHull = b3.MakeBoxHull(h.x, h.y, h.z)
    box2: b3.BoxHull = b3.MakeBoxHull(h.x, h.z, h.y)

    axis: b3.Vec3 = b3.Normalize({0.1, 0.9, 0})

    // box1 over box1
    edge_crossing_row(ctx, &body_def, shape_def, h.y, 20 * h.y, &box1, &box1, axis)

    body_def.position.x = -10
    body_def.position.z = 0

    // box2 over box2
    edge_crossing_row(ctx, &body_def, shape_def, h.z, 20 * h.z, &box2, &box2, axis)

    body_def.position.x = -10
    body_def.position.z = 2

    // box1 under box2
    edge_crossing_row(ctx, &body_def, shape_def, h.y, 20 * h.y, &box1, &box2, axis)
}
