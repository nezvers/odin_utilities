// Port of box3d/samples/sample_compound.cpp
package box3d_sample_compound

import b3 "vendor:box3d"
import b3o "../.."
import shared "../../shared"

@(init)
register_compound :: proc "contextless" () {
    b3o.RegisterSample({category = "Compound", name = "Simple", create = simple_create, render = simple_render, destroy = compound_destroy})
    b3o.RegisterSample({category = "Compound", name = "Spheres", create = spheres_create, render = simple_render, destroy = compound_destroy})
    b3o.RegisterSample({category = "Compound", name = "Hulls", create = hulls_create, render = simple_render, destroy = compound_destroy})
    b3o.RegisterSample({category = "Compound", name = "Tile Floor", create = tile_floor_create, render = tile_floor_render, destroy = compound_destroy})
    b3o.RegisterSample({category = "Compound", name = "Mesh Tile", create = mesh_tile_create, render = mesh_tile_render, destroy = compound_destroy})
    b3o.RegisterSample({
        category = "Compound", name = "Village", create = village_create, step = village_step, render = village_render,
        controls = village_controls, keyboard = village_keyboard, destroy = compound_destroy,
    })
}

// The compound of the running sample, baked data that the sample owns until destroy
@(private = "file")
compound: ^b3.CompoundData

compound_destroy :: proc(ctx: ^b3o.SampleContext) {
    if compound != nil {
        b3.DestroyCompound(compound)
        compound = nil
    }
}

@(private = "file")
draw_origin_axes :: proc(size: f32) {
    transform: b3.Transform = {{0, 0.01, 0}, b3.Quat_identity}
    b3o.DrawAxes(transform, size)
}

// ------------------------------------------------------------------------------------------------
// Simple
// ------------------------------------------------------------------------------------------------

simple_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 45, {})
    }

    {
        a: f32 = 4
        extents: b3.Vec3 = {a, 0.125 * a, a}
        material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()
        box: b3.BoxHull = b3.MakeBoxHull(extents.x, extents.y, extents.z)

        hull_transform: b3.Transform
        hull_transform.p = {1, -0.125 * a, 0}
        hull_transform.q = b3.MakeQuatFromAxisAngle(b3.Normalize({1, 0, 1}), 0 * b3.PI)

        hull_def: b3.CompoundHullDef = {
            hull = &box.base,
            transform = hull_transform,
            material = material,
        }

        def: b3.CompoundDef
        def.hulls = &hull_def
        def.hullCount = 1

        compound = b3.CreateCompound(def)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {2, -1, 0}
        body_def.rotation = b3.MakeQuatFromAxisAngle({0, 1, 0}, 0.25 * b3.PI)
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateBakedCompoundShape(ground_id, shape_def, compound)
    }

    b3.World_SetContactRecycleDistance(ctx.world, 0)

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, 2, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        sphere: b3.Sphere = {b3.Vec3_zero, 0.25}
        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
    }

    ctx.launch_speed_scale = 1
}

// Shared by Simple, Spheres and Hulls
simple_render :: proc(ctx: ^b3o.SampleContext) {
    draw_origin_axes(1)
    b3o.DrawTextLine(ctx, "compound tree height = %d", b3o.CompoundTreeHeight(compound))
}

// ------------------------------------------------------------------------------------------------
// Spheres
// ------------------------------------------------------------------------------------------------

SPHERE_COUNT :: 20

spheres_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 45, {})
    }

    h: f32 = 10
    lower: b3.Vec3 = {-h, -h, -h}
    upper: b3.Vec3 = {h, h, h}
    spheres: [SPHERE_COUNT]b3.CompoundSphereDef
    for i in 0 ..< SPHERE_COUNT {
        spheres[i].sphere.center = b3o.RandomVec3(lower, upper)
        spheres[i].sphere.radius = b3o.RandomFloatRange(0.01 * h, 0.05 * h)
        spheres[i].material = b3.DefaultSurfaceMaterial()
    }

    def: b3.CompoundDef
    def.spheres = raw_data(spheres[:])
    def.sphereCount = SPHERE_COUNT

    compound = b3.CreateCompound(def)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateBakedCompoundShape(ground_id, shape_def, compound)
}

// ------------------------------------------------------------------------------------------------
// Hulls
// ------------------------------------------------------------------------------------------------

HULL_COUNT :: 20

hulls_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 45, {})
    }

    h: f32 = 10
    lower: b3.Vec3 = {-h, -h, -h}
    upper: b3.Vec3 = {h, h, h}
    material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()
    box_hulls: [HULL_COUNT]b3.BoxHull
    hulls: [HULL_COUNT]b3.CompoundHullDef
    for i in 0 ..< HULL_COUNT {
        extents: b3.Vec3 = {
            b3o.RandomFloatRange(0.01 * h, 0.05 * h),
            b3o.RandomFloatRange(0.01 * h, 0.05 * h),
            b3o.RandomFloatRange(0.01 * h, 0.05 * h),
        }

        transform: b3.Transform
        transform.p = b3o.RandomVec3(lower, upper)
        transform.q = b3o.RandomQuat()

        box_hulls[i] = b3.MakeBoxHull(extents.x, extents.y, extents.z)
        hulls[i].hull = &box_hulls[i].base
        hulls[i].transform = transform
        hulls[i].material = material
    }

    def: b3.CompoundDef
    def.hulls = raw_data(hulls[:])
    def.hullCount = HULL_COUNT

    compound = b3.CreateCompound(def)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateBakedCompoundShape(ground_id, shape_def, compound)
}

// ------------------------------------------------------------------------------------------------
// Tile Floor
// ------------------------------------------------------------------------------------------------

TILE_GRID_COUNT :: 50
TILE_BOX_COUNT :: TILE_GRID_COUNT * TILE_GRID_COUNT

// The C++ allocates this array to avoid a stack overflow: here the file owns the storage
@(private = "file")
tile_hulls: [TILE_BOX_COUNT]b3.CompoundHullDef

tile_floor_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 45, {})
    }

    {
        a: f32 = 4
        extents: b3.Vec3 = {a, 0.5 * a, a}
        material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()
        box: b3.BoxHull = b3.MakeBoxHull(extents.x, extents.y, extents.z)

        transform: b3.Transform = b3.Transform_identity

        index: int = 0
        for i in 0 ..< TILE_GRID_COUNT {
            transform.p.x = (2 * f32(i) - TILE_GRID_COUNT) * a

            for j in 0 ..< TILE_GRID_COUNT {
                transform.p.z = (2 * f32(j) - TILE_GRID_COUNT) * a
                transform.p.y = b3o.RandomFloatRange(-0.5, 0.25) * a

                assert(index < TILE_BOX_COUNT)

                tile_hulls[index].hull = &box.base
                tile_hulls[index].transform = transform
                tile_hulls[index].material = material

                index += 1
            }
        }

        def: b3.CompoundDef
        def.hulls = raw_data(tile_hulls[:])
        def.hullCount = TILE_BOX_COUNT

        compound = b3.CreateCompound(def)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-2, 1, -3}
        body_def.rotation = b3.MakeQuatFromAxisAngle(b3.Normalize({1, -1, 0.5}), 0)
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateBakedCompoundShape(ground_id, shape_def, compound)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {3, 12, 0}
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        sphere: b3.Sphere = {b3.Vec3_zero, 0.25}
        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)
    }
}

tile_floor_render :: proc(ctx: ^b3o.SampleContext) {
    draw_origin_axes(1)

    b3o.DrawTextLine(ctx, "compound hull count = %d, mesh count = %d", compound.hullCount, compound.meshCount)
    b3o.DrawTextLine(ctx, "compound byte count = %d", compound.byteCount)

    tree_bytes: i32 = compound.tree.nodeCount * i32(size_of(b3.TreeNode))
    b3o.DrawTextLine(ctx, "compound tree byte count = %d, height = %d", tree_bytes, b3o.CompoundTreeHeight(compound))
}

// ------------------------------------------------------------------------------------------------
// Mesh Tile
// ------------------------------------------------------------------------------------------------

MESH_TILE_GRID_COUNT :: 2
MESH_TILE_COUNT :: MESH_TILE_GRID_COUNT * MESH_TILE_GRID_COUNT

mesh_tile_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 45, {})
    }

    {
        a: f32 = 4
        extents: b3.Vec3 = {a, 0.5 * a, a}
        material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()

        box: ^b3.MeshData = b3.CreateBoxMesh({0, 0, 0}, extents, true)
        meshes: [MESH_TILE_COUNT]b3.CompoundMeshDef
        transform: b3.Transform = b3.Transform_identity
        transform.p.y = -0.5 * a

        index: int = 0
        for i in 0 ..< MESH_TILE_GRID_COUNT {
            transform.p.x = (2 * f32(i) - MESH_TILE_GRID_COUNT) * a

            for j in 0 ..< MESH_TILE_GRID_COUNT {
                transform.p.z = (2 * f32(j) - MESH_TILE_GRID_COUNT) * a

                transform.p.y = b3o.RandomFloatRange(-0.5, 0.25) * a

                assert(index < MESH_TILE_COUNT)

                meshes[index].meshData = box
                meshes[index].transform = transform
                meshes[index].scale = {1, 1, 1}
                meshes[index].materials = &material
                meshes[index].materialCount = 1

                index += 1
            }
        }

        def: b3.CompoundDef
        def.meshes = raw_data(meshes[:])
        def.meshCount = MESH_TILE_COUNT

        compound = b3.CreateCompound(def)
        b3.DestroyMesh(box)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateBakedCompoundShape(ground_id, shape_def, compound)
    }
}

mesh_tile_render :: proc(ctx: ^b3o.SampleContext) {
    draw_origin_axes(1)

    b3o.DrawTextLine(ctx, "compound instance count = %d, byte count = %d", compound.meshCount, compound.byteCount)

    tree_bytes: i32 = compound.tree.nodeCount * i32(size_of(b3.TreeNode))
    b3o.DrawTextLine(ctx, "compound tree byte count = %d, height = %d", tree_bytes, b3o.CompoundTreeHeight(compound))
}

// ------------------------------------------------------------------------------------------------
// Village
// ------------------------------------------------------------------------------------------------

// The C++ builds a smaller village in a debug build; the tests do too (the software draw of 40000 hulls takes a minute)
when ODIN_DEBUG || ODIN_TEST {
    VILLAGE_GRID_COUNT :: 8
} else {
    VILLAGE_GRID_COUNT :: 200
}
VILLAGE_A :: f32(4)
VILLAGE_CAPSULE_CAPACITY :: VILLAGE_GRID_COUNT * VILLAGE_GRID_COUNT / 8 + 1
VILLAGE_HULL_COUNT :: VILLAGE_GRID_COUNT * VILLAGE_GRID_COUNT
VILLAGE_SPHERE_CAPACITY :: VILLAGE_GRID_COUNT * VILLAGE_GRID_COUNT / 8 + 1
VILLAGE_MESH_GRID_COUNT :: VILLAGE_GRID_COUNT / 4
VILLAGE_MESH_COUNT :: VILLAGE_MESH_GRID_COUNT * VILLAGE_MESH_GRID_COUNT
VILLAGE_MATERIAL_CAPACITY :: 5
VILLAGE_STRESS_MAX :: 100000

VillageBoxQuery :: struct {
    aabb: b3.AABB,
    shape_count: i32,
    child_count: i32,
}

StressRay :: struct {
    origin: b3.Pos,
    translation: b3.Vec3,
}

@(private = "file")
village_capsules: [VILLAGE_CAPSULE_CAPACITY]b3.CompoundCapsuleDef
@(private = "file")
village_hulls: [VILLAGE_HULL_COUNT]b3.CompoundHullDef
@(private = "file")
village_spheres: [VILLAGE_SPHERE_CAPACITY]b3.CompoundSphereDef
@(private = "file")
village_meshes: [VILLAGE_MESH_COUNT]b3.CompoundMeshDef
@(private = "file")
village_stress_rays: [VILLAGE_STRESS_MAX]StressRay
@(private = "file")
village_stress_boxes: [VILLAGE_STRESS_MAX]b3.AABB
@(private = "file")
village_stress_ray_count: i32
@(private = "file")
village_stress_box_count: i32
@(private = "file")
village_stress_queries: bool
@(private = "file")
village_mover: shared.GeometricMover
@(private = "file")
village_world_width: f32
@(private = "file")
village_ray_origin: b3.Pos
// The stress arrays hold this many entries made by create_stress_queries
@(private = "file")
village_stress_made_rays: int
@(private = "file")
village_stress_made_boxes: int

overlap_result_fcn :: proc "c" (shape_id: b3.ShapeId, user_context: rawptr) -> bool {
    overlap: ^bool = cast(^bool)user_context
    overlap^ = true
    return false
}

count_compound_child_fcn :: proc "c" (compound: ^b3.CompoundData, child_index: i32, user_context: rawptr) -> bool {
    count: ^i32 = cast(^i32)user_context
    count^ += 1
    return true
}

// The world query only reaches the compound as a whole, so descend into its children like a game would
village_box_query_fcn :: proc "c" (shape_id: b3.ShapeId, user_context: rawptr) -> bool {
    query: ^VillageBoxQuery = cast(^VillageBoxQuery)user_context
    query.shape_count += 1

    if b3.Shape_GetType(shape_id) == .compoundShape {
        body_transform: b3.WorldTransform = b3.Body_GetTransform(b3.Shape_GetBody(shape_id))
        world_to_local: b3.Transform = b3.InvMulWorldTransforms(body_transform, b3.WorldTransform_identity)
        local_box: b3.AABB = b3.AABB_Transform(world_to_local, query.aabb)
        b3o.QueryCompoundPtr(compound, local_box, count_compound_child_fcn, &query.child_count)
    }

    return true
}

village_create :: proc(ctx: ^b3o.SampleContext) {
    village_world_width = 2 * VILLAGE_GRID_COUNT * VILLAGE_A
    village_stress_ray_count = 1000
    village_stress_box_count = 1000
    village_stress_queries = false
    village_stress_made_rays = 0
    village_stress_made_boxes = 0

    position: b3.Pos = {0, 10, 0}
    if !ctx.restart {
        b3o.SetView(ctx, 45, 10, 5, position)
    }

    ctx.launch_speed_scale = 2
    mover_def: shared.GeometricMoverDef = shared.DefaultGeometricMoverDef()
    mover_def.position = position
    shared.GeometricMoverInit(&village_mover)
    shared.GeometricMoverCreate(&village_mover, ctx.world, &mover_def)

    {
        a: f32 = VILLAGE_A
        extents: b3.Vec3 = {a, 0.5 * a, a}
        material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()
        box: b3.BoxHull = b3.MakeBoxHull(extents.x, extents.y, extents.z)

        transform: b3.Transform = b3.Transform_identity

        capsule_index: int = 0
        hull_index: int = 0
        sphere_index: int = 0

        for i in 0 ..< VILLAGE_GRID_COUNT {
            transform.p.x = (2 * f32(i) - VILLAGE_GRID_COUNT) * a

            for j in 0 ..< VILLAGE_GRID_COUNT {
                transform.p.z = (2 * f32(j) - VILLAGE_GRID_COUNT) * a
                transform.p.y = b3o.RandomFloatRange(-0.25, 0.125) * a

                assert(hull_index < VILLAGE_HULL_COUNT)

                if (i & 1) != 0 && (j & 1) != 0 {
                    p1: b3.Vec3 = transform.p + b3o.RandomVec3({-a, a, -a}, {a, 2 * a, a})
                    p2: b3.Vec3 = transform.p + b3o.RandomVec3({-a, a, -a}, {a, 2 * a, a})
                    radius: f32 = b3o.RandomFloatRange(0.1, 0.5)

                    if capsule_index < sphere_index {
                        assert(capsule_index < VILLAGE_CAPSULE_CAPACITY)
                        village_capsules[capsule_index].capsule = {p1, p2, radius}
                        village_capsules[capsule_index].material = material
                        village_capsules[capsule_index].material.userMaterialId = 1
                        capsule_index += 1
                    } else {
                        assert(sphere_index < VILLAGE_CAPSULE_CAPACITY)
                        village_spheres[sphere_index].sphere = {p1, radius}
                        village_spheres[sphere_index].material = material
                        village_spheres[sphere_index].material.userMaterialId = 2
                        sphere_index += 1
                    }
                }

                village_hulls[hull_index].hull = &box.base
                village_hulls[hull_index].transform = transform
                village_hulls[hull_index].material = material
                village_hulls[hull_index].material.userMaterialId = 3

                hull_index += 1
            }
        }

        assert(capsule_index <= VILLAGE_CAPSULE_CAPACITY)
        assert(hull_index == VILLAGE_HULL_COUNT)
        assert(sphere_index <= VILLAGE_SPHERE_CAPACITY)

        b: f32 = 4 * a
        mesh_materials: [VILLAGE_MATERIAL_CAPACITY]b3.SurfaceMaterial

        // Without the building mesh the village still stands, just with no buildings
        path_buffer: [256]u8
        building_mesh: ^b3.MeshData = shared.CreateMeshData(shared.MeshPath("building.obj", path_buffer[:]), 1, false, false, true, true)

        material_count: int = 0
        if building_mesh != nil {
            material_count = int(building_mesh.materialCount)
        }
        assert(material_count <= VILLAGE_MATERIAL_CAPACITY)

        for i in 0 ..< material_count {
            mesh_materials[i] = b3.DefaultSurfaceMaterial()
            if i == 0 {
                mesh_materials[i].friction = 0
            } else if i == 1 {
                mesh_materials[i].restitution = 0.5
            }
            mesh_materials[i].userMaterialId = u64(i + 42)
        }

        transform = b3.Transform_identity

        mesh_index: int = 0
        for i in 0 ..< VILLAGE_MESH_GRID_COUNT {
            if building_mesh == nil { break }
            transform.p.x = (2 * f32(i) - VILLAGE_MESH_GRID_COUNT) * b + 0.5 * b

            for j in 0 ..< VILLAGE_MESH_GRID_COUNT {
                transform.p.y = 0.5 * a
                transform.p.z = (2 * f32(j) - VILLAGE_MESH_GRID_COUNT) * b + 0.5 * b
                transform.q = b3.MakeQuatFromAxisAngle({0, 1, 0}, b3o.RandomFloatRange(-b3.PI, b3.PI))

                assert(mesh_index < VILLAGE_MESH_COUNT)

                village_meshes[mesh_index].meshData = building_mesh
                village_meshes[mesh_index].transform = transform
                village_meshes[mesh_index].scale = b3o.RandomVec3({0.5, 0.5, 0.5}, {2, 2, 2})

                if (mesh_index & 1) != 0 {
                    village_meshes[mesh_index].scale.x = -village_meshes[mesh_index].scale.x
                }

                if (mesh_index & 3) != 0 {
                    village_meshes[mesh_index].scale.z = -village_meshes[mesh_index].scale.z
                }

                village_meshes[mesh_index].materials = raw_data(mesh_materials[:])
                village_meshes[mesh_index].materialCount = i32(material_count)

                mesh_index += 1
            }
        }

        assert(building_mesh == nil || mesh_index == VILLAGE_MESH_COUNT)

        def: b3.CompoundDef
        def.capsules = raw_data(village_capsules[:])
        def.capsuleCount = int(capsule_index)
        def.hulls = raw_data(village_hulls[:])
        def.hullCount = VILLAGE_HULL_COUNT
        def.meshes = raw_data(village_meshes[:]) if building_mesh != nil else nil
        def.meshCount = int(mesh_index)
        def.spheres = raw_data(village_spheres[:])
        def.sphereCount = int(sphere_index)

        compound = b3.CreateCompound(def)

        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-1, -0.5, 2}
        body_def.rotation = b3.MakeQuatFromAxisAngle({0, 1, 0}, -1.15 * b3.PI)
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateBakedCompoundShape(ground_id, shape_def, compound)

        shared.DestroyMeshData(building_mesh)
    }

    village_ray_origin = {-0.45 * village_world_width, 20, -0.45 * village_world_width}
}

village_keyboard :: proc(ctx: ^b3o.SampleContext, key: b3o.Key) {
    if key == .T {
        b3o.ToggleThirdPerson(ctx)
    }
}

// Fixed seed so timings compare across runs and builds. The C++ swaps g_randomSeed; the sample owns its generator here (same XorShift32), which leaves
// the seed of the sample alone.
@(private = "file")
create_stress_queries :: proc() {
    rng: shared.Rng = {seed = 271828}

    h: f32 = 0.45 * village_world_width

    for i in 0 ..< int(village_stress_ray_count) {
        ray: ^StressRay = &village_stress_rays[i]
        ray.origin = {shared.RngFloatRange(&rng, -h, h), 20, shared.RngFloatRange(&rng, -h, h)}
        ray.translation = {shared.RngFloatRange(&rng, -10, 10), -40, shared.RngFloatRange(&rng, -10, 10)}
    }
    village_stress_made_rays = int(village_stress_ray_count)

    for i in 0 ..< int(village_stress_box_count) {
        center: b3.Vec3 = {shared.RngFloatRange(&rng, -h, h), shared.RngFloatRange(&rng, 0, 8), shared.RngFloatRange(&rng, -h, h)}
        extents: b3.Vec3 = {shared.RngFloatRange(&rng, 0.5, 4), shared.RngFloatRange(&rng, 0.5, 4), shared.RngFloatRange(&rng, 0.5, 4)}
        village_stress_boxes[i] = {center - extents, center + extents}
    }
    village_stress_made_boxes = int(village_stress_box_count)
}

@(private = "file")
run_stress_queries :: proc(ctx: ^b3o.SampleContext) {
    filter: b3.QueryFilter = b3.DefaultQueryFilter()

    ticks: u64 = b3.GetTicks()

    ray_hit_count: int = 0
    for i in 0 ..< village_stress_made_rays {
        ray: StressRay = village_stress_rays[i]
        cast_context: b3o.CastClosestContext
        _ = b3.World_CastRay(ctx.world, ray.origin, ray.translation, filter, b3o.CastClosestCallback, &cast_context)
        ray_hit_count += 1 if cast_context.hit else 0
    }

    ray_time: f32 = b3.GetMillisecondsAndReset(&ticks)

    query: VillageBoxQuery
    for i in 0 ..< village_stress_made_boxes {
        box: b3.AABB = village_stress_boxes[i]
        query.aabb = box
        _ = b3.World_OverlapAABB(ctx.world, box, filter, village_box_query_fcn, &query)
    }

    box_time: f32 = b3.GetMilliseconds(ticks)

    ray_count: int = village_stress_made_rays
    box_count: int = village_stress_made_boxes

    b3o.DrawTextLine(ctx, "rays = %d, hits = %d", ray_count, ray_hit_count)
    b3o.DrawTextLine(ctx, "ray time = %.3f ms, ave = %.3f us", ray_time, 1000 * ray_time / f32(max(ray_count, 1)))
    b3o.DrawTextLine(ctx, "aabb queries = %d, shapes = %d, children = %d", box_count, query.shape_count, query.child_count)
    b3o.DrawTextLine(ctx, "aabb time = %.3f ms, ave = %.3f us", box_time, 1000 * box_time / f32(max(box_count, 1)))
}

village_controls :: proc(ctx: ^b3o.SampleContext) {
    changed: bool = b3o.UiCheckbox(ctx.ui, "Query Stress", &village_stress_queries)
    changed = b3o.UiSliderInt(ctx.ui, "Rays", &village_stress_ray_count, 1, VILLAGE_STRESS_MAX) || changed
    changed = b3o.UiSliderInt(ctx.ui, "AABB Queries", &village_stress_box_count, 1, VILLAGE_STRESS_MAX) || changed

    if changed && village_stress_queries {
        create_stress_queries()
    }
}

village_render :: proc(ctx: ^b3o.SampleContext) {
    draw_origin_axes(4)

    b3o.DrawTextLine(ctx, "surface type = %d", int(ctx.user_material_id))
    b3o.DrawTextLine(ctx, "compound capsules/hulls/meshes/sphere = %d / %d / %d / %d", compound.capsuleCount,
        compound.hullCount, compound.meshCount, compound.sphereCount)
    b3o.DrawTextLine(ctx, "compound byte count = %d", compound.byteCount)

    tree_bytes: i32 = compound.tree.nodeCount * i32(size_of(b3.TreeNode))
    b3o.DrawTextLine(ctx, "compound tree byte count = %d, height = %d", tree_bytes, b3o.CompoundTreeHeight(compound))

    // not ported: GetLastCompoundDrawStats ("compound children drawn"), the debug draw of the framework does not cull compound children
}

village_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    input: b3o.MoverInput = b3o.GetMoverInput(ctx)
    if input.jump {
        shared.GeometricMoverJump(&village_mover)
    }

    speed_scale: f32 = 1
    if input.walk {
        speed_scale = 0.25
    } else if village_mover.onGround && input.sprint {
        speed_scale = 1.5
    }
    mover_time_step: f32 = 1 / ctx.hertz if ctx.hertz > 0 else 0
    shared.GeometricMoverUpdate(&village_mover, mover_time_step, input.forward, input.right, input.throttle, speed_scale)

    if ctx.third_person {
        ctx.camera.pivot = village_mover.position
        b3o.CameraUpdate(&ctx.camera)
    }

    shared.GeometricMoverDraw(&village_mover)

    b3o.DrawTextLine(ctx, "third person (T) = %d", int(ctx.third_person))

    if village_stress_queries {
        if village_stress_made_rays == 0 || village_stress_made_boxes == 0 {
            create_stress_queries()
        }
        run_stress_queries(ctx)
    }

    translation: b3.Vec3 = {10, -40, -5}
    filter: b3.QueryFilter = b3.DefaultQueryFilter()

    {
        cast_context: b3o.CastClosestContext
        _ = b3.World_CastRay(ctx.world, village_ray_origin, translation, filter, b3o.CastClosestCallback, &cast_context)

        b3o.DrawLine(village_ray_origin, b3.OffsetPos(village_ray_origin, translation), b3o.MakeColor(.AliceBlue))
        if cast_context.hit {
            p1: b3.Pos = cast_context.point
            p2: b3.Pos = p1 + 0.5 * cast_context.normal
            b3o.DrawLine(p1, p2, b3o.MakeColor(.Yellow))
            b3o.DrawPoint(p1, 8, b3o.MakeColor(.LightCoral))
            b3o.DrawTextLine(ctx, "ray hit triangle/child/material = %d / %d / %d", cast_context.triangle_index, cast_context.child_index,
                int(cast_context.material_id))
        } else {
            b3o.DrawTextLine(ctx, "ray miss")
        }
    }

    {
        cast_context: b3o.CastClosestContext
        origin: b3.Pos = village_ray_origin - b3.Vec3{1, 0, 1}
        point: b3.Vec3 = b3.Vec3_zero
        proxy: b3.ShapeProxy = {&point, 1, 0.25}
        _ = b3.World_CastShape(ctx.world, origin, proxy, translation, filter, b3o.CastClosestCallback, &cast_context)

        b3o.DrawLine(origin, b3.OffsetPos(origin, translation), b3o.MakeColor(.AliceBlue))
        if cast_context.hit {
            position: b3.Pos = b3.OffsetPos(origin, cast_context.fraction * translation)
            p1: b3.Pos = cast_context.point
            p2: b3.Pos = p1 + 0.5 * cast_context.normal
            b3o.DrawLine(p1, p2, b3o.MakeColor(.Yellow))
            b3o.DrawPoint(p1, 8, b3o.MakeColor(.LightCoral))
            sphere: b3.Sphere = {b3.Vec3_zero, 0.25}
            b3o.DrawSolidSphere({position, b3.Quat_identity}, sphere, b3o.MakeColor(.Orchid))
            b3o.DrawTextLine(ctx, "shape hit triangle/child/material = %d / %d / %d", cast_context.triangle_index, cast_context.child_index,
                int(cast_context.material_id))
        } else {
            b3o.DrawTextLine(ctx, "shape miss")
        }
    }

    {
        overlap: bool = false
        origin: b3.Pos = {village_ray_origin.x - 1, 2, village_ray_origin.z - 1}
        point: b3.Vec3 = b3.Vec3_zero
        proxy: b3.ShapeProxy = {&point, 1, 0.3}
        _ = b3.World_OverlapShape(ctx.world, origin, proxy, filter, overlap_result_fcn, &overlap)

        color: b3.HexColor = .DarkMagenta if overlap else .DarkSeaGreen
        sphere: b3.Sphere = {b3.Vec3_zero, 0.3}
        b3o.DrawSolidSphere({origin, b3.Quat_identity}, sphere, b3o.MakeColor(color))
    }

    if village_ray_origin.x > 0.45 * village_world_width {
        village_ray_origin.x = -0.45 * village_world_width
        village_ray_origin.z += 8
    }

    if village_ray_origin.z > 0.45 * village_world_width {
        village_ray_origin.z = -0.45 * village_world_width
    }

    time_step: f32 = 0
    if dt > 0 {
        time_step = 1 / ctx.hertz if ctx.hertz > 0 else 0
    }

    village_ray_origin.x += 2 * time_step
}
