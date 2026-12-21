#+build !js
package box3d

import "core:testing"

// The library links and runs: a sphere falls on a box, comes to rest and the world counts it
@(test)
FallingSphereTest :: proc(t: ^testing.T) {
	world_def: WorldDef = DefaultWorldDef()
	world: WorldId = CreateWorld(world_def)
	defer DestroyWorld(world)

	body_def: BodyDef = DefaultBodyDef()
	ground: BodyId = CreateBody(world, body_def)
	box: BoxHull = MakeBoxHull(10, 1, 10)
	shape_def: ShapeDef = DefaultShapeDef()
	_ = CreateHullShape(ground, shape_def, &box.base)

	body_def.type = .dynamicBody
	body_def.position = {0, 5, 0}
	ball: BodyId = CreateBody(world, body_def)
	_ = CreateSphereShape(ball, shape_def, Sphere{radius = 0.5})

	for _ in 0 ..< 240 {
		World_Step(world, 1.0 / 60.0, 4)
	}
	position: Vec3 = Body_GetPosition(ball)
	// resting on the top of the box (y = 1) with its radius
	testing.expectf(t, position.y > 1.4 && position.y < 1.6, "the sphere rests on the box: %v", position)
}
