#+build !js
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "../box3d"

// The wagon settles on flat ground with its wheels on it, then the horse pulls it forward
@(test)
WagonDriveTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(world_def)
    defer b3.DestroyWorld(world)

    ground_def: b3.BodyDef = b3.DefaultBodyDef()
    ground_def.position = {0, -1, 0}
    ground: b3.BodyId = b3.CreateBody(world, ground_def)
    ground_box: b3.BoxHull = b3.MakeBoxHull(100, 1, 100)
    _ = b3.CreateHullShape(ground, b3.DefaultShapeDef(), &ground_box.base)

    def: WagonDef = GetDefaultWagonDef()
    def.position = {0, 0.1, 0}
    wagon: Wagon = CreateWagon(world, &def)
    defer DestroyWagon(&wagon)

    time_step: f32 = 1.0 / 60.0
    halt: WagonInput = {gait = .Halt, brake = true}
    for _ in 0 ..< 120 {
        UpdateWagon(&wagon, halt, time_step)
        b3.World_Step(world, time_step, 4)
        UpdateWagonResults(&wagon, time_step)
    }

    for wheel in wagon.wheels {
        testing.expect(t, wheel.grounded, "every wheel finds the ground")
    }
    start: b3.Vec3 = b3.Body_GetPosition(wagon.chassisId)
    testing.expectf(t, start.y > -0.2 && start.y < 0.3, "the chassis origin rides near the ground: %v", start)

    walk: WagonInput = {gait = .Walk, brake = false}
    for _ in 0 ..< 240 {
        UpdateWagon(&wagon, walk, time_step)
        b3.World_Step(world, time_step, 4)
        UpdateWagonResults(&wagon, time_step)
    }

    end: b3.Vec3 = b3.Body_GetPosition(wagon.chassisId)
    testing.expectf(t, end.x - start.x > 2.0, "the wagon is pulled forward: %v to %v", start, end)
    testing.expectf(t, wagon.speed > 0.5, "the wagon moves at a walk: %v", wagon.speed)
}
