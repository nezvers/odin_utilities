#+build !js
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "../box3d"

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
