#+build !js
package box3d_shared

import "core:sync"
import b3 "../box3d"
import "core:testing"

@(test)
MeshLoaderTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    buf: [256]u8
    path: string = MeshPath("stairs.obj", buf[:])
    meshData: ^b3.MeshData = CreateMeshData(path, 1, false, false, true, true)
    testing.expect(t, meshData != nil)
    if meshData == nil {
        return
    }
    defer DestroyMeshData(meshData)

    worldDef: b3.WorldDef = b3.DefaultWorldDef()
    world: b3.WorldId = b3.CreateWorld(worldDef)
    defer b3.DestroyWorld(world)
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    body: b3.BodyId = b3.CreateBody(world, bodyDef)
    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shape: b3.ShapeId = b3.CreateMeshShape(body, shapeDef, meshData, {1, 1, 1})
    testing.expect(t, b3.IS_NON_NULL(shape))

    points: [dynamic]b3.Vec3
    defer delete(points)
    hullPath: string = HullPath("axe.txt", buf[:])
    testing.expect(t, LoadHullPoints(hullPath, &points))
    testing.expect(t, len(points) > 3)
}
