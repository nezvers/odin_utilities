#+build !js
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "../box3d"

@(test)
test_device_falling_hinges_follow_the_pinned_hash :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    worldDef: b3.WorldDef = b3.DefaultWorldDef()
    worldDef.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(worldDef)
    defer b3.DestroyWorld(world)

    data: FallingHingeData = CreateFallingHinges(world)
    defer DestroyFallingHinges(&data)

    done: bool = false
    for _ in 0 ..< 2000 {
        b3.World_Step(world, 1.0 / 60, 4)
        if UpdateFallingHinges(world, &data) {
            done = true
            break
        }
    }
    testing.expect(t, done)
    // the pinned values of the C code: the same on every platform when the simulation is deterministic
    testing.expect_value(t, data.sleepStep, FALLING_HINGE_SLEEP_STEP)
    testing.expect_value(t, data.hash, FALLING_HINGE_HASH)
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

// The step is deterministic whatever the number of worker threads: the same pinned hash with 1, 2 and 4 workers
@(test)
test_device_worker_threads_give_the_pinned_hash :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    for workers in ([?]u32{1, 2, 4}) {
        worldDef: b3.WorldDef = b3.DefaultWorldDef()
        worldDef.workerCount = workers
        world: b3.WorldId = b3.CreateWorld(worldDef)
        defer b3.DestroyWorld(world)

        data: FallingHingeData = CreateFallingHinges(world)
        defer DestroyFallingHinges(&data)

        done: bool = false
        for _ in 0 ..< 2000 {
            b3.World_Step(world, 1.0 / 60, 4)
            if UpdateFallingHinges(world, &data) {
                done = true
                break
            }
        }
        testing.expectf(t, done, "%d workers: the hinges fell asleep", workers)
        testing.expectf(t, data.sleepStep == FALLING_HINGE_SLEEP_STEP && data.hash == FALLING_HINGE_HASH, "%d workers: step %d hash %x differ from the single thread values", workers, data.sleepStep, data.hash)
    }
}
