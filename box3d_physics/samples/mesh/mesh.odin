// Port of box3d/samples/sample_mesh.cpp
package box3d_sample_mesh

import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_mesh :: proc "contextless" () {
    b3o.RegisterSample({category = "Mesh", name = "Grid", create = grid_create, destroy = grid_destroy, controls = grid_controls, render = grid_render})
    b3o.RegisterSample({category = "Mesh", name = "Big Box", create = big_box_create, destroy = big_box_destroy, controls = big_box_controls, render = big_box_render})
    b3o.RegisterSample({category = "Mesh", name = "Box", create = box_create, destroy = box_destroy, controls = box_controls})
    b3o.RegisterSample({category = "Mesh", name = "Reflection", create = reflection_create, destroy = reflection_destroy, controls = reflection_controls, render = reflection_render})
    b3o.RegisterSample({category = "Mesh", name = "Height Field", create = height_field_create, destroy = height_field_destroy, controls = height_field_controls, render = height_field_render})
    b3o.RegisterSample({category = "Mesh", name = "Viewer", create = viewer_create, destroy = viewer_destroy, controls = viewer_controls, render = viewer_render})
    b3o.RegisterSample({category = "Mesh", name = "Creation Benchmark", create = benchmark_create, destroy = benchmark_destroy, step = benchmark_step, render = benchmark_render})
    b3o.RegisterSample({category = "Mesh", name = "Voxel", create = voxel_create, destroy = voxel_destroy})
    b3o.RegisterSample({category = "Mesh", name = "Hollow Box", create = hollow_box_create, destroy = hollow_box_destroy, render = hollow_box_render})
    b3o.RegisterSample({category = "Mesh", name = "Wedged Sphere", create = wedged_create, destroy = wedged_destroy, controls = wedged_controls, render = wedged_render})
}

ShapeType :: enum i32 {
    sphere,
    capsule,
    box,
    cylinder,
}

// The four radio buttons of Grid, Big Box and Box; true when another shape was picked
shape_radios :: proc(ctx: ^b3o.SampleContext, shape_type: ^ShapeType) -> bool {
    value: i32 = i32(shape_type^)
    changed: bool = false
    if b3o.UiRadio(ctx.ui, "Sphere", &value, i32(ShapeType.sphere)) { changed = true }
    if b3o.UiRadio(ctx.ui, "Capsule", &value, i32(ShapeType.capsule)) { changed = true }
    if b3o.UiRadio(ctx.ui, "Box", &value, i32(ShapeType.box)) { changed = true }
    if b3o.UiRadio(ctx.ui, "Cylinder", &value, i32(ShapeType.cylinder)) { changed = true }
    shape_type^ = ShapeType(value)
    return changed
}

// The two scale sliders of Grid, Big Box and Box; both are always drawn (the C++ short circuits, which an immediate mode panel cannot)
scale_sliders :: proc(ctx: ^b3o.SampleContext, scale: ^b3.Vec3) -> bool {
    changed_x: bool = b3o.UiSlider(ctx.ui, "Scale X", &scale.x, -2, 2)
    changed_z: bool = b3o.UiSlider(ctx.ui, "Scale Z", &scale.z, -2, 2)
    return changed_x || changed_z
}

// ------------------------------------------------------------------------------------------------
// Grid
// ------------------------------------------------------------------------------------------------

@(private = "file") grid_cylinder_hull: ^b3.HullData
@(private = "file") grid_shape_type: ShapeType
@(private = "file") grid_body: b3.BodyId
@(private = "file") grid_mesh: ^b3.MeshData
@(private = "file") grid_shape: b3.ShapeId
@(private = "file") grid_scale: b3.Vec3

grid_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 6, b3.Pos_zero)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    grid_mesh = b3.CreateGridMesh(20, 20, 1, 0, true)
    grid_scale = {2, 2, 2}

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    grid_shape = b3.CreateMeshShape(ground_id, shape_def, grid_mesh, grid_scale)

    grid_shape_type = .cylinder
    grid_body = b3.nullBodyId
    grid_cylinder_hull = b3.CreateCylinder(1, 0.25, 0, 15)

    grid_spawn(ctx)
    // not ported: GetGuiDraw()->forceScale (debug draw force arrows)
}

grid_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(grid_cylinder_hull)
    b3.DestroyMesh(grid_mesh)
}

grid_spawn :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(grid_body) {
        b3.DestroyBody(grid_body)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0.1, 1, -0.1}
    body_def.angularDamping = 0.1 if grid_shape_type == .cylinder else 0
    grid_body = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    switch grid_shape_type {
    case .sphere:
        shape_def.baseMaterial.rollingResistance = 0.05
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(grid_body, shape_def, &sphere)
    case .capsule:
        shape_def.baseMaterial.rollingResistance = 0.05
        capsule: b3.Capsule = {{0, 0, 1.276}, {0, 0, 0.476}, 0.15}
        _ = b3.CreateCapsuleShape(grid_body, shape_def, &capsule)
    case .box:
        box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
        _ = b3.CreateHullShape(grid_body, shape_def, &box.base)
    case .cylinder:
        shape_def.baseMaterial.rollingResistance = 0.02
        _ = b3.CreateHullShape(grid_body, shape_def, grid_cylinder_hull)
    }
}

grid_controls :: proc(ctx: ^b3o.SampleContext) {
    if shape_radios(ctx, &grid_shape_type) {
        grid_spawn(ctx)
    }
    scale: b3.Vec3 = grid_scale
    if scale_sliders(ctx, &scale) {
        grid_scale = scale
        b3.Shape_SetMesh(grid_shape, grid_mesh, grid_scale)
    }
}

grid_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "triangle count = %d, bytes = %d", grid_mesh.triangleCount, grid_mesh.byteCount)
    transform: b3.Transform = {{0, 0.01, 0}, b3.Quat_identity}
    b3o.DrawAxes(transform, 1)
}

// ------------------------------------------------------------------------------------------------
// Big Box
// ------------------------------------------------------------------------------------------------

@(private = "file") big_box_cylinder_hull: ^b3.HullData
@(private = "file") big_box_shape_type: ShapeType
@(private = "file") big_box_body: b3.BodyId
@(private = "file") big_box_mesh: ^b3.MeshData
@(private = "file") big_box_shape: b3.ShapeId
@(private = "file") big_box_scale: b3.Vec3

big_box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 6, b3.Pos_zero)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    big_box_mesh = b3.CreateBoxMesh({0, -1, 0}, {50, 1, 50}, true)
    big_box_scale = b3.Vec3_one

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.5
    big_box_shape = b3.CreateMeshShape(ground_id, shape_def, big_box_mesh, big_box_scale)

    big_box_shape_type = .cylinder
    big_box_body = b3.nullBodyId
    big_box_cylinder_hull = b3.CreateCylinder(0.3, 0.15, 0, 32)

    // not ported: m_stepWhilePaused = false (the host has no such mode)
    big_box_spawn(ctx)
}

big_box_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(big_box_cylinder_hull)
    b3.DestroyMesh(big_box_mesh)
}

big_box_spawn :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(big_box_body) {
        b3.DestroyBody(big_box_body)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0.5, 0, 0}
    big_box_body = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.rollingResistance = 0.05

    switch big_box_shape_type {
    case .sphere:
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(big_box_body, shape_def, &sphere)
    case .capsule:
        material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()
        material.rollingResistance = 0.1
        shape_def.materials = &material
        shape_def.materialCount = 1
        capsule: b3.Capsule = {{0, 0, 1.276}, {0, 0, 0.476}, 0.15}
        _ = b3.CreateCapsuleShape(big_box_body, shape_def, &capsule)
    case .box:
        box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
        _ = b3.CreateHullShape(big_box_body, shape_def, &box.base)
    case .cylinder:
        _ = b3.CreateHullShape(big_box_body, shape_def, big_box_cylinder_hull)
    }
}

big_box_controls :: proc(ctx: ^b3o.SampleContext) {
    if shape_radios(ctx, &big_box_shape_type) {
        big_box_spawn(ctx)
    }
    scale: b3.Vec3 = big_box_scale
    if scale_sliders(ctx, &scale) {
        big_box_scale = scale
        b3.Shape_SetMesh(big_box_shape, big_box_mesh, big_box_scale)
    }
}

big_box_render :: proc(ctx: ^b3o.SampleContext) {
    transform: b3.Transform = {{0, 0.01, 0}, b3.Quat_identity}
    b3o.DrawAxes(transform, 1)
}

// ------------------------------------------------------------------------------------------------
// Box
// ------------------------------------------------------------------------------------------------

@(private = "file") box_shape_type: ShapeType
@(private = "file") box_body: b3.BodyId
@(private = "file") box_mesh: ^b3.MeshData
@(private = "file") box_cylinder_hull: ^b3.HullData
@(private = "file") box_shape: b3.ShapeId
@(private = "file") box_scale: b3.Vec3

box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 6, b3.Pos_zero)
    }

    b3o.AddGroundBox(ctx, 20)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, -1, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, 0.25 * b3.PI)
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    box_mesh = b3.CreateBoxMesh({0, 1, 0}, {1, 1, 1}, true)
    box_scale = b3.Vec3_one
    box_shape = b3.CreateMeshShape(ground_id, shape_def, box_mesh, box_scale)

    box_cylinder_hull = b3.CreateCylinder(1, 0.75, 0, 8)

    box_shape_type = .box
    box_body = b3.nullBodyId

    box_spawn(ctx)
}

box_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(box_mesh)
    b3.DestroyHull(box_cylinder_hull)
}

box_spawn :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(box_body) {
        b3.DestroyBody(box_body)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, 1.5, 0}
    if box_shape_type == .cylinder {
        body_def.position.y -= 0.5
    }
    box_body = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    switch box_shape_type {
    case .sphere:
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        _ = b3.CreateSphereShape(box_body, shape_def, &sphere)
    case .capsule:
        capsule: b3.Capsule = {{-0.5, 0, 0}, {0.5, 0, 0}, 0.1}
        _ = b3.CreateCapsuleShape(box_body, shape_def, &capsule)
    case .box:
        box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
        _ = b3.CreateHullShape(box_body, shape_def, &box.base)
    case .cylinder:
        _ = b3.CreateHullShape(box_body, shape_def, box_cylinder_hull)
    }
}

box_controls :: proc(ctx: ^b3o.SampleContext) {
    if shape_radios(ctx, &box_shape_type) {
        box_spawn(ctx)
    }
    scale: b3.Vec3 = box_scale
    if scale_sliders(ctx, &scale) {
        box_scale = scale
        b3.Shape_SetMesh(box_shape, box_mesh, box_scale)
    }
}

// ------------------------------------------------------------------------------------------------
// Reflection
// ------------------------------------------------------------------------------------------------

REFLECTION_HUMAN_COUNT :: 20

@(private = "file") reflection_scale: b3.Vec3
@(private = "file") reflection_grid_mesh: ^b3.MeshData
@(private = "file") reflection_building_mesh: ^b3.MeshData
@(private = "file") reflection_mesh_body: b3.BodyId
@(private = "file") reflection_mesh_shape: b3.ShapeId
@(private = "file") reflection_humans: [REFLECTION_HUMAN_COUNT]shared.Human

reflection_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 40, b3.Pos_zero)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    {
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        reflection_grid_mesh = b3.CreateGridMesh(20, 20, 2, 2, true)
        _ = b3.CreateMeshShape(body, shape_def, reflection_grid_mesh, b3.Vec3_one)
    }

    {
        path_buffer: [512]u8
        reflection_building_mesh = shared.CreateMeshData(shared.MeshPath("building.obj", path_buffer[:]), 1, false, false, true, true)

        mesh_shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        materials: [3]b3.SurfaceMaterial = {
            {friction = 0.6},
            {friction = 0, restitution = 0.95, userMaterialId = 1},
            {friction = 0.2, restitution = 0.2, userMaterialId = 2},
        }
        mesh_shape_def.materials = &materials[0]
        mesh_shape_def.materialCount = 3

        body_def.position = {-10, 0, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        reflection_scale = {-1, 1, 1}
        body_def.position = {10, 0, 0}
        reflection_mesh_body = b3.CreateBody(ctx.world, body_def)

        reflection_mesh_shape = b3.nullShapeId
        if reflection_building_mesh != nil {
            _ = b3.CreateMeshShape(body, mesh_shape_def, reflection_building_mesh, b3.Vec3_one)
            reflection_mesh_shape = b3.CreateMeshShape(reflection_mesh_body, mesh_shape_def, reflection_building_mesh, reflection_scale)
        }
    }

    body_def.type = .dynamicBody
    {
        body_def.position = {6, 15, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
        shape_def.baseMaterial.rollingResistance = 0.2
        shape_def.baseMaterial.userMaterialId = 42
        _ = b3.CreateSphereShape(body, shape_def, &sphere)
    }

    {
        body_def.position = {9, 15, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        capsule: b3.Capsule = {{-0.5, 0.5, 0}, {0.5, 0, 0}, 0.25}
        shape_def.baseMaterial.rollingResistance = 0.2
        shape_def.baseMaterial.userMaterialId = 11
        _ = b3.CreateCapsuleShape(body, shape_def, &capsule)
    }

    {
        body_def.position = {12, 15, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        hull: b3.BoxHull = b3.MakeBoxHull(0.25, 0.5, 0.75)
        shape_def.baseMaterial.userMaterialId = 555
        _ = b3.CreateHullShape(body, shape_def, &hull.base)
    }

    friction_torque: f32 = 5
    hertz: f32 = 1
    damping_ratio: f32 = 0.7
    colorize: bool = false
    for human_index in 0 ..< REFLECTION_HUMAN_COUNT {
        reflection_humans[human_index] = {}
        position: b3.Pos = {-14 + 1.5 * f32(human_index), 8, 0}
        shared.CreateHuman(&reflection_humans[human_index], ctx.world, position, friction_torque, hertz, damping_ratio, i32(human_index), nil, colorize)
    }
}

reflection_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(reflection_grid_mesh)
    shared.DestroyMeshData(reflection_building_mesh)
    for i in 0 ..< REFLECTION_HUMAN_COUNT {
        shared.DestroyHuman(&reflection_humans[i])
    }
}

reflection_controls :: proc(ctx: ^b3o.SampleContext) {
    // Each axis is a pair of radio buttons on one value: -1 or +1
    changed: bool = false
    scale: b3.Vec3 = reflection_scale
    for axis in 0 ..< 3 {
        value: i32 = 0 if scale[axis] < 0 else 1
        neg_label: string = "Neg X"
        pos_label: string = "Pos X"
        switch axis {
        case 1:
            neg_label, pos_label = "Neg Y", "Pos Y"
        case 2:
            neg_label, pos_label = "Neg Z", "Pos Z"
        }
        if b3o.UiRadio(ctx.ui, neg_label, &value, 0) {
            scale[axis] = -1
            changed = true
        }
        if b3o.UiRadio(ctx.ui, pos_label, &value, 1) {
            scale[axis] = 1
            changed = true
        }
    }

    if changed {
        reflection_scale = scale
        if reflection_building_mesh != nil {
            b3.Shape_SetMesh(reflection_mesh_shape, reflection_building_mesh, reflection_scale)
        }
    }
}

reflection_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "scale = (%.2g, %.2g, %.2g)", reflection_scale.x, reflection_scale.y, reflection_scale.z)
    b3o.DrawTextLine(ctx, "surface type = %d", int(ctx.user_material_id))
}

// ------------------------------------------------------------------------------------------------
// Height Field
// ------------------------------------------------------------------------------------------------

@(private = "file") hf_ground: b3.BodyId
@(private = "file") hf_body1: b3.BodyId
@(private = "file") hf_body2: b3.BodyId
@(private = "file") hf_amplitude: f32
@(private = "file") hf_scale: b3.Vec3
@(private = "file") hf_ray_origin: b3.Vec3
@(private = "file") hf_ray_translation: b3.Vec3
@(private = "file") hf_field: ^b3.HeightFieldData
@(private = "file") hf_radius: f32
@(private = "file") hf_row_count: i32
@(private = "file") hf_column_count: i32
@(private = "file") hf_holes: bool

HeightCastContext :: struct {
    point: b3.Pos,
    normal: b3.Vec3,
    fraction: f32,
    hit: bool,
}

height_field_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 40, b3.Pos_zero)
    }

    // The C++ picks 400 x 400 for release builds and 10 x 10 for debug builds
    when ODIN_DEBUG {
        hf_row_count = 10
        hf_column_count = 10
    } else {
        hf_row_count = 400
        hf_column_count = 400
    }

    hf_ground = {}
    hf_body1 = {}
    hf_body2 = {}
    hf_amplitude = 0.75
    hf_holes = false
    hf_ray_origin = {5.5, 4, 1.01}
    hf_ray_translation = {0, -8, 0}
    hf_radius = 0.2
    hf_field = nil
    hf_scale = {}

    height_field_scene(ctx)
}

height_field_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHeightField(hf_field)
}

height_field_scene :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(hf_ground) {
        b3.DestroyBody(hf_ground)
        hf_ground = {}
    }
    if b3.IS_NON_NULL(hf_body1) {
        b3.DestroyBody(hf_body1)
        hf_body1 = {}
    }
    if b3.IS_NON_NULL(hf_body2) {
        b3.DestroyBody(hf_body2)
        hf_body2 = {}
    }
    if hf_field != nil {
        b3.DestroyHeightField(hf_field)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    hf_scale = {2, 2 * hf_amplitude, 2}

    if hf_amplitude == 0 {
        hf_field = b3.CreateGrid(hf_row_count, hf_column_count, hf_scale, hf_holes)
    } else {
        hf_field = b3.CreateWave(hf_row_count, hf_column_count, hf_scale, 0.1, 0.03333, hf_holes)
    }

    body_def.position = {-0.5 * hf_field.scale.x * f32(hf_column_count - 1), 0, -0.5 * hf_field.scale.z * f32(hf_row_count - 1)}
    hf_ground = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHeightFieldShape(hf_ground, shape_def, hf_field)
    // the C++ has an #if 0 block with a sphere and a box dropped on the field: not part of the sample
}

height_field_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiSliderInt(ctx.ui, "columns", &hf_column_count, 1, 500) {
        height_field_scene(ctx)
    }
    if b3o.UiSliderInt(ctx.ui, "rows", &hf_row_count, 1, 500) {
        height_field_scene(ctx)
    }
    if b3o.UiSlider(ctx.ui, "amplitude", &hf_amplitude, 0, 2) {
        height_field_scene(ctx)
    }
    if b3o.UiCheckbox(ctx.ui, "holes", &hf_holes) {
        height_field_scene(ctx)
    }

    half_width: f32 = 0.5 * hf_scale.x * f32(hf_column_count - 1)
    half_depth: f32 = 0.5 * hf_scale.z * f32(hf_row_count - 1)
    _ = b3o.UiSlider(ctx.ui, "ray x", &hf_ray_origin.x, -2 * hf_radius - half_width, 2 * hf_radius + half_width)
    _ = b3o.UiSlider(ctx.ui, "ray z", &hf_ray_origin.z, -2 * hf_radius - half_depth, 2 * hf_radius + half_depth)
    _ = b3o.UiSlider(ctx.ui, "delta x", &hf_ray_translation.x, -2 * hf_scale.x * f32(hf_column_count - 1), 2 * hf_scale.x * f32(hf_column_count - 1))
    _ = b3o.UiSlider(ctx.ui, "delta z", &hf_ray_translation.z, -2 * hf_scale.z * f32(hf_row_count - 1), 2 * hf_scale.z * f32(hf_row_count - 1))
    _ = b3o.UiSlider(ctx.ui, "radius", &hf_radius, 0, 1)
}

// Finds the closest hit
height_field_cast_callback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, material_id: u64, triangle_index: i32, child_index: i32, user_context: rawptr) -> f32 {
    cast_context: ^HeightCastContext = cast(^HeightCastContext)user_context
    cast_context.point = point
    cast_context.normal = normal
    cast_context.fraction = fraction
    cast_context.hit = true

    // Returning the fraction clips the ray and continues to the next shape. Shapes are not reported in order, clipping still yields the closest.
    return fraction
}

height_field_render :: proc(ctx: ^b3o.SampleContext) {
    transform: b3.Transform = {{0, 0.1, 0}, b3.Quat_identity}
    b3o.DrawAxes(transform, 0.5)

    if hf_radius == 0 {
        origin: b3.Pos = hf_ray_origin
        result: b3.RayResult = b3.World_CastRayClosest(ctx.world, origin, hf_ray_translation, b3.DefaultQueryFilter())

        b3o.DrawPoint(origin, 6, b3o.MakeColor(.GreenYellow))
        b3o.DrawPoint(origin + hf_ray_translation, 6, b3o.MakeColor(.Red))
        b3o.DrawLine(origin, origin + hf_ray_translation, b3o.MakeColor(.Gray))

        if result.hit {
            point: b3.Pos = result.point
            b3o.DrawLine(point, point + 0.5 * result.normal, b3o.MakeColor(.Gray))
            b3o.DrawPoint(point, 10, b3o.MakeColor(.Orange))
        }
    } else {
        proxy: b3.ShapeProxy = {
            points = &hf_ray_origin,
            count  = 1,
            radius = hf_radius,
        }

        result: HeightCastContext
        result.fraction = 1
        _ = b3.World_CastShape(ctx.world, b3.Pos_zero, proxy, hf_ray_translation, b3.DefaultQueryFilter(), height_field_cast_callback, &result)

        origin: b3.Pos = hf_ray_origin
        b3o.DrawPoint(origin, 2, b3o.MakeColor(.Green))
        b3o.DrawPoint(origin + hf_ray_translation, 2, b3o.MakeColor(.Red))
        b3o.DrawLine(origin, origin + hf_ray_translation, b3o.MakeColor(.Yellow))

        sphere: b3.Sphere = {b3.Vec3_zero, hf_radius}
        sphere_xf: b3.Transform = {hf_ray_origin + result.fraction * hf_ray_translation, b3.Quat_identity}
        b3o.DrawSolidSphere(sphere_xf, sphere, b3o.MakeColor(.Orange))

        if result.hit {
            point: b3.Pos = result.point
            b3o.DrawLine(point, point + 0.5 * result.normal, b3o.MakeColor(.Green))
            b3o.DrawPoint(point, 6, b3o.MakeColor(.Purple))
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Viewer
// ------------------------------------------------------------------------------------------------

VIEWER_MESH_COUNT :: 4
VIEWER_DEGENERATE_CAPACITY :: 64

@(private = "file") viewer_temp_mesh: shared.TempMesh
@(private = "file") viewer_mesh: ^b3.MeshData
@(private = "file") viewer_body: b3.BodyId
@(private = "file") viewer_area: f32
@(private = "file") viewer_weld_tolerance_mm: f32
@(private = "file") viewer_build_time: f32
@(private = "file") viewer_mesh_index: i32
@(private = "file") viewer_degenerate_triangles: [VIEWER_DEGENERATE_CAPACITY]i32
@(private = "file") viewer_draw_level: i32
@(private = "file") viewer_height: i32
@(private = "file") viewer_median_split: bool
@(private = "file") viewer_concave_edges: bool
@(private = "file") viewer_weld_vertices: bool

// The surface area of the internal nodes (the leaves are skipped)
compute_internal_surface_area :: proc(data: ^b3.MeshData) -> f32 {
    nodes: [^]b3.MeshNode = cast([^]b3.MeshNode)b3.GetMeshNodes(data).?
    area: f32 = 0
    for i in 1 ..< int(data.nodeCount) {
        node: ^b3.MeshNode = &nodes[i]
        if node.data.asLeaf.type == 3 {
            continue
        }
        box: b3.AABB = {node.lowerBound, node.upperBound}
        area += b3.AABB_Area(box)
    }
    return area
}

viewer_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 50, b3.Pos_zero)
    }

    viewer_temp_mesh = {}
    viewer_mesh_index = 0
    viewer_mesh = nil
    viewer_body = b3.nullBodyId
    viewer_median_split = true
    viewer_concave_edges = true
    viewer_weld_vertices = true
    viewer_weld_tolerance_mm = 1.5
    viewer_area = 0
    viewer_draw_level = -1
    viewer_height = 0
    viewer_build_time = 0
    ctx.launch_speed_scale = 1

    viewer_load(ctx)
}

viewer_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyMeshData(viewer_mesh)
    viewer_mesh = nil
    shared.DestroyTempMesh(&viewer_temp_mesh)
}

viewer_load :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(viewer_body) {
        b3.DestroyBody(viewer_body)
        viewer_body = b3.nullBodyId
    }

    if viewer_mesh != nil {
        b3.DestroyMesh(viewer_mesh)
        viewer_mesh = nil
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    viewer_body = b3.CreateBody(ctx.world, body_def)
    scale: f32 = 0.01

    file_names: [VIEWER_MESH_COUNT]string = {"voxel_mesh_01.obj", "voxel_mesh_02.obj", "voxel_mesh_03.obj", "voxel_mesh_04.obj"}
    path_buffer: [512]u8
    path: string = shared.MeshPath(file_names[viewer_mesh_index], path_buffer[:])

    if !shared.LoadTempMesh(path, &viewer_temp_mesh, scale, true) {
        viewer_build_time = 0
        viewer_area = 0
        viewer_height = 0
        viewer_draw_level = -1
        return
    }

    def: b3.MeshDef
    def.vertices = raw_data(viewer_temp_mesh.vertices)
    def.vertexCount = i32(len(viewer_temp_mesh.vertices))
    def.indices = raw_data(viewer_temp_mesh.indices)
    def.triangleCount = i32(len(viewer_temp_mesh.indices) / 3)
    def.materialIndices = raw_data(viewer_temp_mesh.materialIndices)
    def.useMedianSplit = viewer_median_split
    def.identifyEdges = viewer_concave_edges
    def.weldVertices = viewer_weld_vertices
    def.weldTolerance = 0.001 * viewer_weld_tolerance_mm

    start_ticks: u64 = b3.GetTicks()
    viewer_mesh = b3.CreateMesh(def, &viewer_degenerate_triangles[0], VIEWER_DEGENERATE_CAPACITY)
    viewer_build_time = b3.GetMilliseconds(start_ticks)

    if viewer_mesh == nil {
        viewer_area = 0
        viewer_height = 0
        viewer_draw_level = -1
        return
    }

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateMeshShape(viewer_body, shape_def, viewer_mesh, b3.Vec3_one)

    viewer_area = compute_internal_surface_area(viewer_mesh)
    viewer_height = b3o.GetMeshHeight(viewer_mesh)
    viewer_draw_level = clamp(viewer_draw_level, -1, viewer_height)
}

VIEWER_COLORS :: [20]b3.HexColor {
    .AliceBlue, .AntiqueWhite, .Aqua, .Aquamarine, .Azure,
    .Beige, .Bisque, .BlanchedAlmond, .Blue, .BlueViolet,
    .Brown, .Burlywood, .CadetBlue, .Chartreuse, .Chocolate,
    .Coral, .CornflowerBlue, .Cornsilk, .Crimson, .Cyan,
}

// The nodes of one level of the tree. The C++ walks breadth first with a queue; depth first reaches the same nodes without allocating.
viewer_draw_nodes :: proc(nodes: [^]b3.MeshNode, index: int, level: i32) {
    node: ^b3.MeshNode = &nodes[index]
    if level == viewer_draw_level {
        box: b3.AABB = {node.lowerBound, node.upperBound}
        colors: [20]b3.HexColor = VIEWER_COLORS
        b3o.DrawBounds(box, 0, b3o.MakeColor(colors[level % 20]))

        axis: u32 = node.data.asNode.axis
        center: b3.Vec3 = b3.AABB_Center(box)
        switch axis {
        case 0:
            b3o.DrawArrow(center, center + 0.1 * b3.Vec3_axisX, b3o.MakeColor(.Red))
        case 1:
            b3o.DrawArrow(center, center + 0.1 * b3.Vec3_axisY, b3o.MakeColor(.Green))
        case 2:
            b3o.DrawArrow(center, center + 0.1 * b3.Vec3_axisZ, b3o.MakeColor(.Blue))
        case:
            b3o.DrawSolidSphere(b3.Transform_identity, {center, 0.03}, b3o.MakeColor(.Orange))
        }
        return
    }

    is_leaf: bool = node.data.asNode.axis == 3
    if !is_leaf {
        // internal knowledge of how the node data is organized: the first child follows the node
        viewer_draw_nodes(nodes, index + 1, level + 1)
        viewer_draw_nodes(nodes, index + int(node.data.asNode.childOffset), level + 1)
    }
}

viewer_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiSliderInt(ctx.ui, "index", &viewer_mesh_index, 0, VIEWER_MESH_COUNT - 1) {
        viewer_load(ctx)
    }

    split: i32 = 0 if viewer_median_split else 1
    if b3o.UiRadio(ctx.ui, "median split", &split, 0) {
        viewer_median_split = true
        viewer_load(ctx)
    }
    if b3o.UiRadio(ctx.ui, "sah binning", &split, 1) {
        viewer_median_split = false
        viewer_load(ctx)
    }

    if b3o.UiCheckbox(ctx.ui, "concave edges", &viewer_concave_edges) {
        viewer_load(ctx)
    }
    if b3o.UiCheckbox(ctx.ui, "weld vertices", &viewer_weld_vertices) {
        viewer_load(ctx)
    }
    if b3o.UiSlider(ctx.ui, "tolerance", &viewer_weld_tolerance_mm, 0, 10) {
        viewer_load(ctx)
    }

    _ = b3o.UiSliderInt(ctx.ui, "draw level", &viewer_draw_level, -1, viewer_height)
}

viewer_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes(b3.Transform_identity, 1)

    if viewer_mesh == nil {
        b3o.DrawTextLine(ctx, "mesh failed to load")
        return
    }

    b3o.DrawTextLine(ctx, "triangle count = %d", viewer_mesh.triangleCount)
    b3o.DrawTextLine(ctx, "vertex count = %d", viewer_mesh.vertexCount)
    b3o.DrawTextLine(ctx, "degenerate count = %d", viewer_mesh.degenerateCount)
    b3o.DrawTextLine(ctx, "node area = %g", viewer_area)
    b3o.DrawTextLine(ctx, "height = %d", viewer_height)
    b3o.DrawTextLine(ctx, "build time (ms) = %g", viewer_build_time)

    if viewer_draw_level >= 0 && viewer_mesh.nodeCount > 0 {
        viewer_draw_nodes(cast([^]b3.MeshNode)b3.GetMeshNodes(viewer_mesh).?, 0, 0)
    }

    offset: b3.Vec3 = {0.01, 0.01, 0.01}
    for i in 0 ..< min(int(viewer_mesh.degenerateCount), VIEWER_DEGENERATE_CAPACITY) {
        triangle_index: i32 = viewer_degenerate_triangles[i]
        i1: i32 = viewer_temp_mesh.indices[3 * triangle_index + 0]
        i2: i32 = viewer_temp_mesh.indices[3 * triangle_index + 1]
        i3: i32 = viewer_temp_mesh.indices[3 * triangle_index + 2]
        v1: b3.Vec3 = viewer_temp_mesh.vertices[i1]
        v2: b3.Vec3 = viewer_temp_mesh.vertices[i2]
        v3: b3.Vec3 = viewer_temp_mesh.vertices[i3]

        p: b3.Vec3 = (1.0 / 3.0) * (v1 + v2 + v3)
        b3o.DrawPoint(p, 10, b3o.MakeColor(.Cyan))
        b3o.DrawString3D(p + offset, b3o.MakeColor(.Orange), "%d", triangle_index)

        b3o.DrawPoint(v1, 10, b3o.MakeColor(.Red))
        b3o.DrawPoint(v2, 10, b3o.MakeColor(.Green))
        b3o.DrawPoint(v3, 10, b3o.MakeColor(.Blue))
        b3o.DrawString3D(v1 + offset, b3o.MakeColor(.Red), "%d", i1)
        b3o.DrawString3D(v2 + offset, b3o.MakeColor(.Green), "%d", i2)
        b3o.DrawString3D(v3 + offset, b3o.MakeColor(.Blue), "%d", i3)
    }
}

// ------------------------------------------------------------------------------------------------
// Creation Benchmark
// Results 9/29/25 of the C++: base median split 0.222 ms per mesh, weld 0.526, weld + edge 0.755
// ------------------------------------------------------------------------------------------------

BENCHMARK_MESH_COUNT :: 4

@(private = "file") benchmark_temp_meshes: [BENCHMARK_MESH_COUNT]shared.TempMesh
@(private = "file") benchmark_time: f32

benchmark_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 40, b3.Pos_zero)
    }

    benchmark_temp_meshes = {}
    names: [BENCHMARK_MESH_COUNT]string = {"voxel_mesh_01.obj", "voxel_mesh_02.obj", "voxel_mesh_03.obj", "voxel_mesh_04.obj"}
    for i in 0 ..< BENCHMARK_MESH_COUNT {
        path_buffer: [512]u8
        _ = shared.LoadTempMesh(shared.MeshPath(names[i], path_buffer[:]), &benchmark_temp_meshes[i], 0.01, true)
    }

    benchmark_time = max(f32)
}

benchmark_destroy :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< BENCHMARK_MESH_COUNT {
        shared.DestroyTempMesh(&benchmark_temp_meshes[i])
    }
}

// The C++ never steps the world here; the host steps the (empty) one after this, which keeps the frame counters of the framework honest
benchmark_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    compute_area: bool = false
    iterations: int = 1 when ODIN_DEBUG else 10
    triangle_count: i32 = 0
    area: f32 = 0

    for i in 0 ..< iterations {
        start_ticks: u64 = b3.GetTicks()

        for j in 0 ..< BENCHMARK_MESH_COUNT {
            mesh: ^shared.TempMesh = &benchmark_temp_meshes[j]
            if len(mesh.indices) < 3 {
                continue
            }
            def: b3.MeshDef
            def.vertices = raw_data(mesh.vertices)
            def.vertexCount = i32(len(mesh.vertices))
            def.indices = raw_data(mesh.indices)
            def.triangleCount = i32(len(mesh.indices) / 3)
            def.materialIndices = raw_data(mesh.materialIndices)
            def.useMedianSplit = true
            def.identifyEdges = false
            def.weldVertices = true
            def.weldTolerance = 0.0015

            mesh_data: ^b3.MeshData = b3.CreateMesh(def, nil, 0)
            if mesh_data == nil {
                continue
            }

            if i == 0 {
                triangle_count += mesh_data.triangleCount
            }
            if compute_area && i == 0 {
                area += compute_internal_surface_area(mesh_data)
            }

            b3.DestroyMesh(mesh_data)
        }

        ms: f32 = b3.GetMilliseconds(start_ticks)
        benchmark_time = min(benchmark_time, ms)
    }

    b3o.DrawTextLine(ctx, "triangle count = %d, area = %g", triangle_count, area)
    b3o.DrawTextLine(ctx, "total time = %.4f ms", benchmark_time)
    b3o.DrawTextLine(ctx, "time per mesh = %.4f ms", benchmark_time / BENCHMARK_MESH_COUNT)
}

// The C++ draws nothing here; the axes keep the view from being empty (the smoke test of the samples expects a drawing)
benchmark_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes(b3.Transform_identity, 1)
}

// ------------------------------------------------------------------------------------------------
// Voxel
// ------------------------------------------------------------------------------------------------

@(private = "file") voxel_mesh_data: ^b3.MeshData

voxel_create :: proc(ctx: ^b3o.SampleContext) {
    // far from the origin to test large world coordinates
    origin: b3.Pos = {5000, 3500, -7000}

    if !ctx.restart {
        b3o.SetView(ctx, -115, 5, 5, origin + b3.Vec3{0, 10, 0})
    }

    ctx.launch_speed_scale = 1
    voxel_mesh_data = nil

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "ground"
        body_def.position = origin
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        scale: f32 = 0.01
        temp_mesh: shared.TempMesh
        defer shared.DestroyTempMesh(&temp_mesh)
        path_buffer: [512]u8
        _ = shared.LoadTempMesh(shared.MeshPath("collision_mesh_01.obj", path_buffer[:]), &temp_mesh, scale, true)

        if len(temp_mesh.indices) >= 3 {
            def: b3.MeshDef
            def.vertices = raw_data(temp_mesh.vertices)
            def.vertexCount = i32(len(temp_mesh.vertices))
            def.indices = raw_data(temp_mesh.indices)
            def.triangleCount = i32(len(temp_mesh.indices) / 3)
            def.materialIndices = raw_data(temp_mesh.materialIndices)
            def.useMedianSplit = true

            // this has a big impact on stability because the faces are nearly coplanar
            def.identifyEdges = true

            def.weldVertices = true
            def.weldTolerance = 0.002

            voxel_mesh_data = b3.CreateMesh(def, nil, 0)

            if voxel_mesh_data != nil {
                shape_def: b3.ShapeDef = b3.DefaultShapeDef()
                _ = b3.CreateMeshShape(ground_id, shape_def, voxel_mesh_data, b3.Vec3_one)
            }
        }
    }

    {
        points: [16]b3.Vec3
        points[0] = {-3.13548756, 3.81141949, 237.289047}
        points[1] = {-16.2333279, -23.4977913, 235.486603}
        points[2] = {-13.8834839, 6.20244455, 23.7760544}
        points[3] = {14.0794125, 4.63170528, 24.9530792}
        points[4] = {3.98322797, -16.4192238, 236.704071}
        points[5] = {-23.3520412, -3.26714420, 236.071594}
        points[6] = {13.4517860, -6.94963741, 24.4085312}
        points[7] = {-5.24953651, 13.9316301, 24.5058060}
        points[8] = {-4.65071201, -24.1484108, 235.974121}
        points[9] = {-14.5111103, -5.37889385, 23.2315063}
        points[10] = {6.33307076, 13.2810068, 24.9935150}
        points[11] = {4.81784487, -14.6788225, 23.6787796}
        points[12] = {-14.7180958, 4.46204281, 236.801331}
        points[13] = {-23.9796677, -14.8484812, 235.527039}
        points[14] = {4.61085415, -4.83788204, 237.248611}
        points[15] = {-6.76476669, -14.0281992, 23.1910706}

        for i in 0 ..< 16 {
            p: b3.Vec3 = points[i]
            points[i] = 0.01 * b3.Vec3{p.y, p.z, p.x}
        }

        hull: ^b3.HullData = b3.CreateHull(&points[0], 16, 16)
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "cylinder"
        body_def.type = .dynamicBody
        body_def.position = {5020.27734, 3506.22559, -6986.48584}
        body_def.rotation = quaternion(x = 0.664546967, y = 0.669287264, z = 0.135021493, w = 0.303646326)

        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.rollingResistance = 0.1
        _ = b3.CreateHullShape(body_id, shape_def, hull)
        b3.DestroyHull(hull)
    }
    // not ported: the commented out human of the C++ and its unused Human member
}

voxel_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyMeshData(voxel_mesh_data)
}

// ------------------------------------------------------------------------------------------------
// Hollow Box
// Pause this to check contact manifolds for axis aligned collisions.
// ------------------------------------------------------------------------------------------------

@(private = "file") hollow_mesh: ^b3.MeshData

hollow_box_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 30, b3.Pos_zero)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        hollow_mesh = b3.CreateHollowBoxMesh({0, 0, 0}, {10, 10, 10})
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateMeshShape(ground_id, shape_def, hollow_mesh, b3.Vec3_one)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.gravityScale = 0
    body_def.enableSleep = false
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    {
        cylinder_hull: ^b3.HullData = b3.CreateCylinder(1, 0.25, 0, 8)

        positions: [6]b3.Pos = {
            {0, -10.2, 0}, {0, 9.2, 0}, {-9.8, 0, 0},
            {9.8, 0, 0}, {0, 0, -9.8}, {0, 0, 9.8},
        }

        for i in 0 ..< 6 {
            body_def.position = positions[i]
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, cylinder_hull)
        }

        b3.DestroyHull(cylinder_hull)
    }

    {
        capsule: b3.Capsule = {{0, 0, 0}, {0, 1, 0}, 0.25}
        positions: [8]b3.Pos = {
            {0, -10.2, 2}, {0, 9.2, 2},
            {0, -9.9, 4}, {0, 8.9, 4},
            {-9.8, 2, 0},
            {9.8, 2, 0}, {0, 2, -9.8}, {0, 2, 9.8},
        }

        for i in 0 ..< 8 {
            body_def.position = positions[i]
            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
        }
    }
}

hollow_box_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(hollow_mesh)
}

hollow_box_render :: proc(ctx: ^b3o.SampleContext) {
    transform: b3.Transform = {{0, 0.01, 0}, b3.Quat_identity}
    b3o.DrawAxes(transform, 1)
}

// ------------------------------------------------------------------------------------------------
// Wedged Sphere
// A sphere fitted inside an inward facing sphere mesh. Every triangle is in range and every contact
// normal is different, so the manifolds cannot be merged. From a voxel cavity filled with wedged debris.
// The sphere should stay inside and go to sleep.
// ------------------------------------------------------------------------------------------------

// 20 faces of the icosahedron, each cut into 4^depth triangles; the deepest level is 4 (5120 triangles)
WEDGED_MAX_TRIANGLES :: 20 * 256
WEDGED_MAX_VERTICES :: 3 * WEDGED_MAX_TRIANGLES

@(private = "file") wedged_mesh: ^b3.MeshData
@(private = "file") wedged_ground: b3.BodyId
@(private = "file") wedged_body: b3.BodyId
@(private = "file") wedged_subdivisions: i32
@(private = "file") wedged_triangle_count: i32
@(private = "file") wedged_build_step: int
@(private = "file") wedged_sleep_step: int
@(private = "file") wedged_max_manifold_count: i32
@(private = "file") wedged_fit: f32
@(private = "file") wedged_fit_edited: bool
@(private = "file") wedged_radius: f32
@(private = "file") wedged_inscribed_radius: f32
@(private = "file") wedged_max_offset: f32
@(private = "file") wedged_max_speed: f32
@(private = "file") wedged_vertices: [WEDGED_MAX_VERTICES]b3.Vec3
@(private = "file") wedged_indices: [WEDGED_MAX_VERTICES]i32
@(private = "file") wedged_vertex_count: int

wedged_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 20, 4, b3.Pos_zero)
    }

    wedged_mesh = nil
    wedged_ground = b3.nullBodyId
    wedged_body = b3.nullBodyId
    wedged_subdivisions = 3
    wedged_fit = 5
    wedged_fit_edited = false
    wedged_triangle_count = 0

    wedged_build(ctx)
}

wedged_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(wedged_mesh)
}

wedged_subdivide :: proc(a, b, c: b3.Vec3, depth: i32) {
    if depth == 0 {
        wedged_vertices[wedged_vertex_count + 0] = a
        wedged_vertices[wedged_vertex_count + 1] = b
        wedged_vertices[wedged_vertex_count + 2] = c
        wedged_vertex_count += 3
        return
    }

    ab: b3.Vec3 = b3.Normalize(a + b)
    bc: b3.Vec3 = b3.Normalize(b + c)
    ca: b3.Vec3 = b3.Normalize(c + a)
    wedged_subdivide(a, ab, ca, depth - 1)
    wedged_subdivide(ab, b, bc, depth - 1)
    wedged_subdivide(ca, bc, c, depth - 1)
    wedged_subdivide(ab, bc, ca, depth - 1)
}

wedged_build :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(wedged_body) {
        b3.DestroyBody(wedged_body)
        b3.DestroyBody(wedged_ground)
        b3.DestroyMesh(wedged_mesh)
    }

    // Unit icosphere as a triangle soup, welded by the mesh builder
    t: f32 = 0.5 * (1 + 2.2360679775) // golden ratio, sqrt(5) is 2.2360679775
    corners: [12]b3.Vec3 = {
        {-1, t, 0}, {1, t, 0}, {-1, -t, 0}, {1, -t, 0},
        {0, -1, t}, {0, 1, t}, {0, -1, -t}, {0, 1, -t},
        {t, 0, -1}, {t, 0, 1}, {-t, 0, -1}, {-t, 0, 1},
    }

    faces: [20][3]int = {
        {0, 11, 5}, {0, 5, 1}, {0, 1, 7}, {0, 7, 10}, {0, 10, 11}, {1, 5, 9}, {5, 11, 4},
        {11, 10, 2}, {10, 7, 6}, {7, 1, 8}, {3, 9, 4}, {3, 4, 2}, {3, 2, 6}, {3, 6, 8},
        {3, 8, 9}, {4, 9, 5}, {2, 4, 11}, {6, 2, 10}, {8, 6, 7}, {9, 8, 1},
    }

    wedged_vertex_count = 0
    for i in 0 ..< 20 {
        wedged_subdivide(b3.Normalize(corners[faces[i][0]]), b3.Normalize(corners[faces[i][1]]), b3.Normalize(corners[faces[i][2]]), wedged_subdivisions)
    }

    wedged_triangle_count = i32(wedged_vertex_count / 3)

    // The flat faces sit inside the unit sphere. The closest one bounds the largest sphere that fits.
    wedged_inscribed_radius = 1
    for i in 0 ..< int(wedged_triangle_count) {
        a: b3.Vec3 = wedged_vertices[3 * i + 0]
        b: b3.Vec3 = wedged_vertices[3 * i + 1]
        c: b3.Vec3 = wedged_vertices[3 * i + 2]
        normal: b3.Vec3 = b3.Normalize(b3.Cross(b - a, c - a))
        wedged_inscribed_radius = min(wedged_inscribed_radius, abs(b3.Dot(normal, a)))

        // Reverse the winding so the triangles face the center
        wedged_indices[3 * i + 0] = i32(3 * i + 0)
        wedged_indices[3 * i + 1] = i32(3 * i + 2)
        wedged_indices[3 * i + 2] = i32(3 * i + 1)
    }

    mesh_def: b3.MeshDef
    mesh_def.vertices = &wedged_vertices[0]
    mesh_def.indices = &wedged_indices[0]
    mesh_def.vertexCount = i32(wedged_vertex_count)
    mesh_def.triangleCount = wedged_triangle_count
    mesh_def.weldVertices = true
    mesh_def.weldTolerance = 1.0e-4
    mesh_def.identifyEdges = true
    wedged_mesh = b3.CreateMesh(mesh_def, nil, 0)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    wedged_ground = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateMeshShape(wedged_ground, shape_def, wedged_mesh, b3.Vec3_one)

    body_def.type = .dynamicBody
    wedged_body = b3.CreateBody(ctx.world, body_def)

    wedged_radius = wedged_inscribed_radius + 0.001 * wedged_fit
    sphere: b3.Sphere = {b3.Vec3_zero, wedged_radius}
    _ = b3.CreateSphereShape(wedged_body, shape_def, &sphere)

    wedged_build_step = ctx.step_count
    wedged_sleep_step = -1
    wedged_max_manifold_count = 0
    wedged_max_offset = 0
    wedged_max_speed = 0
}

wedged_controls :: proc(ctx: ^b3o.SampleContext) {
    rebuild: bool = false

    // the three levels are the radio buttons of the C++ ("320 / 1280 / 5120 triangles")
    if b3o.UiRadio(ctx.ui, "320 triangles", &wedged_subdivisions, 2) { rebuild = true }
    if b3o.UiRadio(ctx.ui, "1280 triangles", &wedged_subdivisions, 3) { rebuild = true }
    if b3o.UiRadio(ctx.ui, "5120 triangles", &wedged_subdivisions, 4) { rebuild = true }

    // Positive is a sphere larger than the cavity. The C++ rebuilds when the slider is let go (IsItemDeactivatedAfterEdit).
    if b3o.UiSlider(ctx.ui, "Fit (mm)", &wedged_fit, -20, 20) {
        wedged_fit_edited = true
    }
    if wedged_fit_edited && !ctx.input.mouse_down[.LEFT] {
        wedged_fit_edited = false
        rebuild = true
    }

    if b3o.UiButton(ctx.ui, "Reset") {
        rebuild = true
    }

    if rebuild {
        wedged_build(ctx)
    }

    if b3o.UiButton(ctx.ui, "Kick") {
        b3.Body_SetLinearVelocity(wedged_body, {6, 7, 3.9})
        b3.Body_SetAwake(wedged_body, true)
        wedged_sleep_step = -1
    }
}

wedged_render :: proc(ctx: ^b3o.SampleContext) {
    manifold_count: i32 = 0
    contact_data: b3.ContactData
    if b3.Body_GetContactData(wedged_body, &contact_data, 1) == 1 {
        manifold_count = contact_data.manifoldCount
    }

    // Surface speed counts spin
    v: b3.Vec3 = b3.Body_GetLinearVelocity(wedged_body)
    w: b3.Vec3 = b3.Body_GetAngularVelocity(wedged_body)
    speed: f32 = b3.Length(v) + wedged_radius * b3.Length(w)
    offset: f32 = b3.Length(b3.Body_GetPosition(wedged_body) - b3.Pos_zero)
    awake: bool = b3.Body_IsAwake(wedged_body)

    wedged_max_manifold_count = max(wedged_max_manifold_count, manifold_count)
    wedged_max_offset = max(wedged_max_offset, offset)
    wedged_max_speed = max(wedged_max_speed, speed)

    if awake {
        wedged_sleep_step = -1
    } else if wedged_sleep_step < 0 {
        wedged_sleep_step = ctx.step_count - wedged_build_step
    }

    b3o.DrawTextLine(ctx, "triangles = %d, sphere radius = %.4f m, cavity radius = %.4f m", wedged_triangle_count, wedged_radius, wedged_inscribed_radius)
    b3o.DrawTextLine(ctx, "manifolds = %d, max %d", manifold_count, wedged_max_manifold_count)
    b3o.DrawTextLine(ctx, "speed = %.3f m/s, max %.3f", speed, wedged_max_speed)
    b3o.DrawTextLine(ctx, "center offset = %.1f mm, max %.1f", 1000 * offset, 1000 * wedged_max_offset)

    if awake {
        b3o.DrawTextLine(ctx, "awake for %d steps", ctx.step_count - wedged_build_step)
    } else {
        b3o.DrawTextLine(ctx, "asleep after %d steps", wedged_sleep_step)
    }

    // The center cannot leave the cavity unless the sphere tunnels
    if wedged_max_offset > wedged_inscribed_radius {
        b3o.DrawTextLine(ctx, "FAIL: tunneled")
    }
}
