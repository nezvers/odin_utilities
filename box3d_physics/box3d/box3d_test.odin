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
	_ = CreateSphereShape(ball, shape_def, &Sphere{radius = 0.5})

	for _ in 0 ..< 240 {
		World_Step(world, 1.0 / 60.0, 4)
	}
	position: Vec3 = Body_GetPosition(ball)
	// resting on the top of the box (y = 1) with its radius
	testing.expectf(t, position.y > 1.4 && position.y < 1.6, "the sphere rests on the box: %v", position)
}

// The relative rotation of a quaternion with itself is the identity, and rotating a vector by q then by inv(q) gives it back:
// the built-in quaternion has the layout of b3Quat but the math is written here
@(test)
QuatMathTest :: proc(t: ^testing.T) {
	q: Quat = NormalizeQuat(quaternion(x = 0.3, y = -0.5, z = 0.7, w = 0.4))
	identity: Quat = InvMulQuat(q, q)
	testing.expectf(t, abs(identity.x) < 1e-6 && abs(identity.y) < 1e-6 && abs(identity.z) < 1e-6 && abs(identity.w - 1) < 1e-6, "inv(q) * q: %v", identity)

	v: Vec3 = {1, 2, 3}
	back: Vec3 = InvRotateVector(q, RotateVector(q, v))
	testing.expectf(t, Length(back - v) < 1e-5, "rotate and back: %v", back)

	// the matrix of a quaternion rotates like the quaternion
	m: Matrix3 = MakeMatrixFromQuat(q)
	testing.expectf(t, Length(m * v - RotateVector(q, v)) < 1e-5, "matrix %v, quaternion %v", m * v, RotateVector(q, v))
	testing.expectf(t, Length(Transpose(m) * (m * v) - v) < 1e-5, "transpose is the inverse of a rotation")
	testing.expectf(t, abs(Det(m) - 1) < 1e-5, "det: %v", Det(m))

	// the library and the bindings agree on the relative transform
	a: Transform = {p = {1, 2, 3}, q = q}
	b: Transform = {p = {-2, 0, 5}, q = NormalizeQuat(quaternion(x = -0.1, y = 0.9, z = 0.2, w = 0.3))}
	relative: Transform = InvMulTransforms(a, b)
	rebuilt: Transform = MulTransforms(a, relative)
	testing.expectf(t, Length(rebuilt.p - b.p) < 1e-5 && abs(DotQuat(rebuilt.q, b.q)) > 0.99999, "a * (inv(a) * b) is b: %v", rebuilt)
}
