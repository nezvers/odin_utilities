#+build !js
package box3d_shared

import "core:sync"
import "core:testing"
import b3 "../box3d"
import b3o ".."

@(test)
GeometricMoverTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(world_def)
    defer b3.DestroyWorld(world)

    // the top of the ground is at y = 0
    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.position = {0, -1, 0}
    ground: b3.BodyId = b3.CreateBody(world, body_def)
    box: b3.BoxHull = b3.MakeBoxHull(10, 1, 10)
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateHullShape(ground, shape_def, &box.base)

    mover: GeometricMover
    GeometricMoverInit(&mover)
    def: GeometricMoverDef = DefaultGeometricMoverDef()
    def.position = {0, 2, 0}
    GeometricMoverCreate(&mover, world, &def)

    camera: b3o.Camera
    b3o.CameraInit(&camera, {1280, 720})
    b3o.DrawBegin(&camera)
    defer b3o.DrawBegin(nil)

    for _ in 0 ..< 60 {
        GeometricMoverUpdate(&mover, 1.0 / 60, {0, 0, -1}, {1, 0, 0}, {0, 0}, 1)
        b3.World_Step(world, 1.0 / 60, 4)
    }
    GeometricMoverDraw(&mover)

    testing.expectf(t, mover.position.y > 0.8, "the mover stays above the ground: %v", mover.position.y)
    testing.expect(t, mover.onGround, "the mover stands on the ground")
    testing.expect(t, GeometricMoverJump(&mover), "a grounded mover jumps")
}
