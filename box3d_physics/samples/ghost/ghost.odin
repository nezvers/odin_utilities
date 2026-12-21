// Port of box3d/samples/sample_ghost.cpp: the base class GhostSample, the helpers and the registration
package box3d_sample_ghost

import "core:math"
import b3 "../../box3d"
import b3o "../.."

// Scenes for comparing ghost collision handling across physics engines. Each one isolates a mechanism where engines differ: crest angles around the
// active edge cutoffs, high valence vertex fans, saddle vertices, long runs through grid vertices, and large bodies on fine meshes. Energy, vertical
// velocity and drift only need body state, so the same scenes can be measured in any engine. The ghost count also needs contact normals and the
// triangle feature behind each point.

@(init)
register_ghost :: proc "contextless" () {
    b3o.RegisterSample({category = "Ghost", name = "Crest Ladder", create = crest_ladder_create, step = crest_ladder_step, render = crest_ladder_render, controls = crest_ladder_controls, destroy = ghost_destroy})
    b3o.RegisterSample({category = "Ghost", name = "Hub Peak", create = hub_peak_create, step = hub_peak_step, render = hub_peak_render, controls = hub_peak_controls, destroy = ghost_destroy})
    b3o.RegisterSample({category = "Ghost", name = "Saddle Vertex", create = saddle_vertex_create,render = saddle_vertex_render, controls = saddle_vertex_controls, destroy = ghost_destroy})
    b3o.RegisterSample({category = "Ghost", name = "Diagonal Roll", create = diagonal_roll_create, step = diagonal_roll_step, render = diagonal_roll_render, controls = diagonal_roll_controls, destroy = ghost_destroy})
    b3o.RegisterSample({category = "Ghost", name = "Fine Mesh Load", create = fine_mesh_load_create, step = fine_mesh_load_step, render = fine_mesh_load_render, controls = fine_mesh_load_controls, destroy = fine_mesh_load_destroy})
    b3o.RegisterSample({category = "Ghost", name = "Scenarios", create = scenarios_create, render = scenarios_render, controls = scenarios_controls, destroy = scenarios_destroy})
    b3o.RegisterSample({category = "Ghost", name = "Conveyor Circuit", create = conveyor_circuit_create, step = conveyor_circuit_step, render = conveyor_circuit_render, controls = conveyor_circuit_controls, destroy = conveyor_circuit_destroy})
}

ProbeShape :: enum i32 {
    Box,
    Cylinder,
    Sphere,
    Capsule,
}

PROBE_SHAPE_NAMES := [?]string{"Box", "Cylinder", "Sphere", "Capsule"}

// Box and cylinder slide without friction. Sphere and capsule roll.
is_roller :: proc(shape: i32) -> bool {
    return shape == i32(ProbeShape.Sphere) || shape == i32(ProbeShape.Capsule)
}

get_probe_radius :: proc(shape: i32) -> f32 {
    return 0.25 if shape == i32(ProbeShape.Sphere) else 0.2
}

DiagonalMode :: enum i32 {
    Forward,
    Backward,
    Alternate,
}

DIAGONAL_NAMES := [?]string{"Along +x+z", "Along +x-z", "Alternate"}

// The ghost scan samples are built from grids of at most this many lines along one axis
GRID_MAX_SAMPLES :: 1024

@(private)
grid_xs: [GRID_MAX_SAMPLES]f32
@(private)
grid_zs: [GRID_MAX_SAMPLES]f32

make_samples :: proc(out: []f32, lower: f32, upper: f32, count: int) -> []f32 {
    assert(count + 1 <= len(out), "ghost grid capacity")
    for i in 0 ..= count {
        out[i] = lower + (upper - lower) * f32(i) / f32(count)
    }
    return out[:count + 1]
}

// Rows run along x. Triangles wind counter clockwise seen from above. The vertices and indices are appended to the scratch builder.
add_grid :: proc(xs: []f32, zs: []f32, height: proc(i: int, j: int) -> f32, mode: i32) {
    base: int = mb_vertex_count
    stride: int = len(zs)
    assert(mb_vertex_count + len(xs) * stride <= MESH_MAX_VERTICES, "ghost mesh vertex capacity")
    for i in 0 ..< len(xs) {
        for j in 0 ..< stride {
            mb_vertices[mb_vertex_count] = {xs[i], height(i, j), zs[j]}
            mb_vertex_count += 1
        }
    }

    x_count: int = len(xs) - 1
    z_count: int = stride - 1
    assert(mb_index_count + 6 * x_count * z_count <= len(mb_indices), "ghost mesh triangle capacity")
    for i in 0 ..< x_count {
        for j in 0 ..< z_count {
            a: i32 = i32(base + i * stride + j)
            b: i32 = a + 1
            c: i32 = a + i32(stride) + 1
            d: i32 = a + i32(stride)

            forward: bool = mode == i32(DiagonalMode.Forward) || (mode == i32(DiagonalMode.Alternate) && ((i + j) & 1) == 0)
            corners: [6]i32 = {a, b, c, c, d, a} if forward else {a, b, d, b, c, d}
            for corner in corners {
                mb_indices[mb_index_count] = corner
                mb_index_count += 1
            }
        }
    }
}

add_up_triangle :: proc(a: i32, b: i32, c: i32) {
    normal: b3.Vec3 = b3.Cross(mb_vertices[b] - mb_vertices[a], mb_vertices[c] - mb_vertices[a])
    second: i32 = b
    third: i32 = c
    if normal.y < 0 {
        second, third = third, second
    }

    mb_indices[mb_index_count] = a
    mb_indices[mb_index_count + 1] = second
    mb_indices[mb_index_count + 2] = third
    mb_index_count += 3
}

// Linear and rotational kinetic energy per unit mass
get_specific_kinetic :: proc(body_id: b3.BodyId) -> f32 {
    v: b3.Vec3 = b3.Body_GetLinearVelocity(body_id)
    w: b3.Vec3 = b3.InvRotateVector(b3.Body_GetRotation(body_id), b3.Body_GetAngularVelocity(body_id))
    inertia: b3.Matrix3 = b3.Body_GetLocalRotationalInertia(body_id)
    return 0.5 * b3.Dot(v, v) + 0.5 * b3.Dot(w, b3.MulMV(inertia, w)) / b3.Body_GetMass(body_id)
}

get_specific_energy :: proc(body_id: b3.BodyId, gravity: b3.Vec3) -> f32 {
    center: b3.Vec3 = b3.Body_GetWorldCenter(body_id)
    return get_specific_kinetic(body_id) - b3.Dot(gravity, center)
}

next_unit :: proc(state: ^u32) -> f32 {
    state^ = 1664525 * state^ + 1013904223
    return f32(state^ >> 8) / 16777216
}

MARKER_CAPACITY :: 256
HISTORY_CAPACITY :: 600

Marker :: struct {
    point: b3.Pos,
    normal: b3.Vec3,
}

// Owns the ground mesh and counts ghost manifolds on it. A pushing manifold is a ghost when its normal matches no nearby triangle and does not lie in
// the normal cone of the edge or vertex that produced it. The members of the C++ base class GhostSample; the first four samples of the file use it.
GhostBase :: struct {
    mesh: ^b3.MeshData,
    ground_id: b3.BodyId,
    follow_id: b3.BodyId,
    cylinder: ^b3.HullData,

    tolerance_degrees: f32,
    class_counts: [GhostClass]int,
    step_class_counts: [GhostClass]int,
    ghost_count: int,
    manifold_count: int,

    markers: [MARKER_CAPACITY]Marker,
    marker_count: int,
    marker_index: int,

    history: [HISTORY_CAPACITY]f32,
    history_count: int,
    history_index: int,
    plot_scale: f32,
    last_height: f32,

    draw_ghosts: bool,
    follow: bool,
    show_history: bool,

    // The body center at the start of the frame, where the contacts were computed (the first line of the C++ Step())
    step_center: b3.Pos,

    // virtual ResetCounters()
    reset_counters: proc(),
}

@(private)
gb: GhostBase

ghost_base_init :: proc(reset_counters: proc()) {
    gb = {}
    gb.ground_id = b3.nullBodyId
    gb.follow_id = b3.nullBodyId
    gb.cylinder = b3.CreateCylinder(0.4, 0.4, -0.2, 16)
    gb.tolerance_degrees = 5
    gb.draw_ghosts = true
    gb.follow = true
    gb.show_history = true
    gb.plot_scale = 1
    gb.reset_counters = reset_counters
    ghost_reset_counts()
    clear_history()
}

// The destructor of GhostSample, the ground body goes before the mesh data it uses
ghost_destroy :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(gb.ground_id) && b3.Body_IsValid(gb.ground_id) {
        b3.DestroyBody(gb.ground_id)
    }
    gb.ground_id = b3.nullBodyId
    if gb.cylinder != nil {
        b3.DestroyHull(gb.cylinder)
        gb.cylinder = nil
    }
    if gb.mesh != nil {
        b3.DestroyMesh(gb.mesh)
        gb.mesh = nil
    }
}

create_ground :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(gb.ground_id) {
        b3.DestroyBody(gb.ground_id)
        gb.ground_id = b3.nullBodyId
    }

    if gb.mesh != nil {
        b3.DestroyMesh(gb.mesh)
        gb.mesh = nil
    }

    def: b3.MeshDef
    def.vertices = &mb_vertices[0]
    def.vertexCount = i32(mb_vertex_count)
    def.indices = &mb_indices[0]
    def.triangleCount = i32(mb_index_count / 3)
    def.useMedianSplit = true
    def.identifyEdges = true
    gb.mesh = b3.CreateMesh(def, nil, 0)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "ground"
    gb.ground_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateMeshShape(gb.ground_id, shape_def, gb.mesh, b3.Vec3_one)

    AdjacencyBuild(gb.mesh)
    ghost_reset_counts()
}

// The direction is horizontal. Rollers start with the spin that matches their speed. The yaw turns a box or cylinder about the vertical axis relative
// to the direction of travel.
create_probe :: proc(ctx: ^b3o.SampleContext, shape: i32, position: b3.Pos, direction: b3.Vec3, yaw_degrees: f32, speed: f32) -> b3.BodyId {
    heading: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, math.atan2(-direction.z, direction.x))
    yaw: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, yaw_degrees * b3.DEG_TO_RAD)
    roller: bool = is_roller(shape)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = position
    body_def.rotation = heading if roller else b3.MulQuat(heading, yaw)
    body_def.linearVelocity = speed * direction
    if roller {
        body_def.angularVelocity = (speed / get_probe_radius(shape)) * b3.Cross(b3.Vec3_axisY, direction)
    }

    // Recycling reuses a manifold while the body barely moves, which hides the collision under test
    body_def.enableContactRecycling = false
    body_def.enableSleep = false
    body_def.name = "probe"
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.6 if roller else 0

    switch ProbeShape(shape) {
    case .Box:
        box: b3.BoxHull = b3.MakeBoxHull(0.4, 0.2, 0.4)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    case .Cylinder:
        _ = b3.CreateHullShape(body_id, shape_def, gb.cylinder)
    case .Sphere:
        sphere: b3.Sphere = {b3.Vec3_zero, get_probe_radius(shape)}
        _ = b3.CreateSphereShape(body_id, shape_def, sphere)
    case .Capsule:
        // Axis across the direction of travel so it rolls
        capsule: b3.Capsule = {{0, 0, -0.4}, {0, 0, 0.4}, get_probe_radius(shape)}
        _ = b3.CreateCapsuleShape(body_id, shape_def, capsule)
    }

    return body_id
}

// The center is the body center at the start of the step, where the anchors were computed
count_ghosts :: proc(body_id: b3.BodyId, center: b3.Pos) -> int {
    AdjacencySetTolerance(gb.tolerance_degrees)

    gb.step_class_counts = {}
    ghost_count: int = 0

    // A pile box touches many neighbors besides the ground
    contacts: [64]b3.ContactData
    capacity: int = min(len(contacts), max(1, int(b3.Body_GetContactCapacity(body_id))))
    contact_count: int = int(b3.Body_GetContactData(body_id, &contacts[0], i32(capacity)))
    for i in 0 ..< contact_count {
        body_is_a: bool = b3.ID_EQUALS(b3.Shape_GetBody(contacts[i].shapeIdA), body_id)
        other_id: b3.ShapeId = contacts[i].shapeIdB if body_is_a else contacts[i].shapeIdA
        if b3.Shape_GetType(other_id) != .meshShape {
            continue
        }

        for j in 0 ..< int(contacts[i].manifoldCount) {
            manifold: ^b3.Manifold = &contacts[i].manifolds[j]
            normal: b3.Vec3 = -manifold.normal if body_is_a else manifold.normal

            // Speculative points that never pushed are harmless. Clustering hands every point the normal of one member, so the manifold is sound if any
            // pushing point owns that normal.
            push_count: int = 0
            first_push: int = 0
            admitted: bool = false
            for k := 0; k < int(manifold.pointCount) && !admitted; k += 1 {
                point: ^b3.ManifoldPoint = &manifold.points[k]
                if point.totalNormalImpulse <= 0 {
                    continue
                }

                first_push = k if push_count == 0 else first_push
                push_count += 1
                admitted = AdjacencyAdmitsPoint(normal, point)
            }

            if push_count == 0 {
                continue
            }

            gb.manifold_count += 1

            if admitted {
                continue
            }

            point: ^b3.ManifoldPoint = &manifold.points[first_push]
            ghost_class: GhostClass = AdjacencyClassify(point)
            gb.class_counts[ghost_class] += 1
            gb.step_class_counts[ghost_class] += 1
            gb.ghost_count += 1
            ghost_count += 1

            anchor: b3.Vec3 = point.anchorA if body_is_a else point.anchorB
            gb.markers[gb.marker_index] = {b3.OffsetPos(center, anchor), normal}
            gb.marker_index = (gb.marker_index + 1) % MARKER_CAPACITY
            gb.marker_count = min(gb.marker_count + 1, MARKER_CAPACITY)
        }
    }

    return ghost_count
}

ghost_reset_counts :: proc() {
    gb.class_counts = {}
    gb.step_class_counts = {}
    gb.ghost_count = 0
    gb.manifold_count = 0
    gb.marker_count = 0
    gb.marker_index = 0
}

// ResetCounters() of the C++ class, the sample's own override
ghost_reset_counters :: proc() {
    if gb.reset_counters != nil {
        gb.reset_counters()
    } else {
        ghost_reset_counts()
    }
}

clear_history :: proc() {
    gb.history_count = 0
    gb.history_index = 0
}

// From the height change over the step, so push out counts and every engine is measured the same way. A fast rolling body can report a steady
// downward velocity that never moves it.
get_vertical_speed :: proc(ctx: ^b3o.SampleContext, height: f32) -> f32 {
    speed: f32 = (height - gb.last_height) * ctx.hertz
    gb.last_height = height
    return speed
}

push_history :: proc(value: f32) {
    gb.history[gb.history_index] = value
    gb.history_index = (gb.history_index + 1) % HISTORY_CAPACITY
    gb.history_count = min(gb.history_count + 1, HISTORY_CAPACITY)
}

draw_ghosts :: proc(ctx: ^b3o.SampleContext) {
    if gb.draw_ghosts {
        for i in 0 ..< gb.marker_count {
            p: b3.Pos = gb.markers[i].point
            b3o.DrawPoint(p, 8, b3o.MakeColor(.Red))
            b3o.DrawLine(p, p + 0.5 * gb.markers[i].normal, b3o.MakeColor(.Red))
        }
    }

    if gb.follow && b3.IS_NON_NULL(gb.follow_id) {
        ctx.camera.pivot = b3.Body_GetPosition(gb.follow_id)
        b3o.CameraUpdate(&ctx.camera)
    }
}

draw_ghost_summary :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "ghost manifolds: %d of %d pushing, face %d, edge %d, vertex %d, unresolved %d", gb.ghost_count, gb.manifold_count, gb.class_counts[.Face], gb.class_counts[.Edge], gb.class_counts[.Vertex], gb.class_counts[.Other])
    b3o.DrawTextLine(ctx, "triangles: %d, mesh bytes: %d", gb.mesh.triangleCount, gb.mesh.byteCount)
}

draw_ghost_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    b3o.UiSpace(ui)
    b3o.UiSlider(ui, "Ghost Tolerance (deg)", &gb.tolerance_degrees, 1, 20)
    b3o.UiCheckbox(ui, "Draw Ghosts", &gb.draw_ghosts)
    b3o.UiCheckbox(ui, "Follow", &gb.follow)
    if b3o.UiButton(ui, "Reset Counters") {
        ghost_reset_counters()
    }

    if gb.show_history {
        b3o.UiSlider(ui, "Plot Scale (m/s)", &gb.plot_scale, 0.1, 5)
        latest: f32 = 0
        if gb.history_count > 0 {
            latest = gb.history[(gb.history_index + HISTORY_CAPACITY - 1) % HISTORY_CAPACITY]
        }
        b3o.UiLabelf(ui, "vertical velocity %.2f m/s", latest)
        b3o.UiPlot(ui, gb.history[:], gb.history_count, gb.history_index, -gb.plot_scale, gb.plot_scale)
    }
}
