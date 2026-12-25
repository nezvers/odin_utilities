// Port of box3d/samples/sample_benchmark.cpp
//
// The scenes live in shared/benchmarks.odin; with BENCHMARK_DEBUG (the default, see there) they are the small debug sizes of the C++ benchmarks.
// not ported in this file: m_shadowSplitFar, GuiDraw forceScale, the step while paused flag
// of Explosion; the `#if 0` Large World class (a copy of Rain) is dead code in C++.
package box3d_sample_benchmark

import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"
import "core:slice"

@(init)
register_benchmark :: proc "contextless" () {
    b3o.RegisterSample({category = "Benchmark", name = "Large Pyramid", create = large_pyramid_create})
    b3o.RegisterSample({category = "Benchmark", name = "Wide Pyramid", create = wide_pyramid_create})
    b3o.RegisterSample({category = "Benchmark", name = "Many Pyramids", create = many_pyramids_create})
    b3o.RegisterSample({category = "Benchmark", name = "Rain", create = rain_create, step = rain_step, render = rain_render, destroy = rain_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Joint Grid", create = joint_grid_create, render = joint_grid_render})
    b3o.RegisterSample({category = "Benchmark", name = "Falling Boxes", create = falling_boxes_create})
    b3o.RegisterSample({category = "Benchmark", name = "Candy Cups", create = candy_cups_create, destroy = candy_cups_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Explosion", create = explosion_create, controls = explosion_controls, destroy = explosion_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Height Field", create = height_field_create, render = height_field_render, controls = height_field_controls, destroy = height_field_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Falling Trees", create = falling_trees_create, controls = falling_trees_controls, destroy = falling_trees_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Mesh Drop", create = mesh_drop_create, destroy = mesh_drop_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Village", create = village_create, step = village_step, render = village_render, controls = village_controls, destroy = village_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Sensor", create = sensor_create, render = sensor_render})
    b3o.RegisterSample({category = "Benchmark", name = "Washer", create = washer_create})
    b3o.RegisterSample({category = "Benchmark", name = "Large World", create = large_world_create, step = large_world_step})
    b3o.RegisterSample({category = "Benchmark", name = "Hull", create = hull_create, step = hull_step, render = hull_render, destroy = hull_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Chains", create = chains_create, step = chains_step, destroy = chains_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Destruction", create = destruction_create, render = destruction_render, destroy = destruction_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Junkyard", create = junkyard_create, step = junkyard_step})
    b3o.RegisterSample({category = "Benchmark", name = "Convex Pile", create = convex_pile_create})
    b3o.RegisterSample({category = "Benchmark", name = "Spinner", create = spinner_create, render = spinner_render, destroy = spinner_destroy})
    b3o.RegisterSample({category = "Benchmark", name = "Sleep", create = sleep_create, step = sleep_step})
    b3o.RegisterSample({category = "Benchmark", name = "Buoyancy", create = buoyancy_create, step = buoyancy_step, render = buoyancy_render})
    // BOX3D_INTERNAL_BENCHMARKS in C++; the GJK half works through the bindings, see shared/sat_benchmark.odin
    b3o.RegisterSample({category = "Benchmark", name = "SAT vs GJK", create = sat_create, step = sat_step, render = sat_render, controls = sat_controls, destroy = sat_destroy})
}

// ------------------------------------------------------------------------------------------------
// Large Pyramid, Wide Pyramid, Many Pyramids
// ------------------------------------------------------------------------------------------------

large_pyramid_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 40, -10, 110, {0, 40, 0})
    }
    shared.CreateLargePyramid(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

wide_pyramid_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 5, 80, {0, 18, 0})
    }
    shared.CreateWidePyramid(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

many_pyramids_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -10, 10, 120, {0, 5, 0})
    }
    shared.CreateManyPyramids(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

// ------------------------------------------------------------------------------------------------
// Rain
// ------------------------------------------------------------------------------------------------

rain_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 25, 10, 70, {})
        ctx.debug_draw.drawJoints = false
    }

    capacity: b3.Capacity
    shared.GetRainCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateRain(ctx.world)
}

rain_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyRain()
}

rain_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    shared.StepRain(ctx.world, ctx.step_count)
}

rain_render :: proc(ctx: ^b3o.SampleContext) {
    t: b3.Transform = {{0, 0.1, 0}, b3.Quat_identity}
    b3o.DrawAxes(b3.MakeWorldTransform(t), 2)
}

// ------------------------------------------------------------------------------------------------
// Joint Grid
// ------------------------------------------------------------------------------------------------

joint_grid_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -25, 25, 94, {30, -30, 30})
    }
    shared.CreateJointGrid(ctx.world)
}

joint_grid_render :: proc(ctx: ^b3o.SampleContext) {
    t: b3.Transform = {{0, 0.1, 0}, b3.Quat_identity}
    b3o.DrawAxes(b3.MakeWorldTransform(t), 4)
}

// ------------------------------------------------------------------------------------------------
// Falling Boxes
// ------------------------------------------------------------------------------------------------

falling_boxes_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 10, 80, {0, 20, 0})
    }

    b3o.AddGroundBox(ctx, 100)

    n: int = 4 if shared.BENCHMARK_DEBUG else 50
    a: f32 = 0.5

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeCubeHull(a)

    for i in 0 ..< n {
        for j in 0 ..< 8 {
            for k in 0 ..< 8 {
                body_def.position = {-16 * a + 4 * a * f32(j), 4 * a * f32(i) + 5 * a, -16 * a + 4 * a * f32(k)}
                body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                _ = b3.CreateHullShape(body_id, shape_def, &box.base)
            }
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Candy Cups
// ------------------------------------------------------------------------------------------------

@(private = "file")
candy_convex: ^b3.HullData

candy_cups_create :: proc(ctx: ^b3o.SampleContext) {
    candy_convex = nil

    if !ctx.restart {
        radius: f32 = 20 if shared.BENCHMARK_DEBUG else 70
        b3o.SetView(ctx, 45, 20, radius, {})
    }

    b3o.AddGroundBox(ctx, 60)

    n: int = 4 if shared.BENCHMARK_DEBUG else 16
    m: int = 4 if shared.BENCHMARK_DEBUG else 16

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    candy_convex = candy_create_convex(0.6, 0, 0.95, 1)
    for i in 0 ..< n {
        for j in 0 ..< m {
            for k in 0 ..< m {
                body_def.position = {-10 + 2.5 * f32(j), 1 * f32(i), -10 + 2.5 * f32(k)}
                body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                _ = b3.CreateHullShape(body_id, shape_def, candy_convex)
            }
        }
    }
}

candy_cups_destroy :: proc(ctx: ^b3o.SampleContext) {
    if candy_convex != nil { b3.DestroyHull(candy_convex) }
    candy_convex = nil
}

@(private = "file")
candy_create_convex :: proc(radius1: f32, height1: f32, radius2: f32, height2: f32) -> ^b3.HullData {
    SIDE_COUNT :: 8
    delta_alpha: f32 = 2 * b3.PI / SIDE_COUNT

    vertex_count: i32 = 2 * SIDE_COUNT
    vertex_base: [2 * SIDE_COUNT]b3.Vec3

    alpha: f32 = 0
    for side_index in 0 ..< SIDE_COUNT {
        cs: b3.CosSin = b3.ComputeCosSin(alpha)

        x1: f32 = radius1 * cs.cosine
        z1: f32 = radius1 * cs.sine
        x2: f32 = radius2 * cs.cosine
        z2: f32 = radius2 * cs.sine

        vertex_base[2 * side_index + 0] = {x1, height1, z1}
        vertex_base[2 * side_index + 1] = {x2, height2, z2}
        alpha += delta_alpha
    }

    return b3.CreateHull(raw_data(vertex_base[:]), vertex_count, vertex_count)
}

// ------------------------------------------------------------------------------------------------
// Explosion
// ------------------------------------------------------------------------------------------------

@(private = "file")
explosion_grid_mesh: ^b3.MeshData
@(private = "file")
explosion_cylinder: ^b3.HullData
@(private = "file")
explosion_impulse: f32

explosion_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        radius: f32 = 15 if shared.BENCHMARK_DEBUG else 30
        b3o.SetView(ctx, 45, 20, radius, {0, 0, 0})
    }

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    explosion_grid_mesh = b3.CreateGridMesh(40, 40, 1, 0, true)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateMeshShape(ground_id, shape_def, explosion_grid_mesh, b3.Vec3_one)

    hy: f32 = 1

    {
        transform: b3.Transform = {{0, hy, -20}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(20, hy, 0.1, transform)
        _ = b3.CreateHullShape(ground_id, shape_def, &wall_box.base)
    }
    {
        transform: b3.Transform = {{0, hy, 20}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(20, hy, 0.1, transform)
        _ = b3.CreateHullShape(ground_id, shape_def, &wall_box.base)
    }
    {
        transform: b3.Transform = {{-20, hy, 0}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(0.1, hy, 20, transform)
        _ = b3.CreateHullShape(ground_id, shape_def, &wall_box.base)
    }
    {
        transform: b3.Transform = {{20, hy, 0}, b3.Quat_identity}
        wall_box: b3.BoxHull = b3.MakeTransformedBoxHull(0.1, hy, 20, transform)
        _ = b3.CreateHullShape(ground_id, shape_def, &wall_box.base)
    }

    // Using 15 sides rather than 16 to avoid manifold degeneracies
    explosion_cylinder = b3.CreateCylinder(0.5, 0.2, 0, 15)

    n: int = 3 if shared.BENCHMARK_DEBUG else 16

    body_def.type = .dynamicBody
    shape_def.explosionScale = 2

    for i in -n ..= n {
        for k in -n ..= n {
            body_def.position = {1 * f32(i), 0, 1 * f32(k)}

            body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(body_id, shape_def, explosion_cylinder)
        }
    }

    explosion_impulse = 1000
}

explosion_destroy :: proc(ctx: ^b3o.SampleContext) {
    if explosion_cylinder != nil { b3.DestroyHull(explosion_cylinder) }
    if explosion_grid_mesh != nil { b3.DestroyMesh(explosion_grid_mesh) }
    explosion_cylinder = nil
    explosion_grid_mesh = nil
}

explosion_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiSlider(ctx.ui, "Magnitude", &explosion_impulse, 0, 2000)

    if b3o.UiButton(ctx.ui, "Explode") {
        def: b3.ExplosionDef = b3.DefaultExplosionDef()
        def.radius = 16
        def.position = {0, -4, 0}
        def.impulsePerArea = explosion_impulse

        b3.World_Explode(ctx.world, def)
    }
}

// ------------------------------------------------------------------------------------------------
// Height Field
// ------------------------------------------------------------------------------------------------

HEIGHT_FIELD_COLUMNS :: 50
HEIGHT_FIELD_ROWS :: 50

@(private = "file")
height_field_data: ^b3.HeightFieldData
@(private = "file")
height_field_radius: f32

@(private = "file")
HeightFieldCast :: struct {
    point:    b3.Pos,
    normal:   b3.Vec3,
    fraction: f32,
    hit:      bool,
}

@(private = "file")
height_field_cast_callback :: proc "c" (shape_id: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, user_material_id: u64, triangle_index: i32, child_index: i32, ctx: rawptr) -> f32 {
    ray_context: ^HeightFieldCast = (^HeightFieldCast)(ctx)
    ray_context.point = point
    ray_context.normal = normal
    ray_context.fraction = fraction
    ray_context.hit = true
    return fraction
}

height_field_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 20, 50, {})
    }

    height_field_radius = 0.1

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {-0.5 * HEIGHT_FIELD_COLUMNS, 0, -0.5 * HEIGHT_FIELD_ROWS}
    body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    height_field_data = b3.CreateWave(50, 50, b3.Vec3_one, 0.02, 0.04, true)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHeightFieldShape(body, shape_def, height_field_data)
}

height_field_destroy :: proc(ctx: ^b3o.SampleContext) {
    if height_field_data != nil { b3.DestroyHeightField(height_field_data) }
    height_field_data = nil
}

height_field_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiSlider(ctx.ui, "Radius", &height_field_radius, 0, 1)
}

height_field_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawLine({}, b3.OffsetPos({}, 0.4 * b3.Vec3_axisX), b3o.MakeColor(.Red))
    b3o.DrawLine({}, b3.OffsetPos({}, 0.4 * b3.Vec3_axisY), b3o.MakeColor(.Green))
    b3o.DrawLine({}, b3.OffsetPos({}, 0.4 * b3.Vec3_axisZ), b3o.MakeColor(.Blue))

    hit_count: int = 0
    iteration_count: int = 0
    inner_iteration_count: int = 0

    delta: f32 = 2 * 0.95 if shared.BENCHMARK_DEBUG else 0.4

    span_x: f32 = 0.94 * 0.5 * HEIGHT_FIELD_COLUMNS
    span_z: f32 = 0.96 * 0.5 * HEIGHT_FIELD_ROWS

    start_tick: u64 = b3.GetTicks()

    ray_translation: b3.Vec3 = {80000, -80000, 8}
    zero_point: b3.Vec3

    cast_count: int = 0

    for x: f32 = -span_x; x <= span_x; x += delta {
        for z: f32 = -span_z; z <= span_z; z += delta {
            ray_origin: b3.Pos = {x, 2, z}

            result: b3.RayResult
            if height_field_radius == 0 {
                result = b3.World_CastRayClosest(ctx.world, ray_origin, ray_translation, b3.DefaultQueryFilter())
            } else {
                cast_context: HeightFieldCast
                proxy: b3.ShapeProxy = {&zero_point, 1, height_field_radius}
                _ = b3.World_CastShape(ctx.world, ray_origin, proxy, ray_translation, b3.DefaultQueryFilter(), height_field_cast_callback, &cast_context)

                if cast_context.hit {
                    result.point = cast_context.point
                    result.normal = cast_context.normal
                    result.fraction = cast_context.fraction
                    result.hit = true
                }
            }

            cast_count += 1

            if result.hit {
                hit_count += 1
                if shared.BENCHMARK_DEBUG {
                    point: b3.Pos = result.point
                    b3o.DrawLine(point, point + 0.5 * result.normal, b3o.MakeColor(.Green))
                    b3o.DrawPoint(point, 10, b3o.MakeColor(.Green))

                    if height_field_radius > 0 {
                        t: b3.WorldTransform = b3.WorldTransform_identity
                        t.p = ray_origin + result.fraction * ray_translation
                        b3o.DrawSphereEx(t, height_field_radius, b3o.MakeColorAlpha(.Purple, 0.5))
                    }

                    ray_end: b3.Pos = ray_origin + result.fraction * ray_translation
                    b3o.DrawLine(ray_origin, ray_end, b3o.MakeColor(.Yellow))
                    b3o.DrawPoint(ray_origin, 2, b3o.MakeColor(.Red))
                    b3o.DrawPoint(ray_end, 2, b3o.MakeColor(.Red))
                }
            } else if shared.BENCHMARK_DEBUG {
                ray_end: b3.Pos = ray_origin + ray_translation
                b3o.DrawLine(ray_origin, ray_end, b3o.MakeColor(.Yellow))
                b3o.DrawPoint(ray_origin, 2, b3o.MakeColor(.Red))
                b3o.DrawPoint(ray_end, 2, b3o.MakeColor(.Red))
            }
        }
    }

    milliseconds: f32 = b3.GetMilliseconds(start_tick)
    tick_count: int = int(b3.GetTicks() - start_tick)
    ave_iterations: f32 = f32(iteration_count) / f32(cast_count)
    ave_inner: f32 = f32(inner_iteration_count) / f32(cast_count)

    ave_cast_time: f32 = 1000 * milliseconds / f32(cast_count)

    b3o.DrawTextLine(ctx, "count = %d, hit count = %d, iterations = %d, inner = %d, ticks = %d", cast_count, hit_count, iteration_count, inner_iteration_count, tick_count)

    b3o.DrawTextLine(ctx, "ave iterations = %.1f, ave inner = %.1f, ave cast us %.3f", ave_iterations, ave_inner, ave_cast_time)
}

// ------------------------------------------------------------------------------------------------
// Falling Trees
// ------------------------------------------------------------------------------------------------

@(private = "file")
trees_grid_size: i32
@(private = "file")
trees_use_height_field: bool

falling_trees_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 0, 140, {0, 15, 0})
    }

    trees_grid_size = 100
    trees_use_height_field = false
    shared.CreateTrees100(ctx.world)
}

falling_trees_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyTrees()
}

@(private = "file")
trees_generate :: proc(ctx: ^b3o.SampleContext) {
    b3o.SampleCreateWorld(ctx)

    shared.DestroyTrees()

    if trees_grid_size == 100 {
        if trees_use_height_field {
            shared.CreateTrees100HeightField(ctx.world)
        } else {
            shared.CreateTrees100(ctx.world)
        }
    } else if trees_grid_size == 50 {
        if trees_use_height_field {
            shared.CreateTrees50HeightField(ctx.world)
        } else {
            shared.CreateTrees50(ctx.world)
        }
    } else {
        if trees_use_height_field {
            shared.CreateTrees25HeightField(ctx.world)
        } else {
            shared.CreateTrees25(ctx.world)
        }
    }
}

falling_trees_controls :: proc(ctx: ^b3o.SampleContext) {
    if b3o.UiCheckbox(ctx.ui, "Height Field", &trees_use_height_field) {
        trees_generate(ctx)
    }

    if b3o.UiRadio(ctx.ui, "100cm", &trees_grid_size, 100) {
        trees_generate(ctx)
    }

    if b3o.UiRadio(ctx.ui, "50cm", &trees_grid_size, 50) {
        trees_generate(ctx)
    }

    if b3o.UiRadio(ctx.ui, "25cm", &trees_grid_size, 25) {
        trees_generate(ctx)
    }
}

// ------------------------------------------------------------------------------------------------
// Mesh Drop
// ------------------------------------------------------------------------------------------------

mesh_drop_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 30, 140, {})
    }

    shared.CreateMeshDropBenchmark(ctx.world)
}

mesh_drop_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyMeshDropBenchmark()
}

// ------------------------------------------------------------------------------------------------
// Village
// ------------------------------------------------------------------------------------------------

@(private = "file")
village_draw_casts: bool
@(private = "file")
village_draw_spheres: bool

village_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 300, {})
    }

    village_draw_casts = true
    village_draw_spheres = true

    capacity: b3.Capacity
    shared.GetVillageCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateVillage(ctx.world)
}

village_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyVillage()
}

village_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    shared.StepVillage(ctx.world, ctx.step_count)
}

village_controls :: proc(ctx: ^b3o.SampleContext) {
    b3o.UiCheckbox(ctx.ui, "Draw Casts", &village_draw_casts)
    b3o.UiCheckbox(ctx.ui, "Draw Spheres", &village_draw_spheres)
}

village_render :: proc(ctx: ^b3o.SampleContext) {
    curtain: shared.VillageCurtain = shared.GetVillageCurtain()

    hit_count: int = 0
    for vc in curtain.casts {
        hit_count += 1 if vc.hit else 0

        if !village_draw_casts {
            continue
        }

        end: b3.Pos = vc.origin + vc.fraction * curtain.translation
        b3o.DrawLine(vc.origin, end, b3o.MakeColor(.Yellow if vc.hit else .Gray))

        if !vc.hit {
            continue
        }

        b3o.DrawPoint(vc.point, 4, b3o.MakeColor(.Green))
        b3o.DrawLine(vc.point, vc.point + 0.5 * vc.normal, b3o.MakeColor(.Green))

        if village_draw_spheres {
            transform: b3.WorldTransform = b3.WorldTransform_identity
            transform.p = end
            b3o.DrawSphereEx(transform, curtain.radius, b3o.MakeColorAlpha(.Purple, 0.5))
        }
    }

    b3o.DrawTextLine(ctx, "casts = %d, hits = %d", len(curtain.casts), hit_count)
}

// ------------------------------------------------------------------------------------------------
// Sensor
// ------------------------------------------------------------------------------------------------

SENSOR_COLUMN_COUNT :: 40
SENSOR_ROW_COUNT :: 40
// One step cannot report more visitors than this; a larger report is cut (C++ used an unbounded std::set)
SENSOR_MAX_ZOMBIES :: 8192

@(private = "file")
ShapeUserData :: struct {
    row:    int,
    active: bool,
}

@(private = "file")
sensor_max_begin_count: i32
@(private = "file")
sensor_max_end_count: i32
@(private = "file")
sensor_passive: [SENSOR_ROW_COUNT]ShapeUserData
@(private = "file")
sensor_active: ShapeUserData
@(private = "file")
sensor_last_step_count: int
@(private = "file")
sensor_filter_row: int
@(private = "file")
sensor_rng: b3o.Rng
@(private = "file")
sensor_zombies: [SENSOR_MAX_ZOMBIES]u64

@(private = "file")
sensor_filter :: proc "c" (id_a: b3.ShapeId, id_b: b3.ShapeId, ctx: rawptr) -> bool {
    user_data: ^ShapeUserData
    if b3.Shape_IsSensor(id_a) {
        user_data = (^ShapeUserData)(b3.Shape_GetUserData(id_a))
    } else if b3.Shape_IsSensor(id_b) {
        user_data = (^ShapeUserData)(b3.Shape_GetUserData(id_b))
    }

    if user_data != nil {
        return user_data.active == true || user_data.row != sensor_filter_row
    }

    return true
}

sensor_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 0, 250, {0, 110, 0})
    }

    b3.World_SetCustomFilterCallback(ctx.world, sensor_filter, nil)

    sensor_active.row = 0
    sensor_active.active = true

    {
        grid_size: f32 = 3

        // These destroy anything they touch, including themselves.
        box: b3.BoxHull = b3.MakeCubeHull(0.48 * grid_size)
        body_def: b3.BodyDef = b3.DefaultBodyDef()

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.isSensor = true
        shape_def.enableSensorEvents = true
        shape_def.userData = &sensor_active
        shape_def.baseMaterial.customColor = b3.MakeDebugColor(b3.HexColor(0x505050), .Metallic)

        y: f32 = 0
        x: f32 = -40 * grid_size
        for _ in 0 ..< 81 {
            body_def.position = {x, y, 0}
            ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
            _ = b3.CreateHullShape(ground_id, shape_def, &box.base)
            x += grid_size
        }
    }

    {
        sensor_rng = b3o.RngInit(42)

        shift: f32 = 5
        x_center: f32 = 0.5 * shift * SENSOR_COLUMN_COUNT

        body_def: b3.BodyDef = b3.DefaultBodyDef()

        box: b3.BoxHull = b3.MakeCubeHull(0.5)
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.isSensor = true
        shape_def.enableSensorEvents = true

        y_start: f32 = 10
        sensor_filter_row = SENSOR_ROW_COUNT >> 1

        for j in 0 ..< SENSOR_ROW_COUNT {
            sensor_passive[j].row = j
            sensor_passive[j].active = false
            shape_def.userData = &sensor_passive[j]

            if j == sensor_filter_row {
                shape_def.enableCustomFiltering = true
                shape_def.baseMaterial.customColor = u32(b3.HexColor.Fuchsia)
            } else {
                shape_def.enableCustomFiltering = false
                shape_def.baseMaterial.customColor = 0
            }

            y: f32 = f32(j) * shift + y_start
            for i in 0 ..< SENSOR_COLUMN_COUNT {
                x: f32 = f32(i) * shift - x_center
                body_def.position = {x, y, 0}
                ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                _ = b3.CreateHullShape(ground_id, shape_def, &box.base)
            }
        }
    }

    sensor_max_begin_count = 0
    sensor_max_end_count = 0
    sensor_last_step_count = 0
}

@(private = "file")
sensor_create_row :: proc(ctx: ^b3o.SampleContext, y: f32) {
    shift: f32 = 5
    x_center: f32 = 0.5 * shift * SENSOR_COLUMN_COUNT

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.gravityScale = 0
    body_def.linearVelocity = {0, -5, 0}

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.enableSensorEvents = true

    sphere: b3.Sphere = {{0, 0, 0}, 0.5}
    for i in 0 ..< SENSOR_COLUMN_COUNT {
        // stagger bodies to avoid bunching up events into a single update
        y_offset: f32 = b3o.RngFloatRange(&sensor_rng, -1, 1)
        body_def.position = {shift * f32(i) - x_center, y + y_offset, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
    }
}

// Step() of the C++ sample runs after Sample::Step(): the render callback
sensor_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.step_count == sensor_last_step_count {
        return
    }

    zombie_count: int = 0

    events: b3.SensorEvents = b3.World_GetSensorEvents(ctx.world)
    for i in 0 ..< int(events.beginCount) {
        event: ^b3.SensorBeginTouchEvent = &events.beginEvents[i]

        // shapes on begin touch are always valid

        user_data: ^ShapeUserData = (^ShapeUserData)(b3.Shape_GetUserData(event.sensorShapeId))
        if user_data.active {
            if zombie_count < SENSOR_MAX_ZOMBIES {
                sensor_zombies[zombie_count] = b3.StoreBodyId(b3.Shape_GetBody(event.visitorShapeId))
                zombie_count += 1
            }
        } else {
            // Check custom filter correctness
            assert(user_data.row != sensor_filter_row)

            // Modify color while overlapped with a sensor
            surface_material: b3.SurfaceMaterial = b3.Shape_GetSurfaceMaterial(event.visitorShapeId)
            surface_material.customColor = u32(b3.HexColor.Lime)
            b3.Shape_SetSurfaceMaterial(event.visitorShapeId, surface_material)
        }
    }

    for i in 0 ..< int(events.endCount) {
        event: ^b3.SensorEndTouchEvent = &events.endEvents[i]

        if !b3.Shape_IsValid(event.visitorShapeId) {
            continue
        }

        // Restore color to default
        surface_material: b3.SurfaceMaterial = b3.Shape_GetSurfaceMaterial(event.visitorShapeId)
        surface_material.customColor = 0
        b3.Shape_SetSurfaceMaterial(event.visitorShapeId, surface_material)
    }

    // a body can touch several sensors: destroy each once (std::set in C++)
    slice.sort(sensor_zombies[:zombie_count])
    for i in 0 ..< zombie_count {
        if i > 0 && sensor_zombies[i] == sensor_zombies[i - 1] {
            continue
        }
        b3.DestroyBody(b3.LoadBodyId(sensor_zombies[i]))
    }

    delay: int = 0x1F

    if (ctx.step_count & delay) == 0 {
        sensor_create_row(ctx, 10 + SENSOR_ROW_COUNT * 5)
    }

    sensor_last_step_count = ctx.step_count

    sensor_max_begin_count = max(events.beginCount, sensor_max_begin_count)
    sensor_max_end_count = max(events.endCount, sensor_max_end_count)
    b3o.DrawTextLine(ctx, "max begin touch events = %d", sensor_max_begin_count)
    b3o.DrawTextLine(ctx, "max end touch events = %d", sensor_max_end_count)
}

// ------------------------------------------------------------------------------------------------
// Washer, Large World
// ------------------------------------------------------------------------------------------------

washer_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 15, 20, 60, {0, 15, 0})
    }

    capacity: b3.Capacity
    shared.GetWasherCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateWasher(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

large_world_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 10, 250, {})
    }

    capacity: b3.Capacity
    shared.GetLargeWorldCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateLargeWorld(ctx.world)
}

large_world_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    shared.StepLargeWorld(ctx.world, ctx.step_count)
}

// ------------------------------------------------------------------------------------------------
// Hull
// ------------------------------------------------------------------------------------------------

HULL_POINT_CAPACITY :: 100
HULL_POINT_COUNT :: 16

@(private = "file")
hull_hull: ^b3.HullData
@(private = "file")
hull_transformed: ^b3.HullData
@(private = "file")
hull_scale: b3.Vec3
@(private = "file")
hull_points: [HULL_POINT_CAPACITY]b3.Vec3

hull_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 5, {})
    }

    rng: b3o.Rng = b3o.RngInit(42)

    for i in 0 ..< HULL_POINT_CAPACITY {
        hull_points[i] = b3o.RngVec3(&rng, {-1, -1, -1}, {1, 1, 1})
    }

    hull_hull = b3.CreateHull(raw_data(hull_points[:]), HULL_POINT_CAPACITY, HULL_POINT_COUNT)
    hull_scale = {-1, 1, 1}
    hull_transformed = b3.CloneAndTransformHull(hull_hull, b3.Transform_identity, hull_scale)
}

hull_destroy :: proc(ctx: ^b3o.SampleContext) {
    if hull_hull != nil { b3.DestroyHull(hull_hull) }
    if hull_transformed != nil { b3.DestroyHull(hull_transformed) }
    hull_hull = nil
    hull_transformed = nil
}

hull_render :: proc(ctx: ^b3o.SampleContext) {
    t1: b3.Transform = {{-2, 0, 0}, b3.Quat_identity}
    t2: b3.Transform = {{2, 0, 0}, b3.Quat_identity}

    b3o.DrawHull(b3.MakeWorldTransform(t1), hull_hull, b3o.MakeColor(.Green))
    b3o.DrawHull(b3.MakeWorldTransform(t2), hull_transformed, b3o.MakeColor(.Yellow))
}

hull_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    start_tick: u64 = b3.GetTicks()
    area: f32 = 0
    trials: int = 200 if shared.BENCHMARK_DEBUG else 2000

    for _ in 0 ..< trials {
        hull: ^b3.HullData = b3.CreateHull(raw_data(hull_points[:]), HULL_POINT_CAPACITY, HULL_POINT_COUNT)
        area += hull.surfaceArea
        b3.DestroyHull(hull)
    }

    create_time: f32 = b3.GetMillisecondsAndReset(&start_tick)

    scaled_area: f32 = 0
    for _ in 0 ..< trials {
        hull: ^b3.HullData = b3.CloneAndTransformHull(hull_hull, b3.Transform_identity, hull_scale)
        scaled_area += hull.surfaceArea
        b3.DestroyHull(hull)
    }

    clone_time: f32 = b3.GetMilliseconds(start_tick)

    b3o.DrawTextLine(ctx, "trials = %d", trials)
    b3o.DrawTextLine(ctx, "createTime (us) = %.2f, area = %.2f", 1000 * create_time / f32(trials), area / f32(trials))
    b3o.DrawTextLine(ctx, "cloneTime (us) = %.2f, area = %.2f", 1000 * clone_time / f32(trials), scaled_area / f32(trials))
    b3o.DrawTextLine(ctx, "createTime / cloneTime = %.2f", create_time / clone_time)
}

// ------------------------------------------------------------------------------------------------
// Chains
// ------------------------------------------------------------------------------------------------

CHAINS_GRID_COUNT :: 10 when shared.BENCHMARK_DEBUG else 25

@(private = "file")
chains_shape_ids: [CHAINS_GRID_COUNT * CHAINS_GRID_COUNT]b3.ShapeId
@(private = "file")
chains_mesh: ^b3.MeshData
@(private = "file")
chains_noise: b3.Vec3

chains_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 50, {0, 5, 0})
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    chains_mesh = b3.CreateWaveMesh(80, 80, 1, 0.5, 0.05, 0.01)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateMeshShape(ground_id, shape_def, chains_mesh, b3.Vec3_one)

    link_radius: f32 = 0.125
    link_extent: f32 = 0.25
    capsule: b3.Capsule = {{0, -link_extent, 0}, {0, link_extent, 0}, link_radius}

    body_def.enableSleep = false

    link_count: int = 4

    joint_def: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
    joint_def.base.localFrameA = {{0, -link_extent, 0}, b3.Quat_identity}
    joint_def.base.localFrameB = {{0, link_extent, 0}, b3.Quat_identity}
    joint_def.enableSpring = true
    joint_def.hertz = 1
    joint_def.dampingRatio = 0.7
    joint_def.enableMotor = true
    joint_def.maxMotorTorque = 1

    shape_index: int = 0

    x: f32 = -1 * CHAINS_GRID_COUNT
    for _ in 0 ..< CHAINS_GRID_COUNT {
        z: f32 = -1 * CHAINS_GRID_COUNT
        for _ in 0 ..< CHAINS_GRID_COUNT {
            for i in 0 ..< link_count {
                body_def.position = {x, (1 - 2 * f32(i)) * link_extent + 3, z}

                body_def.type = .staticBody if i == 0 else .dynamicBody

                body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

                shape_id: b3.ShapeId = b3.CreateCapsuleShape(body_id, shape_def, &capsule)
                if i == link_count - 1 {
                    chains_shape_ids[shape_index] = shape_id
                    shape_index += 1
                }

                if i > 0 {
                    joint_def.base.bodyIdB = body_id
                    _ = b3.CreateSphericalJoint(ctx.world, joint_def)
                }

                joint_def.base.bodyIdA = body_id
            }

            z += 2
        }

        x += 2
    }

    chains_noise = {}
}

chains_destroy :: proc(ctx: ^b3o.SampleContext) {
    if chains_mesh != nil { b3.DestroyMesh(chains_mesh) }
    chains_mesh = nil
}

chains_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    base_wind: b3.Vec3 = {20, 0, 0}
    speed, direction := b3.GetLengthAndNormalize(base_wind)
    wind: b3.Vec3 = speed * (direction + chains_noise)

    for i in 0 ..< CHAINS_GRID_COUNT * CHAINS_GRID_COUNT {
        b3.Shape_ApplyWind(chains_shape_ids[i], wind, 1, 1, false)
    }

    rand: b3.Vec3 = b3o.RandomVec3({-0.3, -0.3, -0.3}, {0.3, 0.3, 0.3})
    chains_noise = b3.Lerp(chains_noise, rand, 0.05)
}

// ------------------------------------------------------------------------------------------------
// Destruction
// ------------------------------------------------------------------------------------------------

DESTRUCTION_SMALL :: shared.BENCHMARK_DEBUG
DESTRUCTION_GRID_COUNT :: 6 when DESTRUCTION_SMALL else 20
DESTRUCTION_EXTENT :: f32(0.75) when DESTRUCTION_SMALL else f32(2.5)

@(private = "file")
destruction_body_ids: [DESTRUCTION_GRID_COUNT * DESTRUCTION_GRID_COUNT * DESTRUCTION_GRID_COUNT]b3.BodyId
@(private = "file")
destruction_body_count: int
@(private = "file")
destruction_explosion_def: b3.ExplosionDef
@(private = "file")
destruction_grid_mesh: ^b3.MeshData
@(private = "file")
destruction_spawn_ms: f32
@(private = "file")
destruction_destroy_ms: f32

destruction_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        if DESTRUCTION_SMALL {
            b3o.SetView(ctx, 0, 40, 20, {0, 0, 0})
        } else {
            b3o.SetView(ctx, 0, 40, 30, {0, 0, 0})
        }
    }

    body_capacity: i32 = DESTRUCTION_GRID_COUNT * DESTRUCTION_GRID_COUNT * DESTRUCTION_GRID_COUNT

    capacity: b3.Capacity
    capacity.dynamicShapeCount = body_capacity
    capacity.dynamicBodyCount = body_capacity
    capacity.contactCount = 10000 if DESTRUCTION_SMALL else 50000
    b3o.SampleCreateWorld(ctx, &capacity)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    destruction_grid_mesh = b3.CreateGridMesh(40, 40, 1, 0, true)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
    _ = b3.CreateMeshShape(ground_id, shape_def, destruction_grid_mesh, b3.Vec3_one)

    // the `#if 0` wall boxes of the C++ sample are left out

    destruction_body_ids = {}
    destruction_body_count = 0

    destruction_explosion_def = b3.DefaultExplosionDef()
    destruction_explosion_def.radius = DESTRUCTION_EXTENT
    destruction_explosion_def.falloff = 0.5 * DESTRUCTION_EXTENT
    destruction_explosion_def.position = {0, 2 * DESTRUCTION_EXTENT, 0}
    destruction_explosion_def.impulsePerArea = 200 if DESTRUCTION_SMALL else 1000

    destruction_spawn_ms = 0
    destruction_destroy_ms = 0

    destruction_spawn(ctx)
}

destruction_destroy :: proc(ctx: ^b3o.SampleContext) {
    if destruction_grid_mesh != nil { b3.DestroyMesh(destruction_grid_mesh) }
    destruction_grid_mesh = nil
}

@(private = "file")
destruction_destroy_bodies :: proc() {
    ticks: u64 = b3.GetTicks()

    for i in 0 ..< destruction_body_count {
        b3.DestroyBody(destruction_body_ids[i])
    }

    destruction_destroy_ms = b3.GetMilliseconds(ticks)
}

@(private = "file")
destruction_spawn :: proc(ctx: ^b3o.SampleContext) {
    ticks: u64 = b3.GetTicks()

    a: f32 = DESTRUCTION_EXTENT / DESTRUCTION_GRID_COUNT
    box: b3.BoxHull = b3.MakeBoxHull(0.8 * a, 0.8 * a, 0.8 * a)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()

    random_range: i32 = 3 if DESTRUCTION_SMALL else 2
    destruction_body_count = 0
    for i in 0 ..< DESTRUCTION_GRID_COUNT {
        for j in 0 ..< DESTRUCTION_GRID_COUNT {
            for k in 0 ..< DESTRUCTION_GRID_COUNT {
                if b3o.RandomIntRange(1, random_range) == 1 {
                    continue
                }

                body_def.position = {
                    (2 * f32(i) - DESTRUCTION_GRID_COUNT + 1) * a,
                    (2 * f32(j) + 1) * a,
                    (2 * f32(k) - DESTRUCTION_GRID_COUNT + 1) * a,
                }

                body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)
                _ = b3.CreateHullShape(body_id, shape_def, &box.base)

                destruction_body_ids[destruction_body_count] = body_id
                destruction_body_count += 1
            }
        }
    }

    b3.World_Explode(ctx.world, destruction_explosion_def)

    destruction_spawn_ms = b3.GetMilliseconds(ticks)
}

// Step() of the C++ sample respawns after Sample::Step(); `did_step` keeps a pause on a multiple of the spawn step from respawning every frame
destruction_render :: proc(ctx: ^b3o.SampleContext) {
    spawn_step: int = 80 if DESTRUCTION_SMALL else 140
    if ctx.did_step && ctx.step_count % spawn_step == 0 {
        destruction_destroy_bodies()
        destruction_spawn(ctx)
    }

    b3o.DrawTextLine(ctx, "spawn = %.2f ms", destruction_spawn_ms)
    b3o.DrawTextLine(ctx, "destroy = %.2f ms", destruction_destroy_ms)

    r: f32 = destruction_explosion_def.radius
    sphere1: b3.Sphere = {b3.Vec3_zero, r}
    b3o.DrawWireSphere({destruction_explosion_def.position, b3.Quat_identity}, sphere1, 24, b3o.MakeColor(.Aqua))

    rf: f32 = r + destruction_explosion_def.falloff
    sphere2: b3.Sphere = {b3.Vec3_zero, rf}
    b3o.DrawWireSphere({destruction_explosion_def.position, b3.Quat_identity}, sphere2, 24, b3o.MakeColor(.Cornsilk))
}

// ------------------------------------------------------------------------------------------------
// Junkyard, Convex Pile
// ------------------------------------------------------------------------------------------------

junkyard_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 125, {})
        ctx.debug_draw.drawJoints = false
    }

    capacity: b3.Capacity
    shared.GetJunkyardCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateJunkyard(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

junkyard_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !ctx.pause || ctx.single_step > 0 {
        shared.StepJunkyard(ctx.world, ctx.step_count)
    }
}

convex_pile_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 20, 150, {0, 15, 0})
    }

    capacity: b3.Capacity
    shared.GetConvexPileCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateConvexPile(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

// ------------------------------------------------------------------------------------------------
// Spinner, Sleep, Buoyancy
// ------------------------------------------------------------------------------------------------

spinner_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 12, 45, {0, 12, 0})
    }

    capacity: b3.Capacity
    shared.GetSpinnerCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateSpinner(ctx.world)
}

spinner_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroySpinner()
}

spinner_render :: proc(ctx: ^b3o.SampleContext) {
    b3o.DrawTextLine(ctx, "spinner angle = %.2f", shared.GetSpinnerAngle())
}

sleep_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -10, 25, 100, {0, 3, 0})
    }

    capacity: b3.Capacity
    shared.GetSleepCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateSleep(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

sleep_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !ctx.pause || ctx.single_step > 0 {
        shared.StepSleep(ctx.world, ctx.step_count)
    }
}

buoyancy_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 20, 30, 70, {0, 3, 0})
    }

    capacity: b3.Capacity
    shared.GetBuoyancyCapacity(&capacity)
    b3o.SampleCreateWorld(ctx, &capacity)

    shared.CreateBuoyancy(ctx.world)
    b3o.SetGroundShape(shared.GetGroundShapeId())
}

buoyancy_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    if !ctx.pause || ctx.single_step > 0 {
        shared.StepBuoyancy(ctx.world, ctx.step_count)
    }
}

buoyancy_render :: proc(ctx: ^b3o.SampleContext) {
    plane: b3.Plane = shared.GetBuoyancyWaterPlane()
    center: b3.Pos = {0, plane.offset / plane.normal.y, 0}
    b3o.DrawGrid(center, plane.normal, shared.GetBuoyancyHalfWidth(), 20, b3o.MakeColorAlpha(.DodgerBlue, 0.6))
}

// ------------------------------------------------------------------------------------------------
// SAT vs GJK
// ------------------------------------------------------------------------------------------------

@(private = "file")
sat_data: shared.SatBenchmarkData
@(private = "file")
sat_type_a: i32
@(private = "file")
sat_type_b: i32
@(private = "file")
sat_pair_index: i32
@(private = "file")
sat_inscribed_sphere: bool
@(private = "file")
sat_warm_start: bool
@(private = "file")
sat_reset_average: bool
@(private = "file")
sat_distance_time: f32
@(private = "file")
sat_sat_time: f32

@(private = "file")
SAT_HULL_NAMES := [shared.SAT_HULL_TYPE_COUNT]string{"Complex", "Rock", "Cylinder"}

sat_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 0, 15, 4, {})
    }

    sat_type_a = i32(shared.SatHullType.complex)
    sat_type_b = i32(shared.SatHullType.complex)
    sat_pair_index = 0
    sat_inscribed_sphere = true
    sat_warm_start = false
    sat_reset_average = true
    sat_distance_time = 0
    sat_sat_time = 0

    shared.CreateSatBenchmark(&sat_data, shared.SatHullType(sat_type_a), shared.SatHullType(sat_type_b))
}

sat_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroySatBenchmark(&sat_data)
}

sat_controls :: proc(ctx: ^b3o.SampleContext) {
    changed: bool = b3o.UiCombo(ctx.ui, "Hull A", &sat_type_a, SAT_HULL_NAMES[:])
    changed = b3o.UiCombo(ctx.ui, "Hull B", &sat_type_b, SAT_HULL_NAMES[:]) || changed
    if changed {
        shared.DestroySatBenchmark(&sat_data)
        shared.CreateSatBenchmark(&sat_data, shared.SatHullType(sat_type_a), shared.SatHullType(sat_type_b))
        sat_reset_average = true
    }

    sat_reset_average = b3o.UiCheckbox(ctx.ui, "Inscribed Sphere", &sat_inscribed_sphere) || sat_reset_average
    sat_reset_average = b3o.UiCheckbox(ctx.ui, "Warm Start GJK", &sat_warm_start) || sat_reset_average
    b3o.UiSliderInt(ctx.ui, "Pair", &sat_pair_index, 0, shared.SAT_PAIR_COUNT - 1)
}

sat_render :: proc(ctx: ^b3o.SampleContext) {
    transform_b: b3.Transform = sat_data.transforms[sat_pair_index]
    world_a: b3.WorldTransform = b3.MakeWorldTransform(b3.Transform_identity)
    world_b: b3.WorldTransform = b3.MakeWorldTransform(transform_b)

    b3o.DrawHull(world_a, sat_data.hullA, b3o.MakeColor(.Green))
    b3o.DrawHull(world_b, sat_data.hullB, b3o.MakeColor(.Cyan))

    input: b3.DistanceInput
    input.proxyA = {b3.GetHullPoints(sat_data.hullA), sat_data.hullA.vertexCount, 0}
    input.proxyB = {b3.GetHullPoints(sat_data.hullB), sat_data.hullB.vertexCount, 0}
    input.transform = transform_b
    input.useRadii = false

    cache: b3.SimplexCache
    output: b3.DistanceOutput = b3.ShapeDistance(input, &cache, nil, 0)

    p_a: b3.Pos = b3.TransformWorldPoint(world_a, output.pointA)
    p_b: b3.Pos = b3.TransformWorldPoint(world_a, output.pointB)
    b3o.DrawPoint(p_a, 8, b3o.MakeColor(.Red))
    b3o.DrawPoint(p_b, 8, b3o.MakeColor(.Yellow))
    b3o.DrawLine(p_a, p_b, b3o.MakeColor(.White))
}

sat_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    shared.EnableSatInscribedSphere(&sat_data, sat_inscribed_sphere)

    repeat_count: int = 1 if shared.BENCHMARK_DEBUG else 10
    result: shared.SatBenchmarkResult = shared.RunSatBenchmark(&sat_data, repeat_count, sat_warm_start)

    scale: f32 = 1000 / f32(result.queryCount)
    distance_time: f32 = scale * result.distanceMs
    sat_time: f32 = scale * result.satMs

    if sat_reset_average {
        sat_distance_time = distance_time
        sat_sat_time = sat_time
        sat_reset_average = false
    } else {
        alpha: f32 = 0.05
        sat_distance_time = b3.LerpFloat(sat_distance_time, distance_time, alpha)
        sat_sat_time = b3.LerpFloat(sat_sat_time, sat_time, alpha)
    }

    b3o.DrawTextLine(ctx, "pairs = %d, queries per frame = %d", shared.SAT_PAIR_COUNT, result.queryCount)
    b3o.DrawTextLine(ctx, "GJK (us) = %.3f, iterations = %.2f", sat_distance_time, result.averageIterations)
    // not ported: the SAT query is internal to the library, see shared/sat_benchmark.odin
    b3o.DrawTextLine(ctx, "SAT (us) = n/a (internal to Box3D)")
    b3o.DrawTextLine(ctx, "target dist = %.4f, avg dist = %.4f", sat_data.targetDistance, result.averageDistance)
}
