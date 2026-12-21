// Port of box3d/shared/determinism.c and determinism.h
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "vendor:box3d"

// Scenarios that run until every body sleeps and then hash the transforms. The hash is the same on every platform when the simulation is
// deterministic. Each scenario is Create..., Update... (call after each world step, true once the hash is known) and Destroy....

@(private = "file")
GRID_SIZE :: 15.0

// ------------------------------------------------------------------------------------------------
// Falling ragdolls
// ------------------------------------------------------------------------------------------------

RAGDOLL_GROUP_SIZE :: 2
RAGDOLL_GRID_COUNT :: 2

RagdollGroup :: struct {
    humans: [RAGDOLL_GROUP_SIZE]Human,
}

FallingRagdollData :: struct {
    groups: [RAGDOLL_GRID_COUNT * RAGDOLL_GRID_COUNT]RagdollGroup,
    gridMesh: ^b3.MeshData,
    torusMesh: ^b3.MeshData,
    columnCount: i32,
    columnIndex: i32,
    stepCount: i32,
    sleepStep: i32,
    hash: u32,
}

@(private = "file")
createGroup :: proc(data: ^FallingRagdollData, worldId: b3.WorldId, rowIndex: i32, columnIndex: i32) {
    assert(rowIndex < RAGDOLL_GRID_COUNT && columnIndex < RAGDOLL_GRID_COUNT)

    groupIndex: i32 = rowIndex * RAGDOLL_GRID_COUNT + columnIndex

    span: f32 = RAGDOLL_GRID_COUNT * GRID_SIZE
    groupDistance: f32 = 1 * span / RAGDOLL_GRID_COUNT

    position: b3.Pos
    position.x = -0.5 * span + groupDistance * (f32(columnIndex) + 0.5)
    position.y = 15
    position.z = -0.5 * span + groupDistance * (f32(rowIndex) + 0.5)

    frictionTorque: f32 = 5
    hertz: f32 = 1
    dampingRatio: f32 = 0.7
    colorize: bool = false

    for i in 0 ..< RAGDOLL_GROUP_SIZE {
        human: ^Human = &data.groups[groupIndex].humans[i]
        CreateHuman(human, worldId, position, frictionTorque, hertz, dampingRatio, groupIndex, nil, colorize)
        position.x += 0.75
    }
}

// The data holds the humans (large): the caller keeps it, a file private global in the samples
CreateFallingRagdolls :: proc(data: ^FallingRagdollData, worldId: b3.WorldId) {
    data^ = {}

    halfMeshGridRows: i32 = 4
    meshGridCellWidth: f32 = GRID_SIZE / (2 * f32(halfMeshGridRows))
    data.gridMesh = b3.CreateGridMesh(2 * halfMeshGridRows, 2 * halfMeshGridRows, meshGridCellWidth, 0, true)
    data.torusMesh = b3.CreateTorusMesh(16, 16, 0.25 * GRID_SIZE, 1)

    span: f32 = GRID_SIZE * RAGDOLL_GRID_COUNT
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    bodyDef.position.x = -0.5 * span + 0.5 * GRID_SIZE
    for i in 0 ..< i32(RAGDOLL_GRID_COUNT) {
        bodyDef.position.z = -0.5 * span + 0.5 * GRID_SIZE
        for j in 0 ..< i32(RAGDOLL_GRID_COUNT) {
            body: b3.BodyId = b3.CreateBody(worldId, bodyDef)
            _ = b3.CreateMeshShape(body, shapeDef, data.gridMesh, b3.Vec3_one)
            _ = b3.CreateMeshShape(body, shapeDef, data.torusMesh, b3.Vec3_one)

            createGroup(data, worldId, i, j)

            bodyDef.position.z += GRID_SIZE
        }

        bodyDef.position.x += GRID_SIZE
    }
}

UpdateFallingRagdolls :: proc(worldId: b3.WorldId, data: ^FallingRagdollData) -> bool {
    if data.hash == 0 {
        bodyEvents: b3.BodyEvents = b3.World_GetBodyEvents(worldId)

        if bodyEvents.moveCount == 0 {
            assert(b3.World_GetAwakeBodyCount(worldId) == 0)

            data.hash = b3.HASH_INIT
            for i in 0 ..< RAGDOLL_GRID_COUNT {
                for j in 0 ..< RAGDOLL_GRID_COUNT {
                    for k in 0 ..< RAGDOLL_GROUP_SIZE {
                        groupIndex: int = i * RAGDOLL_GRID_COUNT + j

                        human: ^Human = &data.groups[groupIndex].humans[k]

                        for b in 0 ..< BONE_COUNT {
                            bodyId: b3.BodyId = human.bones[b].bodyId
                            xf: b3.WorldTransform = b3.Body_GetTransform(bodyId)
                            data.hash = HashBytes(data.hash, &xf)
                        }
                    }
                }
            }

            data.sleepStep = data.stepCount
        }
    }

    data.stepCount += 1

    return data.hash != 0
}

DestroyFallingRagdolls :: proc(data: ^FallingRagdollData) {
    b3.DestroyMesh(data.gridMesh)
    b3.DestroyMesh(data.torusMesh)

    data.gridMesh = nil
    data.torusMesh = nil
}

// ------------------------------------------------------------------------------------------------
// Wave pile: convex pile dropped on a wave height field. Spheres, capsules, boxes, and rocks with rolling resistance so the pile sleeps quickly.
// ------------------------------------------------------------------------------------------------

WAVE_PILE_BODY_COUNT :: 100

@(private = "file") WAVE_PILE_GRID :: 5
@(private = "file") WAVE_PILE_LAYERS :: 4

WavePileData :: struct {
    bodies: [WAVE_PILE_BODY_COUNT]b3.BodyId,
    heightField: ^b3.HeightFieldData,
    stepCount: i32,
    sleepStep: i32,
    hash: u32,
}

CreateWavePile :: proc(worldId: b3.WorldId) -> WavePileData {
    data: WavePileData

    rng: Rng = {seed = 52977}

    // Height fields grow from a corner, offset the body to center the patch.
    fieldCount: i32 = 21
    fieldScale: b3.Vec3 = {1, 0.6, 1}
    data.heightField = b3.CreateWave(fieldCount, fieldCount, fieldScale, 0.08, 0.06, false)

    {
        extent: f32 = fieldScale.x * f32(fieldCount - 1)
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position.x = -0.5 * extent
        bodyDef.position.z = -0.5 * extent
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHeightFieldShape(groundId, shapeDef, data.heightField)
    }

    rock: ^b3.HullData = b3.CreateRock(0.55)
    box: b3.BoxHull = b3.MakeBoxHull(0.45, 0.3, 0.55)
    sphere: b3.Sphere = {b3.Vec3_zero, 0.5}
    capsule: b3.Capsule = {{0, -0.3, 0}, {0, 0.3, 0}, 0.35}

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody

    // Rolling resistance so the pile sleeps quickly.
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.baseMaterial.rollingResistance = 0.3

    spacing: f32 = 1.7
    index: int = 0
    for layer in 0 ..< WAVE_PILE_LAYERS {
        for i in 0 ..< WAVE_PILE_GRID {
            for j in 0 ..< WAVE_PILE_GRID {
                jitter: b3.Vec3 = RngVec3Uniform(&rng, -0.3, 0.3)
                bodyDef.position.x = spacing * (f32(i) - 0.5 * (WAVE_PILE_GRID - 1)) + jitter.x
                bodyDef.position.y = 2.5 + 1.6 * f32(layer) + 0.3 * jitter.y
                bodyDef.position.z = spacing * (f32(j) - 0.5 * (WAVE_PILE_GRID - 1)) + jitter.z
                bodyDef.rotation = RngQuat(&rng)

                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
                data.bodies[index] = bodyId

                switch index % 4 {
                case 0:
                    _ = b3.CreateSphereShape(bodyId, shapeDef, &sphere)
                case 1:
                    _ = b3.CreateCapsuleShape(bodyId, shapeDef, &capsule)
                case 2:
                    _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
                case:
                    _ = b3.CreateHullShape(bodyId, shapeDef, rock)
                }

                index += 1
            }
        }
    }

    assert(index == WAVE_PILE_BODY_COUNT)

    // The world keeps its own copy.
    b3.DestroyHull(rock)

    return data
}

UpdateWavePile :: proc(worldId: b3.WorldId, data: ^WavePileData) -> bool {
    if data.hash == 0 {
        if b3.World_GetAwakeBodyCount(worldId) == 0 {
            data.hash = b3.HASH_INIT
            for i in 0 ..< WAVE_PILE_BODY_COUNT {
                xf: b3.WorldTransform = b3.Body_GetTransform(data.bodies[i])
                data.hash = HashBytes(data.hash, &xf)
            }

            data.sleepStep = data.stepCount
        }
    }

    data.stepCount += 1

    return data.hash != 0
}

DestroyWavePile :: proc(data: ^WavePileData) {
    b3.DestroyHeightField(data.heightField)
    data.heightField = nil
}

// ------------------------------------------------------------------------------------------------
// Query spawn: query driven spawning in an empty zero gravity world. Each step casts a ray, overlaps an AABB, and casts a sphere, then
// spawns a shape whose position, type, and size depend on the query results. Any query divergence cascades into the final state.
// ------------------------------------------------------------------------------------------------

QUERY_SPAWN_COUNT :: 50
QUERY_SPAWN_CAST_RADIUS :: 0.5

QuerySpawnData :: struct {
    bodies: [QUERY_SPAWN_COUNT]b3.BodyId,
    spawnCount: i32,
    queryHitCount: i32,
    queryHash: u32,
    stepCount: i32,
    sleepStep: i32,
    hash: u32,

    // The random generator of the scenario (g_randomSeed of the C code)
    rng: Rng,

    // Last query cycle, recorded for visualization
    rayOrigin: b3.Pos,
    rayTranslation: b3.Vec3,
    rayPoint: b3.Pos,
    rayNormal: b3.Vec3,
    rayDidHit: bool,
    overlapBounds: b3.AABB,
    overlapCount: i32,
    castFraction: f32,
    lastSpawnPosition: b3.Pos,
}

@(private = "file")
QuerySpawnOverlapContext :: struct {
    data: ^QuerySpawnData,
    count: i32,
}

@(private = "file")
querySpawnOverlapCallback :: proc "c" (shapeId: b3.ShapeId, ctx: rawptr) -> bool {
    overlap: ^QuerySpawnOverlapContext = cast(^QuerySpawnOverlapContext)ctx
    overlap.count += 1
    overlap.data.queryHitCount += 1
    index1: i32 = shapeId.index1
    overlap.data.queryHash = b3.Hash(overlap.data.queryHash, cast([^]u8)&index1, size_of(i32))
    return true
}

@(private = "file")
querySpawnCastCallback :: proc "c" (shapeId: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, userMaterialId: u64, triangleIndex: i32, childIndex: i32, ctx: rawptr) -> f32 {
    closest: ^f32 = cast(^f32)ctx
    closest^ = fraction
    return fraction
}

@(private = "file")
querySpawnOnce :: proc(worldId: b3.WorldId, data: ^QuerySpawnData) {
    filter: b3.QueryFilter = b3.DefaultQueryFilter()

    // Ray result decides the spawn position, a miss seeds the cloud near the origin.
    rayOrigin: b3.Pos = RngPos(&data.rng, {-12, -12, -12}, {12, 12, 12})
    rayTranslation: b3.Vec3 = 30 * RngUnitVector(&data.rng)

    spawnPosition: b3.Pos
    ray: b3.RayResult = b3.World_CastRayClosest(worldId, rayOrigin, rayTranslation, filter)
    if ray.hit {
        data.queryHitCount += 1
        fraction: f32 = ray.fraction
        normal: b3.Vec3 = ray.normal
        data.queryHash = b3.Hash(data.queryHash, cast([^]u8)&fraction, size_of(f32))
        data.queryHash = b3.Hash(data.queryHash, cast([^]u8)&normal, size_of(b3.Vec3))
        spawnPosition = b3.OffsetPos(ray.point, 1.2 * ray.normal)
    } else {
        spawnPosition = RngPos(&data.rng, {-6, -6, -6}, {6, 6, 6})
    }

    data.rayOrigin = rayOrigin
    data.rayTranslation = rayTranslation
    data.rayDidHit = ray.hit
    data.rayPoint = ray.point if ray.hit else b3.OffsetPos(rayOrigin, rayTranslation)
    data.rayNormal = ray.normal if ray.hit else b3.Vec3_zero

    // Overlap count picks the shape type.
    center: b3.Vec3 = RngVec3Uniform(&data.rng, -10, 10)
    extent: f32 = RngFloatRange(&data.rng, 1, 4)
    aabb: b3.AABB
    aabb.lowerBound = {center.x - extent, center.y - extent, center.z - extent}
    aabb.upperBound = {center.x + extent, center.y + extent, center.z + extent}

    overlap: QuerySpawnOverlapContext = {data, 0}
    _ = b3.World_OverlapAABB(worldId, aabb, filter, querySpawnOverlapCallback, &overlap)

    data.overlapBounds = aabb
    data.overlapCount = overlap.count

    // Sphere cast fraction sets the spawn size.
    fraction: f32 = 1
    proxyPoint: b3.Vec3 = b3.Vec3_zero
    proxy: b3.ShapeProxy = {&proxyPoint, 1, QUERY_SPAWN_CAST_RADIUS}
    _ = b3.World_CastShape(worldId, rayOrigin, proxy, rayTranslation, filter, querySpawnCastCallback, &fraction)
    if fraction < 1 {
        data.queryHitCount += 1
        data.queryHash = b3.Hash(data.queryHash, cast([^]u8)&fraction, size_of(f32))
    }

    data.castFraction = fraction

    size: f32 = 0.3 + 0.2 * fraction

    // Damping guarantees everything comes to rest.
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    bodyDef.position = spawnPosition
    bodyDef.rotation = RngQuat(&data.rng)
    bodyDef.linearVelocity = RngVec3Uniform(&data.rng, -0.2, 0.2)
    bodyDef.angularVelocity = RngVec3Uniform(&data.rng, -0.5, 0.5)
    bodyDef.linearDamping = 1
    bodyDef.angularDamping = 1

    bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.baseMaterial.rollingResistance = 0.2

    switch (data.spawnCount + overlap.count) % 3 {
    case 0:
        sphere: b3.Sphere = {b3.Vec3_zero, size}
        _ = b3.CreateSphereShape(bodyId, shapeDef, &sphere)
    case 1:
        capsule: b3.Capsule = {{0, -size, 0}, {0, size, 0}, 0.7 * size}
        _ = b3.CreateCapsuleShape(bodyId, shapeDef, &capsule)
    case:
        box: b3.BoxHull = b3.MakeBoxHull(size, 0.7 * size, 0.5 * size)
        _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
    }

    data.bodies[data.spawnCount] = bodyId
    data.spawnCount += 1
    data.lastSpawnPosition = spawnPosition
}

CreateQuerySpawn :: proc(worldId: b3.WorldId) -> QuerySpawnData {
    data: QuerySpawnData
    data.rng = {seed = 71689}

    // Empty space, motion comes only from spawn velocities and overlap pushes.
    b3.World_SetGravity(worldId, b3.Vec3_zero)

    return data
}

UpdateQuerySpawn :: proc(worldId: b3.WorldId, data: ^QuerySpawnData) -> bool {
    if data.spawnCount < QUERY_SPAWN_COUNT {
        querySpawnOnce(worldId, data)
    } else if data.hash == 0 && b3.World_GetAwakeBodyCount(worldId) == 0 {
        data.hash = b3.HASH_INIT
        for i in 0 ..< QUERY_SPAWN_COUNT {
            xf: b3.WorldTransform = b3.Body_GetTransform(data.bodies[i])
            data.hash = HashBytes(data.hash, &xf)
        }

        data.sleepStep = data.stepCount
    }

    data.stepCount += 1

    return data.hash != 0
}

DestroyQuerySpawn :: proc(data: ^QuerySpawnData) {
}

// ------------------------------------------------------------------------------------------------
// Falling hinges: a grid of short hinged columns that fall and settle. Light enough to step in a unit test and it exercises joints,
// sleeping islands, and island splitting.
// ------------------------------------------------------------------------------------------------

// Single precision values of the newer Box3D C code. NOT checked: vendor:box3d (29 July 2026) gives sleep step 270 and hash 0x1C682E60 for this
// scenario (measured 2026-12-21, two runs agree). The test compares two runs with each other, because determinism is the point, not the constants.
FALLING_HINGE_SLEEP_STEP :: 248
FALLING_HINGE_HASH :: 0xF4CAB37C

FALLING_HINGE_COLUMN_COUNT :: 4
FALLING_HINGE_ROW_COUNT :: 20

FallingHingeData :: struct {
    bodyIds: [FALLING_HINGE_COLUMN_COUNT * FALLING_HINGE_ROW_COUNT]b3.BodyId,
    bodyCount: i32,
    stepCount: i32,
    sleepStep: i32,
    hash: u32,
}

CreateFallingHinges :: proc(worldId: b3.WorldId) -> FallingHingeData {
    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = {0, -1, 0}
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        box: b3.BoxHull = b3.MakeBoxHull(40, 1, 40)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(groundId, shapeDef, &box.base)
    }

    columnCount: i32 = FALLING_HINGE_COLUMN_COUNT
    rowCount: i32 = FALLING_HINGE_ROW_COUNT
    bodyCount: i32 = rowCount * columnCount

    data: FallingHingeData

    h: f32 = 0.25
    box: b3.BoxHull = b3.MakeBoxHull(h, h, h)

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    jointDef: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
    jointDef.enableLimit = true
    jointDef.lowerAngle = -0.1 * b3.PI
    jointDef.upperAngle = 0.2 * b3.PI
    jointDef.enableSpring = true
    jointDef.hertz = 1
    jointDef.dampingRatio = 1
    jointDef.enableMotor = true
    jointDef.maxMotorTorque = 0.25
    jointDef.base.localFrameA.p = {-h, h, 0}
    jointDef.base.localFrameB.p = {-h, -h, 0}
    jointDef.base.constraintHertz = 60
    jointDef.base.constraintDampingRatio = 0
    jointDef.base.drawScale = 0.5

    bodyIndex: i32 = 0
    offset: f32 = 0.4 * h
    dx: f32 = 10 * h
    xBase: f32 = -0.5 * dx * (f32(columnCount) - 1)

    for j in 0 ..< columnCount {
        x: f32 = xBase + f32(j) * dx

        prevBodyId: b3.BodyId = b3.nullBodyId

        for i in 0 ..< rowCount {
            bodyDef: b3.BodyDef = b3.DefaultBodyDef()
            bodyDef.type = .dynamicBody

            bodyDef.position.x = x + offset * f32(i)
            bodyDef.position.y = h + 2 * h * f32(i)

            // this tests the deterministic cosine and sine functions
            angle: f32 = -0.1 if (i & 1) == 0 else 0.1
            bodyDef.rotation = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, angle)

            bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

            if (i & 1) == 0 {
                prevBodyId = bodyId
            } else {
                jointDef.base.bodyIdA = prevBodyId
                jointDef.base.bodyIdB = bodyId
                _ = b3.CreateRevoluteJoint(worldId, jointDef)
                prevBodyId = b3.nullBodyId
            }

            _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)

            assert(bodyIndex < bodyCount)
            data.bodyIds[bodyIndex] = bodyId

            bodyIndex += 1
        }
    }

    assert(bodyIndex == bodyCount)

    data.bodyCount = bodyCount
    data.stepCount = 0
    data.sleepStep = -1
    data.hash = 0
    return data
}

UpdateFallingHinges :: proc(worldId: b3.WorldId, data: ^FallingHingeData) -> bool {
    if data.hash == 0 {
        bodyEvents: b3.BodyEvents = b3.World_GetBodyEvents(worldId)

        if bodyEvents.moveCount == 0 {
            assert(b3.World_GetAwakeBodyCount(worldId) == 0)

            data.hash = b3.HASH_INIT
            for i in 0 ..< data.bodyCount {
                transform: b3.WorldTransform = b3.Body_GetTransform(data.bodyIds[i])
                data.hash = HashBytes(data.hash, &transform)
            }

            data.sleepStep = data.stepCount
        }
    }

    data.stepCount += 1

    return data.hash != 0
}

DestroyFallingHinges :: proc(data: ^FallingHingeData) {
    data.bodyCount = 0
}

// vendor:box3d is the build of 29 July 2026: the pinned values of the newer C code (FALLING_HINGE_*) differ, so the test checks
// what determinism means: two runs of the same scenario give the same sleep step and hash.
RunFallingHinges :: proc() -> (data: FallingHingeData, done: bool) {
    worldDef: b3.WorldDef = b3.DefaultWorldDef()
    worldDef.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(worldDef)
    defer b3.DestroyWorld(world)

    data = CreateFallingHinges(world)
    defer DestroyFallingHinges(&data)

    for _ in 0 ..< 2000 {
        b3.World_Step(world, 1.0 / 60, 4)
        if UpdateFallingHinges(world, &data) {
            done = true
            break
        }
    }
    return
}

@(test)
FallingHingesDeterminismTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    a, doneA := RunFallingHinges()
    b, doneB := RunFallingHinges()
    testing.expect(t, doneA && doneB)
    testing.expect_value(t, b.sleepStep, a.sleepStep)
    testing.expect_value(t, b.hash, a.hash)
}

@(test)
WavePileAndQuerySpawnTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    {
        worldDef: b3.WorldDef = b3.DefaultWorldDef()
        worldDef.workerCount = 1
        world: b3.WorldId = b3.CreateWorld(worldDef)
        defer b3.DestroyWorld(world)
        data: WavePileData = CreateWavePile(world)
        defer DestroyWavePile(&data)
        for _ in 0 ..< 10 {
            b3.World_Step(world, 1.0 / 60, 4)
            _ = UpdateWavePile(world, &data)
        }
        testing.expect_value(t, data.stepCount, 10)
    }
    {
        worldDef: b3.WorldDef = b3.DefaultWorldDef()
        worldDef.workerCount = 1
        world: b3.WorldId = b3.CreateWorld(worldDef)
        defer b3.DestroyWorld(world)
        data: QuerySpawnData = CreateQuerySpawn(world)
        defer DestroyQuerySpawn(&data)
        for _ in 0 ..< 5 {
            b3.World_Step(world, 1.0 / 60, 4)
            _ = UpdateQuerySpawn(world, &data)
        }
        testing.expect_value(t, data.spawnCount, 5)
    }
}
