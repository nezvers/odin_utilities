// Port of box3d/samples/sample_manifold.cpp: HullCulling, EdgeAxisWedge and TriangleAndHull
package box3d_sample_manifold

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."
import "../../shared"

// ------------------------------------------------------------------------------------------------
// Hull Culling
// ------------------------------------------------------------------------------------------------

// Shows the candidate axes culled in the separating axis test. No axis n can separate the hulls by more than dot(n, centerB - centerA) -
// innerRadiusA - innerRadiusB, so any face whose bound is below the best separation found so far is skipped. An edge survives only if the plane
// separation of the other hull's inscribed sphere can beat the best face separation somewhere over the Gauss map arc of the edge. The support
// points of the best faces lie on the other hull, so they give a second, tighter arc test. This recomputes the culling decisions of
// b3ComputeSeparatingAxis from public hull data and must be kept in sync with it.

STATE_UNREACHED :: u8(0)
STATE_CULLED :: u8(1)
STATE_TESTED :: u8(2)

BOUND_NONE :: 0
BOUND_SPHERE :: 1
BOUND_SUPPORT :: 2
BOUND_BOTH :: 3

// Mirrors B3_EDGE_PROBE_MIN_TESTS
PROBE_MIN_TESTS :: 10

Culling :: struct {
    hull_a: ^b3.HullData,
    hull_b: ^b3.HullData,
    face_state_a: [b3.MAX_HULL_FACES]u8,
    face_state_b: [b3.MAX_HULL_FACES]u8,
    edge_state_a: [b3.MAX_HULL_EDGES]u8,
    edge_state_b: [b3.MAX_HULL_EDGES]u8,
    seed_a: int,
    seed_b: int,

    // Support vertex on each hull for the best face of the other, it probes the edges of the other hull
    probe_vertex_a: int,
    probe_vertex_b: int,

    kept_edge_count_a: int,
    kept_edge_count_b: int,
    sphere_kept_edge_count_a: int,
    sphere_kept_edge_count_b: int,
    separation_a: f32,
    separation_b: f32,
    gap: f32,
    separated_feature: b3.SeparatingFeature,
    cylinder_height: f32,
    cylinder_radius: f32,
    cylinder_sides: i32,
    use_cylinders: bool,
    show_spheres: bool,
    show_culled: bool,
    show_normals: bool,
    edge_bound: i32,
    probe_applied: bool,
}

cull: Culling

hull_culling_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 20, 20, 14, {0, 1.8, 0})
    }

    cull = {}
    cull.use_cylinders = false
    cull.cylinder_height = 2
    cull.cylinder_radius = 2
    cull.cylinder_sides = 32
    culling_create_hulls()

    base.transform_a = {{0, 0, 0}, b3.Quat_identity}
    base.transform_b = {{0.4, 3.6, 0.2}, b3.MakeQuatFromAxisAngle(b3.Normalize({1, 0, 1}), 0.3)}
    gizmo_attach(&base.transform_b, true)

    cull.show_spheres = true
    cull.show_culled = true
    cull.show_normals = true
    cull.edge_bound = BOUND_BOTH
    culling_reset_counts()
}

hull_culling_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(cull.hull_a)
    b3.DestroyHull(cull.hull_b)
    cull.hull_a = nil
    cull.hull_b = nil
}

culling_create_hulls :: proc() {
    if cull.hull_a != nil {
        b3.DestroyHull(cull.hull_a)
        b3.DestroyHull(cull.hull_b)
    }

    if cull.use_cylinders {
        y_offset: f32 = -0.5 * cull.cylinder_height
        cull.hull_a = b3.CreateCylinder(cull.cylinder_height, cull.cylinder_radius, y_offset, cull.cylinder_sides)
        cull.hull_b = b3.CreateCylinder(cull.cylinder_height, cull.cylinder_radius, y_offset, cull.cylinder_sides)
    } else {
        cull.hull_a = shared.CreateComplexHull(2)
        cull.hull_b = shared.CreateComplexHull(2)
    }
}

hull_culling_controls :: proc(ctx: ^b3o.SampleContext) {
    manifold_controls(ctx)

    b3o.UiCheckbox(ctx.ui, "Inscribed spheres", &cull.show_spheres)
    b3o.UiCheckbox(ctx.ui, "Culled features", &cull.show_culled)
    b3o.UiCheckbox(ctx.ui, "Face normals", &cull.show_normals)
    edge_bounds: [4]string = {"None", "Sphere", "Support", "Sphere + Support"}
    b3o.UiCombo(ctx.ui, "Edge bound", &cull.edge_bound, edge_bounds[:])

    rebuild: bool = b3o.UiCheckbox(ctx.ui, "Cylinders", &cull.use_cylinders)
    if cull.use_cylinders {
        rebuild |= b3o.UiSlider(ctx.ui, "Height", &cull.cylinder_height, 0.1, 8)
        rebuild |= b3o.UiSlider(ctx.ui, "Radius", &cull.cylinder_radius, 0.1, 4)
        rebuild |= b3o.UiSliderInt(ctx.ui, "Sides", &cull.cylinder_sides, 3, 32)
    }

    if rebuild {
        cull.cylinder_height = clamp(cull.cylinder_height, 0.1, 8)
        cull.cylinder_radius = clamp(cull.cylinder_radius, 0.1, 4)
        cull.cylinder_sides = clamp(cull.cylinder_sides, 3, 32)
        culling_create_hulls()
    }
}

culling_reset_counts :: proc() {
    cull.face_state_a = {}
    cull.face_state_b = {}
    cull.edge_state_a = {}
    cull.edge_state_b = {}
    cull.seed_a = 0
    cull.seed_b = 0
    cull.probe_vertex_a = 0
    cull.probe_vertex_b = 0
    cull.kept_edge_count_a = 0
    cull.kept_edge_count_b = 0
    cull.sphere_kept_edge_count_a = 0
    cull.sphere_kept_edge_count_b = 0
    cull.separation_a = -max(f32)
    cull.separation_b = -max(f32)
    cull.gap = 0
    cull.probe_applied = false
    cull.separated_feature = .invalidAxis
}

// Face of A against the vertices of B, in frame A. The deepest vertex of B is the support point.
face_separation_a :: proc(hull_a: ^b3.HullData, hull_b: ^b3.HullData, transform_b_to_a: b3.Transform, face_index: int) -> (separation: f32, vertex_index: int) {
    plane: b3.Plane = b3o.ManifoldHullPlanes(hull_a)[face_index]
    points: [^]b3.Vec3 = b3o.ManifoldHullPoints(hull_b)
    separation = max(f32)
    for i in 0 ..< int(hull_b.vertexCount) {
        point: b3.Vec3 = b3.TransformPoint(transform_b_to_a, points[i])
        s: f32 = b3.Dot(plane.normal, point) - plane.offset
        if s < separation {
            separation = s
            vertex_index = i
        }
    }
    return
}

// Face of B against the vertices of A, in frame B. The deepest vertex of A is the support point.
face_separation_b :: proc(hull_a: ^b3.HullData, hull_b: ^b3.HullData, transform_b_to_a: b3.Transform, face_index: int) -> (separation: f32, vertex_index: int) {
    plane: b3.Plane = b3o.ManifoldHullPlanes(hull_b)[face_index]
    points: [^]b3.Vec3 = b3o.ManifoldHullPoints(hull_a)
    separation = max(f32)
    for i in 0 ..< int(hull_a.vertexCount) {
        point: b3.Vec3 = b3.InvTransformPoint(transform_b_to_a, points[i])
        s: f32 = b3.Dot(plane.normal, point) - plane.offset
        if s < separation {
            separation = s
            vertex_index = i
        }
    }
    return
}

// Mirrors b3TestEdgeCandidateSorted
arc_can_reach_sorted :: proc(a: f32, b: f32, c: f32, bound: f32) -> bool {
    parallel_tolerance: f32 = 1.0e-4
    hi: f32 = max(a, b)
    lo: f32 = min(a, b)
    u: f32 = lo - c * hi
    s: f32 = 1 - c * c
    exterior: bool = hi >= bound
    interior: bool = u >= 0 && (u * u >= (bound - hi) * (bound + hi) * s || s < parallel_tolerance)
    return exterior || interior
}

// Arc test of every surviving edge against the plane separations of a point on the other hull. Mirrors the gather loops and
// b3FilterEdgeCandidates, edges that fail are culled.
cull_edges :: proc(hull: ^b3.HullData, point: b3.Vec3, bound: f32, states: ^[b3.MAX_HULL_EDGES]u8) -> int {
    edges: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(hull)
    planes: [^]b3.Plane = b3o.ManifoldHullPlanes(hull)
    // vendor: no b3GetHullEdgeCosines, the cosine of an edge is the dot product of the normals of its two faces (computed below)
    kept_count: int = 0
    for i := 0; i < int(hull.edgeCount); i += 2 {
        if states[i / 2] == STATE_CULLED { continue }

        plane1: b3.Plane = planes[edges[i].face]
        plane2: b3.Plane = planes[edges[i + 1].face]
        d1: f32 = b3.Dot(plane1.normal, point) - plane1.offset
        d2: f32 = b3.Dot(plane2.normal, point) - plane2.offset
        kept: bool = arc_can_reach_sorted(d1, d2, b3.Dot(plane1.normal, plane2.normal), bound)
        states[i / 2] = STATE_TESTED if kept else STATE_CULLED
        kept_count += 1 if kept else 0
    }
    return kept_count
}

// Mirrors the culling in b3ComputeSeparatingAxis with early return enabled
compute_culling :: proc(transform_b_to_a: b3.Transform) {
    culling_reset_counts()

    hull_a: ^b3.HullData = cull.hull_a
    hull_b: ^b3.HullData = cull.hull_b
    planes_a: [^]b3.Plane = b3o.ManifoldHullPlanes(hull_a)
    planes_b: [^]b3.Plane = b3o.ManifoldHullPlanes(hull_b)
    speculative_distance: f32 = b3.SPECULATIVE_DISTANCE()
    linear_slop: f32 = b3.LINEAR_SLOP()

    delta_center: b3.Vec3 = b3.TransformPoint(transform_b_to_a, hull_b.center) - hull_a.center
    center_distance: f32 = b3.Length(delta_center)
    radius: f32 = hull_a.innerRadius + hull_b.innerRadius
    radius_bound: f32 = radius - (linear_slop + 0.001 * (center_distance + radius))
    cull.gap = center_distance - radius

    dot_a: [b3.MAX_HULL_FACES]f32
    for i in 0 ..< int(hull_a.faceCount) {
        dot_a[i] = b3.Dot(planes_a[i].normal, delta_center)
        cull.seed_a = i if dot_a[i] > dot_a[cull.seed_a] else cull.seed_a
    }

    // The seed support vertex stands in for the probe if no face improves on it
    seed_separation_a: f32
    seed_separation_a, cull.probe_vertex_b = face_separation_a(hull_a, hull_b, transform_b_to_a, cull.seed_a)
    floor_a: f32 = min(seed_separation_a, speculative_distance)
    for i in 0 ..< int(hull_a.faceCount) {
        if dot_a[i] - radius_bound < max(floor_a, cull.separation_a) {
            cull.face_state_a[i] = STATE_CULLED
            continue
        }

        cull.face_state_a[i] = STATE_TESTED
        separation, vertex_index := face_separation_a(hull_a, hull_b, transform_b_to_a, i)
        if separation > cull.separation_a {
            cull.separation_a = separation
            cull.probe_vertex_b = vertex_index
            if separation > speculative_distance {
                cull.separated_feature = .faceAxisA
                return
            }
        }
    }

    delta_center_b: b3.Vec3 = -b3.InvRotateVector(transform_b_to_a.q, delta_center)
    dot_b: [b3.MAX_HULL_FACES]f32
    for i in 0 ..< int(hull_b.faceCount) {
        dot_b[i] = b3.Dot(planes_b[i].normal, delta_center_b)
        cull.seed_b = i if dot_b[i] > dot_b[cull.seed_b] else cull.seed_b
    }

    seed_separation_b: f32
    seed_separation_b, cull.probe_vertex_a = face_separation_b(hull_a, hull_b, transform_b_to_a, cull.seed_b)
    floor_b: f32 = max(seed_separation_b, cull.separation_a)
    floor_b = min(floor_b, speculative_distance)
    for i in 0 ..< int(hull_b.faceCount) {
        if dot_b[i] - radius_bound < max(floor_b, cull.separation_b) {
            cull.face_state_b[i] = STATE_CULLED
            continue
        }

        cull.face_state_b[i] = STATE_TESTED
        separation, vertex_index := face_separation_b(hull_a, hull_b, transform_b_to_a, i)
        if separation > cull.separation_b {
            cull.separation_b = separation
            cull.probe_vertex_a = vertex_index
            if separation > speculative_distance {
                cull.separated_feature = .faceAxisB
                return
            }
        }
    }

    use_sphere: bool = cull.edge_bound == BOUND_SPHERE || cull.edge_bound == BOUND_BOTH
    use_support: bool = cull.edge_bound == BOUND_SUPPORT || cull.edge_bound == BOUND_BOTH
    max_face_separation: f32 = max(cull.separation_a, cull.separation_b)

    if use_sphere {
        // Inscribed sphere bound, the arc inputs are plane separations of the other hull's center
        bound_slack: f32 = radius - radius_bound
        threshold_a: f32 = max_face_separation + hull_b.innerRadius - bound_slack
        threshold_b: f32 = max_face_separation + hull_a.innerRadius - bound_slack
        center_b_in_a: b3.Vec3 = b3.TransformPoint(transform_b_to_a, hull_b.center)
        center_a_in_b: b3.Vec3 = b3.InvTransformPoint(transform_b_to_a, hull_a.center)
        cull.kept_edge_count_a = cull_edges(hull_a, center_b_in_a, threshold_a, &cull.edge_state_a)
        cull.kept_edge_count_b = cull_edges(hull_b, center_a_in_b, threshold_b, &cull.edge_state_b)
    } else {
        cull.kept_edge_count_a = int(hull_a.edgeCount) / 2
        cull.kept_edge_count_b = int(hull_b.edgeCount) / 2
        for i in 0 ..< cull.kept_edge_count_a { cull.edge_state_a[i] = STATE_TESTED }
        for i in 0 ..< cull.kept_edge_count_b { cull.edge_state_b[i] = STATE_TESTED }
    }

    cull.sphere_kept_edge_count_a = cull.kept_edge_count_a
    cull.sphere_kept_edge_count_b = cull.kept_edge_count_b

    // The probe is gated on the edge pair work in SIMD groups of A edges
    test_count: int = cull.kept_edge_count_b * ((cull.kept_edge_count_a + 3) >> 2)
    cull.probe_applied = use_support && test_count >= PROBE_MIN_TESTS
    if cull.probe_applied {
        probe_bound: f32 = max_face_separation - (0.1 * linear_slop + 0.001 * abs(center_distance + radius))
        probe_b: b3.Vec3 = b3.TransformPoint(transform_b_to_a, b3o.ManifoldHullPoints(hull_b)[cull.probe_vertex_b])
        probe_a: b3.Vec3 = b3.InvTransformPoint(transform_b_to_a, b3o.ManifoldHullPoints(hull_a)[cull.probe_vertex_a])
        cull.kept_edge_count_a = cull_edges(hull_a, probe_b, probe_bound, &cull.edge_state_a)
        cull.kept_edge_count_b = cull_edges(hull_b, probe_a, probe_bound, &cull.edge_state_b)
    }
}

hull_culling_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // Clear the cache so every step runs the full separating axis test
    base.sat_cache = {}
    transform_b_to_a: b3.Transform = b3.InvMulTransforms(base.transform_a, base.transform_b)
    b3o.ManifoldCollideHulls(&base.manifold, base.capacity, cull.hull_a, cull.hull_b, transform_b_to_a, &base.sat_cache)
    compute_culling(transform_b_to_a)
}

count_state :: proc(states: []u8, state: u8) -> int {
    n: int = 0
    for s in states {
        n += 1 if s == state else 0
    }
    return n
}

// not ported: the dashed and dimmed occlusion modes of the overlay lines, the thickness is the only part kept
culling_draw_edges :: proc(transform: b3.Transform, hull: ^b3.HullData, states: []u8, kept_color: b3o.Vec4) {
    edges: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(hull)
    points: [^]b3.Vec3 = b3o.ManifoldHullPoints(hull)
    for i := 0; i < int(hull.edgeCount); i += 2 {
        p1: b3.Vec3 = b3.TransformPoint(transform, points[edges[i].origin])
        p2: b3.Vec3 = b3.TransformPoint(transform, points[edges[i + 1].origin])
        state: u8 = states[i / 2]
        if state == STATE_TESTED {
            b3o.DrawLineEx(p1, p2, kept_color, 4)
        } else if state == STATE_CULLED && cull.show_culled {
            b3o.DrawLine(p1, p2, b3o.MakeColor(.SlateGray))
        } else if state == STATE_UNREACHED {
            b3o.DrawLineEx(p1, p2, b3o.MakeColor(.DimGray), 1)
        }
    }
}

culling_draw_face_normals :: proc(transform: b3.Transform, hull: ^b3.HullData, states: []u8, seed: int, tested_color: b3o.Vec4) {
    faces: [^]b3.HullFace = b3o.ManifoldHullFaces(hull)
    edges: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(hull)
    planes: [^]b3.Plane = b3o.ManifoldHullPlanes(hull)
    points: [^]b3.Vec3 = b3o.ManifoldHullPoints(hull)
    length: f32 = 0.4 * b3.GetLengthUnitsPerMeter()

    for i in 0 ..< int(hull.faceCount) {
        state: u8 = states[i]
        if state == STATE_UNREACHED || (state == STATE_CULLED && !cull.show_culled) { continue }

        centroid: b3.Vec3 = b3.Vec3_zero
        count: int = 0
        edge_index: int = int(faces[i].edge)
        for {
            centroid += points[edges[edge_index].origin]
            count += 1
            edge_index = int(edges[edge_index].next)
            if edge_index == int(faces[i].edge) { break }
        }
        centroid = (1 / f32(count)) * centroid

        p1: b3.Vec3 = b3.TransformPoint(transform, centroid)
        p2: b3.Vec3 = b3.TransformPoint(transform, centroid + length * planes[i].normal)

        if i == seed {
            b3o.DrawArrowEx(p1, p2, b3o.MakeColor(.Gold), 3)
        } else if state == STATE_TESTED {
            b3o.DrawArrowEx(p1, p2, tested_color, 2)
        } else {
            b3o.DrawLine(p1, p2, b3o.MakeColor(.SlateGray))
        }
    }
}

hull_culling_render :: proc(ctx: ^b3o.SampleContext) {
    hull_a: ^b3.HullData = cull.hull_a
    hull_b: ^b3.HullData = cull.hull_b

    culling_draw_edges(base.transform_a, hull_a, cull.edge_state_a[:], b3o.MakeColor(.Orange))
    culling_draw_edges(base.transform_b, hull_b, cull.edge_state_b[:], b3o.MakeColor(.DeepSkyBlue))

    if cull.show_normals {
        culling_draw_face_normals(base.transform_a, hull_a, cull.face_state_a[:], cull.seed_a, b3o.MakeColor(.Orange))
        culling_draw_face_normals(base.transform_b, hull_b, cull.face_state_b[:], cull.seed_b, b3o.MakeColor(.DeepSkyBlue))
    }

    center_a: b3.Vec3 = b3.TransformPoint(base.transform_a, hull_a.center)
    center_b: b3.Vec3 = b3.TransformPoint(base.transform_b, hull_b.center)
    b3o.DrawLine(center_a, center_b, b3o.MakeColor(.White))

    if cull.show_spheres {
        sphere_a: b3.Sphere = {hull_a.center, hull_a.innerRadius}
        sphere_b: b3.Sphere = {hull_b.center, hull_b.innerRadius}
        b3o.DrawWireSphere(base.transform_a, sphere_a, 32, b3o.MakeColor(.Orange))
        b3o.DrawWireSphere(base.transform_b, sphere_b, 32, b3o.MakeColor(.DeepSkyBlue))
    }

    if cull.probe_applied {
        probe_a: b3.Vec3 = b3.TransformPoint(base.transform_a, b3o.ManifoldHullPoints(hull_a)[cull.probe_vertex_a])
        probe_b: b3.Vec3 = b3.TransformPoint(base.transform_b, b3o.ManifoldHullPoints(hull_b)[cull.probe_vertex_b])
        b3o.DrawPoint(probe_a, 12, b3o.MakeColor(.Magenta))
        b3o.DrawPoint(probe_b, 12, b3o.MakeColor(.Magenta))
    }

    face_count_a: int = int(hull_a.faceCount)
    face_count_b: int = int(hull_b.faceCount)
    edge_count_a: int = int(hull_a.edgeCount) / 2
    edge_count_b: int = int(hull_b.edgeCount) / 2
    tested_a: int = count_state(cull.face_state_a[:face_count_a], STATE_TESTED)
    tested_b: int = count_state(cull.face_state_b[:face_count_b], STATE_TESTED)
    culled_a: int = count_state(cull.face_state_a[:face_count_a], STATE_CULLED)
    culled_b: int = count_state(cull.face_state_b[:face_count_b], STATE_CULLED)
    edges_reached: bool = cull.separated_feature == .invalidAxis
    seed_count: int = 1 if cull.separated_feature == .faceAxisA else 2

    b3o.DrawTextLine(ctx, "vertices %d, faces %d, edges %d", hull_a.vertexCount, face_count_a, edge_count_a)
    b3o.DrawTextLine(ctx, "|d| - rA - rB = %.3f", cull.gap)
    b3o.DrawTextLine(ctx, "faces A: tested %d, culled %d of %d, best separation %.4f", tested_a, culled_a, face_count_a, cull.separation_a)

    if cull.separated_feature == .faceAxisA {
        b3o.DrawTextLine(ctx, "separated by face A, B faces and edges not reached")
    } else {
        b3o.DrawTextLine(ctx, "faces B: tested %d, culled %d of %d, best separation %.4f", tested_b, culled_b, face_count_b, cull.separation_b)
    }

    if cull.separated_feature == .faceAxisB {
        b3o.DrawTextLine(ctx, "separated by face B, edges not reached")
    }

    b3o.DrawTextLine(ctx, "support queries: %d of %d (including %d seed)", tested_a + tested_b + seed_count, face_count_a + face_count_b, seed_count)

    if edges_reached {
        pair_count: int = cull.kept_edge_count_a * cull.kept_edge_count_b
        total_pair_count: int = edge_count_a * edge_count_b
        b3o.DrawTextLine(ctx, "edges kept: A %d of %d, B %d of %d", cull.kept_edge_count_a, edge_count_a, cull.kept_edge_count_b, edge_count_b)
        b3o.DrawTextLine(ctx, "edge pairs: %d of %d (%.1f%%)", pair_count, total_pair_count, 100 * f32(pair_count) / f32(total_pair_count))

        if cull.probe_applied && cull.edge_bound == BOUND_BOTH {
            sphere_pair_count: int = cull.sphere_kept_edge_count_a * cull.sphere_kept_edge_count_b
            b3o.DrawTextLine(ctx, "sphere bound: A %d, B %d, edge pairs %d (%.1f%%)", cull.sphere_kept_edge_count_a, cull.sphere_kept_edge_count_b, sphere_pair_count, 100 * f32(sphere_pair_count) / f32(total_pair_count))
        }

        if cull.probe_applied {
            b3o.DrawTextLine(ctx, "magenta points are the support probes")
        } else if cull.edge_bound == BOUND_SUPPORT || cull.edge_bound == BOUND_BOTH {
            b3o.DrawTextLine(ctx, "probe skipped, fewer than %d edge tests", PROBE_MIN_TESTS)
        }
    }

    b3o.DrawTextLine(ctx, "SAT type: %d", base.sat_cache.type)

    manifold_render(ctx)
}

// ------------------------------------------------------------------------------------------------
// Edge Axis Wedge
// ------------------------------------------------------------------------------------------------

// Shows that an edge pair can win the separating axis test even when the direction between the hull centers peaks outside the Gauss map arc
// (wedge) of one of its edges. The inscribed sphere bound of such an edge peaks at a face normal at the end of its arc, yet the edge axis beats
// the real separation of those faces. So outside wedge edges can only be culled by their sphere bound, not by the face results. Everything here
// is brute force over all faces and all edge pairs, independent of the pruning in the SAT.

EdgeAxis :: struct {
    normal: b3.Vec3,
    separation: f32,
    edge_a: int,
    edge_b: int,
}

// Gauss map arc of one edge in frame A, with the peak of dot(n, d) on its great circle
Arc :: struct {
    u: b3.Vec3,
    v: b3.Vec3,
    peak: b3.Vec3,
    a: f32,
    b: f32,
    c: f32,
    separation_u: f32,
    separation_v: f32,

    // Angle from the peak to the nearest end of the arc, negative when the peak is on the arc
    outside_degrees: f32,
    inside: bool,
}

HULL_SLAB :: 0
HULL_TETRAHEDRON :: 1
HULL_COMPLEX :: 2

Wedge :: struct {
    hull_a: ^b3.HullData,
    hull_b: ^b3.HullData,
    edge: EdgeAxis,
    arc_a: Arc,
    arc_b: Arc,
    center_offset: b3.Vec3,
    gauss_center: b3.Vec3,
    gauss_radius: f32,
    radius: f32,
    face_separation_a: f32,
    face_separation_b: f32,
    seed: u32,
    search_count: int,
    search_found: bool,
    edge_wins: bool,
    box: b3.BoxHull,
    created_hull: ^b3.HullData,
    hull_type: i32,
}

wedge: Wedge

edge_wedge_create :: proc(ctx: ^b3o.SampleContext) {
    base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 22, {-4.5, 1, 0})
    }

    wedge = {}
    base.transform_a = {{0, 0, 0}, b3.Quat_identity}
    base.transform_b = {{0, 3.6, 0}, b3.Quat_identity}
    gizmo_attach(&base.transform_b, true)

    wedge.gauss_center = {-10, 1, 0}
    wedge.gauss_radius = 2
    wedge.search_count = 0
    wedge.search_found = false
    wedge.hull_type = HULL_SLAB
    wedge.created_hull = nil

    // Start with an example
    wedge_set_hull(wedge.hull_type)
}

edge_wedge_destroy :: proc(ctx: ^b3o.SampleContext) {
    if wedge.created_hull != nil {
        b3.DestroyHull(wedge.created_hull)
        wedge.created_hull = nil
    }
}

// Both hulls are the same shape
wedge_set_hull :: proc(type: i32) {
    if wedge.created_hull != nil {
        b3.DestroyHull(wedge.created_hull)
        wedge.created_hull = nil
    }

    if type == HULL_SLAB {
        wedge.box = b3.MakeBoxHull(2, 0.25, 1)
        wedge.hull_a = &wedge.box.base
    } else if type == HULL_TETRAHEDRON {
        points: [4]b3.Vec3 = {{1, 1, 1}, {1, -1, -1}, {-1, 1, -1}, {-1, -1, 1}}
        wedge.created_hull = b3.CreateHull(raw_data(points[:]), 4, 4)
        wedge.hull_a = wedge.created_hull
    } else {
        wedge.created_hull = shared.CreateComplexHull(2)
        wedge.hull_a = wedge.created_hull
    }

    wedge.hull_b = wedge.hull_a
    wedge.hull_type = type
    wedge.seed = 12345
    wedge_search()
}

// Local generator with 24 bits per draw, like the C++ member (the global one of the samples is not used)
wedge_random_float :: proc() -> f32 {
    wedge.seed = wedge.seed * 1664525 + 1013904223
    return f32(wedge.seed >> 8) / 16777216.0
}

wedge_random_direction :: proc() -> b3.Vec3 {
    v: b3.Vec3
    length_squared: f32
    for {
        v = {2 * wedge_random_float() - 1, 2 * wedge_random_float() - 1, 2 * wedge_random_float() - 1}
        length_squared = b3.Dot(v, v)
        if !(length_squared > 1 || length_squared < 0.01) { break }
    }
    return b3.Normalize(v)
}

// Mirrors the Gauss map test and edge axis of the scalar path in b3ComputeSeparatingAxis, without pruning
find_best_edge_axis :: proc(hull_a: ^b3.HullData, hull_b: ^b3.HullData, transform_b_to_a: b3.Transform) -> EdgeAxis {
    edges_a: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(hull_a)
    planes_a: [^]b3.Plane = b3o.ManifoldHullPlanes(hull_a)
    points_a: [^]b3.Vec3 = b3o.ManifoldHullPoints(hull_a)
    edges_b: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(hull_b)
    planes_b: [^]b3.Plane = b3o.ManifoldHullPlanes(hull_b)
    points_b: [^]b3.Vec3 = b3o.ManifoldHullPoints(hull_b)

    eps: f32 = -0.0001
    squared_tolerance: f32 = b3.PARALLEL_EDGE_TOL * b3.PARALLEL_EDGE_TOL

    best: EdgeAxis = {b3.Vec3_zero, -max(f32), b3.NULL_INDEX, b3.NULL_INDEX}

    for j := 0; j < int(hull_b.edgeCount); j += 2 {
        // B face normals and vertices in frame A, negated
        c: b3.Vec3 = -b3.RotateVector(transform_b_to_a.q, planes_b[edges_b[j].face].normal)
        d: b3.Vec3 = -b3.RotateVector(transform_b_to_a.q, planes_b[edges_b[j + 1].face].normal)
        bv0: b3.Vec3 = -b3.TransformPoint(transform_b_to_a, points_b[edges_b[j].origin])
        bv1: b3.Vec3 = -b3.TransformPoint(transform_b_to_a, points_b[edges_b[j + 1].origin])
        dc: b3.Vec3 = bv1 - bv0

        for i := 0; i < int(hull_a.edgeCount); i += 2 {
            n0: b3.Vec3 = planes_a[edges_a[i].face].normal
            n1: b3.Vec3 = planes_a[edges_a[i + 1].face].normal
            av0: b3.Vec3 = points_a[edges_a[i].origin]
            edge: b3.Vec3 = points_a[edges_a[i + 1].origin] - av0

            cba: f32 = b3.Dot(c, edge)
            dba: f32 = b3.Dot(d, edge)
            adc: f32 = b3.Dot(n0, dc)
            bdc: f32 = b3.Dot(n1, dc)
            if cba * dba >= eps || adc * bdc >= eps || cba * bdc >= eps { continue }

            if max(cba * cba, dba * dba) <= squared_tolerance * b3.Dot(edge, edge) { continue }

            t: f32 = -cba / (dba - cba)
            normal: b3.Vec3 = b3.Normalize(c + t * (d - c))
            separation: f32 = -b3.Dot(normal, av0 + bv0)
            if separation > best.separation {
                best = {normal, separation, i, j}
            }
        }
    }

    return best
}

// The peak of dot(n, d) over the great circle through u and v, and whether it lies on the arc
make_arc :: proc(u: b3.Vec3, v: b3.Vec3, d: b3.Vec3, separation_u: f32, separation_v: f32) -> Arc {
    arc: Arc
    arc.u = u
    arc.v = v
    arc.a = b3.Dot(u, d)
    arc.b = b3.Dot(v, d)
    arc.c = b3.Dot(u, v)
    arc.inside = arc.a >= arc.c * arc.b && arc.b >= arc.c * arc.a
    arc.separation_u = separation_u
    arc.separation_v = separation_v

    axis: b3.Vec3 = b3.Normalize(b3.Cross(u, v))
    in_plane: b3.Vec3 = d - b3.Dot(d, axis) * axis
    arc.peak = b3.Normalize(in_plane) if b3.LengthSquared(in_plane) > 1.0e-12 else u

    arc_angle: f32 = math.acos(clamp(arc.c, -1, 1))
    angle_u: f32 = math.acos(clamp(b3.Dot(u, arc.peak), -1, 1))
    angle_v: f32 = math.acos(clamp(b3.Dot(v, arc.peak), -1, 1))
    nearest: f32 = min(angle_u, angle_v) * 180 / b3.PI
    arc.outside_degrees = -nearest if (angle_u <= arc_angle && angle_v <= arc_angle) else nearest
    return arc
}

wedge_max_separation :: proc(transform_b_to_a: b3.Transform, face_sep_a: ^f32 = nil, face_sep_b: ^f32 = nil, edge_axis: ^EdgeAxis = nil) -> f32 {
    separation_a: f32 = -max(f32)
    for i in 0 ..< int(wedge.hull_a.faceCount) {
        s, _ := face_separation_a(wedge.hull_a, wedge.hull_b, transform_b_to_a, i)
        separation_a = max(separation_a, s)
    }

    separation_b: f32 = -max(f32)
    for i in 0 ..< int(wedge.hull_b.faceCount) {
        s, _ := face_separation_b(wedge.hull_a, wedge.hull_b, transform_b_to_a, i)
        separation_b = max(separation_b, s)
    }

    edge: EdgeAxis = find_best_edge_axis(wedge.hull_a, wedge.hull_b, transform_b_to_a)

    if face_sep_a != nil {
        face_sep_a^ = separation_a
        face_sep_b^ = separation_b
        edge_axis^ = edge
    }

    return max(edge.separation, max(separation_a, separation_b))
}

// Random poses placed just into contact until an edge axis wins with an edge outside its wedge
wedge_search :: proc() {
    wedge.search_found = false
    wedge.search_count = 0

    units: f32 = b3.GetLengthUnitsPerMeter()
    for trial := 0; trial < 500 && !wedge.search_found; trial += 1 {
        wedge.search_count += 1

        direction: b3.Vec3 = wedge_random_direction()
        axis: b3.Vec3 = wedge_random_direction()
        angle: f32 = 2 * b3.PI * wedge_random_float()
        rotation: b3.Quat = b3.MakeQuatFromAxisAngle(axis, angle)

        // Bisect on the center distance to reach a slight overlap
        target: f32 = -0.02 * units
        lower: f32 = 0
        upper: f32 = 1.1 * (b3.Length(b3.AABB_Extents(wedge.hull_a.aabb)) + b3.Length(b3.AABB_Extents(wedge.hull_b.aabb)))
        for _ in 0 ..< 24 {
            mid: f32 = 0.5 * (lower + upper)
            transform: b3.Transform = {mid * direction, rotation}
            if wedge_max_separation(transform) < target {
                lower = mid
            } else {
                upper = mid
            }
        }

        base.transform_b = {base.transform_a.p + upper * direction, rotation}
        wedge_compute()

        // Only accept clear examples, well outside the wedge with a clear edge win
        margin: f32 = wedge.edge.separation - max(wedge.face_separation_a, wedge.face_separation_b)
        outside: f32 = max(wedge.arc_a.outside_degrees, wedge.arc_b.outside_degrees)
        wedge.search_found = wedge.edge_wins && outside >= 10 && margin >= 0.02 * units
    }
}

wedge_compute :: proc() {
    transform_b_to_a: b3.Transform = b3.InvMulTransforms(base.transform_a, base.transform_b)
    wedge_max_separation(transform_b_to_a, &wedge.face_separation_a, &wedge.face_separation_b, &wedge.edge)
    wedge.edge_wins = wedge.edge.edge_a != b3.NULL_INDEX && wedge.edge.separation > max(wedge.face_separation_a, wedge.face_separation_b)

    wedge.center_offset = b3.TransformPoint(transform_b_to_a, wedge.hull_b.center) - wedge.hull_a.center
    wedge.radius = wedge.hull_a.innerRadius + wedge.hull_b.innerRadius

    if wedge.edge.edge_a == b3.NULL_INDEX { return }

    edges_a: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(wedge.hull_a)
    planes_a: [^]b3.Plane = b3o.ManifoldHullPlanes(wedge.hull_a)
    face_a1: int = int(edges_a[wedge.edge.edge_a].face)
    face_a2: int = int(edges_a[wedge.edge.edge_a + 1].face)
    sep_a1, _ := face_separation_a(wedge.hull_a, wedge.hull_b, transform_b_to_a, face_a1)
    sep_a2, _ := face_separation_a(wedge.hull_a, wedge.hull_b, transform_b_to_a, face_a2)
    wedge.arc_a = make_arc(planes_a[face_a1].normal, planes_a[face_a2].normal, wedge.center_offset, sep_a1, sep_a2)

    edges_b: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(wedge.hull_b)
    planes_b: [^]b3.Plane = b3o.ManifoldHullPlanes(wedge.hull_b)
    face_b1: int = int(edges_b[wedge.edge.edge_b].face)
    face_b2: int = int(edges_b[wedge.edge.edge_b + 1].face)
    c: b3.Vec3 = -b3.RotateVector(transform_b_to_a.q, planes_b[face_b1].normal)
    d: b3.Vec3 = -b3.RotateVector(transform_b_to_a.q, planes_b[face_b2].normal)
    sep_b1, _ := face_separation_b(wedge.hull_a, wedge.hull_b, transform_b_to_a, face_b1)
    sep_b2, _ := face_separation_b(wedge.hull_a, wedge.hull_b, transform_b_to_a, face_b2)
    wedge.arc_b = make_arc(c, d, wedge.center_offset, sep_b1, sep_b2)
}

edge_wedge_controls :: proc(ctx: ^b3o.SampleContext) {
    hull_names: [3]string = {"Slab", "Tetrahedron", "Complex Hull"}
    hull_type: i32 = wedge.hull_type
    if b3o.UiCombo(ctx.ui, "Hull", &hull_type, hull_names[:]) {
        wedge_set_hull(hull_type)
    }

    if b3o.UiButton(ctx.ui, "Find Example") {
        wedge_search()
    }

    gizmo_controls(ctx)
}

edge_wedge_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    wedge_compute()
}

gauss_point :: proc(direction_in_a: b3.Vec3) -> b3.Vec3 {
    return wedge.gauss_center + wedge.gauss_radius * b3.RotateVector(base.transform_a.q, direction_in_a)
}

draw_great_arc :: proc(u: b3.Vec3, v: b3.Vec3, color: b3o.Vec4, thickness: f32) {
    SEGMENT_COUNT :: 32
    previous: b3.Vec3 = gauss_point(u)
    for i in 1 ..= SEGMENT_COUNT {
        s: f32 = f32(i) / SEGMENT_COUNT
        point: b3.Vec3 = gauss_point(b3.Normalize((1 - s) * u + s * v))
        b3o.DrawLineEx(previous, point, color, thickness)
        previous = point
    }
}

// The full great circle through the arc, dashed
draw_great_circle :: proc(u: b3.Vec3, v: b3.Vec3, color: b3o.Vec4) {
    axis: b3.Vec3 = b3.Normalize(b3.Cross(u, v))
    w: b3.Vec3 = b3.Cross(axis, u)
    SEGMENT_COUNT :: 96
    cs: b3.CosSin = b3.ComputeCosSin(2 * b3.PI / SEGMENT_COUNT)
    x1: f32 = 1
    y1: f32 = 0
    previous: b3.Vec3 = gauss_point(u)
    for _ in 0 ..< SEGMENT_COUNT {
        x2: f32 = cs.cosine * x1 - cs.sine * y1
        y2: f32 = cs.sine * x1 + cs.cosine * y1
        point: b3.Vec3 = gauss_point(x2 * u + y2 * w)
        b3o.DrawLineEx(previous, point, color, 1)
        x1 = x2
        y1 = y2
        previous = point
    }
}

wedge_draw_edge :: proc(transform: b3.Transform, hull: ^b3.HullData, edge_index: int, color: b3o.Vec4) {
    edges: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(hull)
    points: [^]b3.Vec3 = b3o.ManifoldHullPoints(hull)
    p1: b3.Vec3 = b3.TransformPoint(transform, points[edges[edge_index].origin])
    p2: b3.Vec3 = b3.TransformPoint(transform, points[edges[edge_index + 1].origin])
    b3o.DrawLineEx(p1, p2, color, 5)
}

wedge_draw_arc_text :: proc(ctx: ^b3o.SampleContext, name: string, arc: Arc, edge_bound: f32) {
    if arc.inside {
        b3o.DrawTextLine(ctx, "%s edge: d peak inside wedge", name)
    } else {
        b3o.DrawTextLine(ctx, "%s edge: d peak OUTSIDE wedge by %.1f degrees", name, arc.outside_degrees)
    }
    b3o.DrawTextLine(ctx, "   sphere bound  u %.3f  v %.3f  n %.3f", arc.a - wedge.radius, arc.b - wedge.radius, edge_bound)
    b3o.DrawTextLine(ctx, "   separation    u %.4f  v %.4f  n %.4f", arc.separation_u, arc.separation_v, wedge.edge.separation)
}

edge_wedge_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawHull(base.transform_a, wedge.hull_a, b3o.MakeColor(.SlateGray))
    b3o.DrawHull(base.transform_b, wedge.hull_b, b3o.MakeColor(.SlateGray))

    center_a: b3.Vec3 = b3.TransformPoint(base.transform_a, wedge.hull_a.center)
    center_b: b3.Vec3 = b3.TransformPoint(base.transform_b, wedge.hull_b.center)
    b3o.DrawLine(center_a, center_b, b3o.MakeColor(.White))

    b3o.DrawTextLine(ctx, "search: %s after %d poses", "found" if wedge.search_found else "not found", wedge.search_count)
    b3o.DrawTextLine(ctx, "best separation: face A %.4f, face B %.4f, edge %.4f -> %s", wedge.face_separation_a, wedge.face_separation_b, wedge.edge.separation, "EDGE WINS" if wedge.edge_wins else "face wins")

    if wedge.edge.edge_a == b3.NULL_INDEX {
        manifold_render(ctx)
        return
    }

    color_a: b3o.Vec4 = b3o.MakeColor(.Orange)
    color_b: b3o.Vec4 = b3o.MakeColor(.DeepSkyBlue)
    color_n: b3o.Vec4 = b3o.MakeColor(.Gold)
    color_peak: b3o.Vec4 = b3o.MakeColor(.Magenta)

    wedge_draw_edge(base.transform_a, wedge.hull_a, wedge.edge.edge_a, color_a)
    wedge_draw_edge(base.transform_b, wedge.hull_b, wedge.edge.edge_b, color_b)

    // Winning axis from the midpoint of edge A
    {
        edges: [^]b3.HullHalfEdge = b3o.ManifoldHullEdges(wedge.hull_a)
        points: [^]b3.Vec3 = b3o.ManifoldHullPoints(wedge.hull_a)
        mid: b3.Vec3 = b3.Lerp(points[edges[wedge.edge.edge_a].origin], points[edges[wedge.edge.edge_a + 1].origin], 0.5)
        p: b3.Vec3 = b3.TransformPoint(base.transform_a, mid)
        n: b3.Vec3 = b3.RotateVector(base.transform_a.q, wedge.edge.normal)
        b3o.DrawArrowEx(p, p + n, color_n, 3)
    }

    // Gauss map: both arcs cross at the edge axis n. The magenta dots are the peaks of dot(n, d) on each great circle. The peak of an arc is only
    // reachable when it lies on the arc.
    unit_sphere: b3.Sphere = {b3.Vec3_zero, wedge.gauss_radius}
    b3o.DrawWireSphere({wedge.gauss_center, b3.Quat_identity}, unit_sphere, 24, b3o.MakeColor(.DimGray))

    draw_great_circle(wedge.arc_a.u, wedge.arc_a.v, color_a)
    draw_great_circle(wedge.arc_b.u, wedge.arc_b.v, color_b)
    draw_great_arc(wedge.arc_a.u, wedge.arc_a.v, color_a, 5)
    draw_great_arc(wedge.arc_b.u, wedge.arc_b.v, color_b, 5)

    b3o.DrawPoint(gauss_point(wedge.arc_a.u), 8, color_a)
    b3o.DrawPoint(gauss_point(wedge.arc_a.v), 8, color_a)
    b3o.DrawPoint(gauss_point(wedge.arc_b.u), 8, color_b)
    b3o.DrawPoint(gauss_point(wedge.arc_b.v), 8, color_b)
    b3o.DrawString3D(gauss_point(wedge.arc_a.u), color_a, " uA")
    b3o.DrawString3D(gauss_point(wedge.arc_a.v), color_a, " vA")
    b3o.DrawString3D(gauss_point(wedge.arc_b.u), color_b, " uB")
    b3o.DrawString3D(gauss_point(wedge.arc_b.v), color_b, " vB")

    b3o.DrawPoint(gauss_point(wedge.arc_a.peak), 10, color_peak)
    b3o.DrawString3D(gauss_point(wedge.arc_a.peak), color_peak, " peak A")
    b3o.DrawPoint(gauss_point(wedge.arc_b.peak), 10, color_peak)
    b3o.DrawString3D(gauss_point(wedge.arc_b.peak), color_peak, " peak B")

    b3o.DrawPoint(gauss_point(wedge.edge.normal), 12, color_n)
    b3o.DrawString3D(gauss_point(wedge.edge.normal), color_n, " n")

    d_hat: b3.Vec3 = b3.Normalize(wedge.center_offset)
    b3o.DrawPoint(gauss_point(d_hat), 10, b3o.MakeColor(.White))
    b3o.DrawString3D(gauss_point(d_hat), b3o.MakeColor(.White), " d")

    edge_bound: f32 = b3.Dot(wedge.edge.normal, wedge.center_offset) - wedge.radius
    b3o.DrawTextLine(ctx, "|d| - rA - rB = %.3f", b3.Length(wedge.center_offset) - wedge.radius)
    wedge_draw_arc_text(ctx, "A", wedge.arc_a, edge_bound)
    wedge_draw_arc_text(ctx, "B", wedge.arc_b, edge_bound)

    manifold_render(ctx)
}

// ------------------------------------------------------------------------------------------------
// Triangle vs Hull
// ------------------------------------------------------------------------------------------------

triangle_box_hull: b3.BoxHull
triangle_cylinder: ^b3.HullData
triangle_hull: ^b3.HullData

triangle_hull_create :: proc(ctx: ^b3o.SampleContext) {
    triangle_base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 3, {})
    }

    // Deep overlap where the hull face normal crosses the triangle edge, so SAT tries the edge pair, but the edge closest points fall outside the
    // segments. Only the hull face clip keeps a contact, GJK sees overlap and returns nothing.
    base.triangle[0] = {0.259390, -0.178787, -0.292602}
    base.triangle[1] = {0.861452, 0.228978, 0.393873}
    base.triangle[2] = {-0.539058, 0.127502, 0.225728}

    triangle_box_hull = b3.MakeBoxHull(0.4, 0.2, 0.4)

    base.transform_a = b3.Transform_identity
    base.transform_b = b3.Transform_identity
    gizmo_attach(&base.transform_b, true)

    base.sat_cache = {}
    base.use_cache = false
    triangle_cylinder = b3.CreateCylinder(0.4, 0.05, 0, 6)
    triangle_hull = &triangle_box_hull.base
}

triangle_hull_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(triangle_cylinder)
    triangle_cylinder = nil
}

triangle_hull_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawHull(base.transform_b, triangle_hull, b3o.MakeColor(.Green))

    xf: b3.Transform
    xf.p = b3.TransformPoint(base.transform_b, triangle_hull.center)
    xf.q = base.transform_b.q
    b3o.DrawAxes(xf, 0.1)

    triangle_render(ctx)
}

triangle_hull_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    apply_sat_cache_mode()

    local_triangle: [3]b3.Vec3 = triangle_in_frame_of(base.transform_b)
    b3o.ManifoldCollideTriangleAndHull(&base.manifold, base.capacity, local_triangle[0], local_triangle[1], local_triangle[2], 0, triangle_hull, &base.sat_cache, true)
}
