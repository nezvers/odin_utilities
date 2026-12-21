// Port of box3d/shared/stability.c and stability.h
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "vendor:box3d"

// Thin fast boxes dropped on a wave mesh. Stresses continuous collision and mesh contact stability, and doubles as a determinism scenario
// via the sleep hash. (Named StabilityMeshDrop here: mesh_drop.odin has the other scene of the C code that is called MeshDrop.)

STABILITY_MESH_DROP_GRID_COUNT :: 20

StabilityMeshDropData :: struct {
    mesh: ^b3.MeshData,
    bodies: [STABILITY_MESH_DROP_GRID_COUNT * STABILITY_MESH_DROP_GRID_COUNT]b3.BodyId,
    stepCount: i32,
    sleepStep: i32,
    hash: u32,
}

CreateStabilityMeshDrop :: proc(worldId: b3.WorldId, origin: b3.Pos) -> StabilityMeshDropData {
    data: StabilityMeshDropData

    {
        bodyDef: b3.BodyDef = b3.DefaultBodyDef()
        bodyDef.position = origin
        groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

        gridCount: i32 = 40
        cellWidth: f32 = 1
        rowHz: f32 = 0.1
        columnHz: f32 = 0.2
        groundAmplitude: f32 = 0.5

        data.mesh = b3.CreateWaveMesh(gridCount, gridCount, cellWidth, groundAmplitude, rowHz, columnHz)
        shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
        shapeDef.filter.categoryBits = 1
        _ = b3.CreateMeshShape(groundId, shapeDef, data.mesh, b3.Vec3_one)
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

        rng: Rng = {seed = 3963634789}

        gridCount: i32 = STABILITY_MESH_DROP_GRID_COUNT

        for i in 0 ..< gridCount {
            for j in 0 ..< gridCount {
                linearVelocity: b3.Vec3 = RngVec3Uniform(&rng, -1, 1)
                angularVelocity: b3.Vec3 = RngVec3Uniform(&rng, -5, 5)

                bodyDef.position = b3.OffsetPos(origin, {0.5 * (f32(i) - 0.5 * f32(gridCount)), 5, 0.5 * (f32(j) - 0.5 * f32(gridCount))})
                bodyDef.linearVelocity = linearVelocity
                bodyDef.angularVelocity = angularVelocity
                bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)
                data.bodies[i * gridCount + j] = bodyId

                _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
            }
        }
    }

    return data
}

// Returns true once the bodies sleep and the hash is known
UpdateStabilityMeshDrop :: proc(worldId: b3.WorldId, data: ^StabilityMeshDropData) -> bool {
    if data.hash == 0 {
        if b3.World_GetAwakeBodyCount(worldId) == 0 {
            data.hash = b3.HASH_INIT
            for i in 0 ..< STABILITY_MESH_DROP_GRID_COUNT * STABILITY_MESH_DROP_GRID_COUNT {
                xf: b3.WorldTransform = b3.Body_GetTransform(data.bodies[i])
                data.hash = HashBytes(data.hash, &xf)
            }

            data.sleepStep = data.stepCount
        }
    }

    data.stepCount += 1

    return data.hash != 0
}

DestroyStabilityMeshDrop :: proc(data: ^StabilityMeshDropData) {
    b3.DestroyMesh(data.mesh)
    data.mesh = nil
}

@(test)
StabilityMeshDropTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    // single threaded world with one patch; the pile has to come to rest and give a hash
    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(world_def)
    defer b3.DestroyWorld(world)

    data: StabilityMeshDropData = CreateStabilityMeshDrop(world, b3.Pos_zero)
    defer DestroyStabilityMeshDrop(&data)
    testing.expect(t, data.mesh != nil)
    testing.expect_value(t, b3.World_GetAwakeBodyCount(world), 400)
    for _ in 0 ..< 5 {
        b3.World_Step(world, 1.0 / 60, 4)
        _ = UpdateStabilityMeshDrop(world, &data)
    }
    testing.expect_value(t, data.stepCount, 5)
}
