// Port of box3d/shared/benchmarks.c and benchmarks.h: the benchmark scenes, used by the Benchmark samples (samples/benchmark).
package box3d_shared

import b3 "../box3d"
import b3o ".."
import "core:math"
import "core:sync"
import "core:testing"

// The C++ code picks small scenes in a debug build (BENCHMARK_DEBUG). A software rendered sample and the tests cannot carry the release
// sizes (a million static bodies for Large World), so the small scenes are the default here; `-define:BOX3D_BENCHMARK_FULL=true` builds
// the release sizes of the C++ benchmarks.
BENCHMARK_FULL :: #config(BOX3D_BENCHMARK_FULL, false)
BENCHMARK_DEBUG :: !BENCHMARK_FULL

VILLAGE_STEP_COUNT :: 600

// One cast of the village curtain, kept for drawing
VillageCast :: struct {
    origin:   b3.Pos,
    point:    b3.Pos,
    normal:   b3.Vec3,
    fraction: f32,
    hit:      bool,
}

// The sphere casts from the latest village step, for drawing
VillageCurtain :: struct {
    casts:       []VillageCast,
    translation: b3.Vec3,
    radius:      f32,
}

@(private = "file")
bench_ground_shape: b3.ShapeId

// This is used by the sample app to draw a ground grid. Should only be used for box hulls.
GetGroundShapeId :: proc() -> b3.ShapeId {
    return bench_ground_shape
}

ResetGroundShapeId :: proc() {
    bench_ground_shape = b3.nullShapeId
}

// ------------------------------------------------------------------------------------------------
// Joint grid
// ------------------------------------------------------------------------------------------------

JOINT_GRID_N :: 10 when BENCHMARK_DEBUG else 100

@(private = "file")
joint_grid_bodies: [JOINT_GRID_N * JOINT_GRID_N]b3.BodyId

CreateJointGrid :: proc(worldId: b3.WorldId) {
    b3.World_EnableSleeping(worldId, false)

    n: int = JOINT_GRID_N
    index: int = 0

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.filter.categoryBits = 2
    shapeDef.filter.maskBits = u64(~u32(2))

    sphere: b3.Sphere = {{0, 0, 0}, 0.4}

    jointDef: b3.SphericalJointDef = b3.DefaultSphericalJointDef()
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.enableSleep = false

    for k in 0 ..< n {
        for i in 0 ..< n {
            fk: f32 = f32(k)
            fi: f32 = f32(i)

            if i == 0 {
                bodyDef.type = .staticBody
            } else {
                bodyDef.type = .dynamicBody
            }

            bodyDef.position = {fk, -fi, 0}

            body: b3.BodyId = b3.CreateBody(worldId, bodyDef)
            _ = b3.CreateSphereShape(body, shapeDef, sphere)

            if i > 0 {
                jointDef.base.bodyIdA = joint_grid_bodies[index - 1]
                jointDef.base.bodyIdB = body
                jointDef.base.localFrameA.p = {0, -0.5, 0}
                jointDef.base.localFrameB.p = {0, 0.5, 0}
                _ = b3.CreateSphericalJoint(worldId, jointDef)
            }

            if k > 0 {
                jointDef.base.bodyIdA = joint_grid_bodies[index - n]
                jointDef.base.bodyIdB = body
                jointDef.base.localFrameA.p = {0.5, 0, 0}
                jointDef.base.localFrameB.p = {-0.5, 0, 0}
                _ = b3.CreateSphericalJoint(worldId, jointDef)
            }

            joint_grid_bodies[index] = body
            index += 1
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Pyramids
// ------------------------------------------------------------------------------------------------

// The 80 block version falls over after 1000 steps.
CreateLargePyramid :: proc(worldId: b3.WorldId) {
    b3.World_EnableSleeping(worldId, false)

    baseCount: int = 20 if BENCHMARK_DEBUG else 100

    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = {0, -1, 0}
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        box: b3.BoxHull = b3.MakeBoxHull(400, 1, 400)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &box.base)
    }

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.density = 100

    h: f32 = 0.5
    box: b3.BoxHull = b3.MakeBoxHull(h, h, h)

    shift: f32 = 1 * h

    for i in 0 ..< baseCount {
        y: f32 = (2 * f32(i) + 1) * shift

        for j in i ..< baseCount {
            x: f32 = (f32(i) + 1) * shift + 2 * f32(j - i) * shift - h * f32(baseCount)

            bodyDef.position = {x, y, 0}

            bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
            _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
        }
    }
}

CreateWidePyramid :: proc(worldId: b3.WorldId) {
    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = {0, -1, 0}
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        box: b3.BoxHull = b3.MakeBoxHull(100, 1, 100)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &box.base)
    }

    boxSize: f32 = 2
    boxSeparation: f32 = 0.5
    halfBoxSize: f32 = 0.5 * boxSize
    pyramidHeight: int = 5 if BENCHMARK_DEBUG else 15

    h: f32 = halfBoxSize - 0.025
    box: b3.BoxHull = b3.MakeBoxHull(h, h, h)
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    for i in 0 ..< pyramidHeight {
        for j in i / 2 ..< pyramidHeight - (i + 1) / 2 {
            for k in i / 2 ..< pyramidHeight - (i + 1) / 2 {
                shiftBy: f32 = halfBoxSize if i & 1 != 0 else 0
                x: f32 = -f32(pyramidHeight) + boxSize * f32(j) + shiftBy
                y: f32 = 1 + (boxSize + boxSeparation) * f32(i)
                z: f32 = -f32(pyramidHeight) + boxSize * f32(k) + shiftBy
                bodyDef.position = {x, y, z}

                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
                _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
            }
        }
    }
}

@(private = "file")
benchCreateSmallPyramid :: proc(worldId: b3.WorldId, baseCount: int, extent: f32, centerX: f32, baseZ: f32) {
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    bodyDef.enableSleep = false

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.density = 100

    box: b3.BoxHull = b3.MakeBoxHull(extent, extent, extent)

    for i in 0 ..< baseCount {
        y: f32 = (2 * f32(i) + 1) * extent

        for j in i ..< baseCount {
            x: f32 = (f32(i) + 1) * extent + 2 * f32(j - i) * extent + centerX - 0.5
            bodyDef.position = {x, y, baseZ}

            bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
            _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
        }
    }
}

CreateManyPyramids :: proc(worldId: b3.WorldId) {
    baseCount: int = 10
    extent: f32 = 0.5
    rowCount: int = 3 if BENCHMARK_DEBUG else 14
    columnCount: int = 3 if BENCHMARK_DEBUG else 14
    groundExtent: f32 = extent * f32(columnCount) * (f32(baseCount) + 1)

    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = {0, -1, 0}
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        box: b3.BoxHull = b3.MakeBoxHull(groundExtent, 1, groundExtent)
        bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &box.base)
    }

    baseWidth: f32 = 2 * extent * f32(baseCount)
    baseZ: f32 = -groundExtent + 2 * extent
    deltaZ: f32 = 2 * (groundExtent - 2 * extent) / (f32(rowCount) - 1)

    for _ in 0 ..< rowCount {
        for j in 0 ..< columnCount {
            centerX: f32 = -groundExtent + f32(j) * (baseWidth + 2 * extent) + 2 * extent
            benchCreateSmallPyramid(worldId, baseCount, extent, centerX, baseZ)
        }

        baseZ += deltaZ
    }
}

// ------------------------------------------------------------------------------------------------
// Rain
// ------------------------------------------------------------------------------------------------

RAIN_GRID_SIZE :: 15.0
// RAIN_LARGE_WORLD is 0 in the C source, the large world variant (700 groups of one human) is not built
RAIN_GRID_COUNT :: 3 when BENCHMARK_DEBUG else 10
RAIN_GROUP_SIZE :: 2 when BENCHMARK_DEBUG else 3

@(private = "file")
RainGroup :: struct {
    humans: [RAIN_GROUP_SIZE]Human,
}

@(private = "file")
RainData :: struct {
    groups:      [RAIN_GRID_COUNT * RAIN_GRID_COUNT]RainGroup,
    gridMesh:    ^b3.MeshData,
    torusMesh:   ^b3.MeshData,
    columnCount: int,
    columnIndex: int,
}

@(private = "file")
rain_data: RainData

// Only the large world variant reserves capacity in the C source
GetRainCapacity :: proc(capacity: ^b3.Capacity) {
}

CreateRain :: proc(worldId: b3.WorldId) {
    rain_data = {}

    halfMeshGridRows: i32 = 4
    meshGridCellWidth: f32 = RAIN_GRID_SIZE / (2 * f32(halfMeshGridRows))
    rain_data.gridMesh = b3.CreateGridMesh(2 * halfMeshGridRows, 2 * halfMeshGridRows, meshGridCellWidth, 1, true)
    rain_data.torusMesh = b3.CreateTorusMesh(16, 16, 0.25 * RAIN_GRID_SIZE, 1)

    span: f32 = RAIN_GRID_SIZE * RAIN_GRID_COUNT
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    bodyDef.position.x = -0.5 * span + 0.5 * RAIN_GRID_SIZE
    for _ in 0 ..< RAIN_GRID_COUNT {
        bodyDef.position.z = -0.5 * span + 0.5 * RAIN_GRID_SIZE
        for _ in 0 ..< RAIN_GRID_COUNT {
            body: b3.BodyId = b3.CreateBody(worldId, bodyDef)
            _ = b3.CreateMeshShape(body, shapeDef, rain_data.gridMesh, b3.Vec3_one)
            _ = b3.CreateMeshShape(body, shapeDef, rain_data.torusMesh, b3.Vec3_one)

            bodyDef.position.z += RAIN_GRID_SIZE
        }

        bodyDef.position.x += RAIN_GRID_SIZE
    }
}

DestroyRain :: proc() {
    if rain_data.gridMesh != nil { b3.DestroyMesh(rain_data.gridMesh) }
    if rain_data.torusMesh != nil { b3.DestroyMesh(rain_data.torusMesh) }
    rain_data.gridMesh = nil
    rain_data.torusMesh = nil
}

@(private = "file")
benchRainCreateGroup :: proc(worldId: b3.WorldId, rowIndex: int, columnIndex: int) {
    assert(rowIndex < RAIN_GRID_COUNT && columnIndex < RAIN_GRID_COUNT)

    groupIndex: int = rowIndex * RAIN_GRID_COUNT + columnIndex

    span: f32 = RAIN_GRID_COUNT * RAIN_GRID_SIZE
    groupDistance: f32 = 1 * span / RAIN_GRID_COUNT

    position: b3.Pos
    position.x = -0.5 * span + groupDistance * (f32(columnIndex) + 0.5)
    position.y = 20
    position.z = -0.5 * span + groupDistance * (f32(rowIndex) + 0.5)

    frictionTorque: f32 = 5
    hertz: f32 = 1
    dampingRatio: f32 = 0.7
    colorize: bool = false

    for i in 0 ..< RAIN_GROUP_SIZE {
        human: ^Human = &rain_data.groups[groupIndex].humans[i]
        CreateHuman(human, worldId, position, frictionTorque, hertz, dampingRatio, i32(groupIndex), nil, colorize)
        position.x += 0.75
    }
}

@(private = "file")
benchRainDestroyGroup :: proc(rowIndex: int, columnIndex: int) {
    assert(rowIndex < RAIN_GRID_COUNT && columnIndex < RAIN_GRID_COUNT)

    groupIndex: int = rowIndex * RAIN_GRID_COUNT + columnIndex

    for i in 0 ..< RAIN_GROUP_SIZE {
        DestroyHuman(&rain_data.groups[groupIndex].humans[i])
    }
}

StepRain :: proc(worldId: b3.WorldId, stepCount: int) {
    delay: int = 0x7F if BENCHMARK_DEBUG else 0x2F
    increment: int = 1

    if (stepCount & delay) == 0 {
        if rain_data.columnCount < RAIN_GRID_COUNT {
            for i := 0; i < RAIN_GRID_COUNT; i += increment {
                benchRainCreateGroup(worldId, i, rain_data.columnCount)
            }

            rain_data.columnCount = min(rain_data.columnCount + increment, RAIN_GRID_COUNT)
        } else {
            for i := 0; i < RAIN_GRID_COUNT; i += increment {
                benchRainDestroyGroup(i, rain_data.columnIndex)
                benchRainCreateGroup(worldId, i, rain_data.columnIndex)
            }

            rain_data.columnIndex = rain_data.columnIndex + increment
            if rain_data.columnIndex >= RAIN_GRID_COUNT {
                rain_data.columnIndex = 0
            }
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Large world (static floor)
// ------------------------------------------------------------------------------------------------

// Static Floor: a huge grid of static box bodies with ShapeDef.invokeContactCreation = true, plus a small number of dynamic spheres that drop
// onto it staggered over time. It exercises the broad-phase move buffer at steady state when it was once populated with ~staticShapeCount
// entries and now sees only a handful of dynamic moves per step.
STATIC_FLOOR_CELL_SIZE :: 10.0
STATIC_FLOOR_GRID :: 32 when BENCHMARK_DEBUG else 1000
STATIC_FLOOR_SPHERES :: 16 when BENCHMARK_DEBUG else 100
STATIC_FLOOR_DROP_INTERVAL :: 8 when BENCHMARK_DEBUG else 5

@(private = "file")
static_floor_spheres_dropped: int

GetLargeWorldCapacity :: proc(capacity: ^b3.Capacity) {
    floorCount: i32 = STATIC_FLOOR_GRID * STATIC_FLOOR_GRID
    capacity.staticShapeCount = floorCount
    capacity.staticBodyCount = floorCount
    capacity.dynamicShapeCount = STATIC_FLOOR_SPHERES
    capacity.dynamicBodyCount = STATIC_FLOOR_SPHERES
    capacity.contactCount = max(1024, 8 * STATIC_FLOOR_SPHERES)
}

CreateLargeWorld :: proc(worldId: b3.WorldId) {
    static_floor_spheres_dropped = 0

    cell: f32 = STATIC_FLOOR_CELL_SIZE
    gridCount: int = STATIC_FLOOR_GRID
    halfSpan: f32 = 0.5 * cell * f32(gridCount)

    box: b3.BoxHull = b3.MakeBoxHull(0.5 * cell, 0.25, 0.5 * cell)

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    // The trigger: every static shape gets buffered into the move set on creation.
    shapeDef.invokeContactCreation = true

    for i in 0 ..< gridCount {
        x: f32 = -halfSpan + (f32(i) + 0.5) * cell
        for j in 0 ..< gridCount {
            z: f32 = -halfSpan + (f32(j) + 0.5) * cell
            bodyDef.position = {x, 0, z}
            body: b3.BodyId = b3.CreateBody(worldId, bodyDef)
            _ = b3.CreateHullShape(body, shapeDef, &box.base)
        }
    }
}

StepLargeWorld :: proc(worldId: b3.WorldId, stepCount: int) {
    if static_floor_spheres_dropped >= STATIC_FLOOR_SPHERES {
        return
    }

    if stepCount == 0 {
        return
    }

    if (stepCount % STATIC_FLOOR_DROP_INTERVAL) != 0 {
        return
    }

    // Spread spheres in a coarse grid across the floor so they don't all pile on one box.
    side: int = 1
    for side * side < STATIC_FLOOR_SPHERES {
        side += 1
    }

    idx: int = static_floor_spheres_dropped
    gi: int = idx % side
    gj: int = idx / side

    halfSpan: f32 = 0.5 * STATIC_FLOOR_CELL_SIZE * STATIC_FLOOR_GRID
    // Confine drops to the inner 80% of the floor so spheres can't roll off the edge.
    inset: f32 = 0.1 * 2 * halfSpan
    usable: f32 = 2 * halfSpan - 2 * inset
    x: f32 = -halfSpan + inset + (f32(gi) + 0.5) * (usable / f32(side))
    z: f32 = -halfSpan + inset + (f32(gj) + 0.5) * (usable / f32(side))

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    bodyDef.position = {x, 1.5, z}

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    sphere: b3.Sphere = {{0, 0, 0}, 0.5}

    body: b3.BodyId = b3.CreateBody(worldId, bodyDef)
    _ = b3.CreateSphereShape(body, shapeDef, sphere)

    static_floor_spheres_dropped += 1
}

// ------------------------------------------------------------------------------------------------
// Washer
// ------------------------------------------------------------------------------------------------

GetWasherCapacity :: proc(capacity: ^b3.Capacity) {
    capacity.staticShapeCount = 16
    capacity.dynamicShapeCount = 10000
    capacity.staticBodyCount = 16
    capacity.dynamicBodyCount = 10000
    capacity.contactCount = 60000
}

CreateWasher :: proc(worldId: b3.WorldId) {
    kinematic: bool = true

    groundId: b3.BodyId
    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position.y = -1
        groundId = b3.CreateBody(worldId, bodyDef)

        box: b3.BoxHull = b3.MakeBoxHull(60, 1, 60)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &box.base)
    }

    {
        motorSpeed: f32 = 25

        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = {0, 21, 0}

        if kinematic {
            bodyDef.type = .kinematicBody
            bodyDef.angularVelocity = {0, 0, (b3.PI / 180) * motorSpeed}
            bodyDef.linearVelocity = {0.001, -0.002, 0}
        } else {
            bodyDef.type = .dynamicBody
        }

        bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

        r0: f32 = 14
        r1: f32 = 16
        r2: f32 = 18
        nd: b3.Vec3 = {0, 0, -10}
        pd: b3.Vec3 = {0, 0, 10}

        angle: f32 = b3.PI / 18
        q: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, angle)
        qo: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 0.1 * angle)
        u1: b3.Vec3 = {1, 0, 0}
        for i in 0 ..< 36 {
            u2: b3.Vec3
            if i == 35 {
                u2 = {1, 0, 0}
            } else {
                u2 = b3.RotateVector(q, u1)
            }

            {
                a1: b3.Vec3 = b3.InvRotateVector(qo, u1)
                a2: b3.Vec3 = b3.RotateVector(qo, u2)
                points: [8]b3.Vec3 = {
                    (nd + r1 * a1), (nd + r2 * a1), (nd + r1 * a2), (nd + r2 * a2),
                    (pd + r1 * a1), (pd + r2 * a1), (pd + r1 * a2), (pd + r2 * a2),
                }
                hull: ^b3.HullData = b3.CreateHull(raw_data(points[:]), 8, 8)
                _ = b3.CreateHullShape(bodyId, shapeDef, hull)
                b3.DestroyHull(hull)
            }

            if i % 9 == 0 {
                points: [8]b3.Vec3 = {
                    (nd + r0 * u1), (nd + r1 * u1), (nd + r0 * u2), (nd + r1 * u2),
                    (pd + r0 * u1), (pd + r1 * u1), (pd + r0 * u2), (pd + r1 * u2),
                }
                hull: ^b3.HullData = b3.CreateHull(raw_data(points[:]), 8, 8)
                _ = b3.CreateHullShape(bodyId, shapeDef, hull)
                b3.DestroyHull(hull)
            }

            u1 = u2
        }

        if !kinematic {
            jointDef: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
            jointDef.base.bodyIdA = groundId
            jointDef.base.bodyIdB = bodyId
            jointDef.base.localFrameA.p.y = 10
            jointDef.motorSpeed = (b3.PI / 180) * motorSpeed
            jointDef.maxMotorTorque = 1e8
            jointDef.enableMotor = true

            _ = b3.CreateRevoluteJoint(worldId, jointDef)
        }
    }

    gridCount: int = 8 if BENCHMARK_DEBUG else 20
    a: f32 = 0.2

    cube: b3.BoxHull = b3.MakeBoxHull(a, a, a)
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    x: f32 = -2 * a * f32(gridCount)
    for _ in 0 ..< gridCount {
        y: f32 = -2 * a * f32(gridCount) + 21
        for _ in 0 ..< gridCount {
            z: f32 = -2 * a * f32(gridCount)
            for _ in 0 ..< gridCount {
                bodyDef.position = {x, y, z}
                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

                _ = b3.CreateHullShape(bodyId, shapeDef, &cube.base)
                z += 4 * a
            }

            y += 4 * a
        }

        x += 4 * a
    }
}

// ------------------------------------------------------------------------------------------------
// Trees
// ------------------------------------------------------------------------------------------------

// The finest grid (scale 4, 25 cm cells) has the most height samples
TREES_MAX_COUNT_X :: 4 * 150
TREES_MAX_COUNT_Z :: 4 * 200

@(private = "file")
TreeData :: struct {
    meshData:    ^b3.MeshData,
    heightField: ^b3.HeightFieldData,
}

@(private = "file")
tree_data: TreeData
@(private = "file")
tree_heights: [(TREES_MAX_COUNT_X + 1) * (TREES_MAX_COUNT_Z + 1)]f32
@(private = "file")
tree_material_indices: [TREES_MAX_COUNT_X * TREES_MAX_COUNT_Z]u8

@(private = "file")
benchCreateTrees :: proc(worldId: b3.WorldId, scale: int, useHeightField: bool) {
    tree_data = {}

    // float tilt = 0.15f * B3_PI; the C source keeps the tilt at zero
    tilt: f32 = 0 * b3.PI
    xCount: int = scale * 150
    zCount: int = scale * 200

    cellWidth: f32 = 1 / f32(scale)
    amplitude: f32 = 0.4
    rowHz: f32 = 0.05
    columnHz: f32 = 0.1

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.position = {0, 0, 0}
    bodyDef.rotation = b3.MakeQuatFromAxisAngle({1, 0, 0}, tilt)
    if useHeightField {
        corner: b3.Vec3 = {-0.5 * cellWidth * f32(xCount), 0, -0.5 * cellWidth * f32(zCount)}
        corner = b3.RotateVector(bodyDef.rotation, corner)
        bodyDef.position = {corner.x, corner.y, corner.z}
    }
    groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

    b3.World_SetHitEventThreshold(worldId, 1)

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.enableHitEvents = true

    if useHeightField {
        countX: int = xCount + 1
        countZ: int = zCount + 1
        for i in 0 ..< xCount * zCount {
            tree_material_indices[i] = 0
        }

        omegaX: f32 = 2 * b3.PI * columnHz * cellWidth
        omegaZ: f32 = 2 * b3.PI * rowHz * cellWidth
        for iz in 0 ..< countZ {
            sz: f32 = b3.ComputeCosSin(omegaZ * f32(iz)).sine
            for ix in 0 ..< countX {
                sx: f32 = b3.ComputeCosSin(omegaX * f32(ix)).sine
                tree_heights[iz * countX + ix] = sx * sz
            }
        }

        hfDef: b3.HeightFieldDef
        hfDef.heights = raw_data(tree_heights[:])
        hfDef.materialIndices = raw_data(tree_material_indices[:])
        hfDef.scale = {cellWidth, amplitude, cellWidth}
        hfDef.countX = i32(countX)
        hfDef.countZ = i32(countZ)
        hfDef.globalMinimumHeight = -1
        hfDef.globalMaximumHeight = 1
        hfDef.clockwiseWinding = false

        tree_data.heightField = b3.CreateHeightField(hfDef)

        _ = b3.CreateHeightFieldShape(groundId, shapeDef, tree_data.heightField)
    } else {
        tree_data.meshData = b3.CreateWaveMesh(i32(xCount), i32(zCount), cellWidth, amplitude, rowHz, columnHz)
        _ = b3.CreateMeshShape(groundId, shapeDef, tree_data.meshData, b3.Vec3_one)
    }

    bodyDef.type = .dynamicBody
    bodyDef.sleepThreshold = 0.2
    bodyDef.rotation = b3.Quat_identity

    bodyCount: int = 10 if BENCHMARK_DEBUG else 50

    shapeDef = b3.DefaultShapeDef()
    shapeDef.baseMaterial.friction = 0.9
    shapeDef.baseMaterial.rollingResistance = 0.05
    shapeDef.updateBodyMass = false
    shapeDef.density = 1

    HULL_COUNT :: 22
    hulls: [HULL_COUNT]^b3.HullData

    y: f32 = 1
    r: f32 = 0.75
    l: f32 = 1.5
    for i in 0 ..< HULL_COUNT {
        hulls[i] = b3.CreateCylinder(l + 2 * r, r, y - r, 6)
        y += l + 2 * r
        r = 0.95 * r
    }

    angularVelocity: f32 = -0.5
    z: f32 = -15 if BENCHMARK_DEBUG else -70
    cs: b3.CosSin = b3.ComputeCosSin(tilt)
    yTilt: f32 = cs.sine / cs.cosine
    for bodyIndex in 0 ..< bodyCount {
        bodyDef.position = {0, 1 - z * yTilt, z}
        bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        for shapeIndex in 0 ..< HULL_COUNT {
            _ = b3.CreateHullShape(bodyId, shapeDef, hulls[shapeIndex])
        }

        velocityScale: f32 = 0.5 + (0.5 * f32(bodyIndex)) / f32(bodyCount)
        b3.Body_ApplyMassFromShapes(bodyId)
        center: b3.Pos = b3.Body_GetWorldCenter(bodyId)
        omega: b3.Vec3 = {0, 0, velocityScale * angularVelocity}
        v: b3.Vec3 = b3.Cross(omega, b3.SubPos(center, bodyDef.position))
        b3.Body_SetAngularVelocity(bodyId, omega)
        b3.Body_SetLinearVelocity(bodyId, v)

        z += 3
        angularVelocity = -angularVelocity
    }

    for i in 0 ..< HULL_COUNT {
        b3.DestroyHull(hulls[i])
    }
}

CreateTrees25 :: proc(worldId: b3.WorldId) {
    benchCreateTrees(worldId, 4, false)
}

CreateTrees50 :: proc(worldId: b3.WorldId) {
    benchCreateTrees(worldId, 2, false)
}

CreateTrees100 :: proc(worldId: b3.WorldId) {
    benchCreateTrees(worldId, 1, false)
}

CreateTrees25HeightField :: proc(worldId: b3.WorldId) {
    benchCreateTrees(worldId, 4, true)
}

CreateTrees50HeightField :: proc(worldId: b3.WorldId) {
    benchCreateTrees(worldId, 2, true)
}

CreateTrees100HeightField :: proc(worldId: b3.WorldId) {
    benchCreateTrees(worldId, 1, true)
}

DestroyTrees :: proc() {
    if tree_data.meshData != nil {
        b3.DestroyMesh(tree_data.meshData)
    }

    if tree_data.heightField != nil {
        b3.DestroyHeightField(tree_data.heightField)
    }

    tree_data = {}
}

// ------------------------------------------------------------------------------------------------
// Mesh drop
// ------------------------------------------------------------------------------------------------

@(private = "file")
mesh_drop_mesh: ^b3.MeshData

CreateMeshDropBenchmark :: proc(worldId: b3.WorldId) {
    mesh_drop_mesh = nil

    meshGridCount: i32 = 120
    borderCount: i32 = 10
    cellWidth: f32 = 1

    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        rowHz: f32 = 0.1
        columnHz: f32 = 0.2
        groundAmplitude: f32 = 0.5

        mesh_drop_mesh = b3.CreateWaveMesh(meshGridCount, meshGridCount, cellWidth, groundAmplitude, rowHz, columnHz)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        shapeDef.filter.categoryBits = 1
        _ = b3.CreateMeshShape(groundId, shapeDef, mesh_drop_mesh, b3.Vec3_one)
    }

    {
        box: b3.BoxHull = b3.MakeBoxHull(0.02, 0.2, 0.04)

        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.type = .dynamicBody

        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        shapeDef.baseMaterial.rollingResistance = 0.1

        // Don't allow shapes to collide with each other.
        shapeDef.filter.categoryBits = 2
        shapeDef.filter.maskBits = 1

        rng: b3o.Rng = b3o.RngInit(3963634789)

        gridCount: int = 20 if BENCHMARK_DEBUG else 100
        spacing: f32 = cellWidth * f32(meshGridCount - 2 * borderCount) / f32(gridCount)
        offset: f32 = 0.5 * spacing * f32(1 - gridCount)

        for i in 0 ..< gridCount {
            for j in 0 ..< gridCount {
                linearVelocity: b3.Vec3 = b3o.RngVec3Uniform(&rng, -1, 1)
                angularVelocity: b3.Vec3 = b3o.RngVec3Uniform(&rng, -5, 5)

                bodyDef.position = {offset + spacing * f32(i), 5, offset + spacing * f32(j)}
                bodyDef.linearVelocity = linearVelocity
                bodyDef.angularVelocity = angularVelocity
                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

                _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
            }
        }
    }
}

DestroyMeshDropBenchmark :: proc() {
    if mesh_drop_mesh != nil { b3.DestroyMesh(mesh_drop_mesh) }
    mesh_drop_mesh = nil
}

// ------------------------------------------------------------------------------------------------
// Junkyard
// ------------------------------------------------------------------------------------------------

@(private = "file")
JunkyardData :: struct {
    pusherId: b3.BodyId,
    degrees:  f32,
    radius:   f32,
}

@(private = "file")
junkyard_data: JunkyardData

CreateJunkyard :: proc(worldId: b3.WorldId) {
    groundId: b3.BodyId
    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position.y = -1
        groundId = b3.CreateBody(worldId, bodyDef)
    }

    {
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        {
            box: b3.BoxHull = b3.MakeBoxHull(120, 1, 120)
            bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &box.base)
        }
        {
            offset: b3.Vec3 = {-50, 8, 0}
            box: b3.BoxHull = b3.MakeOffsetBoxHull(1, 8, 50, offset)
            _ = b3.CreateHullShape(groundId, shapeDef, &box.base)
        }
        {
            offset: b3.Vec3 = {50, 8, 0}
            box: b3.BoxHull = b3.MakeOffsetBoxHull(1, 8, 50, offset)
            _ = b3.CreateHullShape(groundId, shapeDef, &box.base)
        }
        {
            offset: b3.Vec3 = {0, 8, -50}
            box: b3.BoxHull = b3.MakeOffsetBoxHull(50, 8, 1, offset)
            _ = b3.CreateHullShape(groundId, shapeDef, &box.base)
        }
        {
            offset: b3.Vec3 = {0, 8, 50}
            box: b3.BoxHull = b3.MakeOffsetBoxHull(50, 8, 1, offset)
            _ = b3.CreateHullShape(groundId, shapeDef, &box.base)
        }
    }
    {
        rockHull: ^b3.HullData = b3.CreateRock(1.5)

        count: int = 2 if BENCHMARK_DEBUG else 24
        height: f32 = 24
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.type = .dynamicBody
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        for Y in 0 ..< count {
            for X in 0 ..= 20 {
                for Z in 0 ..= 20 {
                    bodyDef.position.x = -40 + 4 * f32(X)
                    bodyDef.position.y = 4 * f32(Y) + height + 1
                    bodyDef.position.z = -40 + 4 * f32(Z)
                    bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
                    _ = b3.CreateHullShape(bodyId, shapeDef, rockHull)
                }
            }
        }

        b3.DestroyHull(rockHull)
    }

    junkyard_data.radius = 35
    mHeight: f32 = 24

    hull: ^b3.HullData = b3.CreateCylinder(mHeight, 4, 0, 16)
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .kinematicBody
    bodyDef.position = {junkyard_data.radius, 0, 0}
    junkyard_data.pusherId = b3.CreateBody(worldId, bodyDef)
    junkyard_data.degrees = 0
    b3.World_SetHitEventThreshold(worldId, 1)
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.enableHitEvents = true
    _ = b3.CreateHullShape(junkyard_data.pusherId, shapeDef, hull)
    b3.DestroyHull(hull)
}

GetJunkyardCapacity :: proc(capacity: ^b3.Capacity) {
    when BENCHMARK_DEBUG {
        capacity.staticShapeCount = 16
        capacity.dynamicShapeCount = 20 * 20 * 2 + 1
        capacity.staticBodyCount = 16
        capacity.dynamicBodyCount = 20 * 20 * 2 + 1
    } else {
        capacity.staticShapeCount = 16
        capacity.dynamicShapeCount = 20 * 20 * 24 + 1
        capacity.staticBodyCount = 16
        capacity.dynamicBodyCount = 20 * 20 * 24 + 1
        capacity.contactCount = 250 * 1024
    }
}

StepJunkyard :: proc(worldId: b3.WorldId, stepCount: int) {
    timeStep: f32 = 1.0 / 60.0
    omega: f32 : -6
    junkyard_data.degrees += omega * timeStep
    cs: b3.CosSin = b3.ComputeCosSin(junkyard_data.degrees * b3.PI / 180)
    r: f32 = junkyard_data.radius
    targetPos: b3.Pos = {r * cs.cosine, 0, r * cs.sine}
    target: b3.WorldTransform = {p = targetPos, q = b3.Quat_identity}
    b3.Body_SetTargetTransform(junkyard_data.pusherId, target, timeStep, false)
}

// ------------------------------------------------------------------------------------------------
// Convex pile
// ------------------------------------------------------------------------------------------------

// Huge pile of large convexes, ported from PEEL. Each convex is the hull of 32 random points on a sphere. A fixed seed makes the hull
// identical across runs so results compare directly.
GetConvexPileCapacity :: proc(capacity: ^b3.Capacity) {
    when !BENCHMARK_DEBUG {
        capacity.dynamicShapeCount = 5120
        capacity.dynamicBodyCount = 5120
        capacity.contactCount = 64 * 1024
    }
}

CreateConvexPile :: proc(worldId: b3.WorldId) {
    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = {0, -1, 0}
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        box: b3.BoxHull = b3.MakeBoxHull(250, 1, 250)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &box.base)
    }

    countX: int = 8
    countZ: int = 8
    layers: int = 10 if BENCHMARK_DEBUG else 80
    amplitude: f32 = 2
    scatter: f32 = 2 * amplitude

    convex: ^b3.HullData = b3.CreateComplexHull(amplitude)

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    // Grid tall enough to collapse into a pile
    for layer in 0 ..< layers {
        for z in 0 ..< countZ {
            for x in 0 ..< countX {
                posX: f32 = (f32(x) - 0.5 * f32(countX)) * scatter
                posZ: f32 = (f32(z) - 0.5 * f32(countZ)) * scatter
                posY: f32 = amplitude + 2 * amplitude * f32(layer)

                bodyDef.position = {posX, posY, posZ}
                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
                _ = b3.CreateHullShape(bodyId, shapeDef, convex)
            }
        }
    }

    b3.DestroyHull(convex)
}

// ------------------------------------------------------------------------------------------------
// Spinner
// ------------------------------------------------------------------------------------------------

SPINNER_SEGMENT_COUNT :: 90

@(private = "file")
SpinnerData :: struct {
    cylinderMesh: ^b3.MeshData,
    spinnerId:    b3.JointId,
}

@(private = "file")
spinner_data: SpinnerData

// An inward facing cylinder capped on both ends, axis along z. Every triangle is wound so its normal points at the axis, which is what holds the
// contents in. The caps do the same job along the axis that the 2D loop had for free.
@(private = "file")
benchCreateInwardCylinderMesh :: proc(radius: f32, halfDepth: f32, yCenter: f32, segmentCount: int) -> ^b3.MeshData {
    vertexCount :: 2 * SPINNER_SEGMENT_COUNT + 2
    triangleCount :: 4 * SPINNER_SEGMENT_COUNT
    assert(segmentCount == SPINNER_SEGMENT_COUNT)

    vertices: [vertexCount]b3.Vec3
    indices: [3 * triangleCount]i32

    for i in 0 ..< segmentCount {
        angle: f32 = 2 * b3.PI * f32(i) / f32(segmentCount)
        cs: b3.CosSin = b3.ComputeCosSin(angle)
        x: f32 = radius * cs.cosine
        y: f32 = radius * cs.sine + yCenter
        vertices[2 * i + 0] = {x, y, -halfDepth}
        vertices[2 * i + 1] = {x, y, halfDepth}
    }

    centerNegative: int = 2 * segmentCount
    centerPositive: int = 2 * segmentCount + 1
    vertices[centerNegative] = {0, yCenter, -halfDepth}
    vertices[centerPositive] = {0, yCenter, halfDepth}

    index: int = 0
    for i in 0 ..< segmentCount {
        j: int = (i + 1) % segmentCount

        // Wall, normal towards the axis
        indices[index] = i32(2 * i + 0); index += 1
        indices[index] = i32(2 * i + 1); index += 1
        indices[index] = i32(2 * j + 1); index += 1

        indices[index] = i32(2 * i + 0); index += 1
        indices[index] = i32(2 * j + 1); index += 1
        indices[index] = i32(2 * j + 0); index += 1

        // Near cap, normal towards positive z
        indices[index] = i32(centerNegative); index += 1
        indices[index] = i32(2 * i + 0); index += 1
        indices[index] = i32(2 * j + 0); index += 1

        // Far cap, normal towards negative z
        indices[index] = i32(centerPositive); index += 1
        indices[index] = i32(2 * j + 1); index += 1
        indices[index] = i32(2 * i + 1); index += 1
    }

    assert(index == 3 * triangleCount)

    meshDef: b3.MeshDef
    meshDef.vertices = raw_data(vertices[:])
    meshDef.vertexCount = vertexCount
    meshDef.indices = raw_data(indices[:])
    meshDef.triangleCount = triangleCount
    meshDef.identifyEdges = true

    return b3.CreateMesh(meshDef, nil, 0)
}

GetSpinnerCapacity :: proc(capacity: ^b3.Capacity) {
    capacity.staticShapeCount = 4
    capacity.staticBodyCount = 4
    capacity.dynamicShapeCount = 2000
    capacity.dynamicBodyCount = 2000
    capacity.contactCount = 20000
}

// A paddle on a motor churning a pile of small shapes inside a closed cylinder. The cylinder axis is z so the cross section matches the 2D
// benchmark and the hinge, which turns about the local frame z axis, lines up with it. The paddle circle is internally tangent to the cylinder at
// the bottom, so the tip scrapes the floor.
CreateSpinner :: proc(worldId: b3.WorldId) {
    spinner_data = {}

    radius: f32 = 12
    halfDepth: f32 = 1
    yCenter: f32 = radius

    groundId: b3.BodyId
    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        groundId = b3.CreateBody(worldId, bodyDef)

        spinner_data.cylinderMesh = benchCreateInwardCylinderMesh(radius, halfDepth, yCenter, SPINNER_SEGMENT_COUNT)

        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        shapeDef.baseMaterial.friction = 0.1
        _ = b3.CreateMeshShape(groundId, shapeDef, spinner_data.cylinderMesh, b3.Vec3_one)
    }

    {
        halfLength: f32 = 0.5 * radius

        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.type = .dynamicBody
        bodyDef.position = {0, yCenter - halfLength, 0}
        bodyDef.enableSleep = false

        spinnerId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        paddle: b3.BoxHull = b3.MakeBoxHull(0.3, halfLength + 0.1, halfDepth + 0.1)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        shapeDef.baseMaterial.friction = 0
        _ = b3.CreateHullShape(spinnerId, shapeDef, &paddle.base)

        jointDef: b3.RevoluteJointDef = b3.DefaultRevoluteJointDef()
        jointDef.base.bodyIdA = groundId
        jointDef.base.bodyIdB = spinnerId
        jointDef.base.localFrameA.p = {0, yCenter - halfLength, 0}
        jointDef.enableMotor = true
        jointDef.motorSpeed = 8
        jointDef.maxMotorTorque = math.F32_MAX

        spinner_data.spinnerId = b3.CreateRevoluteJoint(worldId, jointDef)
    }

    sphere: b3.Sphere = {{0, 0, 0}, 0.2}

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.baseMaterial.friction = 0.1
    shapeDef.baseMaterial.restitution = 0.1
    shapeDef.density = 0.25

    bodyCount: int = 500 if BENCHMARK_DEBUG else 1500

    // The grid starts low where the cylinder is narrow, so the span has to fit the chord there
    spacing: f32 = 0.55
    yStart: f32 = 2
    chordHalfWidth: f32 = math.sqrt(radius * radius - (yCenter - yStart) * (yCenter - yStart))
    xLimit: f32 = chordHalfWidth - 2 * spacing
    zLimit: f32 = halfDepth - 2 * sphere.radius

    x: f32 = -xLimit
    y: f32 = yStart
    z: f32 = -zLimit

    for _ in 0 ..< bodyCount {
        bodyDef.position = {x, y, z}
        bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        _ = b3.CreateSphereShape(bodyId, shapeDef, sphere)

        z += spacing

        if z > zLimit {
            z = -zLimit
            x += spacing

            if x > xLimit {
                x = -xLimit
                y += spacing
            }
        }
    }
}

DestroySpinner :: proc() {
    if spinner_data.cylinderMesh != nil {
        b3.DestroyMesh(spinner_data.cylinderMesh)
        spinner_data.cylinderMesh = nil
    }
}

// The motor is unbounded, so a healthy run holds the commanded speed and the angle advances steadily. A stalling solver shows up here before
// it shows up in the step time.
GetSpinnerAngle :: proc() -> f32 {
    if !b3.Joint_IsValid(spinner_data.spinnerId) {
        return 0
    }

    return b3.RevoluteJoint_GetAngle(spinner_data.spinnerId)
}

// ------------------------------------------------------------------------------------------------
// Sleep
// ------------------------------------------------------------------------------------------------

SLEEP_PYRAMID_COUNT :: 10

@(private = "file")
SleepData :: struct {
    bodyIdA: [SLEEP_PYRAMID_COUNT]b3.BodyId,
    bodyIdB: [SLEEP_PYRAMID_COUNT]b3.BodyId,
}

@(private = "file")
sleep_data: SleepData

// Reports two bodies that are certain to share a touching contact, so the filter joint below always lands inside one island.
@(private = "file")
benchCreateSleepPyramid :: proc(worldId: b3.WorldId, baseCount: int, extent: f32, centerX: f32, bodyIdA: ^b3.BodyId, bodyIdB: ^b3.BodyId) {
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    bodyDef.sleepThreshold = 1

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    box: b3.BoxHull = b3.MakeBoxHull(extent, extent, extent)

    for i in 0 ..< baseCount {
        y: f32 = (2 * f32(i) + 1) * extent

        for j in i ..< baseCount {
            x: f32 = (f32(i) + 1) * extent + 2 * f32(j - i) * extent + centerX
            bodyDef.position = {x, y, 0}

            bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
            _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)

            if i == 0 && j == 0 {
                bodyIdA^ = bodyId
            } else if i == 1 && j == 1 {
                // Rests on the base body above, so the pair always has a touching contact
                bodyIdB^ = bodyId
            }
        }
    }
}

GetSleepCapacity :: proc(capacity: ^b3.Capacity) {
    capacity.staticShapeCount = 4
    capacity.staticBodyCount = 4
    capacity.dynamicShapeCount = 2200
    capacity.dynamicBodyCount = 2200
    capacity.contactCount = 12000
}

// Stress tests waking and sleeping. Each pyramid settles into its own island and the step below wakes one of them again, so the island
// splitter never gets to rest.
CreateSleep :: proc(worldId: b3.WorldId) {
    sleep_data = {}

    baseCount: int = 8 if BENCHMARK_DEBUG else 20
    extent: f32 = 0.5

    baseWidth: f32 = 2 * extent * f32(baseCount)
    pitch: f32 = baseWidth + 8 * extent
    span: f32 = pitch * (SLEEP_PYRAMID_COUNT - 1)

    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = {0, -1, 0}
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        box: b3.BoxHull = b3.MakeBoxHull(0.5 * span + baseWidth, 1, 4)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &box.base)
    }

    for i in 0 ..< SLEEP_PYRAMID_COUNT {
        centerX: f32 = -0.5 * span + f32(i) * pitch - 0.5 * baseWidth
        benchCreateSleepPyramid(worldId, baseCount, extent, centerX, &sleep_data.bodyIdA[i], &sleep_data.bodyIdB[i])
    }
}

StepSleep :: proc(worldId: b3.WorldId, stepCount: int) {
    for i in 0 ..< SLEEP_PYRAMID_COUNT {
        if !b3.Body_IsAwake(sleep_data.bodyIdA[i]) {
            // Creating and destroying a joint engages the island splitter
            jointDef: b3.FilterJointDef = b3.DefaultFilterJointDef()
            jointDef.base.bodyIdA = sleep_data.bodyIdA[i]
            jointDef.base.bodyIdB = sleep_data.bodyIdB[i]
            jointId: b3.JointId = b3.CreateFilterJoint(worldId, jointDef)

            // This wakes the island
            b3.DestroyJoint(jointId, true)

            // Only one per step
            break
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Village
// ------------------------------------------------------------------------------------------------

VILLAGE_TILE_WIDTH :: 4
VILLAGE_CAST_RADIUS :: 0.05
VILLAGE_CAST_HEIGHT :: 10.0
VILLAGE_CAST_LENGTH :: 12.0

VILLAGE_GRID :: 10 when BENCHMARK_DEBUG else 100
VILLAGE_BODY_GRID :: 10 when BENCHMARK_DEBUG else 70

// One cast per meter across the full span
VILLAGE_MAX_CASTS :: VILLAGE_GRID * VILLAGE_TILE_WIDTH + 1

// A wave patch replaces one tile in 256, at most
VILLAGE_MAX_MESHES :: (VILLAGE_GRID / 16 + 1) * (VILLAGE_GRID / 16 + 1)
VILLAGE_PROP_CAPACITY :: VILLAGE_GRID * VILLAGE_GRID / 8 + 1

@(private = "file")
VillageData :: struct {
    compound:        ^b3.CompoundData,
    rotation:        b3.Quat,
    halfSpan:        f32,
    castTranslation: b3.Vec3,
    castCount:       int,
    casts:           [VILLAGE_MAX_CASTS]VillageCast,
}

@(private = "file")
village_data: VillageData
// The compound clones its inputs, so these only live while it is built
@(private = "file")
village_hulls: [VILLAGE_GRID * VILLAGE_GRID]b3.CompoundHullDef
@(private = "file")
village_meshes: [VILLAGE_MAX_MESHES]b3.CompoundMeshDef
@(private = "file")
village_capsules: [VILLAGE_PROP_CAPACITY]b3.CompoundCapsuleDef
@(private = "file")
village_spheres: [VILLAGE_PROP_CAPACITY]b3.CompoundSphereDef

GetVillageCapacity :: proc(capacity: ^b3.Capacity) {
    bodyCount: i32 = VILLAGE_BODY_GRID * VILLAGE_BODY_GRID
    capacity.staticShapeCount = 1
    capacity.staticBodyCount = 1
    capacity.dynamicShapeCount = bodyCount
    capacity.dynamicBodyCount = bodyCount
    capacity.contactCount = 4 * bodyCount
}

CreateVillage :: proc(worldId: b3.WorldId) {
    village_data = {}
    rng: b3o.Rng = b3o.RngInit(2718281828)

    gridCount: int = VILLAGE_GRID
    tileWidth: f32 = VILLAGE_TILE_WIDTH
    halfSpan: f32 = 0.5 * tileWidth * f32(gridCount)
    village_data.halfSpan = halfSpan

    {
        material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()
        tile: b3.BoxHull = b3.MakeBoxHull(0.5 * tileWidth, 0.5, 0.5 * tileWidth)

        // A wave patch replaces a sparse set of tiles so the compound carries mesh children
        wave: ^b3.MeshData = b3.CreateWaveMesh(8, 8, tileWidth / 8, 0.25, 0.25, 0.25)

        hullCount: int = 0
        meshCount: int = 0
        capsuleCount: int = 0
        sphereCount: int = 0

        for i in 0 ..< gridCount {
            x: f32 = -halfSpan + (f32(i) + 0.5) * tileWidth

            for j in 0 ..< gridCount {
                z: f32 = -halfSpan + (f32(j) + 0.5) * tileWidth

                if i % 16 == 8 && j % 16 == 8 {
                    village_meshes[meshCount] = {
                        meshData = wave,
                        transform = {{x, 0, z}, b3.Quat_identity},
                        scale = b3.Vec3_one,
                        materials = &material,
                        materialCount = 1,
                    }
                    meshCount += 1
                    continue
                }

                village_hulls[hullCount] = {
                    hull = &tile.base,
                    transform = {{x, -0.5, z}, b3.Quat_identity},
                    material = material,
                }
                hullCount += 1

                tileIndex: int = i * gridCount + j
                if tileIndex % 8 != 0 {
                    continue
                }

                if (tileIndex / 8) & 1 != 0 {
                    radius: f32 = 0.25
                    village_capsules[capsuleCount] = {
                        capsule = {{x - 1, radius, z}, {x + 1, radius, z}, radius},
                        material = material,
                    }
                    capsuleCount += 1
                } else {
                    radius: f32 = 0.5
                    village_spheres[sphereCount] = {
                        sphere = {{x, radius, z}, radius},
                        material = material,
                    }
                    sphereCount += 1
                }
            }
        }

        def: b3.CompoundDef = {
            capsules = raw_data(village_capsules[:]),
            capsuleCount = i32(capsuleCount),
            hulls = raw_data(village_hulls[:]),
            hullCount = i32(hullCount),
            meshes = raw_data(village_meshes[:]),
            meshCount = i32(meshCount),
            spheres = raw_data(village_spheres[:]),
            sphereCount = i32(sphereCount),
        }

        village_data.compound = b3.CreateCompound(def)

        // The compound clones its inputs
        b3.DestroyMesh(wave)

        // Rotated so broad-phase lookups transform into the compound frame
        village_data.rotation = b3.MakeQuatFromAxisAngle({0, 1, 0}, -1.15 * b3.PI)

        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.rotation = village_data.rotation
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateBakedCompoundShape(groundId, &shapeDef, village_data.compound)
    }

    {
        sphere: b3.Sphere = {{0, 0, 0}, 0.3}
        capsule: b3.Capsule = {{-0.3, 0, 0}, {0.3, 0, 0}, 0.2}
        box: b3.BoxHull = b3.MakeCubeHull(0.3)

        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.type = .dynamicBody
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

        bodyGrid: int = VILLAGE_BODY_GRID
        spacing: f32 = 1.6
        offset: f32 = 0.5 * spacing * f32(1 - bodyGrid)

        for i in 0 ..< bodyGrid {
            for j in 0 ..< bodyGrid {
                index: int = i * bodyGrid + j

                bodyDef.position = {offset + spacing * f32(i), b3o.RngFloatRange(&rng, 2, 6), offset + spacing * f32(j)}
                bodyDef.linearVelocity = b3.Vec3_zero
                bodyDef.angularVelocity = b3o.RngVec3Uniform(&rng, -2, 2)

                // Fast enough to need continuous collision against the compound
                if index % 20 == 0 {
                    bodyDef.position.y = 20
                    bodyDef.linearVelocity = {0, -80, 0}
                }

                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

                switch index % 3 {
                case 0:
                    _ = b3.CreateSphereShape(bodyId, shapeDef, sphere)
                case 1:
                    _ = b3.CreateCapsuleShape(bodyId, shapeDef, capsule)
                case:
                    _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
                }
            }
        }
    }
}

@(private = "file")
benchVillageCastCallback :: proc "c" (shapeId: b3.ShapeId, point: b3.Pos, normal: b3.Vec3, fraction: f32, userMaterialId: u64, triangleIndex: i32, childIndex: i32, ctx: rawptr) -> f32 {
    // Clipping makes each report closer than the last, so the final one is the closest
    vcast: ^VillageCast = (^VillageCast)(ctx)
    vcast.point = point
    vcast.normal = normal
    vcast.fraction = fraction
    vcast.hit = true
    return fraction
}

// A curtain of tilted sphere casts, one per meter, sweeps across the compound once per run.
StepVillage :: proc(worldId: b3.WorldId, stepIndex: int) {
    halfSpan: f32 = village_data.halfSpan
    t: f32 = f32(stepIndex % VILLAGE_STEP_COUNT) / f32(VILLAGE_STEP_COUNT - 1)
    x: f32 = -halfSpan + 2 * halfSpan * t

    tilt: b3.CosSin = b3.ComputeCosSin((20.0 / 180.0) * b3.PI)
    localTranslation: b3.Vec3 = {VILLAGE_CAST_LENGTH * tilt.sine, -VILLAGE_CAST_LENGTH * tilt.cosine, 0}

    // The curtain is laid out in the compound frame
    q: b3.Quat = village_data.rotation
    translation: b3.Vec3 = b3.RotateVector(q, localTranslation)

    point: b3.Vec3 = b3.Vec3_zero
    proxy: b3.ShapeProxy = {&point, 1, VILLAGE_CAST_RADIUS}
    filter: b3.QueryFilter = b3.DefaultQueryFilter()

    castCount: int = int(2 * halfSpan) + 1
    assert(castCount <= VILLAGE_MAX_CASTS)

    for i in 0 ..< castCount {
        localOrigin: b3.Vec3 = {x, VILLAGE_CAST_HEIGHT, -halfSpan + f32(i)}

        vcast: ^VillageCast = &village_data.casts[i]
        vcast^ = {}
        vcast.origin = b3.ToPos(b3.RotateVector(q, localOrigin))
        vcast.fraction = 1

        _ = b3.World_CastShape(worldId, vcast.origin, proxy, translation, filter, benchVillageCastCallback, vcast)
    }

    village_data.castTranslation = translation
    village_data.castCount = castCount
}

GetVillageCurtain :: proc() -> VillageCurtain {
    return {
        casts = village_data.casts[:village_data.castCount],
        translation = village_data.castTranslation,
        radius = VILLAGE_CAST_RADIUS,
    }
}

DestroyVillage :: proc() {
    if village_data.compound != nil { b3.DestroyCompound(village_data.compound) }
    village_data = {}
}

// ------------------------------------------------------------------------------------------------
// Buoyancy
// ------------------------------------------------------------------------------------------------

BUOYANCY_GRID_COUNT :: 20
BUOYANCY_LAYER_COUNT :: 1 when BENCHMARK_DEBUG else 10
BUOYANCY_MAX_COUNT :: BUOYANCY_GRID_COUNT * BUOYANCY_GRID_COUNT * 10
BUOYANCY_ROCK_COUNT :: 4

@(private = "file")
BuoyancyData :: struct {
    shapeIds:   [BUOYANCY_MAX_COUNT]b3.ShapeId,
    shapeCount: int,
    waterPlane: b3.Plane,
}

@(private = "file")
buoyancy_data: BuoyancyData

@(private = "file")
BUOYANCY_HALF_WIDTH :: 30.0
@(private = "file")
BUOYANCY_WATER_LEVEL :: 5.0

// Same tuning as the Buoyancy sample
@(private = "file")
BUOYANCY_WATER_DENSITY :: 2.0
@(private = "file")
BUOYANCY_LINEAR_DRAG :: 4.0
@(private = "file")
BUOYANCY_ANGULAR_DRAG :: 4.0

@(private = "file")
benchBuoyancyRandom :: proc(state: ^u32, lower: f32, upper: f32) -> f32 {
    state^ = 1664525 * state^ + 1013904223
    unit: f32 = f32(state^ >> 8) * (1.0 / 16777216.0)
    return lower + (upper - lower) * unit
}

@(private = "file")
benchMakeBuoyancyWaterPlane :: proc(stepCount: int) -> b3.Plane {
    // Slow sloshing on two axes keeps the floaters moving so the clip cases vary
    time: f32 = f32(stepCount) / 60
    tiltX: f32 = 0.04 * b3.ComputeCosSin(0.5 * time).sine
    tiltZ: f32 = 0.03 * b3.ComputeCosSin(0.37 * time + 1).sine
    normal: b3.Vec3 = b3.Normalize({-tiltX, 1, -tiltZ})
    return {normal, normal.y * BUOYANCY_WATER_LEVEL}
}

GetBuoyancyCapacity :: proc(capacity: ^b3.Capacity) {
    count: i32 = BUOYANCY_GRID_COUNT * BUOYANCY_GRID_COUNT * BUOYANCY_LAYER_COUNT
    capacity.staticShapeCount = 8
    capacity.staticBodyCount = 1
    capacity.dynamicShapeCount = count
    capacity.dynamicBodyCount = count
    capacity.contactCount = 12 * count
}

// A tank of mixed shapes and densities in water. Floaters and sinkers both pile up, and every shape gets buoyancy every step.
CreateBuoyancy :: proc(worldId: b3.WorldId) {
    b3.World_EnableSleeping(worldId, false)

    buoyancy_data.shapeCount = 0
    buoyancy_data.waterPlane = benchMakeBuoyancyWaterPlane(0)

    halfWidth: f32 = BUOYANCY_HALF_WIDTH
    height: f32 = 8
    wallThickness: f32 = 0.25

    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

        outer: f32 = halfWidth + wallThickness
        floor: b3.BoxHull = b3.MakeOffsetBoxHull(outer, wallThickness, outer, {0, -wallThickness, 0})
        bench_ground_shape = b3.CreateHullShape(groundId, shapeDef, &floor.base)

        wallHalfHeight: f32 = 0.5 * height
        wall: b3.BoxHull = b3.MakeOffsetBoxHull(wallThickness, wallHalfHeight, outer, {halfWidth + wallThickness, wallHalfHeight, 0})
        _ = b3.CreateHullShape(groundId, shapeDef, &wall.base)
        wall = b3.MakeOffsetBoxHull(wallThickness, wallHalfHeight, outer, {-halfWidth - wallThickness, wallHalfHeight, 0})
        _ = b3.CreateHullShape(groundId, shapeDef, &wall.base)
        wall = b3.MakeOffsetBoxHull(outer, wallHalfHeight, wallThickness, {0, wallHalfHeight, halfWidth + wallThickness})
        _ = b3.CreateHullShape(groundId, shapeDef, &wall.base)
        wall = b3.MakeOffsetBoxHull(outer, wallHalfHeight, wallThickness, {0, wallHalfHeight, -halfWidth - wallThickness})
        _ = b3.CreateHullShape(groundId, shapeDef, &wall.base)
    }

    state: u32 = 12345

    cylinder: ^b3.HullData = b3.CreateCylinder(0.5, 0.25, -0.25, 16)
    rocks: [BUOYANCY_ROCK_COUNT]^b3.HullData
    for i in 0 ..< BUOYANCY_ROCK_COUNT {
        rocks[i] = b3.CreateRock(0.25 + 0.05 * f32(i))
    }

    // Relative to the water density, so some float high, some float low, and some sink
    densities: [4]f32 = {0.5, 1.0, 1.5, 3.0}

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()

    spacing: f32 = 0.95 * 2 * halfWidth / BUOYANCY_GRID_COUNT
    start: f32 = -0.5 * spacing * (BUOYANCY_GRID_COUNT - 1)
    yStart: f32 = 8

    for layer in 0 ..< BUOYANCY_LAYER_COUNT {
        for i in 0 ..< BUOYANCY_GRID_COUNT {
            for j in 0 ..< BUOYANCY_GRID_COUNT {
                bodyDef.position = {start + f32(i) * spacing, yStart + f32(layer) * spacing, start + f32(j) * spacing}
                axis: b3.Vec3 = {
                    benchBuoyancyRandom(&state, -1, 1),
                    benchBuoyancyRandom(&state, -1, 1),
                    benchBuoyancyRandom(&state, -1, 1),
                }
                axis = b3.Normalize(axis + {0, 0.01, 0})
                bodyDef.rotation = b3.MakeQuatFromAxisAngle(axis, benchBuoyancyRandom(&state, -b3.PI, b3.PI))
                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

                shapeDef.density = densities[int(benchBuoyancyRandom(&state, 0, 3.999))]

                scale: f32 = benchBuoyancyRandom(&state, 0.2, 0.35)
                type: int = int(benchBuoyancyRandom(&state, 0, 4.999))

                shapeId: b3.ShapeId
                if type == 0 {
                    sphere: b3.Sphere = {{0, 0, 0}, scale}
                    shapeId = b3.CreateSphereShape(bodyId, shapeDef, sphere)
                } else if type == 1 {
                    capsule: b3.Capsule = {{-scale, 0, 0}, {scale, 0, 0}, 0.5 * scale}
                    shapeId = b3.CreateCapsuleShape(bodyId, shapeDef, capsule)
                } else if type == 2 {
                    box: b3.BoxHull = b3.MakeBoxHull(1.5 * scale, 0.5 * scale, scale)
                    shapeId = b3.CreateHullShape(bodyId, shapeDef, &box.base)
                } else if type == 3 {
                    shapeId = b3.CreateHullShape(bodyId, shapeDef, cylinder)
                } else {
                    rockIndex: int = int(benchBuoyancyRandom(&state, 0, BUOYANCY_ROCK_COUNT - 0.001))
                    shapeId = b3.CreateHullShape(bodyId, shapeDef, rocks[rockIndex])
                }

                buoyancy_data.shapeIds[buoyancy_data.shapeCount] = shapeId
                buoyancy_data.shapeCount += 1
            }
        }
    }

    b3.DestroyHull(cylinder)
    for i in 0 ..< BUOYANCY_ROCK_COUNT {
        b3.DestroyHull(rocks[i])
    }
}

StepBuoyancy :: proc(worldId: b3.WorldId, stepCount: int) {
    plane: b3.Plane = benchMakeBuoyancyWaterPlane(stepCount)
    buoyancy_data.waterPlane = plane
    waterPosition: b3.Pos = {0, BUOYANCY_WATER_LEVEL, 0}

    for i in 0 ..< buoyancy_data.shapeCount {
        b3.Shape_ApplyBuoyancy(
            buoyancy_data.shapeIds[i], plane.normal, waterPosition, BUOYANCY_WATER_DENSITY, b3.Vec3_zero, BUOYANCY_LINEAR_DRAG,
            BUOYANCY_ANGULAR_DRAG, true,
        )
    }
}

GetBuoyancyWaterPlane :: proc() -> b3.Plane {
    return buoyancy_data.waterPlane
}

GetBuoyancyHalfWidth :: proc() -> f32 {
    return BUOYANCY_HALF_WIDTH
}

// ------------------------------------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------------------------------------

// Box3D world creation is not thread safe and the other tests of this package run side by side with these
@(private = "file")
benchmark_test_lock: sync.Mutex

@(private = "file")
benchTestWorld :: proc(capacity: ^b3.Capacity = nil) -> b3.WorldId {
    worldDef: b3.WorldDef = b3.DefaultWorldDef()
    worldDef.workerCount = 1
    if capacity != nil { worldDef.capacity = capacity^ }
    return b3.CreateWorld(worldDef)
}

@(test)
BenchmarkScenesTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)

    // each scene builds, steps and tears down; the counters say that bodies were made
    Scene :: struct {
        create: proc(worldId: b3.WorldId),
        step:   proc(worldId: b3.WorldId, stepCount: int),
    }
    scenes: []Scene = {
        {CreateJointGrid, nil},
        {CreateLargePyramid, nil},
        {CreateWidePyramid, nil},
        {CreateManyPyramids, nil},
        {CreateWasher, nil},
        {CreateJunkyard, StepJunkyard},
        {CreateConvexPile, nil},
        {CreateSleep, StepSleep},
        {CreateBuoyancy, StepBuoyancy},
        {CreateMeshDropBenchmark, nil},
        {CreateTrees100, nil},
        {CreateTrees100HeightField, nil},
    }
    for scene, index in scenes {
        ResetGroundShapeId()
        worldId: b3.WorldId = benchTestWorld()
        scene.create(worldId)
        for step in 0 ..< 3 {
            if scene.step != nil { scene.step(worldId, step) }
            b3.World_Step(worldId, 1.0 / 60.0, 4)
        }
        counters: b3.Counters = b3.World_GetCounters(worldId)
        testing.expectf(t, counters.bodyCount > 1, "scene %d made %d bodies", index, counters.bodyCount)
        b3.DestroyWorld(worldId)
        DestroyTrees()
        DestroyMeshDropBenchmark()
    }

    // the scenes with a state of their own
    {
        capacity: b3.Capacity
        GetVillageCapacity(&capacity)
        worldId: b3.WorldId = benchTestWorld(&capacity)
        CreateVillage(worldId)
        for step in 0 ..< 3 {
            StepVillage(worldId, step)
            b3.World_Step(worldId, 1.0 / 60.0, 4)
        }
        curtain: VillageCurtain = GetVillageCurtain()
        testing.expect(t, len(curtain.casts) == VILLAGE_MAX_CASTS)
        DestroyVillage()
        b3.DestroyWorld(worldId)
    }
    {
        capacity: b3.Capacity
        GetSpinnerCapacity(&capacity)
        worldId: b3.WorldId = benchTestWorld(&capacity)
        CreateSpinner(worldId)
        for _ in 0 ..< 30 { b3.World_Step(worldId, 1.0 / 60.0, 4) }
        testing.expect(t, GetSpinnerAngle() != 0)
        DestroySpinner()
        b3.DestroyWorld(worldId)
    }
    {
        worldId: b3.WorldId = benchTestWorld()
        CreateRain(worldId)
        for step in 0 ..< 3 {
            StepRain(worldId, step)
            b3.World_Step(worldId, 1.0 / 60.0, 4)
        }
        DestroyRain()
        b3.DestroyWorld(worldId)
    }
    {
        capacity: b3.Capacity
        GetLargeWorldCapacity(&capacity)
        worldId: b3.WorldId = benchTestWorld(&capacity)
        CreateLargeWorld(worldId)
        for step in 0 ..< STATIC_FLOOR_DROP_INTERVAL + 1 {
            StepLargeWorld(worldId, step)
            b3.World_Step(worldId, 1.0 / 60.0, 4)
        }
        b3.DestroyWorld(worldId)
    }
}
