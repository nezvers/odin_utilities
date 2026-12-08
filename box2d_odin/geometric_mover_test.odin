#+build !js
package box2d_odin

import "core:sync"
import "core:testing"
import b2 "vendor:box2d"

// --- Tests ---

@(private="file")
make_mover_world :: proc() -> b2.WorldId {
    world_def: b2.WorldDef = b2.DefaultWorldDef()
    world_def.gravity = {0, -10}
    return b2.CreateWorld(world_def)
}

@(private="file")
settle :: proc(mover: ^GeometricMover, steps: int, throttle: f32 = 0) {
    for _ in 0 ..< steps {
        GeometricMoverUpdate(mover, 1.0 / 60, throttle)
        b2.World_Step(mover.world, 1.0 / 60, 4)
    }
}

@(test)
test_mover_falls_and_stands_on_the_pogo :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    world: b2.WorldId = make_mover_world()
    defer b2.DestroyWorld(world)
    CreateGroundSegment(world, {-50, 0}, {50, 0})

    mover: GeometricMover
    def: GeometricMoverDef = GeometricMoverDefaultDef()
    def.position = {0, 4}
    GeometricMoverCreate(&mover, world, def)
    testing.expect(t, !mover.on_ground)

    settle(&mover, 15)
    testing.expect(t, !mover.on_ground, "still in the air after a quarter second")
    testing.expect(t, mover.velocity.y < 0, "gravity pulls it down")

    settle(&mover, 240)
    testing.expect(t, mover.on_ground, "landed")
    testing.expect(t, abs(mover.velocity.y) < 0.01, "no vertical speed on the ground")
    // the pogo holds the capsule bottom (centre - 0.5) one rest length above the ground
    testing.expect(t, abs(mover.position.y - (mover.pogo_rest_length + 0.5)) < 0.1, "held at the rest length above the floor")
    testing.expect(t, mover.pogo_hit)
}

@(test)
test_mover_runs_jumps_and_stops :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    world: b2.WorldId = make_mover_world()
    defer b2.DestroyWorld(world)
    CreateGroundSegment(world, {-50, 0}, {50, 0})

    mover: GeometricMover
    def: GeometricMoverDef = GeometricMoverDefaultDef()
    def.position = {0, 1.4}
    GeometricMoverCreate(&mover, world, def)
    settle(&mover, 60)
    testing.expect(t, mover.on_ground)

    start_x: f32 = mover.position.x
    settle(&mover, 60, 1)
    testing.expect(t, abs(mover.velocity.x - mover.max_speed) < 0.1, "reaches the maximum speed and no more")
    testing.expect(t, mover.position.x > start_x + 3, "ran to the right")

    settle(&mover, 90, 0)
    testing.expect(t, abs(mover.velocity.x) < 0.2, "ground friction brings it to a stop")

    testing.expect(t, GeometricMoverJump(&mover), "can jump from the ground")
    testing.expect_value(t, mover.velocity.y, mover.jump_speed)
    testing.expect(t, !mover.on_ground)
    testing.expect(t, !GeometricMoverJump(&mover), "no second jump in the air")

    peak: f32 = mover.position.y
    for _ in 0 ..< 60 {
        settle(&mover, 1)
        peak = max(peak, mover.position.y)
    }
    testing.expect(t, peak > 1.4 + 0.5 * 10 * 10 / 30 - 0.4, "the jump rises about v^2 / 2g")
}

@(test)
test_mover_is_stopped_by_a_wall_and_pushes_a_crate :: proc(t: ^testing.T) {
    sync.guard(&test_box2d_lock)
    world: b2.WorldId = make_mover_world()
    defer b2.DestroyWorld(world)
    CreateGroundSegment(world, {-50, 0}, {50, 0})
    CreateStaticBox(world, {8, 3}, {0.5, 3})                                               // a wall at x = 8

    crate: b2.BodyId = CreateBodyAt(world, .dynamicBody, {3, 0.5})
    AddBox(crate, 0.5, 0.5, MakeShapeDef(0.2))                                             // a light crate in the way

    mover: GeometricMover
    def: GeometricMoverDef = GeometricMoverDefaultDef()
    def.position = {0, 1.4}
    GeometricMoverCreate(&mover, world, def)
    settle(&mover, 30)

    settle(&mover, 300, 1)
    testing.expect(t, b2.Body_GetPosition(crate).x > 3.5, "the crate was shoved along")
    testing.expect(t, mover.position.x < 8 - 0.5 - mover.capsule.radius + 0.05, "the wall stops the mover")
    testing.expect(t, mover.velocity.x < 1, "speed does not build up against the wall")

    // the same run without pushing leaves the crate where physics alone puts it
    other_world: b2.WorldId = make_mover_world()
    defer b2.DestroyWorld(other_world)
    CreateGroundSegment(other_world, {-50, 0}, {50, 0})
    other_crate: b2.BodyId = CreateBodyAt(other_world, .dynamicBody, {3, 0.5})
    AddBox(other_crate, 0.5, 0.5, MakeShapeDef(0.2))
    other: GeometricMover
    GeometricMoverCreate(&other, other_world, def)
    other.position = {0, 1.4}
    other.push_bodies = false
    settle(&other, 30)
    settle(&other, 120, 1)
    testing.expect(t, other.position.x > 2, "it still moves")
    pushed_x: f32 = b2.Body_GetPosition(crate).x
    testing.expect(t, pushed_x > b2.Body_GetPosition(other_crate).x, "pushing moves the crate further than not pushing")
}

@(test)
test_mover_soft_surface_user_data :: proc(t: ^testing.T) {
    // A surface with a small max_push cannot shove the mover out of its way
    sync.guard(&test_box2d_lock)
    world: b2.WorldId = make_mover_world()
    defer b2.DestroyWorld(world)
    CreateGroundSegment(world, {-50, 0}, {50, 0})

    soft: MoverShapeUserData = {max_push = 0.01, clip_velocity = false}
    body: b2.BodyId = CreateBodyAt(world, .staticBody, {0.1, 1.4})
    shape_def: b2.ShapeDef = b2.DefaultShapeDef()
    shape_def.userData = &soft
    mover: GeometricMover
    def: GeometricMoverDef = GeometricMoverDefaultDef()
    def.position = {0, 1.4}
    GeometricMoverCreate(&mover, world, def)
    soft_shape: b2.ShapeId = AddCapsule(body, mover.capsule.center1, mover.capsule.center2, mover.capsule.radius, shape_def)   // overlaps the mover, slightly to the side

    GeometricMoverUpdate(&mover, 1.0 / 60, 0)
    testing.expect(t, mover.plane_count > 0, "the overlapping shape produced planes")
    for i in 0 ..< mover.plane_count {
        if mover.plane_extras[i].shape == soft_shape {
            testing.expect_value(t, mover.planes[i].pushLimit, f32(0.01))
            testing.expect(t, !mover.planes[i].clipVelocity)
        }
    }
}
