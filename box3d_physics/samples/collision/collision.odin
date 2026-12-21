// Port of box3d/samples/sample_collision.cpp: registration, the cast callbacks and the ray / shape cast samples.
// The GJK, distance, time of impact and hull samples are in collision_distance.odin.
package box3d_sample_collision

import "core:math"
import b3 "../../box3d"
import b3o "../.."

@(init)
register_collision :: proc "contextless" () {
    b3o.RegisterSample({category = "Collision", name = "Ray Curtain", create = ray_curtain_create, render = ray_curtain_render, destroy = ray_curtain_destroy})
    b3o.RegisterSample({category = "Collision", name = "Cast World", custom_mouse = true, create = cast_world_create, render = cast_world_render, controls = cast_world_controls, mouse_down = cast_world_mouse_down, destroy = cast_world_destroy})
    b3o.RegisterSample({category = "Collision", name = "Mesh Scale", create = mesh_scale_create, render = mesh_scale_render, controls = mesh_scale_controls, destroy = mesh_scale_destroy})
    b3o.RegisterSample({category = "Collision", name = "Shape Cast", custom_mouse = true, create = shape_cast_create, render = shape_cast_render, controls = shape_cast_controls, mouse_down = shape_cast_mouse_down, mouse_up = shape_cast_mouse_up, mouse_move = shape_cast_mouse_move, destroy = shape_cast_destroy})
    b3o.RegisterSample({category = "Collision", name = "Overlap World", custom_mouse = true, create = overlap_world_create, render = overlap_world_render, mouse_down = overlap_world_mouse_down, mouse_up = overlap_world_mouse_up, mouse_move = overlap_world_mouse_move, destroy = overlap_world_destroy})
    b3o.RegisterSample({category = "Collision", name = "Long Ray Cast", create = long_ray_cast_create, render = long_ray_cast_render, controls = long_ray_cast_controls, destroy = long_ray_cast_destroy})
    b3o.RegisterSample({category = "Collision", name = "Initial Overlap", create = initial_overlap_create, render = initial_overlap_render, controls = initial_overlap_controls, destroy = initial_overlap_destroy})
    b3o.RegisterSample({category = "Collision", name = "Shape Cast Debug", create = shape_cast_debug_create, render = shape_cast_debug_render, destroy = shape_cast_debug_destroy})
    b3o.RegisterSample({category = "Collision", name = "Encroach Cast", create = encroach_cast_create, render = encroach_cast_render, controls = encroach_cast_controls})
    b3o.RegisterSample({category = "Collision", name = "Distance Debug", create = distance_debug_create, render = distance_debug_render, controls = distance_debug_controls, destroy = distance_debug_destroy})
    b3o.RegisterSample({category = "Collision", name = "Shape Distance", custom_mouse = true, create = shape_distance_create, render = shape_distance_render, controls = shape_distance_controls, mouse_down = shape_distance_mouse_down, mouse_up = shape_distance_mouse_up, mouse_move = shape_distance_mouse_move})
    b3o.RegisterSample({category = "Collision", name = "Time of Impact", create = time_of_impact_create, render = time_of_impact_render, controls = time_of_impact_controls})
    b3o.RegisterSample({category = "Collision", name = "Capsule Cast Ray", create = capsule_cast_ray_create, render = capsule_cast_ray_render})
    b3o.RegisterSample({category = "Collision", name = "Hull 2D", create = hull_2d_create, render = hull_2d_render, controls = hull_2d_controls})
}

// ------------------------------------------------------------------------------------------------
// Cast callbacks and helpers shared by the samples
// ------------------------------------------------------------------------------------------------

// Context for ray cast callbacks. Do what you want with this.
CastContext :: struct {
    points: [3]b3.Pos,
    normals: [3]b3.Vec3,
    fractions: [3]f32,
    material_ids: [3]u64,
    triangle_indices: [3]i32,
    child_indices: [3]i32,
    count: i32,
    initial_overlap: bool,
}

// The cast samples read this one without a hit to tell "nothing hit" from a fraction of zero
FLT_MAX :: max(f32)

@(private="file")
cast_store :: proc "contextless" (rc: ^CastContext, index: i32, point: b3.Pos, normal: b3.Vec3, fraction: f32, material_id: u64, triangle_index: i32, child_index: i32) {
    rc.points[index] = point
    rc.normals[index] = normal
    rc.fractions[index] = fraction
    rc.material_ids[index] = material_id
    rc.triangle_indices[index] = triangle_index
    rc.child_indices[index] = child_index
}

// Ignored: a start inside a shape when the sample does not want it, and shapes flagged through the user data
@(private="file")
cast_ignored :: proc "contextless" (rc: ^CastContext, shape_id: b3.ShapeId, fraction: f32) -> bool {
    if !rc.initial_overlap && fraction == 0 {
        return true
    }
    ignore_flag: uintptr = uintptr(b3.Shape_GetUserData(shape_id))
    return ignore_flag == 1
}

// This callback finds the closest hit. This is the most common callback used in games.
RayCastClosestCallback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, material_id: u64, triangle_index: i32, child_index: i32, user_context: rawptr) -> f32 {
    rc: ^CastContext = cast(^CastContext)user_context
    // returning -1 tells the caller to ignore this shape and continue
    if cast_ignored(rc, shape_id, fraction) { return -1 }
    cast_store(rc, 0, point, normal, fraction, material_id, triangle_index, child_index)
    rc.count = 1
    // returning the fraction clips the ray: shapes are not reported in order, but by clipping the last one is the closest
    return fraction
}

// This callback finds any hit. For this type of query we are usually just checking for obstruction, so the hit data is not relevant.
RayCastAnyCallback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, material_id: u64, triangle_index: i32, child_index: i32, user_context: rawptr) -> f32 {
    rc: ^CastContext = cast(^CastContext)user_context
    if cast_ignored(rc, shape_id, fraction) { return -1 }
    cast_store(rc, 0, point, normal, fraction, material_id, triangle_index, child_index)
    rc.count = 1
    // the ray is obstructed: 0 terminates the cast
    return 0
}

// This ray cast collects multiple hits along the ray. Hits come in any order, so with a limited buffer the closest one can be dropped.
RayCastMultipleCallback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, material_id: u64, triangle_index: i32, child_index: i32, user_context: rawptr) -> f32 {
    rc: ^CastContext = cast(^CastContext)user_context
    if cast_ignored(rc, shape_id, fraction) { return -1 }

    count: i32 = rc.count
    assert_contextless(count < 3)
    cast_store(rc, count, point, normal, fraction, material_id, triangle_index, child_index)
    rc.count = count + 1

    if rc.count == 3 {
        // the buffer is full: terminate
        return 0
    }
    // 1 continues without clipping the ray
    return 1
}

// This ray cast collects multiple hits along the ray and sorts them.
RayCastSortedCallback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, material_id: u64, triangle_index: i32, child_index: i32, user_context: rawptr) -> f32 {
    rc: ^CastContext = cast(^CastContext)user_context
    if cast_ignored(rc, shape_id, fraction) { return -1 }

    count: i32 = rc.count
    assert_contextless(count <= 3)

    index: i32 = 3
    for fraction < rc.fractions[index - 1] {
        index -= 1
        if index == 0 {
            break
        }
    }

    if index == 3 {
        // not closer: continue but tell the caller not to consider fractions beyond the largest one acquired (only once the buffer is full)
        return rc.fractions[2]
    }

    for j: i32 = 2; j > index; j -= 1 {
        rc.points[j] = rc.points[j - 1]
        rc.normals[j] = rc.normals[j - 1]
        rc.fractions[j] = rc.fractions[j - 1]
        rc.material_ids[j] = rc.material_ids[j - 1]
        rc.triangle_indices[j] = rc.triangle_indices[j - 1]
        rc.child_indices[j] = rc.child_indices[j - 1]
    }

    cast_store(rc, index, point, normal, fraction, material_id, triangle_index, child_index)
    rc.count = count + 1 if count < 3 else 3

    if rc.count == 3 {
        return rc.fractions[2]
    }
    return 1
}

// DrawSolidSphere & co take world transforms; every sample here uses a translation only
translation_transform :: proc(p: b3.Vec3, q: b3.Quat = b3.Quat_identity) -> b3.WorldTransform {
    return b3.MakeWorldTransform({p = p, q = q})
}

// The three axes of 0.4 length at the origin (drawn by several samples)
draw_small_axes :: proc() {
    b3o.DrawLine(b3.Pos_zero, b3.OffsetPos(b3.Pos_zero, 0.4 * b3.Vec3_axisX), b3o.MakeColor(.Red))
    b3o.DrawLine(b3.Pos_zero, b3.OffsetPos(b3.Pos_zero, 0.4 * b3.Vec3_axisY), b3o.MakeColor(.Green))
    b3o.DrawLine(b3.Pos_zero, b3.OffsetPos(b3.Pos_zero, 0.4 * b3.Vec3_axisZ), b3o.MakeColor(.Blue))
}

// MOD_CTRL / MOD_SHIFT compare equal in the C++: the modifier alone
only_ctrl :: proc(ctx: ^b3o.SampleContext) -> bool {
    return b3o.InputControl(ctx.input) && !b3o.InputShift(ctx.input) && !b3o.InputAlt(ctx.input)
}

only_shift :: proc(ctx: ^b3o.SampleContext) -> bool {
    return b3o.InputShift(ctx.input) && !b3o.InputControl(ctx.input) && !b3o.InputAlt(ctx.input)
}

// ------------------------------------------------------------------------------------------------
// Ray Curtain
// ------------------------------------------------------------------------------------------------

@(private="file")
RayCurtainState :: struct {
    offset: f32,
    abs_speed: f32,
    speed: f32,
    mesh: ^b3.MeshData,
}

@(private="file")
rc_state: RayCurtainState

ray_curtain_create :: proc(ctx: ^b3o.SampleContext) {
    rc_state = {}
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 20, b3.Pos_zero)
    }

    box: b3.BoxHull = b3.MakeBoxHull(0.6, 0.6, 0.6)
    rc_state.mesh = b3.CreateTorusMesh(10, 12, 0.65, 0.35)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .kinematicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    body_def.position = {-6, 3, 0}
    body_def.angularVelocity = {0.8, 0.4, 0.8}
    sphere_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    sphere: b3.Sphere = {b3.Vec3_zero, 0.9}
    _ = b3.CreateSphereShape(sphere_body, shape_def, sphere)

    body_def.position = {-2, 3, 0}
    body_def.angularVelocity = {0.8, 0.4, 0.8}
    capsule_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    capsule: b3.Capsule = {{-0.5, 0, 0}, {0.5, 0, 0}, 0.8}
    _ = b3.CreateCapsuleShape(capsule_body, shape_def, capsule)

    body_def.position = {2, 3, 0}
    body_def.angularVelocity = {0.8, 0.4, 0.8}
    hull_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateHullShape(hull_body, shape_def, &box.base)

    body_def.position = {6, 3, 0}
    body_def.angularVelocity = {0.8, 0.4, 0.8}
    mesh_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateMeshShape(mesh_body, shape_def, rc_state.mesh, b3.Vec3_one)

    rc_state.abs_speed = 0.015
    rc_state.offset = 2
    rc_state.speed = -rc_state.abs_speed
}

ray_curtain_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(rc_state.mesh)
    rc_state.mesh = nil
}

ray_curtain_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)
    draw_small_axes()

    x: f32 = -8
    for x <= 8 {
        ray_origin: b3.Pos = {x, 8, rc_state.offset}
        ray_end: b3.Pos = {x, 0, rc_state.offset}
        ray_translation: b3.Vec3 = b3.SubPos(ray_end, ray_origin)

        result: b3.RayResult = b3.World_CastRayClosest(ctx.world, ray_origin, ray_translation, b3.DefaultQueryFilter())
        if result.hit {
            b3o.DrawLine(result.point, b3.OffsetPos(result.point, 0.5 * result.normal), b3o.MakeColor(.Green))
        }

        b3o.DrawPoint(ray_origin, 4, b3o.MakeColor(.Green))
        b3o.DrawPoint(b3.OffsetPos(ray_origin, ray_translation), 4, b3o.MakeColor(.Red))
        b3o.DrawLine(ray_origin, b3.OffsetPos(ray_origin, ray_translation), b3o.MakeColor(.Yellow))
        x += 0.1
    }

    if rc_state.offset > 2 {
        rc_state.speed = -rc_state.abs_speed
    } else if rc_state.offset < -2 {
        rc_state.speed = rc_state.abs_speed
    }

    if !ctx.pause {
        rc_state.offset += rc_state.speed
    }
}

// ------------------------------------------------------------------------------------------------
// Cast World
// ------------------------------------------------------------------------------------------------

CAST_WORLD_ANY :: 0
CAST_WORLD_CLOSEST :: 1
CAST_WORLD_MULTIPLE :: 2
CAST_WORLD_SORTED :: 3

CAST_TYPE_RAY :: 0
CAST_TYPE_SPHERE :: 1
CAST_TYPE_CAPSULE :: 2
CAST_TYPE_BOX :: 3

CAST_WORLD_MAX_COUNT :: 64
CAST_WORLD_IGNORE_BASE :: 0x7

@(private="file")
CastWorldState :: struct {
    capsule: b3.Capsule,
    sphere: b3.Sphere,
    box: b3.BoxHull,
    mesh: ^b3.MeshData,
    height_field: ^b3.HeightFieldData,

    bodies: [CAST_WORLD_MAX_COUNT]b3.BodyId,
    body_index: int,
    mode: i32,
    cast_type: i32,
    cast_radius: f32,
    initial_overlap: bool,

    origin: b3.Pos,
    translation: b3.Vec3,

    cast_context: CastContext,
}

@(private="file")
cw: CastWorldState

cast_world_create :: proc(ctx: ^b3o.SampleContext) {
    cw = {}
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 20, b3.Pos_zero)
    }

    cw.sphere = {b3.Vec3_zero, 0.9}
    cw.capsule = {{-0.5, 0, 0}, {0.5, 0, 0}, 0.8}
    cw.box = b3.MakeBoxHull(0.6, 0.6, 0.6)
    cw.mesh = b3.CreateTorusMesh(10, 12, 0.65, 0.35)
    cw.height_field = b3.CreateWave(10, 10, 0.5 * b3.Vec3_one, 0.03, 0.09, false)

    cw.body_index = 0
    for i in 0 ..< CAST_WORLD_MAX_COUNT {
        cw.bodies[i] = {}
    }

    cw.mode = CAST_WORLD_CLOSEST
    cw.cast_type = CAST_TYPE_RAY
    cw.cast_radius = 0.5
    cw.origin = {-20, 10, 0}
    cw.translation = {20, 10, 0}
    cw.cast_context = {}
    cw.initial_overlap = false
}

cast_world_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(cw.mesh)
    b3.DestroyHeightField(cw.height_field)
    cw.mesh = nil
    cw.height_field = nil
}

@(private="file")
cast_world_create_shapes :: proc(ctx: ^b3o.SampleContext, shape_type: b3.ShapeType, count: int) {
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.gravityScale = 0

    for _ in 0 ..< count {
        if !b3.IS_NULL(cw.bodies[cw.body_index]) {
            b3.DestroyBody(cw.bodies[cw.body_index])
            cw.bodies[cw.body_index] = b3.nullBodyId
        }

        if cw.body_index % 3 == 0 {
            body_def.type = .kinematicBody
        } else if cw.body_index % 2 == 0 {
            body_def.type = .dynamicBody
        } else {
            body_def.type = .staticBody
        }

        // Heightfield must be a static body
        if shape_type == .heightShape {
            body_def.type = .staticBody
        }

        body_def.position = b3.OffsetPos(b3.Pos_zero, b3o.RandomVec3Uniform(-20, 20))

        axis: b3.Vec3 = b3o.RandomVec3Uniform(-1, 1)
        axis = b3.Normalize(axis)
        angle: f32 = b3o.RandomFloatRange(-b3.PI, b3.PI)
        body_def.rotation = b3.MakeQuatFromAxisAngle(axis, angle)

        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        flag: uintptr = 1 if (cw.body_index & CAST_WORLD_IGNORE_BASE) == CAST_WORLD_IGNORE_BASE else 0
        shape_def.userData = rawptr(flag)

        #partial switch shape_type {
        case .sphereShape:
            shape_def.baseMaterial.userMaterialId = 11
            _ = b3.CreateSphereShape(body_id, shape_def, cw.sphere)
        case .capsuleShape:
            shape_def.baseMaterial.userMaterialId = 22
            _ = b3.CreateCapsuleShape(body_id, shape_def, cw.capsule)
        case .hullShape:
            shape_def.baseMaterial.userMaterialId = 33
            _ = b3.CreateHullShape(body_id, shape_def, &cw.box.base)
        case .meshShape:
            shape_def.baseMaterial.userMaterialId = 44
            _ = b3.CreateMeshShape(body_id, shape_def, cw.mesh, {4, 3, -2})
        case .heightShape:
            shape_def.baseMaterial.userMaterialId = 55
            materials: [3]b3.SurfaceMaterial = {{userMaterialId = 111}, {userMaterialId = 222}, {userMaterialId = 333}}
            shape_def.materials = &materials[0]
            shape_def.materialCount = 3
            _ = b3.CreateHeightFieldShape(body_id, shape_def, cw.height_field)
            // the definition is copied by the call: the local array must not stay referenced
            shape_def.materials = nil
            shape_def.materialCount = 0
        case:
            assert(false)
        }

        cw.bodies[cw.body_index] = body_id
        cw.body_index = (cw.body_index + 1) % CAST_WORLD_MAX_COUNT
    }
}

@(private="file")
cast_world_destroy_body :: proc() {
    for i in 0 ..< CAST_WORLD_MAX_COUNT {
        if !b3.IS_NULL(cw.bodies[i]) {
            b3.DestroyBody(cw.bodies[i])
            cw.bodies[i] = b3.nullBodyId
            return
        }
    }
}

cast_world_mouse_down :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2, button: b3o.MouseButton) {
    if button == .LEFT && only_ctrl(ctx) {
        origin, direction := b3o.CameraPickRay(&ctx.camera, p)
        cw.origin = origin
        cw.translation = 100 * b3.Normalize(direction)
    }
}

cast_world_controls :: proc(ctx: ^b3o.SampleContext) {
    cast_types: []string = {"Ray", "Sphere", "Capsule", "Box"}
    b3o.UiCombo(ctx.ui, "Cast Type", &cw.cast_type, cast_types)

    if cw.cast_type != CAST_TYPE_RAY && cw.cast_type != CAST_TYPE_BOX {
        b3o.UiSlider(ctx.ui, "Radius", &cw.cast_radius, 0.1, 2)
    }

    modes: []string = {"Any", "Closest", "Multiple", "Sorted"}
    b3o.UiCombo(ctx.ui, "Mode", &cw.mode, modes)

    b3o.UiCheckbox(ctx.ui, "Initial Overlap", &cw.initial_overlap)

    if b3o.UiButton(ctx.ui, "Spheres") { cast_world_create_shapes(ctx, .sphereShape, 10) }
    if b3o.UiButton(ctx.ui, "Capsules") { cast_world_create_shapes(ctx, .capsuleShape, 10) }
    if b3o.UiButton(ctx.ui, "Hulls") { cast_world_create_shapes(ctx, .hullShape, 10) }
    if b3o.UiButton(ctx.ui, "Meshes") { cast_world_create_shapes(ctx, .meshShape, 1) }
    if b3o.UiButton(ctx.ui, "Height Field") { cast_world_create_shapes(ctx, .heightShape, 1) }
    if b3o.UiButton(ctx.ui, "Destroy Shape") { cast_world_destroy_body() }
}

cast_world_render :: proc(ctx: ^b3o.SampleContext) {
    color1: b3.HexColor = .Orange
    color2: b3.HexColor = .Aqua
    green: b3.HexColor = .Green
    gray: b3.HexColor = .Gray

    functions: [4]b3.CastResultFcn = {RayCastAnyCallback, RayCastClosestCallback, RayCastMultipleCallback, RayCastSortedCallback}
    mode_fcn: b3.CastResultFcn = functions[cw.mode]

    cw.cast_context = {}
    cw.cast_context.initial_overlap = cw.initial_overlap

    // Must initialize fractions for sorting
    cw.cast_context.fractions = {FLT_MAX, FLT_MAX, FLT_MAX}

    sphere: b3.Sphere = {b3.Vec3_zero, cw.cast_radius}
    capsule: b3.Capsule = {b3.Vec3_zero, {0, 1, 0}, cw.cast_radius}
    box: b3.BoxHull

    point_buffer: [2]b3.Vec3
    proxy: b3.ShapeProxy

    switch cw.cast_type {
    case CAST_TYPE_RAY:
        proxy.count = 0
    case CAST_TYPE_SPHERE:
        proxy.count = 1
        proxy.radius = cw.cast_radius
        proxy.points = &sphere.center
    case CAST_TYPE_CAPSULE:
        proxy.count = 2
        proxy.radius = cw.cast_radius
        point_buffer[0] = capsule.center1
        point_buffer[1] = capsule.center2
        proxy.points = &point_buffer[0]
    case CAST_TYPE_BOX:
        extent: b3.Vec3 = {cw.cast_radius, 0.5 * cw.cast_radius, 0.25 * cw.cast_radius}
        box_xf: b3.Transform = {b3.Vec3_zero, b3.Quat_identity}
        box = b3.MakeTransformedBoxHull(extent.x, extent.y, extent.z, box_xf)
        proxy.points = &box.boxPoints[0]
        proxy.count = box.base.vertexCount
    case:
        assert(false)
    }

    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    filter.name = "cast_world"
    if cw.cast_type == CAST_TYPE_RAY {
        _ = b3.World_CastRay(ctx.world, cw.origin, cw.translation, filter, mode_fcn, &cw.cast_context)
    } else {
        _ = b3.World_CastShape(ctx.world, cw.origin, proxy, cw.translation, filter, mode_fcn, &cw.cast_context)
    }

    if cw.cast_context.count > 0 {
        assert(cw.cast_context.count <= 3)
        colors: [3]b3.HexColor = {.Red, .Green, .Blue}
        b3o.DrawLine(cw.origin, b3.OffsetPos(cw.origin, cw.translation), b3o.MakeColor(color2))

        for i in 0 ..< int(cw.cast_context.count) {
            point: b3.Pos = cw.cast_context.points[i]
            normal: b3.Vec3 = cw.cast_context.normals[i]
            b3o.DrawPoint(point, 10, b3o.MakeColor(colors[i]))
            head: b3.Pos = b3.OffsetPos(point, 0.5 * normal)

            transform: b3.WorldTransform = translation_transform(cw.origin + cw.cast_context.fractions[i] * cw.translation)

            switch cw.cast_type {
            case CAST_TYPE_RAY:
                b3o.DrawLine(point, head, b3o.MakeColor(colors[i]))
            case CAST_TYPE_SPHERE:
                b3o.DrawLine(point, head, b3o.MakeColor(color1))
                b3o.DrawSolidSphere(transform, sphere, b3o.MakeColorAlpha(colors[i], 0.5))
            case CAST_TYPE_CAPSULE:
                b3o.DrawLine(point, head, b3o.MakeColor(color1))
                b3o.DrawSolidCapsule(transform, capsule, b3o.MakeColor(colors[i]))
            case CAST_TYPE_BOX:
                b3o.DrawLine(point, head, b3o.MakeColor(color1))
                b3o.DrawHull(transform, &box.base, b3o.MakeColor(colors[i]))
            }
        }
    } else {
        b3o.DrawLine(cw.origin, b3.OffsetPos(cw.origin, cw.translation), b3o.MakeColor(color2))

        transform: b3.WorldTransform = translation_transform(cw.origin + cw.translation)

        switch cw.cast_type {
        case CAST_TYPE_SPHERE:
            b3o.DrawSolidSphere(transform, sphere, b3o.MakeColor(gray))
        case CAST_TYPE_CAPSULE:
            b3o.DrawSolidCapsule(transform, capsule, b3o.MakeColor(gray))
        case CAST_TYPE_BOX:
            b3o.DrawHull(transform, &box.base, b3o.MakeColor(gray))
        }
    }

    b3o.DrawPoint(cw.origin, 10, b3o.MakeColor(green))

    b3o.DrawTextLine(ctx, "Ctrl + left mouse to cast through cursor")
    b3o.DrawTextLine(ctx, "Shapes drawn in yellow boxes are ignored by the ray")

    // Outline the bodies the cast ignores
    for i in 0 ..< CAST_WORLD_MAX_COUNT {
        if (i & CAST_WORLD_IGNORE_BASE) == CAST_WORLD_IGNORE_BASE && !b3.IS_NULL(cw.bodies[i]) {
            bounds: b3.AABB = b3.Body_ComputeAABB(cw.bodies[i])
            b3o.DrawBounds(bounds, 0, b3o.MakeColor(.Yellow))
        }
    }

    switch cw.mode {
    case CAST_WORLD_ANY:
        b3o.DrawTextLine(ctx, "Cast mode: any - check for obstruction - unsorted")
    case CAST_WORLD_CLOSEST:
        b3o.DrawTextLine(ctx, "Cast mode: closest - find closest shape along the cast")
    case CAST_WORLD_MULTIPLE:
        b3o.DrawTextLine(ctx, "Cast mode: multiple - gather multiple shapes - unsorted")
    case CAST_WORLD_SORTED:
        b3o.DrawTextLine(ctx, "Cast mode: sorted - gather multiple shapes sorted by closeness")
    case:
        assert(false)
    }

    for i in 0 ..< int(cw.cast_context.count) {
        b3o.DrawTextLine(ctx, "material = %d, triangle = %d", int(cw.cast_context.material_ids[i]), cw.cast_context.triangle_indices[i])
    }

    b3o.DrawGroundGrid(10)
    b3o.DrawAxes(b3.WorldTransform_identity, 1)
}

// ------------------------------------------------------------------------------------------------
// Mesh Scale
// ------------------------------------------------------------------------------------------------

@(private="file")
MeshScaleState :: struct {
    scale: b3.Vec3,
    mesh: ^b3.MeshData,
    mesh_body_id: b3.BodyId,
    mesh_shape_id: b3.ShapeId,
    start: b3.Pos,
    sphere_cast: bool,
}

@(private="file")
ms: MeshScaleState

mesh_scale_create :: proc(ctx: ^b3o.SampleContext) {
    ms = {}
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 20, b3.Pos_zero)
    }

    ms.mesh = b3.CreateBoxMesh({0, 0, 0}, {0.5, 0.5, 0.5}, true)
    ms.scale = {1, 1, 1}

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    ms.mesh_body_id = b3.CreateBody(ctx.world, body_def)
    ms.mesh_shape_id = b3.CreateMeshShape(ms.mesh_body_id, shape_def, ms.mesh, ms.scale)
    ms.start = {-2, 0, 0}
    ms.sphere_cast = true
}

mesh_scale_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(ms.mesh)
    ms.mesh = nil
}

mesh_scale_controls :: proc(ctx: ^b3o.SampleContext) {
    scale: b3.Vec3 = ms.scale
    changed: bool = false
    // every slider is drawn: the C++ short circuits after the first change, which only skips the drawing of the others for a frame
    changed = b3o.UiSlider(ctx.ui, "Scale X", &scale.x, -2, 2) || changed
    changed = b3o.UiSlider(ctx.ui, "Scale Y", &scale.y, -2, 2) || changed
    changed = b3o.UiSlider(ctx.ui, "Scale Z", &scale.z, -2, 2) || changed

    if changed {
        ms.scale = scale
        b3.Shape_SetMesh(ms.mesh_shape_id, ms.mesh, ms.scale)
    }

    delta: b3.Vec3 = b3.SubPos(ms.start, b3.Pos_zero)
    b3o.UiSlider(ctx.ui, "Start Y", &delta.y, -2, 2)
    b3o.UiSlider(ctx.ui, "Start Z", &delta.z, -2, 2)
    ms.start = b3.OffsetPos(b3.Pos_zero, delta)

    b3o.UiCheckbox(ctx.ui, "sphere Cast", &ms.sphere_cast)
}

mesh_scale_render :: proc(ctx: ^b3o.SampleContext) {
    ray_origin: b3.Pos = ms.start
    ray_translation: b3.Vec3 = {4, 0, 0}

    b3o.DrawPoint(ray_origin, 8, b3o.MakeColor(.Green))
    b3o.DrawPoint(b3.OffsetPos(ray_origin, ray_translation), 8, b3o.MakeColor(.Red))
    b3o.DrawLine(ray_origin, b3.OffsetPos(ray_origin, ray_translation), b3o.MakeColor(.White))

    if ms.sphere_cast {
        sphere: b3.Sphere = {b3.Vec3_zero, 0.25}

        cc: CastContext
        proxy: b3.ShapeProxy = {&sphere.center, 1, sphere.radius}
        _ = b3.World_CastShape(ctx.world, ms.start, proxy, ray_translation, b3.DefaultQueryFilter(), RayCastClosestCallback, &cc)

        if cc.count > 0 {
            transform: b3.WorldTransform = translation_transform(cc.fractions[0] * ray_translation)
            b3o.DrawSolidSphere(transform, sphere, b3o.MakeColor(.Yellow))

            point: b3.Pos = cc.points[0]
            b3o.DrawLine(point, b3.OffsetPos(point, 0.5 * cc.normals[0]), b3o.MakeColor(.Green))
            b3o.DrawPoint(point, 5, b3o.MakeColor(.Yellow))
        } else {
            transform: b3.WorldTransform = translation_transform(ray_translation)
            b3o.DrawSolidSphere(transform, sphere, b3o.MakeColor(.Gray))
        }
    } else {
        result: b3.RayResult = b3.World_CastRayClosest(ctx.world, ray_origin, ray_translation, b3.DefaultQueryFilter())
        if result.hit {
            b3o.DrawLine(result.point, b3.OffsetPos(result.point, 0.5 * result.normal), b3o.MakeColor(.Green))
            b3o.DrawPoint(result.point, 5, b3o.MakeColor(.Yellow))
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Shape Cast
// ------------------------------------------------------------------------------------------------

@(private="file")
ShapeCastState :: struct {
    mesh: ^b3.MeshData,
    base_x: f32,
    base_y: f32,
    cast_offset: b3.Vec3,
    tracking_x: bool,
    tracking_y: bool,
    initial_overlap: bool,
}

@(private="file")
sc: ShapeCastState

shape_cast_create :: proc(ctx: ^b3o.SampleContext) {
    sc = {}
    // the C++ sets the view on a restart too
    b3o.SetView(ctx, 120, 30, 20, {0, 1.5, 0})

    box: b3.BoxHull = b3.MakeBoxHull(0.6, 0.6, 0.6)
    sc.mesh = b3.CreateTorusMesh(10, 12, 0.65, 0.35)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    for index in 0 ..< 3 {
        fi: f32 = f32(index)
        body_def.position = {-6, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.5 * b3.PI)
        sphere_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        sphere: b3.Sphere = {b3.Vec3_zero, 0.9}
        _ = b3.CreateSphereShape(sphere_body, shape_def, sphere)

        body_def.position = {-2, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.25 * b3.PI)
        capsule_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        capsule: b3.Capsule = {{-0.5, 0, 0}, {0.5, 0, 0}, 0.7}
        _ = b3.CreateCapsuleShape(capsule_body, shape_def, capsule)

        body_def.position = {2, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.25 * b3.PI)
        hull_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(hull_body, shape_def, &box.base)

        body_def.position = {6, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.5 * b3.PI)
        mesh_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateMeshShape(mesh_body, shape_def, sc.mesh, b3.Vec3_one)

        // todo add height field
    }
}

shape_cast_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(sc.mesh)
    sc.mesh = nil
}

// One cast result drawn the same way for the three shape kinds: the start in green, the closest hit in red or the end in gray
@(private="file")
shape_cast_run :: proc(ctx: ^b3o.SampleContext, proxy: b3.ShapeProxy, translation: b3.Vec3) -> CastContext {
    cc: CastContext
    cc.initial_overlap = sc.initial_overlap
    _ = b3.World_CastShape(ctx.world, b3.Pos_zero, proxy, translation, b3.DefaultQueryFilter(), RayCastClosestCallback, &cc)
    return cc
}

@(private="file")
shape_cast_hit_marks :: proc(cc: ^CastContext) {
    point: b3.Pos = cc.points[0]
    b3o.DrawPoint(point, 2, b3o.MakeColor(.Red))
    b3o.DrawLine(point, b3.OffsetPos(point, 0.2 * cc.normals[0]), b3o.MakeColor(.Yellow))
}

@(private="file")
shape_cast_spheres :: proc(ctx: ^b3o.SampleContext) {
    for cast_index in 0 ..< 4 {
        // World space sweep
        sphere: b3.Sphere = {b3.Vec3_zero, 0.3}
        offset: b3.Vec3 = b3.Vec3{-6 + 4 * f32(cast_index), 3, -5} + sc.cast_offset
        sphere.center += offset
        translation: b3.Vec3 = 10 * b3.Vec3_axisZ
        proxy: b3.ShapeProxy = {&sphere.center, 1, sphere.radius}

        cc: CastContext = shape_cast_run(ctx, proxy, translation)

        b3o.DrawSolidSphere(b3.WorldTransform_identity, sphere, b3o.MakeColor(.Green))

        if cc.count > 0 {
            // final position with overlap resolution
            b3o.DrawSolidSphere(translation_transform(cc.fractions[0] * translation), sphere, b3o.MakeColor(.Red))
            shape_cast_hit_marks(&cc)
        } else {
            b3o.DrawSolidSphere(translation_transform(translation), sphere, b3o.MakeColor(.Gray))
        }
    }
}

@(private="file")
shape_cast_capsules :: proc(ctx: ^b3o.SampleContext) {
    for cast_index in 0 ..< 4 {
        capsule: b3.Capsule = {{-0.2, -0.2, -0.2}, {0.2, 0.2, 0.2}, 0.2}
        offset: b3.Vec3 = b3.Vec3{-6 + 4 * f32(cast_index), 5, -5} + sc.cast_offset
        capsule.center1 += offset
        capsule.center2 += offset
        translation: b3.Vec3 = 10 * b3.Vec3_axisZ
        // center2 follows center1 in memory, the proxy reads both
        proxy: b3.ShapeProxy = {&capsule.center1, 2, capsule.radius}

        cc: CastContext = shape_cast_run(ctx, proxy, translation)

        b3o.DrawSolidCapsule(b3.WorldTransform_identity, capsule, b3o.MakeColor(.Green))

        if cc.count > 0 {
            b3o.DrawSolidCapsule(translation_transform(cc.fractions[0] * translation), capsule, b3o.MakeColor(.Red))
            shape_cast_hit_marks(&cc)
        } else {
            b3o.DrawSolidCapsule(translation_transform(translation), capsule, b3o.MakeColor(.Gray))
        }
    }
}

@(private="file")
shape_cast_hulls :: proc(ctx: ^b3o.SampleContext) {
    for cast_index in 0 ..< 4 {
        offset: b3.Vec3 = b3.Vec3{-6 + 4 * f32(cast_index), 7, -5} + sc.cast_offset
        qx: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.25 * b3.PI)
        qy: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, 0.25 * b3.PI)
        qz: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.25 * b3.PI)

        q: b3.Quat = b3.MulQuat(qx, b3.MulQuat(qy, qz))

        transform: b3.Transform = {offset, q}

        box: b3.BoxHull = b3.MakeTransformedBoxHull(0.3, 0.3, 0.3, transform)

        translation: b3.Vec3 = 10 * b3.Vec3_axisZ
        proxy: b3.ShapeProxy = {&box.boxPoints[0], box.base.vertexCount, 0}

        cc: CastContext = shape_cast_run(ctx, proxy, translation)

        b3o.DrawHull(b3.WorldTransform_identity, &box.base, b3o.MakeColor(.Green))

        if cc.count > 0 {
            // final position with overlap resolution
            b3o.DrawHull(translation_transform(cc.fractions[0] * translation), &box.base, b3o.MakeColor(.Red))
            shape_cast_hit_marks(&cc)
        } else {
            b3o.DrawHull(translation_transform(translation), &box.base, b3o.MakeColor(.Gray))
        }
    }
}

shape_cast_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiCheckbox(ctx.ui, "Initial Overlap", &sc.initial_overlap)
}

shape_cast_mouse_down :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2, button: b3o.MouseButton) {
    if button == .LEFT {
        if only_shift(ctx) {
            sc.tracking_x = true
            sc.base_x = f32(int(p.x))
        } else if only_ctrl(ctx) {
            sc.tracking_y = true
            sc.base_y = f32(int(p.y))
        }
    }
}

shape_cast_mouse_up :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2, button: b3o.MouseButton) {
    if button == .LEFT {
        sc.tracking_x = false
        sc.tracking_y = false
    }
}

shape_cast_mouse_move :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2) {
    if sc.tracking_x {
        sc.cast_offset.z = 0.05 * (sc.base_x - p.x)
    }
    if sc.tracking_y {
        sc.cast_offset.y = 0.05 * (sc.base_y - p.y)
    }
}

shape_cast_render :: proc(ctx: ^b3o.SampleContext) {
    shape_cast_spheres(ctx)
    shape_cast_capsules(ctx)
    shape_cast_hulls(ctx)
    b3o.DrawTextLine(ctx, "Shift + LMB and drag to shift start position")

    b3o.DrawGroundGrid(10)
    b3o.DrawAxes(b3.WorldTransform_identity, 1)
}

// ------------------------------------------------------------------------------------------------
// Overlap World: tests shape overlap versus world
// ------------------------------------------------------------------------------------------------

@(private="file")
OverlapWorldState :: struct {
    box: b3.BoxHull,
    mesh: ^b3.MeshData,
    height_field: ^b3.HeightFieldData,
    base_x: f32,
    cast_offset: f32,
    tracking: bool,
}

@(private="file")
ow: OverlapWorldState

overlap_world_create :: proc(ctx: ^b3o.SampleContext) {
    ow = {}
    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 20, {0, 1.5, 0})
    }

    b3.World_SetGravity(ctx.world, b3.Vec3_zero)

    ow.box = b3.MakeBoxHull(0.6, 0.6, 0.6)
    ow.mesh = b3.CreateTorusMesh(10, 12, 0.65, 0.35)
    ow.height_field = b3.CreateWave(10, 10, 0.2 * b3.Vec3_one, 0.03, 0.09, false)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    for index in 0 ..< 3 {
        fi: f32 = f32(index)
        type: b3.BodyType = b3.BodyType(index)

        body_def.type = type
        body_def.position = {-6, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.5 * b3.PI)
        sphere_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        sphere: b3.Sphere = {b3.Vec3_zero, 0.8}
        _ = b3.CreateSphereShape(sphere_body, shape_def, sphere)

        body_def.type = type
        body_def.position = {-3, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.25 * b3.PI)
        capsule_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        capsule: b3.Capsule = {{-0.5, 0, 0}, {0.5, 0, 0}, 0.5}
        _ = b3.CreateCapsuleShape(capsule_body, shape_def, capsule)

        body_def.type = type
        body_def.position = {0, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.25 * b3.PI)
        hull_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(hull_body, shape_def, &ow.box.base)

        body_def.type = type
        body_def.position = {3, 3 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 0.5 * b3.PI)
        mesh_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateMeshShape(mesh_body, shape_def, ow.mesh, {-0.5, 1.5, -1})

        // Height fields only on static bodies
        body_def.type = .staticBody
        body_def.position = {5, 2 + 2 * fi, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, -0.5 * b3.PI)
        height_body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHeightFieldShape(height_body, shape_def, ow.height_field)
    }
}

overlap_world_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHeightField(ow.height_field)
    b3.DestroyMesh(ow.mesh)
    ow.height_field = nil
    ow.mesh = nil
}

@(private="file")
overlap_result_fcn :: proc "c" (shape_id: b3.ShapeId, user_context: rawptr) -> bool {
    color: ^b3.HexColor = cast(^b3.HexColor)user_context
    color^ = .Red
    // terminate the query
    return false
}

@(private="file")
overlap_proxy :: proc(ctx: ^b3o.SampleContext, proxy: b3.ShapeProxy) -> b3.HexColor {
    color: b3.HexColor = .Green
    _ = b3.World_OverlapShape(ctx.world, b3.Pos_zero, proxy, b3.DefaultQueryFilter(), overlap_result_fcn, &color)
    return color
}

@(private="file")
overlap_world_spheres :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< 5 {
        sphere: b3.Sphere = {{-6 + 3 * f32(i), 3, -5 + ow.cast_offset}, 0.3}
        proxy: b3.ShapeProxy = {&sphere.center, 1, sphere.radius}
        color: b3.HexColor = overlap_proxy(ctx, proxy)
        b3o.DrawSolidSphere(b3.WorldTransform_identity, sphere, b3o.MakeColor(color))
    }
}

@(private="file")
overlap_world_capsules :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< 5 {
        offset: b3.Vec3 = {-6 + 3 * f32(i), 5, -5 + ow.cast_offset}
        capsule: b3.Capsule = {{-0.2, -0.2, -0.2}, {0.2, 0.2, 0.2}, 0.2}
        capsule.center1 += offset
        capsule.center2 += offset
        proxy: b3.ShapeProxy = {&capsule.center1, 2, capsule.radius}
        color: b3.HexColor = overlap_proxy(ctx, proxy)
        b3o.DrawSolidCapsule(b3.WorldTransform_identity, capsule, b3o.MakeColor(color))
    }
}

@(private="file")
overlap_world_hulls :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< 5 {
        transform: b3.Transform = {{-6 + 3 * f32(i), 7, -5 + ow.cast_offset}, b3.Quat_identity}
        box: b3.BoxHull = b3.MakeTransformedBoxHull(0.3, 0.3, 0.3, transform)
        proxy: b3.ShapeProxy = {&box.boxPoints[0], box.base.vertexCount, 0}
        color: b3.HexColor = overlap_proxy(ctx, proxy)
        b3o.DrawHull(b3.WorldTransform_identity, &box.base, b3o.MakeColor(color))
    }
}

overlap_world_mouse_down :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2, button: b3o.MouseButton) {
    if button == .LEFT && only_shift(ctx) {
        ow.tracking = true
        ow.base_x = f32(int(p.x))
    }
}

overlap_world_mouse_up :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2, button: b3o.MouseButton) {
    if button == .LEFT {
        ow.tracking = false
    }
}

overlap_world_mouse_move :: proc(ctx: ^b3o.SampleContext, p: b3o.Vec2) {
    if ow.tracking {
        ow.cast_offset = 0.05 * (ow.base_x - p.x)
    }
}

overlap_world_render :: proc(ctx: ^b3o.SampleContext) {
    overlap_world_spheres(ctx)
    overlap_world_capsules(ctx)
    overlap_world_hulls(ctx)
    b3o.DrawTextLine(ctx, "Shift + LMB and drag to move shapes")

    b3o.DrawGroundGrid(10)
    draw_small_axes()
}

// ------------------------------------------------------------------------------------------------
// Long Ray Cast: very long rays at a row of shapes to exercise the far-origin accuracy of the ray cast solvers.
// Each ray sweeps a small cone over time, so an accurate solver traces a smooth loop of hit points and normals.
// ------------------------------------------------------------------------------------------------

LONG_RAY_SHAPE_COUNT :: 5
LONG_RAY_TRAIL_COUNT :: 180

@(private="file")
LongRayState :: struct {
    hull: ^b3.HullData,
    mesh: ^b3.MeshData,
    height_field: ^b3.HeightFieldData,

    targets: [LONG_RAY_SHAPE_COUNT]b3.Pos,
    trail: [LONG_RAY_SHAPE_COUNT][LONG_RAY_TRAIL_COUNT]b3.Pos,
    trail_next: [LONG_RAY_SHAPE_COUNT]int,
    trail_count: [LONG_RAY_SHAPE_COUNT]int,
    fail_rate: [LONG_RAY_SHAPE_COUNT]f32,

    ray_length_kilometers: f32,
    cone_angle: f32,
    phase: f32,
}

@(private="file")
lr: LongRayState

long_ray_cast_create :: proc(ctx: ^b3o.SampleContext) {
    lr = {}
    if !ctx.restart {
        b3o.SetView(ctx, -35, 22, 34, {0, 1, 0})
    }

    b3.World_SetGravity(ctx.world, b3.Vec3_zero)

    lr.hull = b3.CreateRock(1)
    lr.mesh = b3.CreateWaveMesh(8, 8, 0.5, 0.25, 0.2, 0.2)

    hf_count: i32 = 9
    hf_scale: b3.Vec3 = 0.5 * b3.Vec3_one
    lr.height_field = b3.CreateWave(hf_count, hf_count, hf_scale, 0.08, 0.16, false)

    // Aim each ray at a point above its shape so the cone sweeps the hit across the surface.
    spacing: f32 = 5
    aim_height: f32 = 2.5
    for i in 0 ..< LONG_RAY_SHAPE_COUNT {
        x: f32 = f32(i - 2) * spacing
        lr.targets[i] = {x, aim_height, 0}
        lr.trail_next[i] = 0
        lr.trail_count[i] = 0
        lr.fail_rate[i] = 0
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .staticBody

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    // Sphere
    body_def.position.x = lr.targets[0].x
    {
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        sphere: b3.Sphere = {b3.Vec3_zero, 1}
        _ = b3.CreateSphereShape(body, shape_def, sphere)
    }

    // Capsule along the x-axis
    body_def.position.x = lr.targets[1].x
    {
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        capsule: b3.Capsule = {{-1, 0, 0}, {1, 0, 0}, 0.7}
        _ = b3.CreateCapsuleShape(body, shape_def, capsule)
    }

    // Hull
    body_def.position.x = lr.targets[2].x
    {
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body, shape_def, lr.hull)
    }

    // Wave mesh, centered on its origin and facing up
    body_def.position.x = lr.targets[3].x
    {
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateMeshShape(body, shape_def, lr.mesh, b3.Vec3_one)
    }

    // Height field grows from a corner, so offset the body to center the patch under the ray
    {
        extent_x: f32 = hf_scale.x * f32(hf_count - 1)
        extent_z: f32 = hf_scale.z * f32(hf_count - 1)
        body_def.position = {lr.targets[4].x - 0.5 * extent_x, 0, -0.5 * extent_z}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHeightFieldShape(body, shape_def, lr.height_field)
    }

    lr.ray_length_kilometers = 1
    lr.cone_angle = 5
    lr.phase = 0
}

long_ray_cast_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(lr.hull)
    b3.DestroyMesh(lr.mesh)
    b3.DestroyHeightField(lr.height_field)
    lr.hull = nil
    lr.mesh = nil
    lr.height_field = nil
}

long_ray_cast_controls :: proc(ctx: ^b3o.SampleContext) {
    // the C++ slider is logarithmic (1 to 10000 km): the slider here moves the exponent
    exponent: f32 = math.log10(lr.ray_length_kilometers)
    if b3o.UiSlider(ctx.ui, "Ray Length (log10 km)", &exponent, 0, 4) {
        lr.ray_length_kilometers = math.pow(10, exponent)
    }
    b3o.UiLabelf(ctx.ui, "Ray Length: %.0f km", lr.ray_length_kilometers)
    b3o.UiSlider(ctx.ui, "Cone Angle (deg)", &lr.cone_angle, 0, 12)
}

@(private="file")
LongRayHit :: struct {
    point: b3.Pos,
    normal: b3.Vec3,
    hit: bool,
}

// Cast a ray that passes through the aim point along a cone direction, starting at the given distance above it. Returns the closest hit.
@(private="file")
long_ray_cast_along :: proc(ctx: ^b3o.SampleContext, aim: b3.Pos, cone_dir: b3.Vec3, distance: f32, reach: f32, filter: b3.QueryFilter) -> LongRayHit {
    origin: b3.Pos = b3.OffsetPos(aim, (distance * cone_dir))
    translation: b3.Vec3 = (-(distance + reach) * cone_dir)

    cc: CastContext
    cc.fractions = {FLT_MAX, FLT_MAX, FLT_MAX}
    _ = b3.World_CastRay(ctx.world, origin, translation, filter, RayCastClosestCallback, &cc)

    output: LongRayHit
    output.hit = cc.count > 0
    if output.hit {
        output.point = cc.points[0]
        output.normal = cc.normals[0]
    }
    return output
}

long_ray_cast_render :: proc(ctx: ^b3o.SampleContext) {
    // Advance the cone so it completes one loop per trail buffer.
    lr.phase += 2 * b3.PI / f32(LONG_RAY_TRAIL_COUNT)
    if lr.phase > 2 * b3.PI {
        lr.phase -= 2 * b3.PI
    }

    // Unit direction precessing on a small cone about the up axis.
    half_angle: f32 = lr.cone_angle * (b3.PI / 180)
    tilted: b3.Vec3 = b3.RotateVector(b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, half_angle), b3.Vec3_axisY)
    cone_dir: b3.Vec3 = b3.RotateVector(b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, lr.phase), tilted)

    reach: f32 = 5
    far_distance: f32 = 1000 * lr.ray_length_kilometers
    filter: b3.QueryFilter = b3.DefaultQueryFilter()

    for i in 0 ..< LONG_RAY_SHAPE_COUNT {
        // The long ray under test and a short ray on the same line. The short ray is near enough to be accurate, so it is
        // the ground truth: if it hits where the long ray misses, the miss is an accuracy failure.
        truth: LongRayHit = long_ray_cast_along(ctx, lr.targets[i], cone_dir, 50, reach, filter)
        far_hit: LongRayHit = long_ray_cast_along(ctx, lr.targets[i], cone_dir, far_distance, reach, filter)

        fail: f32 = 0

        if far_hit.hit {
            // Color the hit by how far it drifts from the ground truth.
            error: f32 = b3.Length(far_hit.point - truth.point) if truth.hit else 0
            color: b3.HexColor = .Green if error < 0.05 else .Orange

            lr.trail[i][lr.trail_next[i]] = far_hit.point
            lr.trail_next[i] = (lr.trail_next[i] + 1) % LONG_RAY_TRAIL_COUNT
            if lr.trail_count[i] < LONG_RAY_TRAIL_COUNT {
                lr.trail_count[i] += 1
            }

            b3o.DrawLine(b3.OffsetPos(far_hit.point, (3 * cone_dir)), far_hit.point, b3o.MakeColor(.Aqua))
            b3o.DrawLine(far_hit.point, b3.OffsetPos(far_hit.point, (1.5 * far_hit.normal)), b3o.MakeColor(.Yellow))
            b3o.DrawPoint(far_hit.point, 8, b3o.MakeColor(color))
        } else if truth.hit {
            // Accuracy failure: the line does hit, but single precision lost it at distance.
            // Mark where the hit should have been and slash the empty ray red.
            fail = 1
            expected: b3.Pos = truth.point
            b3o.DrawPoint(expected, 14, b3o.MakeColor(.Red))
            b3o.DrawLine(b3.OffsetPos(expected, (2 * cone_dir)), b3.OffsetPos(expected, (-2 * cone_dir)), b3o.MakeColor(.Red))
        } else {
            // Geometric miss: the cone tilted the ray off the shape. Not an accuracy problem.
            aim: b3.Pos = lr.targets[i]
            b3o.DrawLine(b3.OffsetPos(aim, (2 * cone_dir)), b3.OffsetPos(aim, (-4 * cone_dir)), b3o.MakeColorAlpha(.Gray, 0.4))
        }

        lr.fail_rate[i] = 0.95 * lr.fail_rate[i] + 0.05 * fail

        // Fade the trail from oldest to newest so the loop reads as a path.
        start: int = (lr.trail_next[i] - lr.trail_count[i] + LONG_RAY_TRAIL_COUNT) % LONG_RAY_TRAIL_COUNT
        for j in 0 ..< lr.trail_count[i] {
            index: int = (start + j) % LONG_RAY_TRAIL_COUNT
            alpha: f32 = f32(j + 1) / f32(lr.trail_count[i])
            b3o.DrawPoint(lr.trail[i][index], 4, b3o.MakeColorAlpha(.Green, alpha))
        }
    }

    b3o.DrawTextLine(ctx, "Long ray casts")
    b3o.DrawTextLine(ctx, "Origin %.0f km. Green: accurate, Orange: drifting, Red: miss.", lr.ray_length_kilometers)
    b3o.DrawTextLine(ctx, "Failures: sphere %.0f%%  capsule %.0f%%  hull %.0f%%  mesh %.0f%%  hf %.0f%%",
        100 * lr.fail_rate[0], 100 * lr.fail_rate[1], 100 * lr.fail_rate[2], 100 * lr.fail_rate[3], 100 * lr.fail_rate[4])
}

// ------------------------------------------------------------------------------------------------
// Initial Overlap
// ------------------------------------------------------------------------------------------------

@(private="file")
InitialOverlapState :: struct {
    mesh: ^b3.MeshData,
    initial_overlap: bool,
}

@(private="file")
io_state: InitialOverlapState

initial_overlap_create :: proc(ctx: ^b3o.SampleContext) {
    io_state = {}
    if !ctx.restart {
        b3o.SetView(ctx, -140, 10, 10, {0, 0, 0})
    }

    indices: [6]i32 = {0, 1, 2, 2, 3, 0}
    vertices: [4]b3.Vec3 = {{-0.5, 0.5, 0.5}, {-0.5, 0.5, -0.5}, {-0.5, -0.5, -0.5}, {-0.5, -0.5, 0.5}}

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, 0, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 10 * b3.DEG_TO_RAD)
    body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    def: b3.MeshDef
    def.triangleCount = 2
    def.indices = &indices[0]
    def.vertexCount = 4
    def.vertices = &vertices[0]
    def.materialIndices = nil
    def.useMedianSplit = false

    io_state.mesh = b3.CreateMesh(def, nil, 0)
    _ = b3.CreateMeshShape(body, shape_def, io_state.mesh, 4 * b3.Vec3_one)

    io_state.initial_overlap = true
}

initial_overlap_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(io_state.mesh)
    io_state.mesh = nil
}

initial_overlap_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiCheckbox(ctx.ui, "initial overlap", &io_state.initial_overlap)
}

initial_overlap_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes(b3.WorldTransform_identity, 1)

    offset: b3.Vec3 = {-2.1, -0.8, 0.95}

    cc: CastContext
    cc.initial_overlap = io_state.initial_overlap

    capsule: b3.Capsule = {center1 = offset, center2 = offset + b3.Vec3{0, 1, 0}, radius = 0.25}

    // zero length cast
    translation: b3.Vec3 = {0, 0, 0}

    proxy: b3.ShapeProxy = {&capsule.center1, 2, capsule.radius}

    b3o.DrawSolidCapsule(b3.WorldTransform_identity, capsule, b3o.MakeColor(.Green))

    _ = b3.World_CastShape(ctx.world, b3.Pos_zero, proxy, translation, b3.DefaultQueryFilter(), RayCastClosestCallback, &cc)

    fraction: f32 = cc.fractions[0] if cc.count > 0 else 1
    shape_end: b3.WorldTransform = translation_transform(fraction * translation)
    b3o.DrawSolidCapsule(shape_end, capsule, b3o.MakeColor(.Red if cc.count > 0 else .Green))

    if cc.count > 0 {
        p: b3.Pos = cc.points[0]
        n: b3.Vec3 = cc.normals[0]
        b3o.DrawLine(p, b3.OffsetPos(p, 0.5 * n), b3o.MakeColor(.AliceBlue))
        b3o.DrawPoint(p, 8, b3o.MakeColor(.AliceBlue))
    }
}
