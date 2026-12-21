// Port of CapsulePlane and MoverOverlap of box3d/samples/sample_character.cpp
package box3d_sample_character

import b3 "../../box3d"
import b3o "../.."

// A capsule that is dragged with the mouse: b3.World_CollideMover returns the planes and SolvePlanes pushes it out.
// The mouse tracking works on a point 10 units along the pick ray.
@(private = "file")
MouseDrag :: struct {
    base_translation: b3.Pos,
    origin: b3.Pos,
    tracking: bool,
}

@(private = "file")
drag_begin :: proc(ctx: ^b3o.SampleContext, drag: ^MouseDrag, point: b3o.Vec2, button: b3o.MouseButton, transform: b3.WorldTransform) {
    if button == .LEFT && !b3o.InputAlt(ctx.input) {
        origin, direction := b3o.CameraPickRay(&ctx.camera, point)
        drag.origin = origin + 10 * b3.Normalize(direction)
        drag.base_translation = transform.p
        drag.tracking = true
    }
}

@(private = "file")
drag_move :: proc(ctx: ^b3o.SampleContext, drag: ^MouseDrag, point: b3o.Vec2, transform: ^b3.WorldTransform) {
    if drag.tracking {
        origin, direction := b3o.CameraPickRay(&ctx.camera, point)
        position: b3.Pos = origin + 10 * b3.Normalize(direction)
        transform.p = drag.base_translation + b3.SubPos(position, drag.origin)
    }
}

// ------------------------------------------------------------------------------------------------
// CapsulePlane
// ------------------------------------------------------------------------------------------------

CAPSULE_PLANE_CAPACITY :: 3

@(private = "file")
cp_transform: b3.WorldTransform
@(private = "file")
cp_capsule: b3.Capsule
@(private = "file")
cp_planes: [CAPSULE_PLANE_CAPACITY]b3.CollisionPlane
@(private = "file")
cp_plane_count: int
@(private = "file")
cp_drag: MouseDrag

capsule_plane_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 120, 30, 20, {0, 1.5, 0})
    }

    cp_transform = {{0, 1, 0.4}, b3.Quat_identity}
    cp_capsule = {{0, -0.5, 0}, {0, 0.5, 0}, 0.25}

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, 1, 1}
    body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
    _ = b3.CreateHullShape(body, shape_def, &box.base)

    cp_drag = {}
    cp_plane_count = 0
}

@(private = "file")
capsule_plane_solve :: proc() {
    result: b3.PlaneSolverResult = b3.SolvePlanes(b3.Vec3_zero, raw_data(cp_planes[:]), i32(cp_plane_count))
    cp_transform.p = cp_transform.p + result.delta
}

capsule_plane_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)
    b3o.DrawLine(b3.Pos_zero, b3.OffsetPos(b3.Pos_zero, 2 * b3.Vec3_axisX), b3o.MakeColor(.Red))
    b3o.DrawLine(b3.Pos_zero, b3.OffsetPos(b3.Pos_zero, 2 * b3.Vec3_axisY), b3o.MakeColor(.Green))
    b3o.DrawLine(b3.Pos_zero, b3.OffsetPos(b3.Pos_zero, 2 * b3.Vec3_axisZ), b3o.MakeColor(.Blue))
}

capsule_plane_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiButton(ctx.ui, "Solve") {
        capsule_plane_solve()
    }
}

@(private = "file")
capsule_plane_result_fcn :: proc "c" (shape: b3.ShapeId, results: ^b3.PlaneResult, plane_count: i32, user_context: rawptr) -> bool {
    list: [^]b3.PlaneResult = cast([^]b3.PlaneResult)results
    for i in 0 ..< int(plane_count) {
        if cp_plane_count >= CAPSULE_PLANE_CAPACITY { break }
        cp_planes[cp_plane_count] = {list[i].plane, max(f32), 0, true}
        cp_plane_count += 1
    }
    return true
}

capsule_plane_mouse_down :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2, button: b3o.MouseButton) {
    drag_begin(ctx, &cp_drag, point, button, cp_transform)
}

capsule_plane_mouse_up :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2, button: b3o.MouseButton) {
    cp_drag.tracking = false
}

capsule_plane_mouse_move :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2) {
    drag_move(ctx, &cp_drag, point, &cp_transform)
}

capsule_plane_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    cp_plane_count = 0

    b3o.DrawSolidCapsule(cp_transform, cp_capsule, b3o.MakeColor(.Green))
    filter: b3.QueryFilter = b3.DefaultQueryFilter()

    capsule: b3.Capsule = {cp_capsule.center1, cp_capsule.center2, cp_capsule.radius}
    b3.World_CollideMover(ctx.world, cp_transform.p, capsule, filter, capsule_plane_result_fcn, nil)

    for i in 0 ..< cp_plane_count {
        plane: b3.Plane = cp_planes[i].plane
        p1: b3.Pos = cp_transform.p + (plane.offset - cp_capsule.radius) * plane.normal
        p2: b3.Pos = p1 + 0.1 * plane.normal
        b3o.DrawPoint(p1, 5, b3o.MakeColor(.Yellow))
        b3o.DrawLine(p1, p2, b3o.MakeColor(.Yellow))
    }
}

// ------------------------------------------------------------------------------------------------
// MoverOverlap
//
// Exercises the deep-overlap path of World_CollideMover against each primitive shape type: drag the mover capsule (yellow) into the static sphere,
// capsule and box hull and watch the returned planes (lime arrows) and the solved push-out position (cyan). The HUD reports the count of planes and
// the count of degenerate (zero) normals; the latter must stay at 0 even when the mover is buried inside a shape.
// ------------------------------------------------------------------------------------------------

MOVER_OVERLAP_CAPACITY :: 32

@(private = "file")
mo_transform: b3.WorldTransform
@(private = "file")
mo_capsule: b3.Capsule
@(private = "file")
mo_results: [MOVER_OVERLAP_CAPACITY]b3.PlaneResult
@(private = "file")
mo_plane_count: int
@(private = "file")
mo_zero_normal_count: int
@(private = "file")
mo_drag: MouseDrag

mover_overlap_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 120, 25, 10, {0, 1, 0})
    }

    mo_capsule = {{0, -0.5, 0}, {0, 0.5, 0}, 0.35}
    mo_transform = {{0, 3.5, 0}, b3.Quat_identity}

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    // Static sphere
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-3, 1, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        sphere: b3.Sphere = {b3.Vec3_zero, 0.6}
        _ = b3.CreateSphereShape(body, shape_def, sphere)
    }

    // Static capsule
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 1, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        capsule: b3.Capsule = {{0, 0, -0.7}, {0, 0, 0.7}, 0.4}
        _ = b3.CreateCapsuleShape(body, shape_def, capsule)
    }

    // Static box hull
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {3, 1, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        box: b3.BoxHull = b3.MakeBoxHull(0.6, 0.6, 0.6)
        _ = b3.CreateHullShape(body, shape_def, &box.base)
    }

    mo_drag = {}
    mo_plane_count = 0
    mo_zero_normal_count = 0
}

mover_overlap_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(12)
}

@(private = "file")
mover_overlap_result_fcn :: proc "c" (shape: b3.ShapeId, results: ^b3.PlaneResult, plane_count: i32, user_context: rawptr) -> bool {
    list: [^]b3.PlaneResult = cast([^]b3.PlaneResult)results
    for i in 0 ..< int(plane_count) {
        if mo_plane_count >= MOVER_OVERLAP_CAPACITY { break }
        mo_results[mo_plane_count] = list[i]
        mo_plane_count += 1
    }
    return true
}

mover_overlap_mouse_down :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2, button: b3o.MouseButton) {
    drag_begin(ctx, &mo_drag, point, button, mo_transform)
}

mover_overlap_mouse_up :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2, button: b3o.MouseButton) {
    mo_drag.tracking = false
}

mover_overlap_mouse_move :: proc(ctx: ^b3o.SampleContext, point: b3o.Vec2) {
    drag_move(ctx, &mo_drag, point, &mo_transform)
}

mover_overlap_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // Query overlapping shapes. The mover capsule is relative to the body origin.
    mover: b3.Capsule = {mo_capsule.center1, mo_capsule.center2, mo_capsule.radius}

    mo_plane_count = 0
    mo_zero_normal_count = 0
    filter: b3.QueryFilter = b3.DefaultQueryFilter()
    b3.World_CollideMover(ctx.world, mo_transform.p, mover, filter, mover_overlap_result_fcn, nil)

    // Mover at the queried position.
    b3o.DrawSolidCapsule(mo_transform, mo_capsule, b3o.MakeColor(.Yellow))

    // One arrow per returned plane, drawn from the contact point along the normal. A degenerate (zero) normal is drawn red to surface the bug.
    solver_planes: [MOVER_OVERLAP_CAPACITY]b3.CollisionPlane
    for i in 0 ..< mo_plane_count {
        r: b3.PlaneResult = mo_results[i]
        valid: bool = b3.IsNormalized(r.plane.normal)
        color: b3.HexColor = .LimeGreen if valid else .Red
        rp: b3.Pos = b3.OffsetPos(mo_transform.p, r.point)
        b3o.DrawPoint(rp, 6, b3o.MakeColor(color))
        b3o.DrawArrow(rp, b3.OffsetPos(rp, 0.5 * r.plane.normal), b3o.MakeColor(color))
        if !valid {
            mo_zero_normal_count += 1
        }
        solver_planes[i] = {r.plane, max(f32), 0, true}
    }

    // Solve the planes and show the pushed-out capsule pose.
    solved: b3.PlaneSolverResult = b3.SolvePlanes(b3.Vec3_zero, raw_data(solver_planes[:]), i32(mo_plane_count))
    pushed: b3.WorldTransform = {mo_transform.p + solved.delta, mo_transform.q}
    b3o.DrawSolidCapsule(pushed, mo_capsule, b3o.MakeColor(.Cyan))

    b3o.DrawTextLine(ctx, "drag the capsule with the left mouse to push it into the shapes")
    b3o.DrawTextLine(ctx, "yellow = queried pose, cyan = solved push-out, lime = valid plane normals")
    b3o.DrawTextLine(ctx, "planes: %d   degenerate normals: %d", mo_plane_count, mo_zero_normal_count)
}

mover_overlap_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiLabelf(ctx.ui, "planes: %d", mo_plane_count)
    b3o.UiLabelf(ctx.ui, "degenerate normals: %d", mo_zero_normal_count)
}
