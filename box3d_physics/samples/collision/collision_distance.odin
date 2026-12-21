// Port of box3d/samples/sample_collision.cpp, second half: shape cast debug, encroach cast, GJK distance, time of impact, body ray cast and 2D hulls.
package box3d_sample_collision

import "core:math"
import b3 "../../box3d"
import b3o "../.."

// ------------------------------------------------------------------------------------------------
// Shape Cast Debug
// ------------------------------------------------------------------------------------------------

@(private="file")
ShapeCastDebugState :: struct {
    transform: b3.Transform,
    translation: b3.Vec3,
    capsule: b3.Capsule,
    box: ^b3.HullData,
    points: [8]b3.Vec3,
    triangle: [3]b3.Vec3,
}

@(private="file")
scd: ShapeCastDebugState

//   pointA[0] = {0, 0, 0}   pointA[1] = {0, -6400, 0}   pointA[2] = {6400, 0, 22.609375}
//   pointB = {43616.2109375, -100213, 132631.8125}, {342231.96875, 359711.6875, 132631.8125}, radiusB = 40
//   xfB = {-115200, -19200, -202755}, t = {0.008614914, 0, 72267.1171875}, maxFraction = 0.970617533, canEncroach = 0
shape_cast_debug_create :: proc(ctx: ^b3o.SampleContext) {
    scd = {}
    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 20, {0, 1.5, 0})
    }

    // this triggers an assert with scale of 1 and b3_lengthUnitsPerMeter of 100
    scale: f32 = 0.01
    scd.triangle[0] = scale * b3.Vec3{0, 0, 0}
    scd.triangle[1] = scale * b3.Vec3{0, -6400, 0}
    scd.triangle[2] = scale * b3.Vec3{6400, 0, 22.609375}

    origin: b3.Vec3 = scd.triangle[0]
    scd.triangle[0] = b3.Vec3_zero
    scd.triangle[1] -= origin
    scd.triangle[2] -= origin

    scd.points[0] = scale * b3.Vec3{200.305283, 200.460999, 9.53760529}
    scd.points[1] = scale * b3.Vec3{-200.305283, 200.460999, 9.53760529}
    scd.points[2] = scale * b3.Vec3{-200.305283, -200.460999, 9.53760529}
    scd.points[3] = scale * b3.Vec3{200.305283, -200.460999, 9.53760529}
    scd.points[4] = scale * b3.Vec3{200.305283, 200.460999, -9.53760529}
    scd.points[5] = scale * b3.Vec3{-200.305283, 200.460999, -9.53760529}
    scd.points[6] = scale * b3.Vec3{-200.305283, -200.460999, -9.53760529}
    scd.points[7] = scale * b3.Vec3{200.305283, -200.460999, -9.53760529}

    scd.capsule.center1 = scale * b3.Vec3{43616.210937500, -100213.000000000, 132631.812500000}
    scd.capsule.center2 = scale * b3.Vec3{342231.968750000, 359711.687500000, 132631.812500000}
    scd.capsule.radius = scale * 1

    scd.transform = {scale * b3.Vec3{-115200, -19200, -202755} - origin, quaternion(x = 0, y = 0, z = 0, w = 1)}

    scd.translation = scale * b3.Vec3{0.008614914, 0, 72267.117187500}

    scd.box = b3.CreateHull(&scd.points[0], 8, 8)
}

shape_cast_debug_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(scd.box)
    scd.box = nil
}

shape_cast_debug_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)
    b3o.DrawAxes(b3.WorldTransform_identity, 1)

    input: b3.ShapeCastPairInput
    input.proxyA = {&scd.triangle[0], 3, 0}
    input.proxyB = {&scd.capsule.center1, 2, scd.capsule.radius}
    input.transform = scd.transform
    input.translationB = scd.translation
    input.maxFraction = 0.970617533
    input.canEncroach = false

    output: b3.CastOutput = b3.ShapeCast(input)

    b3o.DrawTriangle(b3.WorldTransform_identity, scd.triangle[0], scd.triangle[1], scd.triangle[2], b3o.MakeColor(.Cyan))
    b3o.DrawSolidCapsule(b3.MakeWorldTransform(scd.transform), scd.capsule, b3o.MakeColor(.Green))

    if output.hit {
        // final position with overlap resolution
        shape_end: b3.Vec3 = scd.transform.p + output.fraction * scd.translation
        b3o.DrawSolidCapsule(b3.MakeWorldTransform({shape_end, scd.transform.q}), scd.capsule, b3o.MakeColor(.Red))
    }

    shape_end: b3.Vec3 = scd.transform.p + scd.translation
    b3o.DrawSolidCapsule(b3.MakeWorldTransform({shape_end, scd.transform.q}), scd.capsule, b3o.MakeColor(.Gray))
}

// ------------------------------------------------------------------------------------------------
// Encroach Cast: box resting a few millimeters above a ground box, inside the cast target distance.
// With encroach enabled the box can be cast away from the surface. Without it the cast reports an initial overlap.
// ------------------------------------------------------------------------------------------------

@(private="file")
EncroachCastState :: struct {
    ground: b3.BoxHull,
    box: b3.BoxHull,
    gap: f32,
    angle: f32,
    distance: f32,
    can_encroach: bool,
}

@(private="file")
ec: EncroachCastState

encroach_cast_create :: proc(ctx: ^b3o.SampleContext) {
    ec = {}
    if !ctx.restart {
        b3o.SetView(ctx, 120, 25, 8, {0, 0.5, 0})
    }

    ec.ground = b3.MakeTransformedBoxHull(3, 0.25, 3, {{0, -0.25, 0}, b3.Quat_identity})
    ec.box = b3.MakeBoxHull(0.5, 0.5, 0.5)
    ec.gap = 4
    ec.angle = 0.5
    ec.distance = 2
    ec.can_encroach = true
}

encroach_cast_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiCheckbox(ctx.ui, "Can Encroach", &ec.can_encroach)
    b3o.UiSlider(ctx.ui, "Gap (mm)", &ec.gap, 0, 20)
    b3o.UiSlider(ctx.ui, "Angle (deg)", &ec.angle, -5, 5)
    b3o.UiSlider(ctx.ui, "Distance", &ec.distance, 0, 4)
}

encroach_cast_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(20)

    transform: b3.Transform = {{0, 0.5 + 0.001 * ec.gap, 0}, b3.Quat_identity}
    radians: f32 = ec.angle * b3.DEG_TO_RAD
    translation: b3.Vec3 = ec.distance * b3.Vec3{math.cos(radians), math.sin(radians), 0}

    input: b3.ShapeCastPairInput
    input.proxyA = {&ec.ground.boxPoints[0], ec.ground.base.vertexCount, 0}
    input.proxyB = {&ec.box.boxPoints[0], ec.box.base.vertexCount, 0}
    input.transform = transform
    input.translationB = translation
    input.maxFraction = 1
    input.canEncroach = ec.can_encroach

    output: b3.CastOutput = b3.ShapeCast(input)

    b3o.DrawHull(b3.WorldTransform_identity, &ec.ground.base, b3o.MakeColor(.SteelBlue))
    b3o.DrawHull(b3.MakeWorldTransform(transform), &ec.box.base, b3o.MakeColor(.Green))

    fraction: f32 = output.fraction if output.hit else 1
    end: b3.Transform = {transform.p + fraction * translation, transform.q}
    b3o.DrawHull(b3.MakeWorldTransform(end), &ec.box.base, b3o.MakeColor(.Red if output.hit else .Gray))
    b3o.DrawLine(b3.ToPos(transform.p), b3.ToPos(transform.p + translation), b3o.MakeColor(.White))

    if output.hit {
        p: b3.Pos = b3.ToPos(output.point)
        b3o.DrawPoint(p, 8, b3o.MakeColor(.Red))
        b3o.DrawLine(p, b3.OffsetPos(p, 0.5 * output.normal), b3o.MakeColor(.Yellow))
    }

    b3o.DrawTextLine(ctx, "hit = %v, fraction = %.3f, iterations = %d", output.hit, output.fraction, output.iterations)
    b3o.DrawTextLine(ctx, "Encroach applies to gaps up to %.2f mm", 1250 * b3.LINEAR_SLOP())
}

// ------------------------------------------------------------------------------------------------
// Simplex helpers shared by the two distance samples
// ------------------------------------------------------------------------------------------------

// Witness points of a GJK simplex in the frame of shape A
@(private="file")
simplex_witness_points :: proc(simplex: ^b3.Simplex) -> (a: b3.Vec3, b: b3.Vec3) {
    vs: ^[4]b3.SimplexVertex = &simplex.vertices
    count: i32 = simplex.count
    assert(1 <= count && count <= 4)

    switch count {
    case 1:
        a = vs[0].wA
        b = vs[0].wB
    case 2:
        a = vs[0].a * vs[0].wA + vs[1].a * vs[1].wA
        b = vs[0].a * vs[0].wB + vs[1].a * vs[1].wB
    case 3:
        a = vs[0].a * vs[0].wA + vs[1].a * vs[1].wA + vs[2].a * vs[2].wA
        b = vs[0].a * vs[0].wB + vs[1].a * vs[1].wB + vs[2].a * vs[2].wB
    case 4:
        // Force identical points and *zero* distance
        a = vs[0].a * vs[0].wA + vs[1].a * vs[1].wA + vs[2].a * vs[2].wA + vs[3].a * vs[3].wA
        b = a
    }
    return
}

@(private="file")
simplex_closest_point :: proc(simplex: ^b3.Simplex) -> b3.Vec3 {
    count: i32 = simplex.count
    assert(1 <= count && count <= 4)
    vs: ^[4]b3.SimplexVertex = &simplex.vertices

    switch count {
    case 1:
        return vs[0].w
    case 2:
        return vs[0].a * vs[0].w + vs[1].a * vs[1].w
    case 3:
        return vs[0].a * vs[0].w + vs[1].a * vs[1].w + vs[2].a * vs[2].w
    case 4:
        return vs[0].a * vs[0].w + vs[1].a * vs[1].w + vs[2].a * vs[2].w + vs[3].a * vs[3].w
    }
    return b3.Vec3_zero
}

// ------------------------------------------------------------------------------------------------
// Distance Debug
// ------------------------------------------------------------------------------------------------

@(private="file")
DistanceDebugState :: struct {
    transform_a: b3.WorldTransform,
    transform_b: b3.WorldTransform,
    box: ^b3.HullData,
    box_a: b3.BoxHull,
    box_b: b3.BoxHull,
    points: [8]b3.Vec3,
    triangle: [3]b3.Vec3,
    simplexes: [32]b3.Simplex,
    simplex_index: i32,
    simplex_count: i32,
}

@(private="file")
dd: DistanceDebugState

distance_debug_create :: proc(ctx: ^b3o.SampleContext) {
    dd = {}
    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 20, {0, 1.5, 0})
    }

    // this triggers an assert with scale of 1 and b3_lengthUnitsPerMeter of 100
    scale: f32 = 0.01
    dd.triangle[0] = scale * b3.Vec3{1400, 1600, 70.1534424}
    dd.triangle[1] = scale * b3.Vec3{1400, 1500, 66.1250000}
    dd.triangle[2] = scale * b3.Vec3{1500, 1600, 72.3507080}

    // shifting to the origin give more accuracy
    origin: b3.Vec3 = dd.triangle[0]
    dd.triangle[0] = b3.Vec3_zero
    dd.triangle[1] -= origin
    dd.triangle[2] -= origin

    dd.points[0] = scale * b3.Vec3{200.305283, 200.460999, 9.53760529}
    dd.points[1] = scale * b3.Vec3{-200.305283, 200.460999, 9.53760529}
    dd.points[2] = scale * b3.Vec3{-200.305283, -200.460999, 9.53760529}
    dd.points[3] = scale * b3.Vec3{200.305283, -200.460999, 9.53760529}
    dd.points[4] = scale * b3.Vec3{200.305283, 200.460999, -9.53760529}
    dd.points[5] = scale * b3.Vec3{-200.305283, 200.460999, -9.53760529}
    dd.points[6] = scale * b3.Vec3{-200.305283, -200.460999, -9.53760529}
    dd.points[7] = scale * b3.Vec3{200.305283, -200.460999, -9.53760529}

    dd.box_a = b3.MakeBoxHull(40, 1, 40)
    dd.box_b = b3.MakeTransformedBoxHull(0.5, 10, 0.5, {{0, 10, 0}, b3.Quat_identity})

    dd.transform_a = b3.WorldTransform_identity
    dd.transform_b = {p = {-1.64657831e-06, 1.00989532471, 0}, q = quaternion(x = 0, y = 0, z = 0.00494779600, w = 0.999987781)}

    dd.box = b3.CreateHull(&dd.points[0], 8, 8)

    dd.simplex_count = 0
    dd.simplex_index = 0
}

distance_debug_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(dd.box)
    dd.box = nil
}

distance_debug_controls :: proc(ctx: ^b3o.SampleContext) {
    if dd.simplex_count > 0 {
        b3o.UiSliderInt(ctx.ui, "simplex index", &dd.simplex_index, 0, dd.simplex_count - 1)
    }
}

distance_debug_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)
    b3o.DrawAxes(b3.WorldTransform_identity, 1)

    input: b3.DistanceInput
    input.proxyA = {&dd.box_a.boxPoints[0], 8, 0}
    input.proxyB = {&dd.box_b.boxPoints[0], 8, 0}
    input.transform = b3.InvMulWorldTransforms(dd.transform_a, dd.transform_b)
    input.useRadii = false

    cache: b3.SimplexCache
    output: b3.DistanceOutput = b3.ShapeDistance(input, &cache, &dd.simplexes[0], 32)
    dd.simplex_count = output.simplexCount

    b3o.DrawHull(dd.transform_a, &dd.box_a.base, b3o.MakeColor(.Green))
    b3o.DrawHull(dd.transform_b, &dd.box_b.base, b3o.MakeColor(.Cyan))

    for i in 0 ..< int(dd.box_b.base.vertexCount) {
        p: b3.Pos = b3.TransformWorldPoint(dd.transform_b, dd.box_b.boxPoints[i])
        b3o.DrawString3D(p, b3o.MakeColor(.AliceBlue), " %d", i)
    }

    pa: b3.Pos = b3.TransformWorldPoint(dd.transform_a, output.pointA)
    pb: b3.Pos = b3.TransformWorldPoint(dd.transform_a, output.pointB)
    b3o.DrawPoint(pa, 5, b3o.MakeColor(.White))
    b3o.DrawPoint(pb, 5, b3o.MakeColor(.White))
    normal: b3.Vec3 = b3.RotateVector(dd.transform_a.q, output.normal)
    b3o.DrawLine(pa, b3.OffsetPos(pa, 1 * normal), b3o.MakeColor(.White))

    b3o.DrawTextLine(ctx, "distance = %g, normal = %g, %g, %g", output.distance, normal.x, normal.y, normal.z)

    assert(output.distance > 0 && b3.IsNormalized(output.normal))

    if dd.simplex_count > 0 {
        dd.simplex_index = clamp(dd.simplex_index, 0, dd.simplex_count - 1)
        simplex: ^b3.Simplex = &dd.simplexes[dd.simplex_index]

        v1, v2 := simplex_witness_points(simplex)

        wv1: b3.Pos = b3.TransformWorldPoint(dd.transform_a, v1)
        wv2: b3.Pos = b3.TransformWorldPoint(dd.transform_a, v2)
        b3o.DrawPoint(wv1, 10, b3o.MakeColor(.Green))
        b3o.DrawPoint(wv2, 10, b3o.MakeColor(.Green))

        for i in 0 ..< int(simplex.count) {
            wa: b3.Pos = b3.TransformWorldPoint(dd.transform_a, simplex.vertices[i].wA)
            wb: b3.Pos = b3.TransformWorldPoint(dd.transform_a, simplex.vertices[i].wB)
            b3o.DrawPoint(wa, 5, b3o.MakeColor(.Red))
            b3o.DrawPoint(wb, 5, b3o.MakeColor(.Red))
        }

        p: b3.Vec3 = simplex_closest_point(simplex)
        distance: f32 = b3.Length(p)

        b3o.DrawTextLine(ctx, "current distance = %.5f", distance)
    }

    for i in 0 ..< int(dd.simplex_count) {
        simplex: ^b3.Simplex = &dd.simplexes[i]
        vs: ^[4]b3.SimplexVertex = &simplex.vertices

        if simplex.count == 1 {
            b3o.DrawTextLine(ctx, "v1s : %d, v2s : %d", vs[0].indexA, vs[0].indexB)
        } else if simplex.count == 2 {
            b3o.DrawTextLine(ctx, "v1s : %d/%d, v2s : %d/%d", vs[0].indexA, vs[1].indexA, vs[0].indexB, vs[1].indexB)
        } else if simplex.count == 3 {
            b3o.DrawTextLine(ctx, "v1s : %d/%d/%d, v2s : %d/%d/%d", vs[0].indexA, vs[1].indexA, vs[2].indexA, vs[0].indexB, vs[1].indexB, vs[2].indexB)
        }
        // the C++ tests count == 3 twice, so its four vertex line is never printed
    }
}

// ------------------------------------------------------------------------------------------------
// Shape Distance
// ------------------------------------------------------------------------------------------------

SHAPE_POINT :: 0
SHAPE_SEGMENT :: 1
SHAPE_TRIANGLE :: 2
SHAPE_BOX :: 3

SHAPE_DISTANCE_SIMPLEX_CAPACITY :: 20

@(private="file")
ShapeDistanceState :: struct {
    box: b3.BoxHull,
    triangle: [3]b3.Vec3,
    point: b3.Vec3,
    segment: [2]b3.Vec3,

    type_a: i32,
    type_b: i32,
    radius_a: f32,
    radius_b: f32,
    proxy_a: b3.ShapeProxy,
    proxy_b: b3.ShapeProxy,

    cache: b3.SimplexCache,
    simplexes: [SHAPE_DISTANCE_SIMPLEX_CAPACITY]b3.Simplex,
    simplex_count: i32,
    simplex_index: i32,

    transform_a: b3.WorldTransform,
    transform_b: b3.WorldTransform,

    base_position: b3.Pos,
    drag_start: b3.Pos,

    base_quat: b3.Quat,
    rotate_start: f32,

    dragging: bool,
    rotating: bool,
    show_indices: bool,
    use_cache: bool,
    draw_simplex: bool,
}

@(private="file")
sd: ShapeDistanceState

@(private="file")
shape_distance_make_proxy :: proc(type: i32, radius: f32) -> b3.ShapeProxy {
    proxy: b3.ShapeProxy
    proxy.radius = radius

    switch type {
    case SHAPE_POINT:
        proxy.points = &sd.point
        proxy.count = 1
    case SHAPE_SEGMENT:
        proxy.points = &sd.segment[0]
        proxy.count = 2
    case SHAPE_TRIANGLE:
        proxy.points = &sd.triangle[0]
        proxy.count = 3
    case SHAPE_BOX:
        proxy.points = b3.GetHullPoints(&sd.box.base)
        proxy.count = sd.box.base.vertexCount
    case:
        assert(false)
    }
    return proxy
}

shape_distance_create :: proc(ctx: ^b3o.SampleContext) {
    sd = {}
    if !ctx.restart {
        b3o.SetView(ctx, -45, 10, 5, {0, 0, 0})
    }

    sd.point = b3.Vec3_zero
    sd.segment[0] = {-0.5, 0, 0}
    sd.segment[1] = {0.5, 0, 0}

    sd.triangle[0] = {-1.5, 0, 0}
    sd.triangle[1] = {1.5, 0, 0}
    sd.triangle[2] = {0, 0, 2}
    sd.box = b3.MakeBoxHull(0.125, 0.25, 0.5)

    sd.transform_a = b3.WorldTransform_identity
    sd.transform_b = {{0, 1, 0}, b3.Quat_identity}

    sd.cache = {}
    sd.simplex_count = 0
    sd.simplex_index = 0
    sd.drag_start = {0, 0, 0}
    sd.base_position = {0, 0, 0}
    sd.base_quat = quaternion(x = 0, y = 0, z = 1, w = 0)

    sd.dragging = false
    sd.rotating = false
    sd.show_indices = false
    sd.use_cache = false
    sd.draw_simplex = false

    sd.type_a = SHAPE_TRIANGLE
    sd.type_b = SHAPE_BOX
    sd.radius_a = 0
    sd.radius_b = 0

    sd.proxy_a = shape_distance_make_proxy(sd.type_a, sd.radius_a)
    sd.proxy_b = shape_distance_make_proxy(sd.type_b, sd.radius_b)
}

@(private="file")
shape_distance_draw_shape :: proc(type: i32, transform: b3.WorldTransform, radius: f32, color: b3.HexColor) {
    switch type {
    case SHAPE_POINT:
        if radius > 0 {
            sphere: b3.Sphere = {center = sd.point, radius = radius}
            b3o.DrawSolidSphere(transform, sphere, b3o.MakeColor(color))
        } else {
            p: b3.Pos = b3.TransformWorldPoint(transform, sd.point)
            b3o.DrawPoint(p, 5, b3o.MakeColor(color))
        }
    case SHAPE_SEGMENT:
        if radius > 0 {
            capsule: b3.Capsule = {center1 = sd.segment[0], center2 = sd.segment[1], radius = radius}
            b3o.DrawSolidCapsule(transform, capsule, b3o.MakeColor(color))
        } else {
            p1: b3.Pos = b3.TransformWorldPoint(transform, sd.segment[0])
            p2: b3.Pos = b3.TransformWorldPoint(transform, sd.segment[1])
            b3o.DrawLine(p1, p2, b3o.MakeColor(color))
        }
    case SHAPE_TRIANGLE:
        p1: b3.Pos = b3.TransformWorldPoint(transform, sd.triangle[0])
        p2: b3.Pos = b3.TransformWorldPoint(transform, sd.triangle[1])
        p3: b3.Pos = b3.TransformWorldPoint(transform, sd.triangle[2])
        b3o.DrawLine(p1, p2, b3o.MakeColor(color))
        b3o.DrawLine(p2, p3, b3o.MakeColor(color))
        b3o.DrawLine(p3, p1, b3o.MakeColor(color))
    case SHAPE_BOX:
        b3o.DrawHull(transform, &sd.box.base, b3o.MakeColor(color))
    case:
        assert(false)
    }
}

shape_distance_controls :: proc(ctx: ^b3o.SampleContext) {
    shape_types: []string = {"point", "segment", "triangle", "box"}
    if b3o.UiCombo(ctx.ui, "shape A", &sd.type_a, shape_types) {
        sd.proxy_a = shape_distance_make_proxy(sd.type_a, sd.radius_a)
    }

    if (sd.type_a == SHAPE_POINT || sd.type_a == SHAPE_SEGMENT) && b3o.UiSlider(ctx.ui, "radius A", &sd.radius_a, 0, 0.5) {
        sd.proxy_a.radius = sd.radius_a
    }

    if b3o.UiCombo(ctx.ui, "shape B", &sd.type_b, shape_types) {
        sd.proxy_b = shape_distance_make_proxy(sd.type_b, sd.radius_b)
    }

    if (sd.type_b == SHAPE_POINT || sd.type_b == SHAPE_SEGMENT) && b3o.UiSlider(ctx.ui, "radius B", &sd.radius_b, 0, 0.5) {
        sd.proxy_b.radius = sd.radius_b
    }

    b3o.UiSpace(ctx.ui)

    b3o.UiCheckbox(ctx.ui, "show indices", &sd.show_indices)
    b3o.UiCheckbox(ctx.ui, "use cache", &sd.use_cache)

    b3o.UiSpace(ctx.ui)

    if b3o.UiCheckbox(ctx.ui, "draw simplex", &sd.draw_simplex) {
        sd.simplex_index = 0
    }

    if sd.draw_simplex && sd.simplex_count > 0 {
        b3o.UiSliderInt(ctx.ui, "index", &sd.simplex_index, 0, sd.simplex_count - 1)
        sd.simplex_index = clamp(sd.simplex_index, 0, sd.simplex_count - 1)
    }
}

// Where the pick ray crosses the plane through the origin that faces the camera
@(private="file")
shape_distance_plane_point :: proc(ctx: ^b3o.SampleContext, ps: b3o.Vec2) -> b3.Pos {
    origin, direction := b3o.CameraPickRay(&ctx.camera, ps)
    // p = c + alpha * d with dot(p, d) = 0: p = c - dot(c, d) * d
    return origin - b3.Dot(origin - b3.Pos_zero, direction) * direction
}

shape_distance_mouse_down :: proc(ctx: ^b3o.SampleContext, ps: b3o.Vec2, button: b3o.MouseButton) {
    if button != .LEFT { return }
    no_mods: bool = !b3o.InputShift(ctx.input) && !b3o.InputControl(ctx.input) && !b3o.InputAlt(ctx.input)
    if no_mods && !sd.rotating {
        sd.dragging = true
        sd.drag_start = shape_distance_plane_point(ctx, ps)
        sd.base_position = sd.transform_b.p
    } else if only_shift(ctx) && !sd.dragging {
        sd.rotating = true
        sd.rotate_start = ps.x
        sd.base_quat = sd.transform_b.q
    }
}

shape_distance_mouse_up :: proc(ctx: ^b3o.SampleContext, ps: b3o.Vec2, button: b3o.MouseButton) {
    if button == .LEFT {
        sd.dragging = false
        sd.rotating = false
    }
}

shape_distance_mouse_move :: proc(ctx: ^b3o.SampleContext, ps: b3o.Vec2) {
    if sd.dragging {
        p: b3.Pos = shape_distance_plane_point(ctx, ps)
        sd.transform_b.p = sd.base_position + (p - sd.drag_start)
    } else if sd.rotating && ctx.camera.size.x > 0 {
        dx: f32 = (ps.x - sd.rotate_start) / ctx.camera.size.x
        angle: f32 = clamp(2 * dx, -b3.PI, b3.PI)
        // camera.forward points from the pivot to the eye, as GetForward of the C++ camera
        axis: b3.Vec3 = ctx.camera.forward
        delta_quat: b3.Quat = b3.MakeQuatFromAxisAngle(axis, angle)
        sd.transform_b.q = b3.MulQuat(delta_quat, sd.base_quat)
    }
}

shape_distance_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes(b3.WorldTransform_identity, 0.5)

    input: b3.DistanceInput
    input.proxyA = sd.proxy_a
    input.proxyB = sd.proxy_b
    input.transform = b3.InvMulWorldTransforms(sd.transform_a, sd.transform_b)
    input.useRadii = sd.radius_a > 0 || sd.radius_b > 0

    if !sd.use_cache {
        sd.cache.count = 0
    }

    output: b3.DistanceOutput = b3.ShapeDistance(input, &sd.cache, &sd.simplexes[0], SHAPE_DISTANCE_SIMPLEX_CAPACITY)

    if output.distance > 0 {
        assert(b3.IsNormalized(output.normal))
        d: b3.Vec3 = output.pointB - output.pointA
        length: f32 = b3.Length(d)
        assert(abs(length - output.distance) < 10 * math.F32_EPSILON)
        n: b3.Vec3 = b3.Normalize(d)
        assert(abs(n.x - output.normal.x) < 0.0001)
        assert(abs(n.y - output.normal.y) < 0.0001)
        assert(abs(n.z - output.normal.z) < 0.0001)
    }

    sd.simplex_count = output.simplexCount

    shape_distance_draw_shape(sd.type_a, b3.WorldTransform_identity, sd.radius_a, .Cyan)
    shape_distance_draw_shape(sd.type_b, sd.transform_b, sd.radius_b, .Bisque)

    if sd.draw_simplex {
        sd.simplex_index = clamp(sd.simplex_index, 0, max(sd.simplex_count - 1, 0))
        simplex: ^b3.Simplex = &sd.simplexes[sd.simplex_index]

        if sd.simplex_index > 0 {
            // The first recorded simplex does not have valid barycentric coordinates
            point_a, point_b := simplex_witness_points(simplex)

            pa: b3.Pos = b3.TransformWorldPoint(sd.transform_a, point_a)
            pb: b3.Pos = b3.TransformWorldPoint(sd.transform_a, point_b)
            b3o.DrawLine(pa, pb, b3o.MakeColor(.White))
            b3o.DrawPoint(pa, 10, b3o.MakeColor(.LightGreen))
            b3o.DrawPoint(pb, 10, b3o.MakeColor(.LightBlue))
        }

        colors: [3]b3.HexColor = {.Red, .Green, .Blue}

        for i in 0 ..< int(simplex.count) {
            vertex: ^b3.SimplexVertex = &simplex.vertices[i]
            wa: b3.Pos = b3.TransformWorldPoint(sd.transform_a, vertex.wA)
            wb: b3.Pos = b3.TransformWorldPoint(sd.transform_a, vertex.wB)
            // a fourth vertex has no color in the C++ (it reads past the array): reuse the last one
            color: b3.HexColor = colors[min(i, 2)]
            b3o.DrawPoint(wa, 10, b3o.MakeColor(color))
            b3o.DrawPoint(wb, 10, b3o.MakeColor(color))
        }
    } else {
        pa: b3.Pos = b3.TransformWorldPoint(sd.transform_a, output.pointA)
        pb: b3.Pos = b3.TransformWorldPoint(sd.transform_a, output.pointB)
        b3o.DrawLine(pa, pb, b3o.MakeColor(.DimGray))
        b3o.DrawPoint(pa, 10, b3o.MakeColor(.LightGreen))
        b3o.DrawPoint(pb, 10, b3o.MakeColor(.LightBlue))

        normal: b3.Vec3 = b3.RotateVector(sd.transform_a.q, output.normal)
        b3o.DrawLine(pa, b3.OffsetPos(pa, 0.5 * normal), b3o.MakeColor(.Yellow))
    }

    if sd.show_indices {
        for i in 0 ..< int(sd.proxy_a.count) {
            p: b3.Pos = b3.TransformWorldPoint(sd.transform_a, sd.proxy_a.points[i])
            b3o.DrawString3D(p, b3o.MakeColor(.White), " %d", i)
        }

        for i in 0 ..< int(sd.proxy_b.count) {
            p: b3.Pos = b3.TransformWorldPoint(sd.transform_b, sd.proxy_b.points[i])
            b3o.DrawString3D(p, b3o.MakeColor(.White), " %d", i)
        }
    }

    b3o.DrawTextLine(ctx, "mouse button 1: drag")
    b3o.DrawTextLine(ctx, "mouse button 1 + shift: rotate")
    b3o.DrawTextLine(ctx, "distance = %.4f, iterations = %d", output.distance, output.iterations)

    if sd.cache.count == 1 {
        b3o.DrawTextLine(ctx, "cache = {%d}, {%d}", sd.cache.indexA[0], sd.cache.indexB[0])
    } else if sd.cache.count == 2 {
        b3o.DrawTextLine(ctx, "cache = {%d, %d}, {%d, %d}", sd.cache.indexA[0], sd.cache.indexA[1], sd.cache.indexB[0], sd.cache.indexB[1])
    } else if sd.cache.count == 3 {
        b3o.DrawTextLine(ctx, "cache = {%d, %d, %d}, {%d, %d, %d}", sd.cache.indexA[0], sd.cache.indexA[1], sd.cache.indexA[2],
            sd.cache.indexB[0], sd.cache.indexB[1], sd.cache.indexB[2])
    }
}

// ------------------------------------------------------------------------------------------------
// Time of Impact
// ------------------------------------------------------------------------------------------------

TOI_BOX :: 0
TOI_CAPSULE :: 1
TOI_TRIANGLE :: 2

@(private="file")
TimeOfImpactState :: struct {
    box: b3.BoxHull,
    triangle: [3]b3.Vec3,
    capsule: b3.Capsule,

    type_a: i32,
    type_b: i32,
    proxy_a: b3.ShapeProxy,
    proxy_b: b3.ShapeProxy,
    sweep_a: b3.Sweep,
    sweep_b: b3.Sweep,
}

@(private="file")
toi: TimeOfImpactState

@(private="file")
toi_make_proxy :: proc(type: i32) -> b3.ShapeProxy {
    proxy: b3.ShapeProxy

    switch type {
    case TOI_CAPSULE:
        proxy.points = &toi.capsule.center1
        proxy.radius = toi.capsule.radius
        proxy.count = 2
    case TOI_TRIANGLE:
        proxy.points = &toi.triangle[0]
        proxy.count = 3
    case TOI_BOX:
        proxy.points = b3.GetHullPoints(&toi.box.base)
        proxy.count = toi.box.base.vertexCount
    case:
        assert(false)
    }
    return proxy
}

time_of_impact_create :: proc(ctx: ^b3o.SampleContext) {
    toi = {}
    if !ctx.restart {
        b3o.SetView(ctx, -90, 0, 10, {0, 0, 0})
    }

    toi.box = b3.MakeBoxHull(0.02, 0.2, 0.04)
    toi.capsule = {{0, -0.2, 0}, {0, 0.2, 0}, 0.02}
    toi.triangle[0] = {-4, 0, -4}
    toi.triangle[1] = {-4, 0, -8}
    toi.triangle[2] = {-8, 0, -8}

    toi.type_a = TOI_TRIANGLE
    toi.type_b = TOI_CAPSULE

    toi.proxy_a = toi_make_proxy(toi.type_a)
    toi.proxy_b = toi_make_proxy(toi.type_b)

    toi.sweep_a = {}
    toi.sweep_a.q1.w = 1
    toi.sweep_a.q2.w = 1

    toi.sweep_b = {}
    toi.sweep_b.c1 = {-4.06512070, 0.101333618, -7.87591267}
    toi.sweep_b.c2 = {-4.15895557, 0.0356027633, -7.69682646}
    toi.sweep_b.q1 = quaternion(x = -0.860495985, y = -0.272824734, z = 0.0724888667, w = 0.424097389)
    toi.sweep_b.q2 = quaternion(x = -0.604184389, y = -0.424355596, z = 0.0457959622, w = 0.672894001)
}

@(private="file")
toi_draw_shape :: proc(type: i32, transform: b3.WorldTransform, color: b3.HexColor) {
    switch type {
    case TOI_CAPSULE:
        b3o.DrawSolidCapsule(transform, toi.capsule, b3o.MakeColor(color))
        center: b3.Vec3 = b3.Lerp(toi.capsule.center1, toi.capsule.center2, 0.5)
        xf: b3.WorldTransform = {p = b3.TransformWorldPoint(transform, center), q = transform.q}
        b3o.DrawAxes(xf, 0.025)
    case TOI_TRIANGLE:
        p1: b3.Pos = b3.TransformWorldPoint(transform, toi.triangle[0])
        p2: b3.Pos = b3.TransformWorldPoint(transform, toi.triangle[1])
        p3: b3.Pos = b3.TransformWorldPoint(transform, toi.triangle[2])
        b3o.DrawLine(p1, p2, b3o.MakeColor(color))
        b3o.DrawLine(p2, p3, b3o.MakeColor(color))
        b3o.DrawLine(p3, p1, b3o.MakeColor(color))
        b3o.DrawString3D(p1, b3o.MakeColor(.White), "0")
        b3o.DrawString3D(p2, b3o.MakeColor(.White), "1")
        b3o.DrawString3D(p3, b3o.MakeColor(.White), "2")
    case TOI_BOX:
        b3o.DrawHull(transform, &toi.box.base, b3o.MakeColor(color))
    case:
        assert(false)
    }
}

time_of_impact_controls :: proc(ctx: ^b3o.SampleContext) {
    // the C++ combo lists "point, segment, triangle, box" for the three shapes of this sample: the labels here name the shapes
    shape_types: []string = {"box", "capsule", "triangle"}
    if b3o.UiCombo(ctx.ui, "shape A", &toi.type_a, shape_types) {
        toi.proxy_a = toi_make_proxy(toi.type_a)
    }
    if b3o.UiCombo(ctx.ui, "shape B", &toi.type_b, shape_types) {
        toi.proxy_b = toi_make_proxy(toi.type_b)
    }
}

time_of_impact_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawAxes(b3.WorldTransform_identity, 0.5)

    input: b3.TOIInput
    input.proxyA = toi.proxy_a
    input.proxyB = toi.proxy_b
    input.sweepA = toi.sweep_a
    input.sweepB = toi.sweep_b
    input.maxFraction = 1

    output: b3.TOIOutput = b3.TimeOfImpact(input)

    toi_draw_shape(toi.type_a, b3.WorldTransform_identity, .Cyan)

    transform1: b3.Transform = b3.GetSweepTransform(toi.sweep_b, 0)
    transform2: b3.Transform = b3.GetSweepTransform(toi.sweep_b, 1)

    // qr = inv(q1) * q2
    qr: b3.Quat = b3.InvMulQuat(transform1.q, transform2.q)
    angle, _ := b3.GetAxisAngle(qr)
    b3o.DrawTextLine(ctx, "angle = %g", 180 * angle / b3.PI)

    toi_draw_shape(toi.type_b, b3.MakeWorldTransform(transform1), .LightGreen)
    toi_draw_shape(toi.type_b, b3.MakeWorldTransform(transform2), .LightCoral)

    if output.fraction < 1 {
        transform_hit: b3.Transform = b3.GetSweepTransform(toi.sweep_b, output.fraction)
        toi_draw_shape(toi.type_b, b3.MakeWorldTransform(transform_hit), .LightCyan)
    }

    if output.state == .Hit || output.state == .Failed {
        p: b3.Pos = b3.ToPos(output.point)
        b3o.DrawLine(p, b3.OffsetPos(p, 0.5 * output.normal), b3o.MakeColor(.DimGray))
        b3o.DrawPoint(p, 10, b3o.MakeColor(.LightGreen))
    }

    switch output.state {
    case .Unknown:
        b3o.DrawTextLine(ctx, "unknown")
    case .Failed:
        b3o.DrawTextLine(ctx, "failed")
    case .Overlapped:
        b3o.DrawTextLine(ctx, "overlapped")
    case .Hit:
        b3o.DrawTextLine(ctx, "hit %g", output.fraction)
    case .Separated:
        b3o.DrawTextLine(ctx, "separated")
    }

    b3o.DrawTextLine(ctx, "iterations / push / root = %d / %d / %d", output.distanceIterations, output.pushBackIterations, output.rootIterations)
}

// ------------------------------------------------------------------------------------------------
// Capsule Cast Ray
// ------------------------------------------------------------------------------------------------

@(private="file")
CapsuleCastRayState :: struct {
    body_id: b3.BodyId,
    offset: b3.Vec3,
    scale: f32,
}

@(private="file")
ccr: CapsuleCastRayState

capsule_cast_ray_create :: proc(ctx: ^b3o.SampleContext) {
    ccr = {}
    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 20, {0, 1.5, 0})
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .kinematicBody
    ccr.body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    ccr.scale = 1

    capsule: b3.Capsule = {center1 = {0, 0, 0}, center2 = {0, 1, 0}, radius = 0.5}

    ccr.offset = capsule.center1

    _ = b3.CreateCapsuleShape(ccr.body_id, shape_def, &capsule)
}

capsule_cast_ray_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)
    draw_small_axes()

    origin: b3.Pos = {-1, 0.5, 0}
    translation: b3.Vec3 = {2, 0, 0}
    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    max_fraction: f32 = 1
    body_transform: b3.WorldTransform = b3.WorldTransform_identity

    result: b3.BodyCastResult = b3.Body_CastRay(ccr.body_id, origin, translation, filter, max_fraction, body_transform)

    ray_end: b3.Pos = origin + translation
    b3o.DrawLine(origin, ray_end, b3o.MakeColor(.Gray))
    b3o.DrawPoint(origin, 4, b3o.MakeColor(.Green))
    b3o.DrawPoint(ray_end, 4, b3o.MakeColor(.Red))

    if result.hit {
        b3o.DrawPoint(result.point, 4, b3o.MakeColor(.Orange))
    }
}

// ------------------------------------------------------------------------------------------------
// Hull 2D: the 2D manifold point reduction that runs when B3_MAX_MANIFOLD_POINTS is more than 4.
// Cyan is the convex hull and yellow the simplified version.
// ------------------------------------------------------------------------------------------------

HULL_2D_RANDOM :: 0
HULL_2D_CIRCLE :: 1
HULL_2D_SLIVER :: 2
HULL_2D_GRID :: 3

HULL_2D_POINT_CAPACITY :: 64

@(private="file")
Hull2DState :: struct {
    input_points: [HULL_2D_POINT_CAPACITY]b3.Point2D,
    hull_points: [2 * HULL_2D_POINT_CAPACITY]b3.Point2D,
    simplified_points: [2 * HULL_2D_POINT_CAPACITY]b3.Point2D,
    draw_scale: f32,
    source_mode: i32,
    input_count: i32,
    hull_count: i32,
    simplified_count: i32,
    target_count: i32,
    point_count: i32,
    hull_flags: b3.Hull2DFlags,
    draw_labels: bool,
}

@(private="file")
h2: Hull2DState

@(private="file")
hull_2d_generate :: proc() {
    switch h2.source_mode {
    case HULL_2D_RANDOM:
        h2.draw_scale = 1
        h2.input_count = h2.point_count

        for i in 0 ..< int(h2.input_count) {
            h2.input_points[i].p = {b3o.RandomFloatRange(-5, 5), b3o.RandomFloatRange(-5, 5)}
            h2.input_points[i].separation = 0
            h2.input_points[i].originalIndex = i32(i)
        }
    case HULL_2D_CIRCLE:
        // Every vertex of a regular polygon contributes the same area, so this is the case where the simplification has
        // nothing but its pecking order to break ties with. libm rather than b3ComputeCosSin, whose rational approximation
        // is coarse enough to make the areas unequal and hide that.
        h2.draw_scale = 1
        h2.input_count = h2.point_count

        radius: f32 = 5
        delta: f32 = 2 * b3.PI / f32(h2.input_count)

        for i in 0 ..< int(h2.input_count) {
            angle: f32 = delta * f32(i)
            h2.input_points[i].p = {radius * math.cos(angle), radius * math.sin(angle)}
            h2.input_points[i].separation = 0
            h2.input_points[i].originalIndex = i32(i)
        }
    case HULL_2D_GRID:
        // Every border point is collinear with its neighbors, so the hull keeps them only with the collinear flag
        h2.draw_scale = 1
        h2.input_count = 36

        for i in 0 ..< int(h2.input_count) {
            h2.input_points[i].p = {-5 + 2 * f32(i % 6), -5 + 2 * f32(i / 6)}
            h2.input_points[i].separation = 0
            h2.input_points[i].originalIndex = i32(i)
        }
    case:
        // A near degenerate sliver with a duplicate pair. Welding and collinear removal have to survive this without
        // producing a zero area hull.
        points: [5]b3.Vec2 = {
            {0, 0},
            {-0.00305632968, 0.0000554900616},
            {-0.00305632968, 0.0246563386},
            {-0.00305632968, 0.0246562902},
            {-0.00305632968, 0.0800221488},
        }

        h2.draw_scale = 50
        h2.input_count = len(points)

        for i in 0 ..< int(h2.input_count) {
            h2.input_points[i].p = points[i]
            h2.input_points[i].separation = 0
            h2.input_points[i].originalIndex = i32(i)
        }
    }

    h2.target_count = clamp(h2.target_count, 3, h2.input_count)
}

hull_2d_create :: proc(ctx: ^b3o.SampleContext) {
    h2 = {}
    if !ctx.restart {
        b3o.SetView(ctx, 0, 0, 20, b3.Pos_zero)
    }

    h2.source_mode = HULL_2D_RANDOM
    h2.input_count = 0
    h2.hull_count = 0
    h2.simplified_count = 0
    h2.target_count = 6
    h2.point_count = 20
    h2.draw_scale = 1
    h2.draw_labels = true
    h2.hull_flags = {}

    hull_2d_generate()
}

hull_2d_controls :: proc(ctx: ^b3o.SampleContext) {
    modes: []string = {"Random", "Circle", "Sliver", "Grid"}
    if b3o.UiCombo(ctx.ui, "Source", &h2.source_mode, modes) {
        hull_2d_generate()
    }

    if h2.source_mode == HULL_2D_RANDOM || h2.source_mode == HULL_2D_CIRCLE {
        if b3o.UiSliderInt(ctx.ui, "Point Count", &h2.point_count, 4, HULL_2D_POINT_CAPACITY) {
            hull_2d_generate()
        }
    }

    if h2.source_mode == HULL_2D_RANDOM {
        if b3o.UiButton(ctx.ui, "Regenerate") {
            hull_2d_generate()
        }
    }

    b3o.UiSliderInt(ctx.ui, "Target Count", &h2.target_count, 3, h2.input_count)

    keep_collinear: bool = .KeepCollinear in h2.hull_flags
    if b3o.UiCheckbox(ctx.ui, "Keep Collinear", &keep_collinear) {
        if keep_collinear { h2.hull_flags += {.KeepCollinear} } else { h2.hull_flags -= {.KeepCollinear} }
    }
    exact_merge: bool = .ExactMerge in h2.hull_flags
    if b3o.UiCheckbox(ctx.ui, "Exact Merge", &exact_merge) {
        if exact_merge { h2.hull_flags += {.ExactMerge} } else { h2.hull_flags -= {.ExactMerge} }
    }
    b3o.UiCheckbox(ctx.ui, "Draw Labels", &h2.draw_labels)
}

@(private="file")
hull_2d_to_world :: proc(p: b3.Vec2, z: f32) -> b3.Pos {
    return b3.Pos{h2.draw_scale * p.x, h2.draw_scale * p.y, z}
}

hull_2d_render :: proc(ctx: ^b3o.SampleContext) {
    h2.target_count = clamp(h2.target_count, 3, h2.input_count)

    // b3Hull2D sorts and welds in place, so it needs a scratch copy of the input
    scratch: [HULL_2D_POINT_CAPACITY]b3.Point2D
    for i in 0 ..< int(h2.input_count) {
        scratch[i] = h2.input_points[i]
    }

    h2.hull_count = b3.Hull2D(&scratch[0], h2.input_count, &h2.hull_points[0], h2.hull_flags)

    for i in 0 ..< int(h2.hull_count) {
        h2.simplified_points[i] = h2.hull_points[i]
    }

    h2.simplified_count = b3.SimplifyHull2D(&h2.simplified_points[0], h2.hull_count, h2.target_count)

    b3o.DrawTextLine(ctx, "input = %d, hull = %d, simplified = %d", h2.input_count, h2.hull_count, h2.simplified_count)

    b3o.DrawAxes(b3.WorldTransform_identity, 0.4)

    on_hull: [HULL_2D_POINT_CAPACITY]bool
    for i in 0 ..< int(h2.hull_count) {
        on_hull[h2.hull_points[i].originalIndex] = true
    }

    for i in 0 ..< int(h2.input_count) {
        if on_hull[i] {
            continue
        }

        p: b3.Pos = hull_2d_to_world(h2.input_points[i].p, 0)
        b3o.DrawPoint(p, 4, b3o.MakeColor(.Gray))

        if h2.draw_labels {
            b3o.DrawString3D(p, b3o.MakeColor(.Gray), "  %d", i)
        }
    }

    for i in 0 ..< int(h2.hull_count) {
        next: int = (i + 1) % int(h2.hull_count)
        p1: b3.Pos = hull_2d_to_world(h2.hull_points[i].p, 0)
        p2: b3.Pos = hull_2d_to_world(h2.hull_points[next].p, 0)
        b3o.DrawLine(p1, p2, b3o.MakeColor(.Cyan))
        b3o.DrawPoint(p1, 6, b3o.MakeColor(.Cyan))

        if h2.draw_labels {
            b3o.DrawString3D(p1, b3o.MakeColor(.Cyan), "  %d", h2.hull_points[i].originalIndex)
        }
    }

    // Lifted so the survivors read on top of the hull they came from
    for i in 0 ..< int(h2.simplified_count) {
        next: int = (i + 1) % int(h2.simplified_count)
        p1: b3.Pos = hull_2d_to_world(h2.simplified_points[i].p, 0.01)
        p2: b3.Pos = hull_2d_to_world(h2.simplified_points[next].p, 0.01)
        b3o.DrawLine(p1, p2, b3o.MakeColor(.Yellow))
        b3o.DrawPoint(p1, 10, b3o.MakeColor(.Yellow))
    }
}
