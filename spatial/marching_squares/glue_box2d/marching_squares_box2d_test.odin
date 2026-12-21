#+build !js
package marching_squares_box2d

import "core:testing"
import b2 "vendor:box2d"
import ms ".."

// A ball dropped on terrain that was made by the library comes to rest on its surface, and when the terrain is dug away under it the chunk collider is replaced
// and the ball falls on.
@(test)
ColliderCatchesABallTest :: proc(t: ^testing.T) {
    SIZE :: ms.Vec2i{16, 12}
    field: [SIZE.x * SIZE.y]f32
    for y in 0 ..< SIZE.y {
        for x in 0 ..< SIZE.x {
            field[x + y * SIZE.x] = f32(y)                    // the ground from y = 8.5 down (level 8.5), y pointing down
        }
    }
    world_def: b2.WorldDef = b2.DefaultWorldDef()
    world_def.gravity = {0, -10}
    world: b2.WorldId = b2.CreateWorld(world_def)
    defer b2.DestroyWorld(world)

    points: [256]ms.Vec2
    chains: [16]ms.Chain
    scratch: [2 * ((SIZE.x - 1) * SIZE.y + SIZE.x * (SIZE.y - 1))]i32
    _, chain_count, _ := ms.MarchingSquaresChains(field[:], SIZE, 8.5, points[:], chains[:], scratch[:])
    simple: [256]ms.Vec2
    simple_chains: [16]ms.Chain
    simple_scratch: [3 * 256]i32
    used: int
    for chain, i in chains[:chain_count] {
        n, _ := ms.MarchingSquaresSimplify(points[:], chain, 0.01, simple[used:], simple_scratch[:])
        simple_chains[i] = {first = used, count = n, closed = chain.closed}
        used += n
    }
    converted: [64]b2.Vec2
    collider: Collider
    testing.expect(t, ColliderBuild(world, &collider, simple[:], simple_chains[:chain_count], converted[:], flip_y = true))
    testing.expect(t, collider.valid)

    ball_def: b2.BodyDef = b2.DefaultBodyDef()
    ball_def.type = .dynamicBody
    ball_def.position = {8, -2}                             // above the surface at world y = -8.5
    ball: b2.BodyId = b2.CreateBody(world, ball_def)
    _ = b2.CreateCircleShape(ball, b2.DefaultShapeDef(), b2.Circle{radius = 0.5})
    for _ in 0 ..< 300 {
        b2.World_Step(world, 1.0 / 60, 4)
    }
    y: f32 = b2.Body_GetPosition(ball).y
    testing.expectf(t, abs(y - (-8.5 + 0.5)) < 0.1, "the ball rests on the surface, y = %v", y)

    // dig under it: the chunk gets a new collider (an empty field gives none)
    for i in 0 ..< len(field) { field[i] = 0 }
    _, chain_count, _ = ms.MarchingSquaresChains(field[:], SIZE, 8.5, points[:], chains[:], scratch[:])
    testing.expect_value(t, chain_count, 0)
    testing.expect(t, ColliderBuild(world, &collider, simple[:], simple_chains[:0], converted[:], flip_y = true))
    testing.expect(t, !collider.valid)
    for _ in 0 ..< 60 {
        b2.World_Step(world, 1.0 / 60, 4)
    }
    testing.expect(t, b2.Body_GetPosition(ball).y < -10, "nothing holds it any more")
}
