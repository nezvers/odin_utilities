#+build !js
package box3d_shared

import b3 "../box3d"
import "core:sync"
import "core:testing"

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
