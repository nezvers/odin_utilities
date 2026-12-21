// Port of box3d/samples/sample_geometry.cpp
package box3d_sample_geometry

import "core:fmt"
import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// not ported: HasSolverControls() == false (the host always shows the world settings)
@(init)
register_geometry :: proc "contextless" () {
    b3o.RegisterSample({category = "Geometry", name = "Box Hull", create = box_hull_create, render = box_hull_render, controls = box_hull_controls, destroy = box_hull_destroy})
    b3o.RegisterSample({category = "Geometry", name = "Hull", create = hull_create, render = hull_render, destroy = hull_destroy})
    b3o.RegisterSample({category = "Geometry", name = "Hull Reduction", create = reduction_create, render = reduction_render, controls = reduction_controls, destroy = reduction_destroy})
    b3o.RegisterSample({category = "Geometry", name = "Hull Transform", create = transform_create, render = transform_render, controls = transform_controls, destroy = transform_destroy})
    b3o.RegisterSample({category = "Geometry", name = "Capsule Mass", create = capsule_create, render = capsule_render, controls = capsule_controls, destroy = capsule_destroy})
}

@(private = "file")
set_default_view :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 5, b3.Vec3_zero)
    }
}

// ------------------------------------------------------------------------------------------------
// Box Hull
// ------------------------------------------------------------------------------------------------

@(private = "file")
box_half_widths, box_rotation, box_post_scale: b3.Vec3
@(private = "file")
box_transform: b3.Transform
@(private = "file")
box_box: b3.BoxHull
@(private = "file")
box_hull: ^b3.HullData

box_hull_create :: proc(ctx: ^b3o.SampleContext) {
    set_default_view(ctx)

    box_hull = nil
    box_half_widths = {1, 0.5, 0.25}
    box_post_scale = {1, 1, 1}
    box_rotation = {0, 0, 0}
    box_transform = b3.Transform_identity

    box_update_rotation()
    box_create_hulls(box_half_widths, box_transform, box_post_scale)
}

box_hull_destroy :: proc(ctx: ^b3o.SampleContext) {
    if box_hull != nil {
        b3.DestroyHull(box_hull)
        box_hull = nil
    }
}

@(private = "file")
box_update_rotation :: proc() {
    qx: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, b3.DEG_TO_RAD * box_rotation.x)
    qy: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, b3.DEG_TO_RAD * box_rotation.y)
    qz: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, b3.DEG_TO_RAD * box_rotation.z)

    box_transform.q = b3.MulQuat(qz, b3.MulQuat(qy, qx))
}

@(private = "file")
box_create_hulls :: proc(h: b3.Vec3, transform: b3.Transform, post_scale: b3.Vec3) {
    if box_hull != nil {
        b3.DestroyHull(box_hull)
        box_hull = nil
    }

    scale: b3.Vec3 = b3.SafeScale(post_scale)
    points: [8]b3.Vec3

    points[0] = scale * b3.TransformPoint(transform, {h.x, h.y, h.z})
    points[1] = scale * b3.TransformPoint(transform, {h.x, h.y, -h.z})
    points[2] = scale * b3.TransformPoint(transform, {h.x, -h.y, h.z})
    points[3] = scale * b3.TransformPoint(transform, {h.x, -h.y, -h.z})
    points[4] = scale * b3.TransformPoint(transform, {-h.x, h.y, h.z})
    points[5] = scale * b3.TransformPoint(transform, {-h.x, h.y, -h.z})
    points[6] = scale * b3.TransformPoint(transform, {-h.x, -h.y, h.z})
    points[7] = scale * b3.TransformPoint(transform, {-h.x, -h.y, -h.z})

    box_hull = b3.CreateHull(raw_data(points[:]), 8, 8)
    box_box = b3.MakeScaledBoxHull(h, transform, post_scale)
}

// ImGui SliderFloat3: one slider per component, changed when any of them was
@(private = "file")
slider3 :: proc(ctx: ^b3o.SampleContext, label: string, v: ^b3.Vec3, low, high: f32) -> bool {
    labels: [3]string = {"x", "y", "z"}
    changed: bool = false
    buffer: [32]byte
    for i in 0 ..< 3 {
        text: string = fmt.bprintf(buffer[:], "%s.%s", label, labels[i])
        if b3o.UiSlider(ctx.ui, text, &v[i], low, high) {
            changed = true
        }
    }
    return changed
}

box_hull_controls :: proc(ctx: ^b3o.SampleContext) {
    if slider3(ctx, "h", &box_half_widths, 0.1, 2) {
        box_create_hulls(box_half_widths, box_transform, box_post_scale)
    }

    if slider3(ctx, "c", &box_transform.p, -2, 2) {
        box_create_hulls(box_half_widths, box_transform, box_post_scale)
    }

    if slider3(ctx, "r", &box_rotation, -180, 180) {
        box_update_rotation()
        box_create_hulls(box_half_widths, box_transform, box_post_scale)
    }

    if slider3(ctx, "s", &box_post_scale, -2, 2) {
        box_create_hulls(box_half_widths, box_transform, box_post_scale)
    }

    if b3o.UiButton(ctx.ui, "Refresh") {
        box_create_hulls(box_half_widths, box_transform, box_post_scale)
    }
}

box_hull_render :: proc(ctx: ^b3o.SampleContext) {
    // Thin scales make hull creation fail
    if box_hull != nil {
        b3o.DrawHull(b3.Transform_identity, box_hull, b3o.MakeColor(.Yellow))
    }

    b3o.DrawHull(b3.Transform_identity, &box_box.base, b3o.MakeColor(.Cyan))

    b3o.DrawAxes(b3.Transform_identity, 1)
}

// ------------------------------------------------------------------------------------------------
// Hull
// ------------------------------------------------------------------------------------------------

HULL_CAPACITY :: 64

@(private = "file")
hull_hull: ^b3.HullData
@(private = "file")
hull_points: [HULL_CAPACITY]b3.Vec3
@(private = "file")
hull_count: int

hull_create :: proc(ctx: ^b3o.SampleContext) {
    set_default_view(ctx)

    hull_hull = nil

    // this fails because it generates too many edges
    points := [?]b3.Vec3{
        {-3.9866004, 75.4595108, 28.3783073},     {-13.1079493, 73.080368, 28.296587},
        {-18.6611958, 72.0040894, 16.9292431},    {4.82537603, 79.2908554, 22.2369995},
        {-12.7315464, 79.2187576, 2.94275379},    {-21.806488, 78.7758865, 0.985544085},
        {-27.7619209, 73.3481522, 11.9647141},    {-22.3994541, 72.2203826, 21.4116211},
        {-25.3797474, 76.7417755, 27.9124985},    {-22.7552319, 77.0559006, 29.4733639},
        {-6.81736374, 78.3484726, 36.8649979},    {3.62397718, 85.5270843, 29.2077713},
        {7.90363788, 84.121231, 18.2612896},      {-12.3809223, 84.5280533, -0.43230924},
        {5.83599472, 95.2908325, 4.4423275},      {-22.5541401, 89.9094467, -4.87791252},
        {-43.9060402, 78.5287094, 1.32877088},    {-42.6015129, 76.7829742, 7.67437983},
        {-25.735527, 78.1218796, 27.908411},      {-23.5183544, 77.6326675, 29.1178799},
        {2.0977366, 100.430191, 34.3929482},      {1.09743047, 103.952553, 35.5656395},
        {8.50175952, 96.0529861, 8.73674774},     {2.52570295, 103.303696, 32.2314339},
        {-20.099781, 89.4923248, -4.15468454},    {2.8092947, 123.516098, -1.12693477},
        {-43.9318161, 79.1106186, 1.39006138},    {-23.358511, 90.9599686, -4.25683546},
        {2.10804915, 123.603645, -1.38435471},    {-44.1329117, 78.7192383, 1.54941654},
        {-42.4365158, 77.725357, 8.14835929},     {-43.204792, 77.5811691, 7.14319515},
        {-44.17416, 78.7810363, 2.50146222},      {-32.8975143, 99.1221771, 7.55588436},
        {-0.624746263, 110.070351, 32.7381058},   {0.00431228895, 109.14341, 33.6411133},
        {-0.58865279, 122.980537, 16.6554794},    {2.18539238, 124.324593, -0.620266676},
        {-1.02177501, 123.881721, 16.8230057},    {1.9842999, 124.571777, -0.321986318},
        {1.86570692, 124.365791, -0.599836588},   {-43.591507, 78.1373291, 6.1135149},
        {-43.8235397, 79.2239074, 3.48619604},    {-43.591507, 78.50811, 5.54555655},
        {1.21086729, 124.49453, 1.07543683},      {-1.86223853, 124.195847, 15.6257992},
        {-1.46520972, 124.355492, 16.9864483},    {1.654302, 124.612976, 0.621887207},
    }

    #assert(len(points) < HULL_CAPACITY)

    hull_points = {}
    hull_count = len(points)
    for i in 0 ..< hull_count {
        hull_points[i] = 0.01 * points[i]
    }

    hull_hull = b3.CreateHull(raw_data(hull_points[:]), i32(hull_count), 16)
}

hull_destroy :: proc(ctx: ^b3o.SampleContext) {
    if hull_hull != nil {
        b3.DestroyHull(hull_hull)
        hull_hull = nil
    }
}

hull_render :: proc(ctx: ^b3o.SampleContext) {
    if hull_hull != nil {
        b3o.DrawHull(b3.Transform_identity, hull_hull, b3o.MakeColor(.Yellow))
    }

    b3o.DrawAxes(b3.Transform_identity, 1)
}

// ------------------------------------------------------------------------------------------------
// Hull Reduction
// ------------------------------------------------------------------------------------------------

REDUCTION_CAPACITY :: 128
REDUCTION_BOX :: 0
REDUCTION_SPHERE :: 1

@(private = "file")
reduction_type: i32
@(private = "file")
reduction_hull: ^b3.HullData
@(private = "file")
reduction_points: [REDUCTION_CAPACITY]b3.Vec3
@(private = "file")
reduction_count: i32

reduction_create :: proc(ctx: ^b3o.SampleContext) {
    set_default_view(ctx)

    reduction_hull = nil
    reduction_type = REDUCTION_SPHERE
    reduction_count = 16
    reduction_generate_points()
    reduction_generate_hull()
}

@(private = "file")
reduction_generate_points :: proc() {
    // The C++ sets its generator seed to 42; the framework generator has one fixed start, the points are reproducible all the same
    b3o.RandomReset()

    if reduction_type == REDUCTION_BOX {
        lower: b3.Vec3 = {-2, -2, -2}
        upper: b3.Vec3 = {2, 2, 2}
        box: b3.AABB = {{-1, -1, -1}, {1, 1, 1}}
        a: f32 = 0.001
        noise: b3.AABB = {{-a, -a, -a}, {a, a, a}}

        for i in 0 ..< REDUCTION_CAPACITY {
            p: b3.Vec3 = b3o.RandomVec3(lower, upper)
            p = b3.Clamp(p, box.lowerBound, box.upperBound)
            f: b3.Vec3 = b3o.RandomVec3(noise.lowerBound, noise.upperBound)
            reduction_points[i] = p + f
        }
    } else {
        for i in 0 ..< REDUCTION_CAPACITY {
            reduction_points[i] = b3o.RandomUnitVector()
        }
    }
}

@(private = "file")
reduction_generate_hull :: proc() {
    if reduction_hull != nil {
        b3.DestroyHull(reduction_hull)
    }

    reduction_hull = b3.CreateHull(raw_data(reduction_points[:]), REDUCTION_CAPACITY, reduction_count)
}

reduction_destroy :: proc(ctx: ^b3o.SampleContext) {
    if reduction_hull != nil {
        b3.DestroyHull(reduction_hull)
        reduction_hull = nil
    }
}

reduction_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    if b3o.UiRadio(ui, "Box", &reduction_type, REDUCTION_BOX) {
        reduction_generate_points()
        reduction_generate_hull()
    }

    if b3o.UiRadio(ui, "Sphere", &reduction_type, REDUCTION_SPHERE) {
        reduction_generate_points()
        reduction_generate_hull()
    }

    if b3o.UiSliderInt(ui, "count", &reduction_count, 4, REDUCTION_CAPACITY) {
        reduction_generate_hull()
    }
}

reduction_render :: proc(ctx: ^b3o.SampleContext) {
    if reduction_hull != nil {
        b3o.DrawHull(b3.Transform_identity, reduction_hull, b3o.MakeColor(.Yellow))

        b3o.DrawTextLine(ctx, "v/f/e = %d/%d/%d", reduction_hull.vertexCount, reduction_hull.faceCount, reduction_hull.edgeCount / 2)
    }

    b3o.DrawAxes(b3.Transform_identity, 1)
}

// ------------------------------------------------------------------------------------------------
// Hull Transform
// ------------------------------------------------------------------------------------------------

@(private = "file")
transform_box: b3.BoxHull
@(private = "file")
transform_original, transform_hull: ^b3.HullData
@(private = "file")
transform_angles, transform_scale, transform_offset: b3.Vec3

// vendor: CloneAndTransformHull is declared `#by_ptr original: HullData`; the hull has trailing arrays, so the pointer itself is passed
// (a `#by_ptr` argument may be copied by the compiler and lose the tail)
@(private = "file")
clone_and_transform_hull :: proc(original: ^b3.HullData, transform: b3.Transform, scale: b3.Vec3) -> ^b3.HullData {
    clone_ptr: proc "c" (original: ^b3.HullData, transform: b3.Transform, scale: b3.Vec3) -> ^b3.HullData = auto_cast b3.CloneAndTransformHull
    return clone_ptr(original, transform, scale)
}

@(private = "file")
compute_hull_mass :: proc(hull: ^b3.HullData, density: f32) -> b3.MassData {
    mass_ptr: proc "c" (hull: ^b3.HullData, density: f32) -> b3.MassData = auto_cast b3.ComputeHullMass
    return mass_ptr(hull, density)
}

transform_create :: proc(ctx: ^b3o.SampleContext) {
    set_default_view(ctx)

    transform_original = b3.CreateCylinder(1, 0.5, 0, 9)
    transform_box = b3.MakeBoxHull(0.5, 0.5, 0.5)
    transform_scale = {1, 1, 1}
    transform_angles = b3.Vec3_zero
    transform_offset = b3.Vec3_zero
    transform_hull = clone_and_transform_hull(transform_original, b3.Transform_identity, transform_scale)
}

transform_destroy :: proc(ctx: ^b3o.SampleContext) {
    if transform_original != nil {
        b3.DestroyHull(transform_original)
        transform_original = nil
    }
    if transform_hull != nil {
        b3.DestroyHull(transform_hull)
        transform_hull = nil
    }
}

@(private = "file")
transform_update_hull :: proc() {
    b3.DestroyHull(transform_hull)

    qx: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, transform_angles.x * b3.PI / 180)
    qy: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, transform_angles.y * b3.PI / 180)
    qz: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, transform_angles.z * b3.PI / 180)
    q: b3.Quat = b3.MulQuat(qz, b3.MulQuat(qy, qx))

    transform_hull = clone_and_transform_hull(transform_original, {transform_offset, q}, transform_scale)
}

transform_render :: proc(ctx: ^b3o.SampleContext) {
    transform1: b3.Transform = {{-2, 0, 0}, b3.Quat_identity}
    transform2: b3.Transform = {{2, 0, 0}, b3.Quat_identity}

    b3o.DrawHull(transform1, transform_original, b3o.MakeColor(.Green))
    b3o.DrawHull(transform2, transform_hull, b3o.MakeColor(.Yellow))
    b3o.DrawAxes(b3.Transform_identity, 1)

    b3o.DrawTextLine(ctx, "hull 1: area = %g, volume = %g, radius = %g", transform_original.surfaceArea, transform_original.volume, transform_original.innerRadius)
    b3o.DrawTextLine(ctx, "hull 2: area = %g, volume = %g, radius = %g", transform_hull.surfaceArea, transform_hull.volume, transform_hull.innerRadius)
}

transform_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    if b3o.UiSlider(ui, "sx", &transform_scale.x, -2, 2) { transform_update_hull() }
    if b3o.UiSlider(ui, "sy", &transform_scale.y, -2, 2) { transform_update_hull() }
    if b3o.UiSlider(ui, "sz", &transform_scale.z, -2, 2) { transform_update_hull() }
    if b3o.UiSlider(ui, "rx", &transform_angles.x, -180, 180) { transform_update_hull() }
    if b3o.UiSlider(ui, "ry", &transform_angles.y, -180, 180) { transform_update_hull() }
    if b3o.UiSlider(ui, "rz", &transform_angles.z, -180, 180) { transform_update_hull() }
    if b3o.UiSlider(ui, "px", &transform_offset.x, -1, 1) { transform_update_hull() }
    if b3o.UiSlider(ui, "py", &transform_offset.y, -1, 1) { transform_update_hull() }
    if b3o.UiSlider(ui, "pz", &transform_offset.z, -1, 1) { transform_update_hull() }
}

// ------------------------------------------------------------------------------------------------
// Capsule Mass
// ------------------------------------------------------------------------------------------------

// Limited by edge count
CAPSULE_MAX_SIDES :: 6

@(private = "file")
capsule_capsule: b3.Capsule
@(private = "file")
capsule_box: b3.BoxHull
@(private = "file")
capsule_hull: ^b3.HullData
@(private = "file")
capsule_radius, capsule_length: f32
@(private = "file")
capsule_sides: i32

capsule_create :: proc(ctx: ^b3o.SampleContext) {
    set_default_view(ctx)

    capsule_radius = 1
    capsule_length = 2
    capsule_sides = 6
    capsule_capsule = {{-0.5 * capsule_length, 0, 0}, {0.5 * capsule_length, 0, 0}, capsule_radius}
    capsule_box = b3.MakeBoxHull(capsule_radius + 0.5 * capsule_length, capsule_radius, capsule_radius)

    capsule_hull = nil
    capsule_create_hull(int(capsule_sides))
}

capsule_destroy :: proc(ctx: ^b3o.SampleContext) {
    if capsule_hull != nil {
        b3.DestroyHull(capsule_hull)
        capsule_hull = nil
    }
}

@(private = "file")
capsule_create_hull :: proc(sides: int) {
    if capsule_hull != nil {
        b3.DestroyHull(capsule_hull)
        capsule_hull = nil
    }

    N :: CAPSULE_MAX_SIDES
    points: [2 * N * N]b3.Vec3

    if sides > N {
        return
    }

    count: int = 2 * sides * sides
    d: f32 = b3.PI / (f32(sides) - 1)
    angle1: f32 = -0.5 * b3.PI
    index: int = 0
    for _ in 0 ..< sides {
        s1: f32 = math.sin(angle1)
        c1: f32 = math.cos(angle1)
        angle2: f32 = -0.5 * b3.PI
        for _ in 0 ..< sides {
            points[index].x = 1 + capsule_radius * c1
            points[index].y = capsule_radius * s1 * math.cos(angle2)
            points[index].z = capsule_radius * s1 * math.sin(angle2)
            angle2 += d
            index += 1
        }

        angle1 += d
    }

    angle1 = 0.5 * b3.PI
    for _ in 0 ..< sides {
        s1: f32 = math.sin(angle1)
        c1: f32 = math.cos(angle1)
        angle2: f32 = -0.5 * b3.PI
        for _ in 0 ..< sides {
            points[index].x = -1 + capsule_radius * c1
            points[index].y = capsule_radius * s1 * math.cos(angle2)
            points[index].z = capsule_radius * s1 * math.sin(angle2)
            angle2 += d
            index += 1
        }

        angle1 += d
    }

    assert(index == count)

    capsule_hull = b3.CreateHull(raw_data(points[:]), i32(count), i32(count))
}

capsule_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiSliderInt(ctx.ui, "sides", &capsule_sides, 3, CAPSULE_MAX_SIDES) {
        capsule_create_hull(int(capsule_sides))
    }
}

capsule_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawSolidCapsule(b3.Transform_identity, capsule_capsule, b3o.MakeColorAlpha(.Aqua, 0.8))
    b3o.DrawHull(b3.Transform_identity, &capsule_box.base, b3o.MakeColor(.BlueViolet))

    if capsule_hull != nil {
        b3o.DrawHull(b3.Transform_identity, capsule_hull, b3o.MakeColor(.Yellow))
    }

    b3o.DrawAxes(b3.Transform_identity, 1)

    if capsule_hull != nil {
        lower: b3.MassData = compute_hull_mass(capsule_hull, 1)
        mid: b3.MassData = b3.ComputeCapsuleMass(capsule_capsule, 1)
        upper: b3.MassData = compute_hull_mass(&capsule_box.base, 1)

        b3o.DrawTextLine(ctx, "mass hull:    %g", lower.mass)
        b3o.DrawTextLine(ctx, "mass capsule: %g", mid.mass)
        b3o.DrawTextLine(ctx, "mass box:     %g", upper.mass)
        b3o.DrawTextLine(ctx, " ")
        b3o.DrawTextLine(ctx, "Ixx hull:    %g", lower.inertia[0, 0])
        b3o.DrawTextLine(ctx, "Ixx capsule: %g", mid.inertia[0, 0])
        b3o.DrawTextLine(ctx, "Ixx box:     %g", upper.inertia[0, 0])
        b3o.DrawTextLine(ctx, " ")
        b3o.DrawTextLine(ctx, "Iyy hull:    %g", lower.inertia[1, 1])
        b3o.DrawTextLine(ctx, "Iyy capsule: %g", mid.inertia[1, 1])
        b3o.DrawTextLine(ctx, "Iyy box:     %g", upper.inertia[1, 1])
        b3o.DrawTextLine(ctx, " ")
        b3o.DrawTextLine(ctx, "Izz hull:    %g", lower.inertia[2, 2])
        b3o.DrawTextLine(ctx, "Izz capsule: %g", mid.inertia[2, 2])
        b3o.DrawTextLine(ctx, "Izz box:     %g", upper.inertia[2, 2])
    }
}
