#+build !js
package box3d_shared

import "core:sync"
import b3 "../box3d"
import "core:testing"

@(test)
HumanStepTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    worldDef: b3.WorldDef = b3.DefaultWorldDef()
    world: b3.WorldId = b3.CreateWorld(worldDef)
    defer b3.DestroyWorld(world)

    human: Human
    CreateHuman(&human, world, {0, 1, 0}, 0.05, 5, 0.5, 1, nil, true)
    testing.expect(t, human.isSpawned)
    Human_SetJointFrictionTorque(&human, 0.1)
    Human_SetJointSpringHertz(&human, 2)
    Human_SetJointDampingRatio(&human, 0.7)
    Human_SetVelocity(&human, {0, 0, 1})
    for _ in 0 ..< 10 {
        b3.World_Step(world, 1.0 / 60.0, 4)
    }
    p: b3.Vec3 = b3.Body_GetPosition(human.bones[BoneId.pelvis].bodyId)
    testing.expect(t, p.y < 1.99 && p.z > 0)
    DestroyHuman(&human)
    testing.expect(t, !human.isSpawned)
}
