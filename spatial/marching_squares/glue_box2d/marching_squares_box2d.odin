package marching_squares_box2d

// The terrain outline as Box2D collision: one static body per chunk, with a chain shape for each line or loop of the chunk (made from the simplified chains of
// MarchingSquaresSimplify). When a chunk is rebuilt, ColliderBuild replaces its body; the old shapes go with the old body. The package keeps nothing: a `Collider` is
// one body handle in your chunk array, the points come from your chunk storage, and the scratch for converted points is yours.
//
// Box2D chains are one sided: the normal points to the right of the walking direction. The outline of the library walks with the terrain on the other side, which is
// right for a world with y down (the samples as they are, gravity +y); with `flip_y` (a world with y up, gravity -y) the points are walked in the opposite order so the
// normals still point out of the terrain.

import b2 "vendor:box2d"
import ms ".."

Collider :: struct {
    body: b2.BodyId,
    valid: bool,
}

// Removes the body of a chunk (nothing happens when it has none).
ColliderDestroy :: proc(collider: ^Collider) {
    if collider.valid {
        b2.DestroyBody(collider.body)
    }
    collider^ = {}
}

// Makes the static body of one chunk from `chains` over `points` (the output of MarchingSquaresSimplify, or the plain outline), replacing the chunk's old body. A sample
// at x, y is put at `origin + {x, y} * scale` (y negated first with `flip_y`). `scratch` holds the converted points of the longest chain. Returns false when a chain did not
// fit `scratch` or when there was nothing to collide with (the chunk is empty: the old body is gone and no new one is made).
ColliderBuild :: proc(
    world: b2.WorldId, collider: ^Collider, points: []ms.Vec2, chains: []ms.Chain, scratch: []b2.Vec2, scale: f32 = 1, origin: b2.Vec2 = {}, flip_y: bool = false,
    friction: f32 = 0.6,
) -> bool {
    ColliderDestroy(collider)
    usable: int
    for chain in chains {
        if chain.count >= (3 if chain.closed else 2) { usable += 1 }
    }
    if usable == 0 { return true }
    body_def: b2.BodyDef = b2.DefaultBodyDef()
    body_def.type = .staticBody
    collider.body = b2.CreateBody(world, body_def)
    collider.valid = true
    material: b2.SurfaceMaterial = b2.DefaultSurfaceMaterial()
    material.friction = friction
    shape_def: b2.ShapeDef = b2.DefaultShapeDef()
    for chain in chains {
        if chain.count < (3 if chain.closed else 2) { continue }
        if chain.count > len(scratch) { return false }
        for i in 0 ..< chain.count {
            source: ms.Vec2 = points[chain.first + (chain.count - 1 - i if flip_y else i)]
            y: f32 = -source.y if flip_y else source.y
            scratch[i] = {origin.x + source.x * scale, origin.y + y * scale}
        }
        def: b2.ChainDef = b2.DefaultChainDef()
        def.points = raw_data(scratch)
        def.pointCount = i32(chain.count)
        def.isLoop = chain.closed
        if !chain.closed {
            // an open chain needs its neighbours so that a body does not catch on the end: each end continues in its own direction
            last: int = chain.count - 1
            def.ghost1 = scratch[0] + (scratch[0] - scratch[1])
            def.ghost2 = scratch[last] + (scratch[last] - scratch[last - 1])
        }
        def.filter = shape_def.filter
        def.materials = &material
        def.materialCount = 1
        _ = b2.CreateChain(collider.body, def)
    }
    return true
}
