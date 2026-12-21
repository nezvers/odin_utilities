// Port of box3d/samples/sample_manifold.cpp (the base classes Manifold and TriangleManifold and the shape pairs without a hull search)
package box3d_sample_manifold

import b3 "../../box3d"
import b3o "../.."

// One @(init) so the order of the samples is the order of the C++ file (the order of @(init) procs of several files is not defined)
@(init)
register_manifold :: proc "contextless" () {
    b3o.RegisterSample({category = "Manifold", name = "Sphere vs Sphere", custom_mouse = true, create = sphere_sphere_create, step = sphere_sphere_step, render = sphere_sphere_render, controls = manifold_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Capsule vs Sphere", custom_mouse = true, create = capsule_sphere_create, step = capsule_sphere_step, render = capsule_sphere_render, controls = manifold_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Hull vs Sphere", custom_mouse = true, create = hull_sphere_create, step = hull_sphere_step, render = hull_sphere_render, controls = manifold_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Triangle vs Sphere", custom_mouse = true, create = triangle_sphere_create, step = triangle_sphere_step, render = triangle_sphere_render, controls = triangle_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Capsule vs Capsule", custom_mouse = true, create = capsule_capsule_create, step = capsule_capsule_step, render = capsule_capsule_render, controls = manifold_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Capsule vs Hull", custom_mouse = true, create = capsule_hull_create, step = capsule_hull_step, render = capsule_hull_render, controls = manifold_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Triangle vs Capsule", custom_mouse = true, create = triangle_capsule_create, step = triangle_capsule_step, render = triangle_capsule_render, controls = triangle_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Hull vs Hull", custom_mouse = true, create = hull_hull_create, step = hull_hull_step, render = hull_hull_render, controls = manifold_controls, keyboard = manifold_keyboard})
    b3o.RegisterSample({category = "Manifold", name = "Hull Culling", custom_mouse = true, create = hull_culling_create, step = hull_culling_step, render = hull_culling_render, controls = hull_culling_controls, keyboard = manifold_keyboard, destroy = hull_culling_destroy})
    b3o.RegisterSample({category = "Manifold", name = "Edge Axis Wedge", custom_mouse = true, create = edge_wedge_create, step = edge_wedge_step, render = edge_wedge_render, controls = edge_wedge_controls, keyboard = manifold_keyboard, destroy = edge_wedge_destroy})
    b3o.RegisterSample({category = "Manifold", name = "Triangle vs Hull", custom_mouse = true, create = triangle_hull_create, step = triangle_hull_step, render = triangle_hull_render, controls = triangle_controls, keyboard = manifold_keyboard, destroy = triangle_hull_destroy})
    b3o.RegisterSample({category = "Manifold", name = "Hull Ghost Manifold", custom_mouse = true, create = hull_ghost_create, step = ghost_step, render = ghost_render, controls = ghost_controls, keyboard = manifold_keyboard, destroy = ghost_destroy})
    b3o.RegisterSample({category = "Manifold", name = "Sphere Ghost Manifold", custom_mouse = true, create = sphere_ghost_create, step = ghost_step, render = ghost_render, controls = ghost_controls, keyboard = manifold_keyboard, destroy = ghost_destroy})
    b3o.RegisterSample({category = "Manifold", name = "Ghost Oracle", create = oracle_create, step = oracle_step, render = oracle_render, controls = oracle_controls, destroy = oracle_destroy})
}

// ------------------------------------------------------------------------------------------------
// Transform gizmo
// ------------------------------------------------------------------------------------------------

// not ported: the ImGuizmo manipulator (no 3D widget in the framework). Sliders move and rotate the transform instead, with the same G key and
// local axes switch. The rotation sliders turn the pose the sample started with.
Gizmo :: struct {
    show: bool,
    local: bool,
    target: ^b3.Transform,
    start: b3.Quat,
    angles: b3.Vec3,    // degrees
}

gizmo: Gizmo

gizmo_attach :: proc(target: ^b3.Transform, show: bool) {
    gizmo = {show = show, target = target, start = target.q}
}

gizmo_apply_rotation :: proc() {
    qx: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, gizmo.angles.x * b3.DEG_TO_RAD)
    qy: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, gizmo.angles.y * b3.DEG_TO_RAD)
    qz: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, gizmo.angles.z * b3.DEG_TO_RAD)
    delta: b3.Quat = b3.MulQuat(qy, b3.MulQuat(qx, qz))
    if gizmo.local {
        gizmo.target.q = b3.NormalizeQuat(b3.MulQuat(gizmo.start, delta))
    } else {
        gizmo.target.q = b3.NormalizeQuat(b3.MulQuat(delta, gizmo.start))
    }
}

gizmo_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiCheckbox(ctx.ui, "Gizmo (G)", &gizmo.show)
    if b3o.UiCheckbox(ctx.ui, "Local axes", &gizmo.local) {
        gizmo_apply_rotation()
    }
    if !gizmo.show || gizmo.target == nil { return }

    b3o.UiSlider(ctx.ui, "Move x", &gizmo.target.p[0], -8, 8)
    b3o.UiSlider(ctx.ui, "Move y", &gizmo.target.p[1], -8, 8)
    b3o.UiSlider(ctx.ui, "Move z", &gizmo.target.p[2], -8, 8)
    changed: bool = false
    changed |= b3o.UiSlider(ctx.ui, "Rotate x", &gizmo.angles[0], -180, 180)
    changed |= b3o.UiSlider(ctx.ui, "Rotate y", &gizmo.angles[1], -180, 180)
    changed |= b3o.UiSlider(ctx.ui, "Rotate z", &gizmo.angles[2], -180, 180)
    if changed {
        gizmo_apply_rotation()
    }
}

manifold_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .G && !b3o.InputShift(ctx.input) && !b3o.InputControl(ctx.input) {
        gizmo.show = !gizmo.show
    }
}

// ------------------------------------------------------------------------------------------------
// Manifold: two shapes, the manifold of the collide function, drawn
// ------------------------------------------------------------------------------------------------

POINT_CAPACITY :: 64
TRIANGLE_POINT_CAPACITY :: 8

Base :: struct {
    manifold: b3.LocalManifold,
    points: [POINT_CAPACITY]b3.LocalManifoldPoint,
    capacity: i32,
    transform_a: b3.Transform,
    transform_b: b3.Transform,
    simplex_cache: b3.SimplexCache,
    sat_cache: b3.SATCache,
    manual_feature: i32,
    use_cache: bool,
    draw_points: bool,
    triangle: [3]b3.Vec3,
}

base: Base

// Manifold::Manifold
base_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 35, 30, 50, {0, 5, 0})
    }

    base = {}
    base.capacity = POINT_CAPACITY
    base.manifold.points = raw_data(base.points[:])
    base.transform_a.p = {3.5, 0.5, 0}
    base.transform_a.q = b3.MakeQuatFromAxisAngle({0, 1, 0}, 0.5 * b3.PI)
    base.transform_b.p = {0, 1.5, 3.5}
    base.transform_b.q = b3.Quat_identity
    base.draw_points = true
    gizmo_attach(&base.transform_b, true)
}

// TriangleManifold::TriangleManifold
triangle_base_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    base.capacity = TRIANGLE_POINT_CAPACITY
    base.manifold = {}
    base.points = {}
    base.manifold.points = raw_data(base.points[:])
}

manifold_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "count = %d", base.manifold.pointCount)

    b3o.DrawAxes(b3.WorldTransform_identity, 0.5)
    b3o.DrawGroundGrid(80)

    if base.manifold.pointCount == 0 || !base.draw_points { return }

    length: f32 = 0.5 * b3.GetLengthUnitsPerMeter()
    normal: b3.Vec3 = b3.RotateVector(base.transform_a.q, base.manifold.normal)

    for point_index in 0 ..< int(base.manifold.pointCount) {
        manifold_point: b3.LocalManifoldPoint = base.manifold.points[point_index]
        point: b3.Vec3 = b3.TransformWorldPoint(base.transform_a, manifold_point.point)

        b3o.DrawLine(point, point + length * normal, b3o.MakeColor(.White))
        if manifold_point.separation > 0 {
            b3o.DrawPoint(point, 10, b3o.MakeColor(.White))
        } else {
            b3o.DrawPoint(point, 10, b3o.MakeColor(.Yellow))
        }

        b3o.DrawString3D(point, b3o.MakeColor(.White), "   %.3f", manifold_point.separation)

        perp: b3.Vec3 = b3.Perp(normal)
        pair: b3.FeaturePair = manifold_point.pair
        b3o.DrawString3D(point + 0.025 * normal + 0.05 * perp, b3o.MakeColor(.PapayaWhip), "  %X:%X %X:%X", pair.owner1, pair.index1, pair.owner2, pair.index2)
    }
}

triangle_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "count = %d", base.manifold.pointCount)
    b3o.DrawTextLine(ctx, "feature = %d", i32(base.manifold.feature))
    b3o.DrawTextLine(ctx, "cache hit = %d", base.sat_cache.hit)

    b3o.DrawAxes(b3.WorldTransform_identity, 1)
    b3o.DrawGroundGrid(10)

    if base.manifold.pointCount > 0 {
        length: f32 = 0.5 * b3.GetLengthUnitsPerMeter()
        normal: b3.Vec3 = b3.RotateVector(base.transform_b.q, base.manifold.normal)

        for point_index in 0 ..< int(base.manifold.pointCount) {
            manifold_point: b3.LocalManifoldPoint = base.manifold.points[point_index]
            point: b3.Vec3 = b3.TransformWorldPoint(base.transform_b, manifold_point.point)
            b3o.DrawLine(point, point + length * normal, b3o.MakeColor(.White))

            if manifold_point.separation > 0 {
                b3o.DrawPoint(point, 10, b3o.MakeColor(.White))
            } else {
                b3o.DrawPoint(point, 10, b3o.MakeColor(.Yellow))
            }

            b3o.DrawString3D(point, b3o.MakeColor(.White), "  %.2f", 100 * manifold_point.separation)

            pair: b3.FeaturePair = manifold_point.pair
            b3o.DrawString3D(point + 0.025 * normal, b3o.MakeColor(.PapayaWhip), "  %X:%X %X:%X", pair.owner1, pair.index1, pair.owner2, pair.index2)
        }
    }

    b3o.DrawTriangle(base.transform_a, base.triangle[0], base.triangle[1], base.triangle[2], b3o.MakeColor(.Cyan))

    p1: b3.Vec3 = b3.TransformWorldPoint(base.transform_a, base.triangle[0])
    p2: b3.Vec3 = b3.TransformWorldPoint(base.transform_a, base.triangle[1])
    p3: b3.Vec3 = b3.TransformWorldPoint(base.transform_a, base.triangle[2])
    b3o.DrawString3D(p1, b3o.MakeColor(.White), "0")
    b3o.DrawString3D(p2, b3o.MakeColor(.White), "1")
    b3o.DrawString3D(p3, b3o.MakeColor(.White), "2")

    normal: b3.Vec3 = b3.Normalize(b3.Cross(p2 - p1, p3 - p1))
    center: b3.Vec3 = p1 + (1.0 / 3.0) * ((p2 - p1) + (p3 - p1))
    b3o.DrawArrow(center, center + 0.5 * normal, b3o.MakeColor(.MediumPurple))
}

cache_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiCheckbox(ctx.ui, "Use cache", &base.use_cache)
    if base.use_cache {
        b3o.UiRadio(ctx.ui, "auto", &base.manual_feature, 0)
        b3o.UiRadio(ctx.ui, "faceA", &base.manual_feature, 1)
        b3o.UiRadio(ctx.ui, "faceB", &base.manual_feature, 2)
        b3o.UiRadio(ctx.ui, "edgePair", &base.manual_feature, 3)
    }
}

manifold_controls :: proc(ctx: ^b3o.SampleContext) {
    cache_controls(ctx)
    b3o.UiCheckbox(ctx.ui, "Draw Points", &base.draw_points)
    gizmo_controls(ctx)
}

triangle_controls :: proc(ctx: ^b3o.SampleContext) {
    cache_controls(ctx)
    gizmo_controls(ctx)
}

// The SAT cache of the hull samples: with the cache on a manual feature forces the axis type, else the cache is cleared
apply_sat_cache_mode :: proc() {
    if base.use_cache {
        if base.manual_feature == 1 {
            base.sat_cache.type = u8(b3.SeparatingFeature.manualFaceAxisA)
        } else if base.manual_feature == 2 {
            base.sat_cache.type = u8(b3.SeparatingFeature.manualFaceAxisB)
        } else if base.manual_feature == 3 {
            base.sat_cache.type = u8(b3.SeparatingFeature.manualEdgePairAxis)
        }
    } else {
        base.sat_cache = {}
    }
}

// The triangle in the frame of the shape B of a triangle sample
triangle_in_frame_of :: proc(shape: b3.Transform) -> [3]b3.Vec3 {
    xf: b3.Transform = b3.InvMulWorldTransforms(shape, base.transform_a)
    return {b3.TransformPoint(xf, base.triangle[0]), b3.TransformPoint(xf, base.triangle[1]), b3.TransformPoint(xf, base.triangle[2])}
}

// ------------------------------------------------------------------------------------------------
// Sphere vs Sphere
// ------------------------------------------------------------------------------------------------

sphere: b3.Sphere
capsule: b3.Capsule
box_hull: b3.BoxHull

sphere_sphere_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    sphere = {{0.5, 0, -0.25}, 2}
}

sphere_sphere_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawSolidSphere(base.transform_a, sphere, b3o.MakeColor(.Green))
    b3o.DrawSolidSphere(base.transform_b, sphere, b3o.MakeColor(.Cyan))
    manifold_render(ctx)
}

sphere_sphere_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    transform_b_to_a: b3.Transform = b3.InvMulWorldTransforms(base.transform_a, base.transform_b)
    b3.CollideSpheres(&base.manifold, base.capacity, sphere, sphere, transform_b_to_a)
}

// ------------------------------------------------------------------------------------------------
// Capsule vs Sphere
// ------------------------------------------------------------------------------------------------

capsule_sphere_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    capsule = {{-2, 0, 0}, {2, 0, 0}, 1}
    sphere = {{0, 0, 0}, 2}
    base.transform_a = {{0, 0, 0}, b3.Quat_identity}
    base.transform_b = {{-4, 0, 0}, b3.Quat_identity}
}

capsule_sphere_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawSolidCapsule(base.transform_a, capsule, b3o.MakeColor(.Cyan))
    b3o.DrawSolidSphere(base.transform_b, sphere, b3o.MakeColor(.Green))
    manifold_render(ctx)
}

capsule_sphere_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    transform_b_to_a: b3.Transform = b3.InvMulWorldTransforms(base.transform_a, base.transform_b)
    b3.CollideCapsuleAndSphere(&base.manifold, base.capacity, capsule, sphere, transform_b_to_a)
}

// ------------------------------------------------------------------------------------------------
// Hull vs Sphere
// ------------------------------------------------------------------------------------------------

hull_sphere_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    sphere = {{0, 0, 0}, 1}
    box_hull = b3.MakeBoxHull(2, 0.5, 0.5)
    base.transform_a = {{0, 0, 0}, b3.Quat_identity}
    base.transform_b = {{1.5, 0, 0}, b3.Quat_identity}
}

hull_sphere_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawHull(base.transform_a, &box_hull.base, b3o.MakeColor(.Cyan))
    b3o.DrawSolidSphere(base.transform_b, sphere, b3o.MakeColor(.Green))
    manifold_render(ctx)
}

hull_sphere_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !base.use_cache {
        base.simplex_cache = {}
    }
    transform_b_to_a: b3.Transform = b3.InvMulWorldTransforms(base.transform_a, base.transform_b)
    b3.CollideHullAndSphere(&base.manifold, base.capacity, &box_hull.base, sphere, transform_b_to_a, &base.simplex_cache)
}

// ------------------------------------------------------------------------------------------------
// Triangle vs Sphere
// ------------------------------------------------------------------------------------------------

triangle_sphere_create :: proc(ctx: ^b3o.SampleContext) {
    triangle_base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 10, {})
    }

    sphere = {{0, 0, 0}, 0.25}
    base.triangle[0] = {0, 0, 0}
    base.triangle[1] = {4, 0, 4}
    base.triangle[2] = {4, 0, 0}

    base.transform_a = b3.WorldTransform_identity
    base.transform_b = {{2, 0.5, 1}, b3.Quat_identity}
}

triangle_sphere_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawSolidSphere(base.transform_b, sphere, b3o.MakeColorAlpha(.Green, 0.5))
    triangle_render(ctx)
}

triangle_sphere_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // Convert triangle to frame B
    local_triangle: [3]b3.Vec3 = triangle_in_frame_of(base.transform_b)
    b3.CollideTriangleAndSphere(&base.manifold, base.capacity, &local_triangle, sphere)
}

// ------------------------------------------------------------------------------------------------
// Capsule vs Capsule
// ------------------------------------------------------------------------------------------------

capsule_capsule_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    capsule = {{-2, 0, 0}, {2, 0, 0}, 1}
    base.transform_a = {{1, 1, 0}, b3.Quat_identity}
    base.transform_b = {{-4, 1, 0}, b3.Quat_identity}
}

capsule_capsule_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawSolidCapsule(base.transform_a, capsule, b3o.MakeColor(.Green))
    b3o.DrawSolidCapsule(base.transform_b, capsule, b3o.MakeColor(.Cyan))
    manifold_render(ctx)
}

capsule_capsule_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    transform_b_to_a: b3.Transform = b3.InvMulWorldTransforms(base.transform_a, base.transform_b)
    b3.CollideCapsules(&base.manifold, base.capacity, capsule, capsule, transform_b_to_a)
}

// ------------------------------------------------------------------------------------------------
// Capsule vs Hull
// ------------------------------------------------------------------------------------------------

capsule_hull_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 5, {})
    }

    capsule = {{-1, 0, 0}, {1, 0, 0}, 0.15}
    box_hull = b3.MakeBoxHull(1, 0.5, 0.5)

    base.transform_a = {{0, 0, 0}, b3.Quat_identity}
    // A pose captured from a failing case
    base.transform_b = {{1.58523774, 0.729615569, 0.451690674}, quaternion(x = -0.00256555085, y = -0.0201825816, z = 0.126076236, w = 0.991811991)}
    gizmo_attach(&base.transform_b, true)
}

capsule_hull_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawHull(base.transform_a, &box_hull.base, b3o.MakeColor(.Cyan))
    b3o.DrawSolidCapsule(base.transform_b, capsule, b3o.MakeColor(.Green))
    manifold_render(ctx)
}

capsule_hull_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !base.use_cache {
        base.simplex_cache = {}
    }
    transform_b_to_a: b3.Transform = b3.InvMulWorldTransforms(base.transform_a, base.transform_b)
    b3.CollideHullAndCapsule(&base.manifold, base.capacity, &box_hull.base, capsule, transform_b_to_a, &base.simplex_cache)
}

// ------------------------------------------------------------------------------------------------
// Triangle vs Capsule
// ------------------------------------------------------------------------------------------------

triangle_capsule_create :: proc(ctx: ^b3o.SampleContext) {
    triangle_base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 10, {})
    }

    capsule = {{-0.5, 0, 0}, {0.5, 0, 0}, 0.05}
    base.triangle[0] = {-4, 0, -4}
    base.triangle[1] = {-4, 0, 0}
    base.triangle[2] = {0, 0, 0}

    base.transform_a = b3.WorldTransform_identity
    base.transform_b = {{-1, 0, -1}, b3.Quat_identity}
}

triangle_capsule_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawSolidCapsule(base.transform_b, capsule, b3o.MakeColorAlpha(.Green, 0.5))
    b3o.DrawAxes(base.transform_b, 0.1)
    triangle_render(ctx)
}

triangle_capsule_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !base.use_cache {
        base.simplex_cache = {}
    }

    // Put triangle into capsule coordinates
    local_triangle: [3]b3.Vec3 = triangle_in_frame_of(base.transform_b)
    b3.CollideTriangleAndCapsule(&base.manifold, base.capacity, &local_triangle, capsule, &base.simplex_cache)
}

// ------------------------------------------------------------------------------------------------
// Hull vs Hull
// ------------------------------------------------------------------------------------------------

box_a: b3.BoxHull
box_b: b3.BoxHull

hull_hull_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 4, {})
    }

    // not ported: CreateConvex (a helper of the C++ class that nothing calls) and the hull destructor, both hulls are box hulls
    box_a = b3.MakeTransformedBoxHull(0.5, 1, 1, {{1, 0.5, 0}, b3.Quat_identity})
    box_b = b3.MakeBoxHull(0.5, 0.5, 0.5)

    base.transform_a = {{0, 0, 0}, b3.Quat_identity}
    base.transform_b = {{0, 0, 0}, b3.Quat_identity}
    base.sat_cache = {}
}

hull_hull_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawHull(base.transform_a, &box_a.base, b3o.MakeColor(.Green))
    b3o.DrawHull(base.transform_b, &box_b.base, b3o.MakeColor(.Cyan))
    manifold_render(ctx)
}

hull_hull_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    apply_sat_cache_mode()

    transform_b_to_a: b3.Transform = b3.InvMulWorldTransforms(base.transform_a, base.transform_b)
    b3.CollideHulls(&base.manifold, base.capacity, &box_a.base, &box_b.base, transform_b_to_a, &base.sat_cache)

    b3o.DrawTextLine(ctx, "SAT type: %d", base.sat_cache.type)
}
