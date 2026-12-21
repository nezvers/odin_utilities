// Port of box3d/samples/sample_continuous.cpp
package box3d_sample_continuous

import "core:math"
import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_continuous :: proc "contextless" () {
    b3o.RegisterSample({category = "Continuous", name = "Thin Wall", create = thin_wall_create})
    b3o.RegisterSample({category = "Continuous", name = "Bounce House", create = bounce_house_create, destroy = bounce_house_destroy})
    b3o.RegisterSample({category = "Continuous", name = "Spinning Stick", create = spinning_stick_create})
    b3o.RegisterSample({category = "Continuous", name = "Bullet vs Stack", create = bullet_stack_create, controls = bullet_stack_controls, keyboard = bullet_stack_keyboard})
    b3o.RegisterSample({category = "Continuous", name = "Needle Mesh", create = needle_mesh_create, render = needle_mesh_render, destroy = needle_mesh_destroy})
    b3o.RegisterSample({category = "Continuous", name = "Mesh Drop", create = mesh_drop_create, step = mesh_drop_step, render = mesh_drop_render, controls = mesh_drop_controls, destroy = mesh_drop_destroy})
    b3o.RegisterSample({category = "Continuous", name = "Rough Mesh Drop", create = rough_mesh_drop_create, step = mesh_drop_step, render = mesh_drop_render, controls = mesh_drop_controls, destroy = mesh_drop_destroy})
    b3o.RegisterSample({category = "Continuous", name = "Hump Mesh", create = hump_mesh_create, destroy = hump_mesh_destroy})
    b3o.RegisterSample({category = "Continuous", name = "Is Fast", create = is_fast_create})
    b3o.RegisterSample({category = "Continuous", name = "Stall", create = stall_create, controls = stall_controls, destroy = stall_destroy})
    b3o.RegisterSample({category = "Continuous", name = "Safety Factor", create = safety_factor_create, render = safety_factor_render, controls = safety_factor_controls})
}

// ------------------------------------------------------------------------------------------------
// Thin Wall
// ------------------------------------------------------------------------------------------------

thin_wall_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 30, {})
    }

    b3o.AddGroundBox(ctx, 40)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    body_def.position = {0, 10, 0}
    body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisX, 90 * b3.DEG_TO_RAD)
    wall_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    wall_box: b3.BoxHull = b3.MakeBoxHull(10, 0.1, 10)
    _ = b3.CreateHullShape(wall_id, shape_def, &wall_box.base)

    body_def.type = .dynamicBody
    body_def.rotation = b3.Quat_identity
    shape_def.baseMaterial.rollingResistance = 0.1

    body_def.position = {-5, 10, 20}
    body_def.linearVelocity = {0, 0, -180}
    body_def.angularVelocity = {20, 0, 0}
    sphere_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    sphere: b3.Sphere = {b3.Vec3_zero, 0.1}
    _ = b3.CreateSphereShape(sphere_body_id, shape_def, sphere)

    body_def.position = {0, 10, 20}
    body_def.linearVelocity = {0, 0, -180}
    body_def.angularVelocity = {20, -5, 0}
    capsule_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    capsule: b3.Capsule = {{-0.3, 0, 0}, {0.3, 0, 0}, 0.1}
    _ = b3.CreateCapsuleShape(capsule_body_id, shape_def, capsule)

    body_def.position = {5, 10, 20}
    body_def.linearVelocity = {0, 0, -180}
    body_def.angularVelocity = {20, 5, 0}
    box_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    box: b3.BoxHull = b3.MakeBoxHull(0.4, 0.1, 0.1)
    _ = b3.CreateHullShape(box_body_id, shape_def, &box.base)
}

// ------------------------------------------------------------------------------------------------
// Bounce House
// ------------------------------------------------------------------------------------------------

@(private = "file")
bounce_house_dummy_mesh: ^b3.MeshData

bounce_house_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 45, 50, {})
    }

    b3o.AddGroundBox(ctx, 10)

    body_def: b3.BodyDef = b3.DefaultBodyDef()

    body_def.position = {0, -1, 0}
    ground_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    {
        transform: b3.Transform = {{10, 5, 0}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(0.1, 5, 10, transform)
        _ = b3.CreateHullShape(ground_body_id, shape_def, &wall_box.base)
    }

    {
        transform: b3.Transform = {{-10, 5, 0}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(0.1, 5, 10, transform)
        _ = b3.CreateHullShape(ground_body_id, shape_def, &wall_box.base)
    }

    {
        transform: b3.Transform = {{0, 5, -10}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(10, 5, 0.1, transform)
        _ = b3.CreateHullShape(ground_body_id, shape_def, &wall_box.base)
    }

    {
        transform: b3.Transform = {{0, 5, 10}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(10, 5, 0.1, transform)
        _ = b3.CreateHullShape(ground_body_id, shape_def, &wall_box.base)
    }

    body_def.type = .dynamicBody
    body_def.gravityScale = 0
    body_def.position = {-8, 4, 0}
    body_def.linearVelocity = {120, 0, 120}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
    shape_def.baseMaterial.friction = 0
    shape_def.baseMaterial.restitution = 1
    _ = b3.CreateSphereShape(body_id, shape_def, sphere)

    // This mesh tries to collide with the hulls. Not a good setup. (The C++ creates it and never attaches it.)
    bounce_house_dummy_mesh = b3.CreateBoxMesh(b3.Vec3_zero, {0.8, 0.4, 0.4}, true)
}

bounce_house_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(bounce_house_dummy_mesh)
    bounce_house_dummy_mesh = nil
}

// ------------------------------------------------------------------------------------------------
// Spinning Stick
// ------------------------------------------------------------------------------------------------

spinning_stick_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 20, {0, 2, 0})
    }

    b3o.AddGroundBox(ctx, 10)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, 0.5, 0}
    wall_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    wall_box: b3.BoxHull = b3.MakeBoxHull(0.125, 0.5, 10)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(wall_body_id, shape_def, &wall_box.base)

    body_def.type = .dynamicBody
    body_def.position = {0, 20, 0.5}
    body_def.linearVelocity = {0, -100, 0}
    range: b3.Vec3 = {50, 50, 50}
    omega: b3.Vec3 = b3o.RandomVec3(-range, range)
    body_def.angularVelocity = omega
    // not ported: the printf of the random angular velocity (a console line)
    stick_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    stick_box: b3.BoxHull = b3.MakeBoxHull(2, 0.1, 0.1)
    shape_def.baseMaterial.rollingResistance = 0.1
    _ = b3.CreateHullShape(stick_body_id, shape_def, &stick_box.base)
}

// ------------------------------------------------------------------------------------------------
// Bullet vs Stack: this tests bullets and chain reactions
// ------------------------------------------------------------------------------------------------

@(private = "file")
bullet_stack_bullet_id: b3.BodyId

bullet_stack_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 15, 20, 30, {0, 2, 0})
    }

    b3o.AddGroundBox(ctx, 50)

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, -1, 0}
        ground_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        transform: b3.Transform = {{-1, 5, 0}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(0.1, 5, 10, transform)
        _ = b3.CreateHullShape(ground_body_id, shape_def, &wall_box.base)
    }

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.5, 0.5)
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    for row in 0 ..< 10 {
        body_def.position = {0, 0.5 + 1.1 * f32(row), 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }

    bullet_stack_bullet_id = b3.nullBodyId
}

@(private = "file")
bullet_stack_launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(bullet_stack_bullet_id) {
        b3.DestroyBody(bullet_stack_bullet_id)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.isBullet = true
    body_def.position = {20.5, 5.5, 0}
    body_def.linearVelocity = {-500, 0, 0}
    bullet_stack_bullet_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.density *= 10
    sphere: b3.Sphere = {b3.Vec3_zero, 0.25}
    _ = b3.CreateSphereShape(bullet_stack_bullet_id, shape_def, sphere)
}

bullet_stack_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .L {
        bullet_stack_launch(ctx)
    }
}

bullet_stack_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiButton(ctx.ui, "Launch") {
        bullet_stack_launch(ctx)
    }
}

// ------------------------------------------------------------------------------------------------
// Needle Mesh
// ------------------------------------------------------------------------------------------------

NEEDLE_SLICES :: 8

@(private = "file")
needle_meshes: [4]^b3.MeshData

@(private = "file")
needle_create :: proc(height: f32, radius: f32, center: b3.Vec3, slices: i32) -> ^b3.MeshData {
    // Vertices
    vertices: [NEEDLE_SLICES + 1]b3.Vec3
    vertex_count: i32 = slices + 1
    assert(vertex_count <= len(vertices))

    alpha: f32 = 0
    delta_alpha: f32 = 2 * b3.PI / f32(slices)

    vertices[0] = b3.Vec3{0, height, 0} + center
    for index in 1 ..< vertex_count {
        cs: b3.CosSin = b3.ComputeCosSin(alpha)
        vertices[index] = b3.Vec3{radius * cs.cosine, 0, radius * cs.sine} + center
        alpha += delta_alpha
    }

    // Indices
    triangle_count: i32 = slices
    index_base: [3 * NEEDLE_SLICES]i32

    index1: i32 = vertex_count - 1
    for index in 0 ..< triangle_count {
        index2: i32 = index + 1
        index_base[3 * index + 0] = 0
        index_base[3 * index + 1] = index2
        index_base[3 * index + 2] = index1
        index1 = index2
    }

    def: b3.MeshDef
    def.vertexCount = vertex_count
    def.vertices = raw_data(vertices[:])
    def.triangleCount = triangle_count
    def.indices = raw_data(index_base[:])
    def.useMedianSplit = true

    // the mesh copies the data
    return b3.CreateMesh(def, nil, 0)
}

needle_mesh_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 4, {0, 1.2, 0})
    }

    slices: i32 = NEEDLE_SLICES
    needle_meshes[0] = needle_create(0.99, 0.1, {0.2, 0, 0.2}, slices)
    needle_meshes[1] = needle_create(1.01, 0.1, {0.2, 0, -0.2}, slices)
    needle_meshes[2] = needle_create(0.98, 0.1, {-0.2, 0, -0.2}, slices)
    needle_meshes[3] = needle_create(1.02, 0.1, {-0.2, 0, 0.2}, slices)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    for mesh in needle_meshes {
        _ = b3.CreateMeshShape(ground_body_id, shape_def, mesh, b3.Vec3_one)
    }

    body_def.type = .dynamicBody
    body_def.position = {0, 5, 0}
    body_def.linearVelocity = {0, -10, 0}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    box: b3.BoxHull = b3.MakeBoxHull(0.3, 0.01, 0.3)
    _ = b3.CreateHullShape(body_id, shape_def, &box.base)
}

needle_mesh_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawGroundGrid(10)
}

needle_mesh_destroy :: proc(ctx: ^b3o.SampleContext) {
    for i := len(needle_meshes) - 1; i >= 0; i -= 1 {
        b3.DestroyMesh(needle_meshes[i])
        needle_meshes[i] = nil
    }
}

// ------------------------------------------------------------------------------------------------
// Mesh Drop (and Rough Mesh Drop): the rough wave has bumps smaller than the bodies, so a mesh contact reaches the manifold cap
// ------------------------------------------------------------------------------------------------

@(private = "file") md_settings: shared.MeshDropSettings
@(private = "file") md_depth: shared.MeshDropDepth
@(private = "file") md_ground_mesh: ^b3.MeshData
@(private = "file") md_ground_id: b3.BodyId
@(private = "file") md_cylinder: ^b3.HullData
@(private = "file") md_bodies: [shared.MESH_DROP_BODY_COUNT]b3.BodyId
@(private = "file") md_seed: u32
@(private = "file") md_run_count: i32
@(private = "file") md_failure: bool
@(private = "file") md_auto_generate: bool
@(private = "file") md_replay_seed: i32
@(private = "file") md_solo: [2]i32
@(private = "file") md_last_step_count: int
@(private = "file") md_amplitude_dirty: bool
@(private = "file") md_failure_text: [2]i32

rough_mesh_drop_create :: proc(ctx: ^b3o.SampleContext) {
    mesh_drop_create_with(ctx, true)
}

mesh_drop_create :: proc(ctx: ^b3o.SampleContext) {
    mesh_drop_create_with(ctx, false)
}

@(private = "file")
mesh_drop_create_with :: proc(ctx: ^b3o.SampleContext, rough: bool) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 12 if rough else 20, {})
        ctx.debug_draw.forceScale = 0.1
    }

    md_settings = shared.GetDefaultMeshDropSettings()
    md_settings.rough = rough
    md_settings.amplitude = shared.GetMeshDropDefaultAmplitude(rough)
    md_ground_id = b3.nullBodyId
    md_ground_mesh = nil
    md_replay_seed = 0
    md_solo = {-1, -1}
    md_amplitude_dirty = false
    md_failure_text = {-1, -1}
    mesh_drop_create_ground(ctx)

    for i in 0 ..< shared.MESH_DROP_BODY_COUNT {
        md_bodies[i] = b3.nullBodyId
    }

    md_cylinder = shared.CreateMeshDropCylinder()
    md_seed = 0
    md_run_count = 0
    md_failure = false
    md_auto_generate = false
    // m_stepWhilePaused of the C++ is never read
    md_last_step_count = ctx.step_count

    mesh_drop_generate(ctx)
}

mesh_drop_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyHull(md_cylinder)
    b3.DestroyMesh(md_ground_mesh)
    md_cylinder = nil
    md_ground_mesh = nil
    // the scale of the force arrows belongs to this sample only
    ctx.debug_draw.forceScale = 1
}

@(private = "file")
mesh_drop_create_ground :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(md_ground_id) {
        b3.DestroyBody(md_ground_id)
        md_ground_id = b3.nullBodyId
    }

    if md_ground_mesh != nil {
        b3.DestroyMesh(md_ground_mesh)
        md_ground_mesh = nil
    }

    md_ground_mesh = shared.CreateMeshDropMesh(md_settings)
    md_ground_id = shared.CreateMeshDropGround(ctx.world, md_ground_mesh, md_settings)
}

@(private = "file")
mesh_drop_generate :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< shared.MESH_DROP_BODY_COUNT {
        if b3.IS_NULL(md_bodies[i]) {
            continue
        }

        b3.DestroyBody(md_bodies[i])
        md_bodies[i] = b3.nullBodyId
    }

    // A non-zero seed replays a generation reported by the mesh_soak tool
    md_seed = u32(md_replay_seed) if md_replay_seed != 0 else u32(b3.GetTicks())

    md_run_count += 1
    ctx.step_count = 0
    md_last_step_count = 0

    settings: shared.MeshDropSettings = md_settings
    if md_solo[0] >= 0 && md_solo[1] >= 0 {
        settings.soloIndex = shared.MESH_DROP_GRID_COUNT * md_solo[0] + md_solo[1]
    }

    shared.CreateMeshDropBodies(ctx.world, settings, md_seed, md_cylinder, md_bodies[:])
    shared.ResetMeshDropDepth(&md_depth, settings, md_cylinder)
}

mesh_drop_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui

    shape_type: i32 = i32(md_settings.shape)
    if b3o.UiCombo(ui, "Type", &shape_type, shared.MESH_DROP_SHAPE_NAMES[:]) {
        ctx.step_count = 0
        md_settings.shape = shared.MeshDropShape(shape_type)
        mesh_drop_generate(ctx)
    }

    if b3o.UiCheckbox(ui, "Rough", &md_settings.rough) {
        md_settings.amplitude = shared.GetMeshDropDefaultAmplitude(md_settings.rough)
        mesh_drop_create_ground(ctx)
        mesh_drop_generate(ctx)
    }

    // The rough mesh is slow to build, so wait for the slider to settle (the C++ waits for IsItemDeactivatedAfterEdit)
    max_amplitude: f32 = 0.05 if md_settings.rough else 1
    amplitude_changed: bool = b3o.UiSlider(ui, "Amplitude", &md_settings.amplitude, 0, max_amplitude)
    if amplitude_changed {
        md_amplitude_dirty = true
    }
    if md_amplitude_dirty && (!md_settings.rough || !ctx.input.mouse_down[.LEFT]) {
        md_amplitude_dirty = false
        mesh_drop_create_ground(ctx)
        mesh_drop_generate(ctx)
    }

    if b3o.UiCheckbox(ui, "Collide", &md_settings.collide) {
        mesh_drop_generate(ctx)
    }

    // not ported: the input field of the seed takes digits; here steps of one (the field of a replay seed from the soak tool)
    _ = b3o.UiInputInt(ui, "Seed", &md_replay_seed, 1)

    // Drop only the body at these indices, -1 for all
    solo_changed: bool = b3o.UiInputInt(ui, "Solo row", &md_solo[0], 1)
    solo_changed = b3o.UiInputInt(ui, "Solo column", &md_solo[1], 1) || solo_changed
    if solo_changed {
        md_solo[0] = clamp(md_solo[0], -1, shared.MESH_DROP_GRID_COUNT - 1)
        md_solo[1] = clamp(md_solo[1], -1, shared.MESH_DROP_GRID_COUNT - 1)
    }

    if b3o.UiButton(ui, "Generate") {
        mesh_drop_generate(ctx)
    }

    if b3o.UiButton(ui, "Auto Generate") {
        md_auto_generate = !md_auto_generate
        ctx.step_count = 0
    }
}

// Sample::Step() of the base is the host's: remember the step count before it
mesh_drop_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    md_last_step_count = ctx.step_count
}

mesh_drop_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.step_count != md_last_step_count {
        shared.UpdateMeshDropDepth(ctx.world, &md_depth)
    }

    {
        origin, direction := b3o.CameraPickRay(&ctx.camera, ctx.input.mouse)
        result: b3.RayResult = b3.World_CastRayClosest(ctx.world, origin, direction * 2000, b3.DefaultQueryFilter())

        if result.hit {
            body_id: b3.BodyId = b3.Shape_GetBody(result.shapeId)
            index: i32 = shared.GetMeshDropBodyIndex(b3.Body_GetUserData(body_id))
            if index >= 0 {
                b3o.DrawTextLine(ctx, "indices: (%d, %d)", index / shared.MESH_DROP_GRID_COUNT, index % shared.MESH_DROP_GRID_COUNT)
            }
        }
    }

    b3o.DrawTextLine(ctx, "seed %d", md_seed)

    // The last bucket is the cap, so it holds every contact that was reduced
    counters: b3.Counters = b3.World_GetCounters(ctx.world)
    contact_count: i32 = 0
    for i in 0 ..< b3.MAX_MANIFOLDS {
        contact_count += counters.manifoldCounts[i]
    }
    b3o.DrawTextLine(ctx, "contacts at the manifold cap: %d of %d", counters.manifoldCounts[b3.MAX_MANIFOLDS - 1], contact_count)

    if md_depth.maxIndex >= 0 {
        index: i32 = md_depth.maxIndex
        b3o.DrawTextLine(ctx, "deepest: (%d, %d) %.1f slop at step %d", index / shared.MESH_DROP_GRID_COUNT, index % shared.MESH_DROP_GRID_COUNT, md_depth.maxDepth / b3.LINEAR_SLOP(), md_depth.maxStep)
    }

    tunnel_height: f32 = shared.GetMeshDropTunnelHeight()
    for i in 0 ..< shared.MESH_DROP_BODY_COUNT {
        if md_failure {
            break
        }
        body_id: b3.BodyId = md_bodies[i]
        if b3.IS_NULL(body_id) {
            continue
        }

        mass_center: b3.Pos = b3.Body_GetWorldCenter(body_id)
        if mass_center.y < tunnel_height {
            // the C++ prints the indices and position to the console; the text line stays on screen
            md_failure_text = {i32(i) / shared.MESH_DROP_GRID_COUNT, i32(i) % shared.MESH_DROP_GRID_COUNT}
            ctx.pause = true
            md_failure = true
            md_auto_generate = false
        }
    }
    if md_failure_text[0] >= 0 {
        b3o.DrawTextLine(ctx, "tunneled: (%d, %d)", md_failure_text[0], md_failure_text[1])
    }

    if md_auto_generate {
        body_events: b3.BodyEvents = b3.World_GetBodyEvents(ctx.world)
        if body_events.moveCount == 0 {
            mesh_drop_generate(ctx)
        }

        time_step: f32 = 0
        if !ctx.pause || ctx.single_step > 0 {
            time_step = 1 / ctx.hertz if ctx.hertz > 0 else 0
            ctx.single_step = max(0, ctx.single_step - 1)
        }

        // Many steps
        if time_step > 0 {
            n: int = 20
            for _ in 0 ..< n {
                b3.World_Step(ctx.world, time_step, ctx.sub_steps)
                shared.UpdateMeshDropDepth(ctx.world, &md_depth)
            }

            ctx.step_count += n
        }

        if i32(ctx.step_count) > shared.GetMeshDropStepLimit(md_settings.shape) {
            ctx.pause = true
            md_failure = true
            md_auto_generate = false
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Hump Mesh: clustering based on the manifold normal can lead to clipping and/or tunneling
// ------------------------------------------------------------------------------------------------

@(private = "file")
hump_mesh: ^b3.MeshData

@(private = "file")
hump_create :: proc(cell_width: f32) -> ^b3.MeshData {
    // Vertices
    vertices: [6]b3.Vec3

    index: int = 0
    x: f32 = -0.5 * cell_width
    for _ in 0 ..= 1 {
        z: f32 = -cell_width
        for iz in 0 ..= 2 {
            vertices[index] = {x, 0, z}
            if iz == 1 {
                vertices[index].y = 0.05 * cell_width
            }
            z += cell_width
            index += 1
        }
        x += cell_width
    }
    assert(index == 6)

    triangle_count: int = 4
    indices: [3 * 4]i32

    index = 0
    for ix in 0 ..< 1 {
        for iz in 0 ..< 2 {
            index1: i32 = i32(iz + 3 * ix)
            index2: i32 = index1 + 1
            index3: i32 = index2 + 3
            index4: i32 = index3 - 1

            assert(index1 < 6)
            assert(index2 < 6)
            assert(index3 < 6)
            assert(index4 < 6)

            indices[index + 0] = index1
            indices[index + 1] = index2
            indices[index + 2] = index3

            indices[index + 3] = index3
            indices[index + 4] = index4
            indices[index + 5] = index1

            index += 6
        }
    }
    assert(index == 3 * triangle_count)

    def: b3.MeshDef
    def.vertexCount = 6
    def.vertices = raw_data(vertices[:])
    def.triangleCount = 4
    def.indices = raw_data(indices[:])
    def.useMedianSplit = true
    def.identifyEdges = true

    return b3.CreateMesh(def, nil, 0)
}

hump_mesh_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 25, 10, {0, 1.2, 0})
    }

    b3o.AddGroundBox(ctx, 20)

    hump_mesh = hump_create(8)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateMeshShape(ground_body_id, shape_def, hump_mesh, b3.Vec3_one)

    body_def.type = .dynamicBody
    body_def.position = {0, 5, 0}
    body_def.linearVelocity = {0, -50, 0}
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 0.05, 1)
    _ = b3.CreateHullShape(body_id, shape_def, &box.base)
}

hump_mesh_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(hump_mesh)
    hump_mesh = nil
}

// ------------------------------------------------------------------------------------------------
// Is Fast
// ------------------------------------------------------------------------------------------------

is_fast_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 50, {0, 15, 0})
    }

    b3o.AddGroundBox(ctx, 40)

    box: b3.BoxHull = b3.MakeBoxHull(0.5, 10, 0.5)
    capsule: b3.Capsule = {{0, -9.5, 0}, {0, 9.5, 0}, 0.5}

    use_capsule: bool = false

    positions: [3]b3.Vec3 = {{-12, 20, 0}, {0, 20, 0}, {12, 20, 0}}
    spins: [3]b3.Vec3 = {{0, 0, 4}, {0, 4, 0}, {4, 0, 0}}
    for i in 0 ..< 3 {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = positions[i]
        body_def.gravityScale = 0
        body_def.angularVelocity = spins[i]
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        if use_capsule {
            _ = b3.CreateCapsuleShape(body_id, shape_def, capsule)
        } else {
            _ = b3.CreateHullShape(body_id, shape_def, &box.base)
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Stall: CCD versus a dense mesh can stall the solver. CCD does an AABB query so it considers along the sweep.
// ------------------------------------------------------------------------------------------------

@(private = "file") stall_mesh: ^b3.MeshData
@(private = "file") stall_bullet_id: b3.BodyId

stall_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 130, 15, 15, {0, 2, 0})
    }

    b3o.AddGroundBox(ctx, 500)

    stall_bullet_id = b3.nullBodyId

    {
        stall_mesh = b3.CreateTorusMesh(200, 200, 2, 1)
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.name = "torus"
        body_def.position.y = 2
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateMeshShape(body_id, shape_def, stall_mesh, b3.Vec3_one)
    }

    stall_launch(ctx)
}

@(private = "file")
stall_launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(stall_bullet_id) {
        b3.DestroyBody(stall_bullet_id)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.isBullet = true
    body_def.name = "rock"
    body_def.position = {0, 1, -10}
    // This exceeds the default maximum speed.
    body_def.linearVelocity = {0, 0, 600}
    body_def.angularVelocity = {0, 0, 20}
    stall_bullet_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    rock: ^b3.HullData = b3.CreateRock(0.25)
    _ = b3.CreateHullShape(stall_bullet_id, shape_def, rock)
    b3.DestroyHull(rock)
}

stall_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiButton(ctx.ui, "Launch") {
        stall_launch(ctx)
    }
}

stall_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(stall_mesh)
    stall_mesh = nil
}

// ------------------------------------------------------------------------------------------------
// Safety Factor: adjusting the CCD safety factor can engage continuous collision at lower speeds to avoid the slight overlap that happens
// with discrete collision detection. Run it paused (P), restart (R) or press Drop, then single step (.), and look at the metrics.
// ------------------------------------------------------------------------------------------------

@(private = "file") safety_body_id: b3.BodyId
@(private = "file") safety_extent: f32
@(private = "file") safety_height: f32
@(private = "file") safety_factor: f32
@(private = "file") safety_overlap: f32

safety_factor_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 3, 8, {0, 1, 0})
    }

    b3o.AddGroundBox(ctx, 20)

    safety_body_id = b3.nullBodyId
    safety_extent = 0.5
    safety_height = 0.3
    safety_factor = 0.1
    safety_overlap = 0

    safety_launch(ctx)
}

@(private = "file")
safety_launch :: proc(ctx: ^b3o.SampleContext) {
    if b3.IS_NON_NULL(safety_body_id) {
        b3.DestroyBody(safety_body_id)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = {0, safety_height + safety_extent, 0}
    body_def.safetyFactor = safety_factor
    safety_body_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(safety_extent, safety_extent, safety_extent)
    _ = b3.CreateHullShape(safety_body_id, shape_def, &box.base)

    safety_overlap = 0
}

safety_factor_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        // Contacts are computed at the beginning of the step, so the manifold holds the initial separation.
        data: b3.ContactData
        count: i32 = b3.Body_GetContactData(safety_body_id, &data, 1)
        if count == 1 {
            for i in 0 ..< data.manifoldCount {
                manifold: ^b3.Manifold = &data.manifolds[i]
                for j in 0 ..< manifold.pointCount {
                    safety_overlap = max(safety_overlap, -manifold.points[j].separation)
                }
            }
        }
    }

    // not ported: the dashed occlusion of the overlap line (it sits below the ground surface); drawn as a plain line
    b3o.DrawLineEx({-3, -safety_overlap, 0}, {3, -safety_overlap, 0}, b3o.MakeColor(.Red), 1.5)

    time_step: f32 = 1 / ctx.hertz if ctx.hertz > 0 else 0
    motion: f32 = time_step * b3.Length(b3.Body_GetLinearVelocity(safety_body_id))

    b3o.DrawTextLine(ctx, "actual movement = %.3f m", motion)
    b3o.DrawTextLine(ctx, "fast movement = %.3f m", safety_factor * safety_extent)
    b3o.DrawTextLine(ctx, "overlap = %.4f m", safety_overlap)
}

safety_factor_controls :: proc(ctx: ^b3o.SampleContext) {
    changed: bool = false

    changed = b3o.UiSlider(ctx.ui, "Height", &safety_height, 0, 2) || changed
    changed = b3o.UiSlider(ctx.ui, "Safety", &safety_factor, 0, 1) || changed

    if b3o.UiButton(ctx.ui, "Drop") || changed {
        safety_launch(ctx)
    }
}

_ :: math
