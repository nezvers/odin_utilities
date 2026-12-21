// Port of box3d/samples/sample_manifold.cpp: GhostManifold with HullGhostManifold and SphereGhostManifold
package box3d_sample_manifold

import "core:math"
import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"

// Minimal meshes that each show one kind of ghost collision and how ghost handling treats it. Contacts are computed fresh every step with the same
// triangle pipeline the world uses, so a breakpoint in the mesh collide function stops on this scene. The C++ base class has virtual functions per
// shape type, here `kind` selects the shape in each of them.

GHOST_MAX_SCENES :: 20
GHOST_MANIFOLD_CAPACITY :: 32
GHOST_TRIANGLE_CAPACITY :: 64
GHOST_TRIANGLE_POINT_CAPACITY :: 64

// The largest mesh is the oracle wave, 169 vertices and 288 triangles
GHOST_MAX_VERTICES :: 256
GHOST_MAX_INDICES :: 1024

// The C++ builders may push several meshes, every scene pushes one
GHOST_MAX_MESHES :: 1

// The C++ container is a std::vector, here fixed arrays sized for the scenes
GhostMesh :: struct {
    vertices: [GHOST_MAX_VERTICES]b3.Vec3,
    vertex_count: int,
    indices: [GHOST_MAX_INDICES]i32,
    index_count: int,
}

GhostScene :: struct {
    name: string,
    ghost: string,
    handling: string,
    build: proc(mesh: ^GhostMesh),

    // Interpreted by the shape, for example box half extents
    extents: b3.Vec3,
    position: b3.Vec3,
    // Degrees, applied as yaw * pitch * roll
    angles: b3.Vec3,
    speculative: bool,
}

EdgeType :: enum u8 {
    Boundary,
    Flat,
    Convex,
    Concave,
}

MeshView :: struct {
    source: GhostMesh,
    edge_types: [GHOST_MAX_INDICES]EdgeType,
    // By engine triangle index, which differs from the source order
    triangle_centers: [GHOST_MAX_INDICES / 3]b3.Vec3,
    triangle_center_count: int,
    data: ^b3.MeshData,
}

TriangleResult :: struct {
    manifold: b3.LocalManifold,
    points: [GHOST_TRIANGLE_POINT_CAPACITY]b3.LocalManifoldPoint,
}

GhostShape :: enum {
    Hull,
    Sphere,
}

Ghost :: struct {
    kind: GhostShape,
    scenes: []GhostScene,
    scene_index: int,
    meshes: [GHOST_MAX_MESHES]MeshView,
    mesh_count: int,

    transform: b3.Transform,
    handle_ghosts: bool,
    cull_distance: f32,
    speculative: bool,
    draw_triangle_manifolds: bool,
    draw_triangle_indices: bool,
    draw_vertex_indices: bool,

    manifolds: [GHOST_MANIFOLD_CAPACITY]b3.Manifold,
    manifold_mesh: [GHOST_MANIFOLD_CAPACITY]int,
    manifold_count: int,

    query_triangles: [GHOST_TRIANGLE_CAPACITY][3]b3.Vec3,
    query_indices: [GHOST_TRIANGLE_CAPACITY]i32,
    triangle_manifolds: [GHOST_TRIANGLE_CAPACITY]TriangleResult,
    triangle_manifold_count: int,

    // The shapes
    box: b3.BoxHull,
    sphere: b3.Sphere,
}

ghost: Ghost

// A text of a scene is longer than one line of the screen
draw_wrapped :: proc(ctx: ^b3o.SampleContext, prefix: string, text: string) {
    WIDTH :: 84
    rest: string = text
    first: bool = true
    for len(rest) > 0 {
        cut: int = len(rest)
        if cut > WIDTH {
            cut = WIDTH
            for cut > 0 && rest[cut] != ' ' { cut -= 1 }
            if cut == 0 { cut = WIDTH }
        }
        b3o.DrawTextLine(ctx, "%s%s", prefix if first else "  ", rest[:cut])
        rest = rest[cut:]
        for len(rest) > 0 && rest[0] == ' ' { rest = rest[1:] }
        first = false
    }
}

// Most surfaces in these scenes face up, so wind each triangle upward unless told otherwise
add_ghost_triangle :: proc(mesh: ^GhostMesh, a: int, b: int, c: int, facing: b3.Vec3 = b3.Vec3_axisY) {
    va: b3.Vec3 = mesh.vertices[a]
    normal: b3.Vec3 = b3.Cross(mesh.vertices[b] - va, mesh.vertices[c] - va)
    bb: int = b
    cc: int = c
    if b3.Dot(normal, facing) < 0 {
        bb, cc = cc, bb
    }

    assert(mesh.index_count + 3 <= GHOST_MAX_INDICES)
    mesh.indices[mesh.index_count] = i32(a)
    mesh.indices[mesh.index_count + 1] = i32(bb)
    mesh.indices[mesh.index_count + 2] = i32(cc)
    mesh.index_count += 3
}

add_ghost_vertex :: proc(mesh: ^GhostMesh, vertex: b3.Vec3) {
    assert(mesh.vertex_count < GHOST_MAX_VERTICES)
    mesh.vertices[mesh.vertex_count] = vertex
    mesh.vertex_count += 1
}

// ------------------------------------------------------------------------------------------------
// Scenes
// ------------------------------------------------------------------------------------------------

ghost_create :: proc(ctx: ^b3o.SampleContext, kind: GhostShape, scenes: []GhostScene) {
    base_create(ctx)
    if !ctx.restart {
        b3o.SetView(ctx, 30, 25, 4, {0, 0.3, 0})
    }

    ghost = {}
    ghost.kind = kind
    ghost.handle_ghosts = true
    ghost.speculative = true
    ghost.cull_distance = 0.5
    ghost.transform = b3.WorldTransform_identity
    gizmo_attach(&ghost.transform, false)

    // SetScenes
    ghost.scenes = scenes
    load_scene(0)
}

hull_ghost_create :: proc(ctx: ^b3o.SampleContext) {
    ghost_create(ctx, .Hull, hull_ghost_scenes[:])
}

sphere_ghost_create :: proc(ctx: ^b3o.SampleContext) {
    ghost_create(ctx, .Sphere, sphere_ghost_scenes[:])
}

ghost_destroy :: proc(ctx: ^b3o.SampleContext) {
    destroy_meshes()
}

destroy_meshes :: proc() {
    for i in 0 ..< ghost.mesh_count {
        b3.DestroyMesh(ghost.meshes[i].data)
        ghost.meshes[i].data = nil
    }
    ghost.mesh_count = 0
}

store_triangle_center :: proc "c" (a: b3.Vec3, b: b3.Vec3, c: b3.Vec3, triangle_index: i32, user_context: rawptr) -> bool {
    mesh: ^MeshView = cast(^MeshView)user_context
    if int(triangle_index) < mesh.triangle_center_count {
        mesh.triangle_centers[triangle_index] = (1.0 / 3.0) * (a + (b + c))
    }
    return true
}

load_scene :: proc(index: int) {
    destroy_meshes()

    ghost.scene_index = index
    scene: ^GhostScene = &ghost.scenes[index]

    mesh: ^MeshView = &ghost.meshes[0]
    mesh^ = {}
    scene.build(&mesh.source)
    ghost.mesh_count = 1

    mesh_def: b3.MeshDef
    mesh_def.vertices = raw_data(mesh.source.vertices[:])
    mesh_def.indices = raw_data(mesh.source.indices[:])
    mesh_def.vertexCount = i32(mesh.source.vertex_count)
    mesh_def.triangleCount = i32(mesh.source.index_count / 3)
    mesh_def.weldVertices = true
    mesh_def.weldTolerance = 0.001
    mesh_def.identifyEdges = true

    mesh.data = b3.CreateMesh(mesh_def, nil, 0)
    classify_edges(mesh)

    bounds: b3.AABB = {mesh.source.vertices[0], mesh.source.vertices[0]}
    for i in 0 ..< mesh.source.vertex_count {
        bounds.lowerBound = b3.Min(bounds.lowerBound, mesh.source.vertices[i])
        bounds.upperBound = b3.Max(bounds.upperBound, mesh.source.vertices[i])
    }

    margin: b3.Vec3 = {0.1, 0.1, 0.1}
    bounds.lowerBound -= margin
    bounds.upperBound += margin

    mesh.triangle_center_count = int(mesh_def.triangleCount)
    query: b3.Mesh = {mesh.data, b3.Vec3_one}
    b3.QueryMesh(query, bounds, store_triangle_center, mesh)

    reset_pose()
    ghost.speculative = scene.speculative
    create_shape(scene)
}

reset_pose :: proc() {
    scene: ^GhostScene = &ghost.scenes[ghost.scene_index]
    qx: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, scene.angles.x * b3.DEG_TO_RAD)
    qy: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, scene.angles.y * b3.DEG_TO_RAD)
    qz: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, scene.angles.z * b3.DEG_TO_RAD)
    ghost.transform.q = b3.MulQuat(qy, b3.MulQuat(qx, qz))
    ghost.transform.p = scene.position

    // the gizmo turns the new pose
    show: bool = gizmo.show
    local: bool = gizmo.local
    gizmo_attach(&ghost.transform, show)
    gizmo.local = local
}

create_shape :: proc(scene: ^GhostScene) {
    switch ghost.kind {
    case .Hull: ghost.box = b3.MakeBoxHull(scene.extents.x, scene.extents.y, scene.extents.z)
    case .Sphere: ghost.sphere = {b3.Vec3_zero, scene.extents.x}
    }
}

// Matches edges by vertex index, so a t-junction or a seam between meshes is a boundary edge, as in the mesh builder
classify_edges :: proc(mesh: ^MeshView) {
    v: ^[GHOST_MAX_VERTICES]b3.Vec3 = &mesh.source.vertices
    idx: ^[GHOST_MAX_INDICES]i32 = &mesh.source.indices
    triangle_count: int = mesh.source.index_count / 3
    for i in 0 ..< 3 * triangle_count {
        mesh.edge_types[i] = .Boundary
    }

    for i in 0 ..< triangle_count {
        t: [3]i32 = {idx[3 * i], idx[3 * i + 1], idx[3 * i + 2]}
        normal: b3.Vec3 = b3.Normalize(b3.Cross(v[t[1]] - v[t[0]], v[t[2]] - v[t[0]]))

        for k in 0 ..< 3 {
            a: i32 = t[k]
            b: i32 = t[k + 1 if k < 2 else 0]

            for j in 0 ..< triangle_count {
                u: [3]i32 = {idx[3 * j], idx[3 * j + 1], idx[3 * j + 2]}
                for m := 0; m < 3 && j != i; m += 1 {
                    if u[m] != b || u[m + 1 if m < 2 else 0] != a { continue }

                    opposite: i32 = u[m - 1 if m > 0 else 2]
                    distance: f32 = b3.Dot(normal, v[opposite] - v[a])
                    tolerance: f32 = 0.001
                    type: EdgeType = .Convex if distance < -tolerance else (.Concave if distance > tolerance else .Flat)
                    mesh.edge_types[3 * i + k] = type
                }
            }
        }
    }
}

collect_triangle :: proc "c" (a: b3.Vec3, b: b3.Vec3, c: b3.Vec3, triangle_index: i32, user_context: rawptr) -> bool {
    if ghost.triangle_manifold_count == GHOST_TRIANGLE_CAPACITY { return false }

    ghost.query_triangles[ghost.triangle_manifold_count] = {a, b, c}
    ghost.query_indices[ghost.triangle_manifold_count] = triangle_index
    ghost.triangle_manifold_count += 1
    return true
}

collide_mesh :: proc(manifolds: [^]b3.Manifold, capacity: i32, mesh: b3.Mesh, transform_b_to_a: b3.Transform, speculative: bool, handle_ghosts: bool) -> int {
    switch ghost.kind {
    case .Hull: return int(b3.CollideMeshAndHull(manifolds, capacity, mesh, &ghost.box.base, transform_b_to_a, speculative, handle_ghosts))
    case .Sphere: return int(b3.CollideMeshAndSphere(manifolds, capacity, mesh, ghost.sphere, transform_b_to_a, speculative, handle_ghosts))
    }
    return 0
}

// Triangle in the shape frame, before any ghost handling
collide_triangle :: proc(manifold: ^b3.LocalManifold, capacity: i32, triangle: ^[3]b3.Vec3, speculative: bool) {
    switch ghost.kind {
    case .Hull:
        cache: b3.SATCache
        b3.CollideTriangleAndHull(manifold, capacity, triangle[0], triangle[1], triangle[2], &ghost.box.base, &cache, speculative)
    case .Sphere:
        b3.CollideTriangleAndSphere(manifold, capacity, triangle, ghost.sphere)
    }
}

compute_shape_bounds :: proc(transform: b3.Transform) -> b3.AABB {
    switch ghost.kind {
    case .Hull:
        return b3.ComputeHullAABB(&ghost.box.base, transform)
    case .Sphere:
        center: b3.Vec3 = b3.TransformPoint(transform, ghost.sphere.center)
        extent: b3.Vec3 = {ghost.sphere.radius, ghost.sphere.radius, ghost.sphere.radius}
        return {center - extent, center + extent}
    }
    return {}
}

draw_shape :: proc(transform: b3.Transform) {
    switch ghost.kind {
    case .Hull: b3o.DrawHull(transform, &ghost.box.base, b3o.MakeColor(.Green))
    case .Sphere: b3o.DrawWireSphere(transform, ghost.sphere, 32, b3o.MakeColor(.Green))
    }
}

ghost_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // Mesh frame is the world frame
    transform_b_to_a: b3.Transform = b3.InvMulWorldTransforms(b3.WorldTransform_identity, ghost.transform)

    ghost.manifold_count = 0
    for i in 0 ..< ghost.mesh_count {
        mesh: b3.Mesh = {ghost.meshes[i].data, b3.Vec3_one}
        count: int = collide_mesh(raw_data(ghost.manifolds[ghost.manifold_count:]), i32(GHOST_MANIFOLD_CAPACITY - ghost.manifold_count), mesh, transform_b_to_a, ghost.speculative, ghost.handle_ghosts)
        for j in 0 ..< count {
            ghost.manifold_mesh[ghost.manifold_count + j] = i
        }
        ghost.manifold_count += count
    }

    ghost.triangle_manifold_count = 0
    if !ghost.draw_triangle_manifolds { return }

    bounds: b3.AABB = compute_shape_bounds(transform_b_to_a)
    margin: f32 = b3.SPECULATIVE_DISTANCE()
    bounds.lowerBound -= {margin, margin, margin}
    bounds.upperBound += {margin, margin, margin}

    transform_a_to_b: b3.Transform = b3.InvMulWorldTransforms(ghost.transform, b3.WorldTransform_identity)
    for i in 0 ..< ghost.mesh_count {
        mesh: b3.Mesh = {ghost.meshes[i].data, b3.Vec3_one}
        first: int = ghost.triangle_manifold_count
        b3.QueryMesh(mesh, bounds, collect_triangle, nil)

        for k in first ..< ghost.triangle_manifold_count {
            query: [3]b3.Vec3 = ghost.query_triangles[k]
            triangle: [3]b3.Vec3 = {b3.TransformPoint(transform_a_to_b, query[0]), b3.TransformPoint(transform_a_to_b, query[1]), b3.TransformPoint(transform_a_to_b, query[2])}

            tm: ^TriangleResult = &ghost.triangle_manifolds[k]
            tm.manifold = {}
            tm.manifold.points = raw_data(tm.points[:])
            collide_triangle(&tm.manifold, GHOST_TRIANGLE_POINT_CAPACITY, &triangle, ghost.speculative)
            tm.manifold.triangleIndex = ghost.query_indices[k]
        }
    }
}

ghost_render :: proc(ctx: ^b3o.SampleContext) {
    scene: ^GhostScene = &ghost.scenes[ghost.scene_index]
    b3o.DrawTextLine(ctx, "%s", scene.name)
    draw_wrapped(ctx, "ghost: ", scene.ghost)
    draw_wrapped(ctx, "handling: ", scene.handling)
    b3o.DrawTextLine(ctx, "manifolds: %d", ghost.manifold_count)

    b3o.DrawGroundGrid(80)

    edge_colors: [EdgeType]b3o.Vec4 = {
        .Boundary = b3o.MakeColor(.Red),
        .Flat = b3o.MakeColor(.Gray),
        .Convex = b3o.MakeColor(.Orange),
        .Concave = b3o.MakeColor(.DodgerBlue),
    }
    face_colors: [2]b3o.Vec4 = {b3o.MakeColor(.DarkSlateGray), b3o.MakeColor(.DarkOliveGreen)}

    for i in 0 ..< ghost.mesh_count {
        mesh: ^MeshView = &ghost.meshes[i]
        v: ^[GHOST_MAX_VERTICES]b3.Vec3 = &mesh.source.vertices
        idx: ^[GHOST_MAX_INDICES]i32 = &mesh.source.indices
        triangle_count: int = mesh.source.index_count / 3

        for t in 0 ..< triangle_count {
            a: b3.Vec3 = v[idx[3 * t]]
            b: b3.Vec3 = v[idx[3 * t + 1]]
            c: b3.Vec3 = v[idx[3 * t + 2]]
            b3o.DrawTriangle(b3.WorldTransform_identity, a, b, c, face_colors[i & 1])

            corners: [3]b3.Vec3 = {a, b, c}
            for k in 0 ..< 3 {
                b3o.DrawLine(corners[k], corners[k + 1 if k < 2 else 0], edge_colors[mesh.edge_types[3 * t + k]])
            }
        }
    }

    if ghost.draw_triangle_indices {
        multiple_meshes: bool = ghost.mesh_count > 1
        for i in 0 ..< ghost.mesh_count {
            mesh: ^MeshView = &ghost.meshes[i]
            for t in 0 ..< mesh.triangle_center_count {
                if multiple_meshes {
                    b3o.DrawString3D(mesh.triangle_centers[t], b3o.MakeColor(.LightGray), "m%d t%d", i, t)
                } else {
                    b3o.DrawString3D(mesh.triangle_centers[t], b3o.MakeColor(.LightGray), "t%d", t)
                }
            }
        }
    }

    if ghost.draw_vertex_indices {
        multiple_meshes: bool = ghost.mesh_count > 1
        for i in 0 ..< ghost.mesh_count {
            // Welded engine vertices, which differ from the source vertices
            data: ^b3.MeshData = ghost.meshes[i].data
            vertices: [^]b3.Vec3 = b3.GetMeshVertices(data)
            for v in 0 ..< int(data.vertexCount) {
                if multiple_meshes {
                    b3o.DrawString3D(vertices[v], b3o.MakeColor(.Aquamarine), "m%d v%d", i, v)
                } else {
                    b3o.DrawString3D(vertices[v], b3o.MakeColor(.Aquamarine), "v%d", v)
                }
            }
        }
    }

    draw_shape(ghost.transform)

    length: f32 = 0.3 * b3.GetLengthUnitsPerMeter()
    for i in 0 ..< ghost.manifold_count {
        offset: b3.Vec3 = {0, 0.01 * f32(i), 0}
        manifold: ^b3.Manifold = &ghost.manifolds[i]
        for j in 0 ..< int(manifold.pointCount) {
            mp: ^b3.ManifoldPoint = &manifold.points[j]
            if mp.separation > 0.01 * ghost.cull_distance { continue }

            point: b3.Vec3 = mp.anchorA + offset
            color: b3o.Vec4 = b3o.MakeColor(.White) if mp.separation > 0 else b3o.MakeColor(.Yellow)
            b3o.DrawArrow(point, point + length * manifold.normal, color)
            b3o.DrawPoint(point, 8, color)
            b3o.DrawString3D(point, b3o.MakeColor(.White), "  %.1f mm", 1000 * mp.separation)
        }

        b3o.DrawTextLine(ctx, "  mesh %d normal (%.3f %.3f %.3f) points %d", ghost.manifold_mesh[i], manifold.normal.x, manifold.normal.y, manifold.normal.z, manifold.pointCount)
    }

    if ghost.draw_triangle_manifolds {
        feature_names: [9]string = {"none", "tri face", "hull face", "edge1", "edge2", "edge3", "vertex1", "vertex2", "vertex3"}
        rotation: b3.Matrix3 = b3.MakeMatrixFromQuat(ghost.transform.q)

        for i in 0 ..< ghost.triangle_manifold_count {
            manifold: ^b3.LocalManifold = &ghost.triangle_manifolds[i].manifold
            if manifold.pointCount == 0 { continue }

            normal: b3.Vec3 = b3.MulMV(rotation, manifold.normal)
            for j in 0 ..< int(manifold.pointCount) {
                point: b3.Vec3 = b3.TransformWorldPoint(ghost.transform, manifold.points[j].point)
                b3o.DrawArrow(point, point + 0.5 * length * normal, b3o.MakeColor(.Orange))
            }

            point: b3.Vec3 = b3.TransformWorldPoint(ghost.transform, manifold.points[0].point)
            b3o.DrawString3D(point + 0.5 * length * normal, b3o.MakeColor(.Orange), " t%d %s", manifold.triangleIndex, feature_names[int(manifold.feature)])
        }
    }

    b3o.DrawAxes(b3.WorldTransform_identity, 0.25)
}

ghost_controls :: proc(ctx: ^b3o.SampleContext) {
    names: [GHOST_MAX_SCENES]string
    count: int = min(len(ghost.scenes), GHOST_MAX_SCENES)
    for i in 0 ..< count {
        names[i] = ghost.scenes[i].name
    }

    index: i32 = i32(ghost.scene_index)
    if b3o.UiCombo(ctx.ui, "Scene", &index, names[:count]) {
        load_scene(int(index))
    }

    b3o.UiCheckbox(ctx.ui, "Ghost Handling", &ghost.handle_ghosts)
    b3o.UiCheckbox(ctx.ui, "Speculative", &ghost.speculative)
    b3o.UiCheckbox(ctx.ui, "Triangle Manifolds", &ghost.draw_triangle_manifolds)
    b3o.UiCheckbox(ctx.ui, "Triangle Indices", &ghost.draw_triangle_indices)
    b3o.UiCheckbox(ctx.ui, "Vertex Indices", &ghost.draw_vertex_indices)
    b3o.UiSlider(ctx.ui, "Cull Distance (cm)", &ghost.cull_distance, 0, 200)
    if b3o.UiButton(ctx.ui, "Reset Pose") {
        reset_pose()
    }

    gizmo_controls(ctx)

    b3o.UiText(ctx.ui, {255, 0, 0, 255}, "boundary")
    b3o.UiText(ctx.ui, {128, 128, 128, 255}, "flat")
    b3o.UiText(ctx.ui, {255, 166, 0, 255}, "convex")
    b3o.UiText(ctx.ui, {31, 143, 255, 255}, "concave")
}

// ------------------------------------------------------------------------------------------------
// Mesh builders
// ------------------------------------------------------------------------------------------------

// Two triangles sharing the edge x = 0, optionally folded along it
build_ghost_fold :: proc(mesh: ^GhostMesh, crest_height: f32, side_height: f32) {
    w: f32 = 2
    l: f32 = 2
    add_ghost_vertex(mesh, {0, crest_height, -w})
    add_ghost_vertex(mesh, {0, crest_height, w})
    add_ghost_vertex(mesh, {-l, side_height, 0})
    add_ghost_vertex(mesh, {l, side_height, 0})
    add_ghost_triangle(mesh, 0, 1, 2)
    add_ghost_triangle(mesh, 1, 0, 3)
}

build_ghost_flat :: proc(mesh: ^GhostMesh) {
    build_ghost_fold(mesh, 0, 0)
}

// 15 degree slopes
build_ghost_crest :: proc(mesh: ^GhostMesh) {
    build_ghost_fold(mesh, 2 * math.tan(f32(15) * b3.PI / 180), 0)
}

build_ghost_valley :: proc(mesh: ^GhostMesh) {
    build_ghost_fold(mesh, 0, 2 * math.tan(f32(15) * b3.PI / 180))
}

// Rotated so the box corner arrives in the middle of a wedge
build_ghost_fan :: proc(mesh: ^GhostMesh) {
    add_ghost_vertex(mesh, b3.Vec3_zero)
    for i in 0 ..< 6 {
        angle: f32 = (f32(i) + 0.5) * b3.PI / 3
        add_ghost_vertex(mesh, {2 * math.cos(angle), 0, 2 * math.sin(angle)})
    }

    for i in 0 ..< 6 {
        add_ghost_triangle(mesh, 0, 1 + i, 1 + (i + 1) % 6)
    }
}

// The right side is split at a vertex in the middle of the left triangle edge
build_ghost_t_junction :: proc(mesh: ^GhostMesh) {
    add_ghost_vertex(mesh, {0, 0, -2})
    add_ghost_vertex(mesh, {0, 0, 2})
    add_ghost_vertex(mesh, {-2, 0, 0})
    add_ghost_vertex(mesh, {2, 0, 0})
    add_ghost_vertex(mesh, b3.Vec3_zero)
    add_ghost_triangle(mesh, 0, 1, 2)
    add_ghost_triangle(mesh, 4, 1, 3)
    add_ghost_triangle(mesh, 0, 4, 3)
}

// A 90 degree convex ridge along z, two cells along the ridge
build_ghost_ridge :: proc(mesh: ^GhostMesh) {
    profile: [3][2]f32 = {{-1.5, -1.5}, {0, 0}, {1.5, -1.5}}
    facings: [2]b3.Vec3 = {{-1, 1, 0}, {1, 1, 0}}
    for k in 0 ..< 3 {
        for i in 0 ..< 3 {
            add_ghost_vertex(mesh, {profile[i][0], profile[i][1], -1 + f32(k)})
        }
    }

    for k in 0 ..< 2 {
        for i in 0 ..< 2 {
            a: int = 3 * k + i
            b: int = a + 1
            c: int = a + 4
            d: int = a + 3
            add_ghost_triangle(mesh, a, b, c, facings[i])
            add_ghost_triangle(mesh, a, c, d, facings[i])
        }
    }
}

// A welded strip with an open boundary along x = 0, like a PEEL slab lying on other ground
build_ghost_strip :: proc(mesh: ^GhostMesh) {
    for row in 0 ..< 5 {
        for column in 0 ..< 3 {
            add_ghost_vertex(mesh, {0.5 * f32(column), 0, -1 + 0.5 * f32(row)})
        }
    }

    for row in 0 ..< 4 {
        for column in 0 ..< 2 {
            a: int = 3 * row + column
            b: int = a + 1
            c: int = a + 4
            d: int = a + 3
            if (row + column) & 1 != 0 {
                add_ghost_triangle(mesh, a, d, b)
                add_ghost_triangle(mesh, d, c, b)
            } else {
                add_ghost_triangle(mesh, a, d, c)
                add_ghost_triangle(mesh, c, b, a)
            }
        }
    }
}

// s&box units are inches. Beam top at y = 0 for x > 0, chamfer dropping 1 inch over 1.5 inch for x < 0, 8 inch cells along z with the chamfer
// quads split like the s&box sample. A side depth in inches adds a vertical face below the chamfer, so the chamfer bottom edge is convex instead
// of a boundary.
build_chamfer_beam :: proc(mesh: ^GhostMesh, side_depth: f32) {
    inch: f32 = 0.0254
    has_side: bool = side_depth > 0
    row_size: int = 4 if has_side else 3
    for k in 0 ..= 4 {
        z: f32 = 4 * (-16 + 8 * f32(k)) * inch
        add_ghost_vertex(mesh, {-1.5 * inch, -1 * inch, z})
        add_ghost_vertex(mesh, {0, 0, z})
        add_ghost_vertex(mesh, {48 * inch, 0, z})
        if has_side {
            add_ghost_vertex(mesh, {-1.5 * inch, (-1 - side_depth) * inch, z})
        }
    }

    for k in 0 ..< 4 {
        low0: int = row_size * k
        top0: int = low0 + 1
        far0: int = low0 + 2
        low1: int = low0 + row_size
        top1: int = top0 + row_size
        far1: int = far0 + row_size
        add_ghost_triangle(mesh, low0, low1, top1)
        add_ghost_triangle(mesh, low0, top1, top0)
        add_ghost_triangle(mesh, top0, top1, far1)
        add_ghost_triangle(mesh, top0, far1, far0)

        if has_side {
            side0: int = low0 + 3
            side1: int = low1 + 3
            facing: b3.Vec3 = {-1, 0, 0}
            add_ghost_triangle(mesh, side0, side1, low1, facing)
            add_ghost_triangle(mesh, side0, low1, low0, facing)
        }
    }
}

build_ghost_chamfer :: proc(mesh: ^GhostMesh) {
    build_chamfer_beam(mesh, 0)
}

build_ghost_chamfer_extended :: proc(mesh: ^GhostMesh) {
    build_chamfer_beam(mesh, 6)
}

// A conveyor side rail running along x, from the Conveyor Circuit sample. The upper half of the inner wall facing -z and the 8 cm rail top meet
// at a convex edge, two cells along x so the vertex at x = 0 is interior. Quad diagonals alternate as in the conveyor mesh.
build_ghost_rail :: proc(mesh: ^GhostMesh) {
    section: [3][2]f32 = {{0, 0.175}, {0, 0.35}, {0.08, 0.35}}
    for row in 0 ..< 3 {
        for column in 0 ..< 3 {
            add_ghost_vertex(mesh, {-0.25 + 0.25 * f32(column), section[row][1], section[row][0]})
        }
    }

    facings: [2]b3.Vec3 = {{0, 0, -1}, b3.Vec3_axisY}
    for row in 0 ..< 2 {
        for column in 0 ..< 2 {
            a: int = 3 * row + column
            b: int = a + 1
            c: int = a + 4
            d: int = a + 3
            if (row + column) & 1 != 0 {
                add_ghost_triangle(mesh, a, d, b, facings[row])
                add_ghost_triangle(mesh, d, c, b, facings[row])
            } else {
                add_ghost_triangle(mesh, a, d, c, facings[row])
                add_ghost_triangle(mesh, c, b, a, facings[row])
            }
        }
    }
}

// A 35 degree ridge along x that runs into a wall rising toward x = 1, so the ridge end at the origin is a saddle vertex, convex across the ridge
// and concave along it. The ridge sags 4 mm toward x = -2.
build_ghost_saddle_ridge :: proc(mesh: ^GhostMesh) {
    xs: [3]f32 = {-2, 0, 1}
    crests: [3]f32 = {-0.004, 0, 0.3}
    sides: [3]f32 = {-0.7, -0.7, -0.4}
    for i in 0 ..< 3 {
        add_ghost_vertex(mesh, {xs[i], sides[i], -1})
        add_ghost_vertex(mesh, {xs[i], crests[i], 0})
        add_ghost_vertex(mesh, {xs[i], sides[i], 1})
    }

    for i in 0 ..< 2 {
        for k in 0 ..< 2 {
            a: int = 3 * i + k
            b: int = a + 1
            c: int = a + 3
            d: int = a + 4
            add_ghost_triangle(mesh, a, b, c)
            add_ghost_triangle(mesh, c, b, d)
        }
    }
}

// The ghost oracle wave, 3 m square with 25 cm cells
build_ghost_wave :: proc(mesh: ^GhostMesh) {
    data: ^b3.MeshData = shared.CreateOracleMesh(.Wave)
    vertices: [^]b3.Vec3 = b3.GetMeshVertices(data)
    triangles: [^]b3.MeshTriangle = b3.GetMeshTriangles(data)

    for i in 0 ..< int(data.vertexCount) {
        add_ghost_vertex(mesh, vertices[i])
    }
    for i in 0 ..< int(data.triangleCount) {
        mesh.indices[mesh.index_count] = triangles[i].index1
        mesh.indices[mesh.index_count + 1] = triangles[i].index2
        mesh.indices[mesh.index_count + 2] = triangles[i].index3
        mesh.index_count += 3
    }

    b3.DestroyMesh(data)
}

// A flat floor for x > 0 meeting a 10 degree ramp at the concave edge x = 0
build_ghost_ramp :: proc(mesh: ^GhostMesh) {
    add_ghost_vertex(mesh, {0, 0, -2})
    add_ghost_vertex(mesh, {0, 0, 2})
    add_ghost_vertex(mesh, {-2, 2 * math.tan(f32(10) * b3.PI / 180), 0})
    add_ghost_vertex(mesh, {2, 0, 0})
    add_ghost_triangle(mesh, 0, 1, 2)
    add_ghost_triangle(mesh, 1, 0, 3)
}

// A hub whose six spokes alternate 8 degree ridges and 32 degree gullies, so every fan triangle has a concave edge and the mesh flags the hub
// concave. Every spoke still runs downhill, so the hub is the closest point for a body resting on it.
build_ghost_saddle :: proc(mesh: ^GhostMesh) {
    radius: f32 = 1.5
    to_radians: f32 = b3.PI / 180
    hub_height: f32 = radius * math.tan(32 * to_radians)

    add_ghost_vertex(mesh, {0, hub_height, 0})
    for i in 0 ..< 6 {
        angle: f32 = f32(i) * b3.PI / 3
        drop: f32 = 32 if (i & 1) != 0 else 8
        add_ghost_vertex(mesh, {radius * math.cos(angle), hub_height - radius * math.tan(drop * to_radians), radius * math.sin(angle)})
    }

    for i in 0 ..< 6 {
        add_ghost_triangle(mesh, 0, 1 + i, 1 + (i + 1) % 6)
    }
}

// ------------------------------------------------------------------------------------------------
// Scenes of the hull and the sphere
// ------------------------------------------------------------------------------------------------

S_INCH :: f32(0.0254)

hull_ghost_scenes := [?]GhostScene{
    {
        "Flat edge, side face",
        "box 1 cm deep, leading face 5 mm past the shared edge, the right triangle picks the box side face",
        "flat edge, the hull face snaps to the triangle normal",
        build_ghost_flat,
        {0.5, 0.5, 0.5},
        {-0.495, 0.49, 0},
        {0, 0, 0},
        true,
    },
    {
        "Flat edge, corner",
        "box yawed 45 degrees, a corner 1 mm deep stops 1 mm short of the shared edge, edge pair normal",
        "flat edge, snap to the triangle face, which has no points here",
        build_ghost_flat,
        {0.5, 0.5, 0.5},
        {-0.708, 0.499, 0},
        {0, 45, 0},
        true,
    },
    {
        "Flat vertex",
        "the corner stops 3 mm short of the fan center, triangles ahead see the center vertex and the box side faces",
        "flat vertex and edges, snap",
        build_ghost_fan,
        {0.5, 0.5, 0.5},
        {-0.71, 0.499, 0},
        {0, 45, 0},
        true,
    },
    {
        "Convex edge",
        "box on the right slope tilted 8 degrees, the left triangle crest edge gives a normal past the right slope",
        "convex edge, the normal is outside the edge cone so the left triangle skips and the right one owns the contact",
        build_ghost_crest,
        {0.5, 0.5, 0.5},
        {0.57, 0.959, 0},
        {0, 0, -8},
        true,
    },
    {
        "Concave edge",
        "box on the left slope tilted 20 degrees, its corner in the fold, the right triangle picks the box side face",
        "concave edge, snap to the triangle face",
        build_ghost_valley,
        {0.5, 0.5, 0.5},
        {-0.3, 0.64, 0},
        {0, 0, -20},
        true,
    },
    {
        "Concave edge, deep",
        "box on the left slope tilted 18 degrees and 2 cm deep, the right triangle picks the box side face 11 mm deep",
        "concave edge, snap to the triangle face, which has no points here, so the left triangle owns the contact",
        build_ghost_valley,
        {0.5, 0.5, 0.5},
        {-0.314, 0.61, 0},
        {0, 0, -18},
        true,
    },
    {
        "Ridge, deep",
        "box corner jammed on a 90 degree ridge, the apex is 3 cm inside the box, 28 mm into the left slope and 34 mm into the right",
        "deep, the right triangle picks an edge pair, a convex skip that snaps when deep, and its face contact is empty. The left triangles snap to their own face, which pushes the box off the apex",
        build_ghost_ridge,
        {0.5, 0.5, 0.5},
        {-0.564, 0.579, -0.016},
        {-32, -20, 8},
        true,
    },
    {
        "T-junction",
        "a vertex in the middle of the left triangle edge, the left edge matches neither right edge so all three are boundary edges",
        "unsupported, the mesh must be welded. Boundary edges are 90 degree convex edges, so the T-junction vertex admits the box side face normal",
        build_ghost_t_junction,
        {0.5, 0.5, 0.5},
        {-0.708, 0.499, 0.3},
        {0, 45, 0},
        true,
    },
    {
        "Open boundary",
        "box hanging over the open edge of a welded strip, yawed 5 degrees and 1 cm deep, its leading face 5 mm past the row edge at the boundary vertex",
        "boundary edge, a 90 degree convex edge. The normal leans over the next row triangle at the boundary vertex, so it snaps to the triangle face",
        build_ghost_strip,
        {0.5, 0.5, 0.5},
        {-0.25, 0.49, 0.019},
        {0, 5, 0},
        true,
    },
    {
        "Chamfer",
        "none without handling, SAT picks the box bottom for the chamfer triangles, 0.07 inch deep",
        "causes the ghost, the deepest point is on a flat chamfer vertex or diagonal next to the convex top edge so the hull face snaps to the 34 degree chamfer normal (ghost plan step 2c)",
        build_ghost_chamfer,
        {16 * S_INCH, 36 * S_INCH, 16 * S_INCH},
        {4 * S_INCH, 36 * S_INCH - 0.073 * S_INCH, 3 * S_INCH},
        {0, 0, 0},
        false,
    },
    {
        "Chamfer extended",
        "the chamfer scene with 6 inches of vertical beam side below the chamfer, 0.07 inch deep",
        "the chamfer bottom edge is convex instead of a boundary",
        build_ghost_chamfer_extended,
        {16 * S_INCH, 36 * S_INCH, 16 * S_INCH},
        {4 * S_INCH, 36 * S_INCH - 0.073 * S_INCH, 3 * S_INCH},
        {0, 0, 0},
        false,
    },
    {
        "Rail edge",
        "box pitched 60 degrees across the rail, its face cuts the convex rail edge 7 cm past the x = 0 vertex, the real contact is edge on edge and perpendicular to the rail",
        "the edge pair is shallower than the hull face and the hull face normal crosses the rail edge, so SAT takes the edge pair. Without that the hull face is admitted at a rail edge vertex and leans 60 degrees along the rail.",
        build_ghost_rail,
        {0.4, 0.2, 0.4},
        {0.1, 0.77, -0.15},
        {-15, 0, 60},
        true,
    },
    {
        "Saddle ridge",
        "box resting flat on a ridge, its footprint covers the saddle where the ridge meets a wall, the saddle is 4 mm deep and the ridge under the box sags to 2 mm",
        "the deepest points within linear slop span the ridge edge, which admits the up normal. Taking only the deepest point picks the saddle vertex, whose cone rejects up, and snaps to the 35 degree slope",
        build_ghost_saddle_ridge,
        {0.46, 0.1, 0.5},
        {-0.44, 0.096, 0},
        {0, 0, 0},
        true,
    },
    {
        "Open boundary, snapped neighbors",
        "box rolled 44 degrees over the open edge of the strip, its low edge crosses the boundary 1.6 mm up. Its own triangle gives a face contact and the neighbor triangles pick a box side face",
        "the neighbors snap to the strip normal and join the face cluster with points 19 to 21 cm up the box side, so the cluster reduction keeps those over the touching point unless the deepest point is put back",
        build_ghost_strip,
        {0.145, 0.225, 0.155},
        {-0.071, 0.26, 0.023},
        {5, -23, 44},
        true,
    },
    {
        "Open boundary, rolled",
        "box rolled 40 degrees over the open edge of the strip, its low edge 4 mm from the boundary. The edge axis wins SAT by 0.1 mm but the box bottom face is kept for its points, leaning 12 degrees along the boundary edge",
        "the leaning face snaps to the strip normal, whose clip reaches 29 cm up the box face. A boundary edge has no neighbor, so the GJK contact at the edge replaces the snapped clip with one point and the edge normal",
        build_ghost_strip,
        {0.2, 0.1, 0.2},
        {0, 0.184, 0.25},
        {-15, 0, 40},
        true,
    },
    {
        "Rail end",
        "box rolled 30 degrees against the open end of the rail, its corner edge 4 mm from the wall end edge, SAT picks a box face whose normal is not perpendicular to that edge",
        "the face normal fails the edge test and snaps to the wall face, whose clip is empty beside the rail. A boundary edge has no neighbor to take the contact, so the GJK normal at the edge replaces it",
        build_ghost_rail,
        {0.2, 0.2, 0.2},
        {0.527, 0.3, 0},
        {0, 0, -30},
        true,
    },
    {
        "Wave, resting cull",
        "box on a wave resting within 1 degree of one triangle 12 mm away, the closest triangles are 7 mm away, tilted about 5 degrees and below the lowest box corner along the resting normal",
        "the closest triangles snap to their own faces. The resting cull only drops triangles farther than the resting contact, otherwise these drop and the only contact left is 5 mm too far",
        build_ghost_wave,
        {0.35, 0.17, 0.15},
        {0.532, 0.198, -1.175},
        {-3, 77, -6},
        true,
    },
}

// Sphere radius in the x extent
sphere_ghost_scenes := [?]GhostScene{
    {
        "Flat edge",
        "sphere 1 mm deep over the left triangle, 5 cm from the shared edge, the right triangle sees the edge and tilts its normal 5.7 degrees",
        "flat edge, the normal leans over the left triangle and a sphere off the face cannot snap, so the right triangle drops it",
        build_ghost_flat,
        {0.5, 0.5, 0.5},
        {0, 0.499, 0},
        {0, 0, 0},
        true,
    },
    {
        "Flat vertex",
        "sphere 1 mm deep, 5 cm from the fan center inside one wedge, the other triangles see the center vertex or a spoke and tilt their normals 5.7 degrees",
        "flat vertex and edges, the normal is not the face normal, so they drop it",
        build_ghost_fan,
        {0.5, 0.5, 0.5},
        {0, 0.499, 0},
        {0, 0, 0},
        true,
    },
    {
        "Convex edge",
        "sphere 1 mm deep on the right slope 5 cm below the crest, the left triangle sees the crest edge and gives a normal 5.7 degrees past the right slope",
        "convex edge, the normal is outside the edge cone so the left triangle skips and the right one owns the contact",
        build_ghost_crest,
        {0.5, 0.5, 0.5},
        {0.1774, 1.005, 0},
        {0, 0, 0},
        true,
    },
    {
        "Concave edge",
        "sphere 1 mm deep on the floor 10 cm from a 10 degree ramp, the ramp triangle sees the crease edge 9 mm away and tilts its normal 11.3 degrees away from the ramp",
        "concave edge, the normal is neither face normal so it snaps, and a sphere off the face cannot snap, so the ramp triangle drops it",
        build_ghost_ramp,
        {0.5, 0.5, 0.5},
        {0.1, 0.499, 0},
        {0, 0, 0},
        true,
    },
    {
        "Saddle vertex",
        "none, sphere 1 mm deep on the hub. The spokes alternate 8 degree ridges and 32 degree gullies, so every fan triangle has a concave edge, yet the hub is the closest point",
        "the edge tests of every triangle reject the vertical normal across its gully. The normal is in the hub fan cone, so every triangle keeps it",
        build_ghost_saddle,
        {0.5, 0.5, 0.5},
        {0, 1.4363, 0},
        {0, 0, 0},
        true,
    },
}
