#+build !js
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "../box3d"

@(test)
GhostCollisionsTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(world_def)
    defer b3.DestroyWorld(world)

    // every scene builds its ground (as a mesh and as a height field) and a body crosses it without the ghost scan failing
    data: GhostCollisionsData
    settings: GhostSettings = GetDefaultGhostSettings()
    CreateGhostCollisions(world, settings, &data)
    defer DestroyGhostCollisions(&data)
    reports: [4]GhostReport
    for scene in GhostScene {
        for height_field in 0 ..< 2 {
            data.settings.scene = scene
            data.settings.height_field = height_field == 1
            CreateGhostGround(world, &data)
            LaunchGhostBody(world, &data)
            for _ in 0 ..< 10 {
                b3.World_Step(world, 1.0 / 60, 4)
                _ = UpdateGhostCollisions(world, &data, reports[:])
            }
            testing.expect(t, data.profile_count >= 2, "scene has a profile")
            testing.expect(t, data.mesh_count + data.height_field_count > 0, "scene has a ground")
            pos: b3.Pos = b3.Body_GetPosition(data.body_id)
            testing.expect(t, pos.y > -3 || scene == .Cliff, "the body stays above the ground")
        }
    }
}
