package box3d

import "base:builtin"
import "core:math"
import "core:math/linalg"

// The math types are Odin types with the layout of Box3D's own: `Vec2` and `Vec3` are `[N]f32` (vector operators and
// swizzles), `Quat` is the built-in `quaternion128` (x, y, z, w in memory, like b3Quat) and `Matrix3` is the built-in
// `matrix[3, 3]f32` (three columns of three floats, like b3Matrix3: `m[0]` is the column cx, `m * v` multiplies).
//
// The functions that Box3D implements in math_functions.c (ComputeCosSin, MakeQuatFromMatrix,
// ComputeQuatBetweenUnitVectors, Steiner, the segment distances and the IsValid checks) link to the library and are
// declared in box3d.odin. The rest of the header only functions are here. The bindings only support single precision.

// https://en.wikipedia.org/wiki/Pi
DOUBLE_PRECISION :: false

PI :: math.PI

EPSILON :: math.F32_EPSILON

// Convenience constant to convert from degrees to radians.
DEG_TO_RAD :: 0.01745329251

// Convenience constant to convert from radians to degrees.
RAD_TO_DEG :: 57.2957795131

// Minimum scale used for scaling collision meshes, etc.
MIN_SCALE :: 0.01

// A 2D vector.
Vec2 :: [2]f32

// A 3D vector.
Vec3 :: [3]f32

// Cosine and sine pair.
// This uses a custom implementation designed for cross-platform determinism.
CosSin :: struct {
	// cosine and sine
	cosine: f32,
	sine:   f32,
}

// A quaternion. `q.xyz` is the vector part and `q.w` the scalar part.
Quat :: quaternion128

// A rigid transform.
Transform :: struct {
	p: Vec3,
	q: Quat,
}

// A world position. The bindings only support single precision.
Pos :: [3]f64 when DOUBLE_PRECISION else [3]f32

// A world transform. As in the C library the type is the plain transform in single precision.
WorldTransform :: Transform when !DOUBLE_PRECISION else struct {
	p: Pos,
	q: Quat,
}

// A 3x3 matrix, stored as three column vectors.
Matrix3 :: matrix[3, 3]f32

// Axis aligned bounding box.
AABB :: struct {
	lowerBound: Vec3,
	upperBound: Vec3,
}

// A plane.
// separation = dot(normal, point) - offset
Plane :: struct {
	normal: Vec3,
	offset: f32,
}

// The closest points between to segments or infinite lines.
SegmentDistanceResult :: struct {
	point1:    Vec3,
	fraction1: f32,
	point2:    Vec3,
	fraction2: f32,
}

Vec3_zero               :: Vec3{0, 0, 0}
Vec3_one                :: Vec3{1, 1, 1}
Vec3_axisX              :: Vec3{1, 0, 0}
Vec3_axisY              :: Vec3{0, 1, 0}
Vec3_axisZ              :: Vec3{0, 0, 1}
Quat_identity           :: Quat(1)
Transform_identity      :: Transform{p = {0, 0, 0}, q = 1}
Mat3_zero               :: Matrix3(0)
Mat3_identity           :: Matrix3(1)
Pos_zero                :: Pos{0, 0, 0}
WorldTransform_identity :: WorldTransform{p = {0, 0, 0}, q = 1}

MinInt :: builtin.min
MaxInt :: builtin.max
ClampInt :: builtin.clamp
AbsFloat :: builtin.abs
MinFloat :: builtin.min
MaxFloat :: builtin.max
ClampFloat :: builtin.clamp

// Interpolate a scalar.
@(require_results)
LerpFloat :: proc "c" (a, b, alpha: f32) -> f32 {
	return (1 - alpha) * a + alpha * b
}

// Compute an approximate arctangent in the range [-pi, pi]
// This is hand coded for cross-platform determinism. The atan2f
// function in the standard library is not cross-platform deterministic.
//	Accurate to around 0.0023 degrees.
// https://stackoverflow.com/questions/46210708/atan2-approximation-with-11bits-in-mantissa-on-x86with-sse2-and-armwith-vfpv4
@(require_results)
Atan2 :: proc "c" (y, x: f32) -> f32 {
	// Added check for (0,0) to match atan2f and avoid NaN
	if x == 0 && y == 0 {
		return 0
	}

	ax := abs(x)
	ay := abs(y)
	mx := max(ay, ax)
	mn := min(ay, ax)
	a := mn / mx

	// Minimax polynomial approximation to atan(a) on [0,1]
	s := a * a
	c := s * a
	q := s * s
	r := 0.024840285 * q + 0.18681418
	t := -0.094097948 * q - 0.33213072
	r = r * s + t
	r = r * c + a

	// Map to full circle
	if ay > ax {
		r = 1.57079637 - r
	}

	if x < 0 {
		r = 3.14159274 - r
	}

	if y < 0 {
		r = -r
	}

	return r
}

// Convert any angle into the range [-pi, pi].
@(require_results)
UnwindAngle :: proc "c" (radians: f32) -> f32 {
	return math.remainder(radians, 2 * PI)
}

// Vector dot product.
@(require_results)
Dot :: proc "c" (a, b: Vec3) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

// Vector length.
@(require_results)
Length :: proc "c" (v: Vec3) -> f32 {
	return math.sqrt(Dot(v, v))
}

// Vector length squared.
@(require_results)
LengthSquared :: proc "c" (a: Vec3) -> f32 {
	return a.x * a.x + a.y * a.y + a.z * a.z
}

// Distance between two points.
@(require_results)
Distance :: proc "c" (a, b: Vec3) -> f32 {
	return Length(b - a)
}

// Squared distance between two points.
@(require_results)
DistanceSquared :: proc "c" (a, b: Vec3) -> f32 {
	dv := b - a
	return dv.x * dv.x + dv.y * dv.y + dv.z * dv.z
}

// Normalize a vector. Returns a zero vector if the input vector is very small.
@(require_results)
Normalize :: #force_inline proc "c" (a: Vec3) -> Vec3 {
	lengthSquared := a.x * a.x + a.y * a.y + a.z * a.z
	if lengthSquared > 1000 * math.F32_MIN {
		s := 1 / math.sqrt(lengthSquared)
		return {s * a.x, s * a.y, s * a.z}
	}
	return Vec3_zero
}

// Normalize a vector and return the length. Returns a zero vector
// if the input is very small.
@(require_results)
GetLengthAndNormalize :: proc "c" (a: Vec3) -> (length: f32, vn: Vec3) {
	lengthSquared := a.x * a.x + a.y * a.y + a.z * a.z
	if lengthSquared > 1000 * math.F32_MIN {
		length = math.sqrt(lengthSquared)
		s := 1 / length
		vn = {s * a.x, s * a.y, s * a.z}
	}
	return
}

// Get a unit vector that is perpendicular to the supplied vector.
@(require_results)
Perp :: proc "c" (a: Vec3) -> Vec3 {
	// Suppose vector a has all equal components and is a unit vector: a = (s, s, s)
	// Then 3*s*s = 1, s = sqrt(1/3) = 0.57735. This means that at least one component
	// of a unit vector must be greater or equal to 0.57735.
	p: Vec3
	if a.x < -0.5 || 0.5 < a.x {
		p = {a.y, -a.x, 0}
	} else {
		p = {0, a.z, -a.y}
	}

	return Normalize(p)
}

// Is a vector normalized? In other words, does it have unit length?
@(require_results)
IsNormalized :: proc "c" (a: Vec3) -> bool {
	aa := Dot(a, a)
	return abs(1 - aa) < 100 * EPSILON
}

// https://en.wikipedia.org/wiki/Cross_product
@(require_results)
Cross :: proc "c" (a, b: Vec3) -> Vec3 {
	return {
		a.y * b.z - a.z * b.y,
		a.z * b.x - a.x * b.z,
		a.x * b.y - a.y * b.x,
	}
}

// Linearly interpolate between two vectors.
@(require_results)
Lerp :: proc "c" (a, b: Vec3, alpha: f32) -> Vec3 {
	assert_contextless(0 <= alpha && alpha <= 1)
	return {
		(1 - alpha) * a.x + alpha * b.x,
		(1 - alpha) * a.y + alpha * b.y,
		(1 - alpha) * a.z + alpha * b.z,
	}
}

// Blend two vectors: s * a + t * b
@(require_results)
Blend2 :: proc "c" (s: f32, a: Vec3, t: f32, b: Vec3) -> Vec3 {
	return {
		s * a.x + t * b.x,
		s * a.y + t * b.y,
		s * a.z + t * b.z,
	}
}

// Component-wise absolute value.
@(require_results)
Abs :: proc "c" (a: Vec3) -> Vec3 {
	return {abs(a.x), abs(a.y), abs(a.z)}
}

// Component-wise -1 or 1 (1 if zero).
@(require_results)
Sign :: proc "c" (a: Vec3) -> Vec3 {
	return {
		a.x >= 0 ? 1 : -1,
		a.y >= 0 ? 1 : -1,
		a.z >= 0 ? 1 : -1,
	}
}

// Component-wise minimum value.
@(require_results)
Min :: proc "c" (a, b: Vec3) -> Vec3 {
	return {min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)}
}

// Component-wise maximum value.
@(require_results)
Max :: proc "c" (a, b: Vec3) -> Vec3 {
	return {max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)}
}

// Component-wise clamped value.
@(require_results)
Clamp :: proc "c" (a, lower, upper: Vec3) -> Vec3 {
	return {
		clamp(a.x, lower.x, upper.x),
		clamp(a.y, lower.y, upper.y),
		clamp(a.z, lower.z, upper.z),
	}
}

// Create a safe scaling value for scaling collision. This allows
// negative scale, but keeps scale sufficiently far from zero.
@(require_results)
SafeScale :: proc "c" (a: Vec3) -> Vec3 {
	absScale := Abs(a)
	minScale := Vec3{MIN_SCALE, MIN_SCALE, MIN_SCALE}
	return Sign(a) * Max(absScale, minScale)
}

// Does the supplied quaternion have unit length?
@(require_results)
IsNormalizedQuat :: proc "c" (q: Quat) -> bool {
	qq := q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w
	return 1 - 20 * EPSILON < qq && qq < 1 + 20 * EPSILON
}

// Rotate a vector.
@(require_results)
RotateVector :: proc "c" (q: Quat, v: Vec3) -> Vec3 {
	// v + 2 * cross(q.xyz, cross(q.xyz, v) + q.w * v)
	t1 := Cross(q.xyz, v)
	t2 := t1 + q.w * v
	t3 := Cross(q.xyz, t2)
	return v + 2 * t3
}

// Inverse rotate a vector.
@(require_results)
InvRotateVector :: proc "c" (q: Quat, v: Vec3) -> Vec3 {
	// v + 2 * cross(q.xyz, cross(q.xyz, v) - q.w * v)
	t1 := Cross(q.xyz, v)
	t2 := t1 - q.w * v
	t3 := Cross(q.xyz, t2)
	return v + 2 * t3
}

// Compute dot product of two quaternions. Useful for polarity tests.
@(require_results)
DotQuat :: proc "c" (a, b: Quat) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
}

// Multiply two quaternions.
@(require_results)
MulQuat :: proc "c" (q1, q2: Quat) -> Quat {
	return q1 * q2
}

// Compute a relative quaternion.
// inv(q1) * q2
@(require_results)
InvMulQuat :: proc "c" (q1, q2: Quat) -> Quat {
	t1 := Cross(q2.xyz, q1.xyz)
	t2 := t1 + q1.w * q2.xyz
	t3 := t2 - q2.w * q1.xyz
	return quaternion(x = t3.x, y = t3.y, z = t3.z, w = q1.w * q2.w + Dot(q1.xyz, q2.xyz))
}

// Quaternion conjugate (cheap inverse).
Conjugate :: builtin.conj

// Component-wise quaternion negation.
@(require_results)
NegateQuat :: proc "c" (q: Quat) -> Quat {
	return -q
}

// Normalize a quaternion.
@(require_results)
NormalizeQuat :: proc "c" (q: Quat) -> Quat {
	lengthSq := DotQuat(q, q)
	if lengthSq > 1000 * math.F32_MIN {
		s := 1 / math.sqrt(lengthSq)
		return Quat(s) * q
	}

	return Quat_identity
}

// Make a quaternion that is equivalent to rotating around an axis by a specified angle.
@(require_results)
MakeQuatFromAxisAngle :: proc "c" (axis: Vec3, radians: f32) -> Quat {
	assert_contextless(IsNormalized(axis))
	cs := ComputeCosSin(0.5 * radians)
	return quaternion(x = cs.sine * axis.x, y = cs.sine * axis.y, z = cs.sine * axis.z, w = cs.cosine)
}

// Get the axis and angle from a quaternion. Assumes the quaternion is normalized.
@(require_results)
GetAxisAngle :: proc "c" (q: Quat) -> (radians: f32, axis: Vec3) {
	length := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
	radians = 2 * Atan2(length, q.w)
	if length > 0 {
		invLength := 1 / length
		axis = {invLength * q.x, invLength * q.y, invLength * q.z}
	}
	return
}

// Get the angle for a quaternion in radians
@(require_results)
GetQuatAngle :: proc "c" (q: Quat) -> f32 {
	length := math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
	return 2 * Atan2(length, q.w)
}

// Twist angle around the z-axis, used for twist limit and revolute angle limit
@(require_results)
GetTwistAngle :: proc "c" (q: Quat) -> f32 {
	// Account for polarity to keep the twist angle in range.
	// This is simpler than asking the user to check polarity or unwinding.
	twist := q.w < 0 ? Atan2(-q.z, -q.w) : Atan2(q.z, q.w)
	twist *= 2
	assert_contextless(-PI <= twist && twist <= PI)
	return twist
}

// Swing angle used for cone limit
@(require_results)
GetSwingAngle :: #force_inline proc "c" (q: Quat) -> f32 {
	// Polarity should not matter because all terms are squared.
	x := math.sqrt(q.z * q.z + q.w * q.w)
	y := math.sqrt(q.x * q.x + q.y * q.y)
	swing := 2 * Atan2(y, x)
	assert_contextless(0 <= swing && swing <= PI)
	return swing
}

// Linearly interpolate and normalize between two quaternions
@(require_results)
NLerp :: proc "c" (q1, q2: Quat, alpha: f32) -> Quat {
	q1 := q1
	if DotQuat(q1, q2) < 0 {
		q1 = -q1
	}

	q: Quat
	q.xyz = Lerp(q1.xyz, q2.xyz, alpha)
	q.w = (1 - alpha) * q1.w + alpha * q2.w

	return NormalizeQuat(q)
}

// Multiply two transforms. If the result is applied to a point p local to frame B,
// the transform would first convert p to a point local to frame A, then into a point
// in the world frame. This is useful if frame B is a child of frame A.
@(require_results)
MulTransforms :: proc "c" (a, b: Transform) -> Transform {
	return {
		p = RotateVector(a.q, b.p) + a.p,
		q = MulQuat(a.q, b.q),
	}
}

// Creates a transform that converts a local point in frame B to a local point in frame A.
// This is useful for transforming points between the local spaces of two frames that are
// in world space.
@(require_results)
InvMulTransforms :: #force_inline proc "c" (a, b: Transform) -> Transform {
	return {
		p = InvRotateVector(a.q, b.p - a.p),
		q = InvMulQuat(a.q, b.q),
	}
}

// Get the inverse of a transform.
@(require_results)
InvertTransform :: proc "c" (t: Transform) -> Transform {
	return {
		p = InvRotateVector(t.q, -t.p),
		q = Conjugate(t.q),
	}
}

// Transform a point.
@(require_results)
TransformPoint :: #force_inline proc "c" (t: Transform, v: Vec3) -> Vec3 {
	return RotateVector(t.q, v) + t.p
}

// Inverse transform a point.
@(require_results)
InvTransformPoint :: proc "c" (t: Transform, v: Vec3) -> Vec3 {
	return InvRotateVector(t.q, v - t.p)
}

// World position boundary. In the C library these cross between the double precision world space at the public
// boundary and the float interior. The bindings are single precision, so the types collapse and the conversions are
// plain.

// Convert a vector to a world position.
@(require_results)
ToPos :: proc "c" (v: Vec3) -> Pos {
	return v
}

// Lossy conversion of a world position to a float vector.
@(require_results)
ToVec3 :: proc "c" (p: Pos) -> Vec3 {
	return p
}

// Narrow a world coordinate to float, rounding toward negative infinity. With large world mode off this is a plain
// conversion.
@(require_results)
RoundDownFloat :: proc "c" (x: f64) -> f32 {
	return f32(x)
}

// Narrow a world coordinate to float, rounding toward positive infinity. With large world mode off this is a plain
// conversion.
@(require_results)
RoundUpFloat :: proc "c" (x: f64) -> f32 {
	return f32(x)
}

// p + d
@(require_results)
OffsetPos :: proc "c" (p: Pos, d: Vec3) -> Pos {
	return p + d
}

// World position interpolation for sweeps and sampling.
@(require_results)
LerpPosition :: proc "c" (a, b: Pos, t: f32) -> Pos {
	return {
		(1 - t) * a.x + t * b.x,
		(1 - t) * a.y + t * b.y,
		(1 - t) * a.z + t * b.z,
	}
}

// Transform a local point to a world position. Rotation in float, translation in double.
@(require_results)
TransformWorldPoint :: proc "c" (t: WorldTransform, p: Vec3) -> Pos {
	return t.p + RotateVector(t.q, p)
}

// Transform a world position to a local point. One double subtraction, then float.
@(require_results)
InvTransformWorldPoint :: proc "c" (t: WorldTransform, p: Pos) -> Vec3 {
	return InvRotateVector(t.q, p - t.p)
}

// Compose a world transform with a local transform.
@(require_results)
MulWorldTransforms :: #force_inline proc "c" (A: WorldTransform, B: Transform) -> WorldTransform {
	return {
		q = MulQuat(A.q, B.q),
		p = A.p + RotateVector(A.q, B.p),
	}
}

// Relative transform of frame B in frame A. The narrow phase boundary.
@(require_results)
InvMulWorldTransforms :: #force_inline proc "c" (A, B: WorldTransform) -> Transform {
	return {
		q = InvMulQuat(A.q, B.q),
		p = InvRotateVector(A.q, B.p - A.p),
	}
}

// Shift a world transform into the frame of a base position.
@(require_results)
ToRelativeTransform :: proc "c" (t: WorldTransform, base: Pos) -> Transform {
	return {
		q = t.q,
		p = t.p - base,
	}
}

// Promote a float transform to a world transform. Lossless.
@(require_results)
MakeWorldTransform :: proc "c" (t: Transform) -> WorldTransform {
	return {
		p = ToPos(t.p),
		q = t.q,
	}
}

// Translate a local AABB by a world position, rounding outward so the single precision box
// encloses the double precision box. In single precision mode the rounding is a no-op.
@(require_results)
OffsetAABB :: proc "c" (localBox: AABB, origin: Pos) -> AABB {
	return {
		lowerBound = {
			RoundDownFloat(f64(origin.x + localBox.lowerBound.x)),
			RoundDownFloat(f64(origin.y + localBox.lowerBound.y)),
			RoundDownFloat(f64(origin.z + localBox.lowerBound.z)),
		},
		upperBound = {
			RoundUpFloat(f64(origin.x + localBox.upperBound.x)),
			RoundUpFloat(f64(origin.y + localBox.upperBound.y)),
			RoundUpFloat(f64(origin.z + localBox.upperBound.z)),
		},
	}
}

// Compute the determinant of a 3-by-3 matrix.
Det :: linalg.determinant

// Matrix transpose.
Transpose :: linalg.transpose

// General matrix inverse.
@(require_results)
InvertMatrix :: proc "c" (m: Matrix3) -> Matrix3 {
	det := Det(m)
	if abs(det) > 1000 * math.F32_MIN {
		invDet := 1 / det
		out: Matrix3
		out[0] = invDet * Cross(m[1], m[2])
		out[1] = invDet * Cross(m[2], m[0])
		out[2] = invDet * Cross(m[0], m[1])
		return Transpose(out)
	}

	return Mat3_zero
}

// Solve a matrix equation.
// @return inv(m) * a
@(require_results)
Solve3 :: #force_inline proc "c" (m: Matrix3, a: Vec3) -> Vec3 {
	det := Det(m)
	if abs(det) > 1000 * math.F32_MIN {
		invDet := 1 / det
		return {
			invDet * Dot(Cross(m[1], m[2]), a),
			invDet * Dot(Cross(m[2], m[0]), a),
			invDet * Dot(Cross(m[0], m[1]), a),
		}
	}

	return Vec3_zero
}

// Invert a matrix.
@(require_results)
InvertT :: proc "c" (m: Matrix3) -> Matrix3 {
	det := Det(m)
	if abs(det) > 1000 * math.F32_MIN {
		invDet := 1 / det
		out: Matrix3
		out[0] = invDet * Cross(m[1], m[2])
		out[1] = invDet * Cross(m[2], m[0])
		out[2] = invDet * Cross(m[0], m[1])
		return out
	}

	return Mat3_zero
}

// Get the component-wise absolute value of a matrix.
@(require_results)
AbsMatrix3 :: proc "c" (m: Matrix3) -> (out: Matrix3) {
	out[0] = Abs(m[0])
	out[1] = Abs(m[1])
	out[2] = Abs(m[2])
	return
}

// Make a matrix from a quaternion. This is useful if you need to
// rotate many vectors.
@(require_results)
MakeMatrixFromQuat :: #force_inline proc "c" (q: Quat) -> (out: Matrix3) {
	xx := q.x * q.x
	yy := q.y * q.y
	zz := q.z * q.z
	xy := q.x * q.y
	xz := q.x * q.z
	xw := q.x * q.w
	yz := q.y * q.z
	yw := q.y * q.w
	zw := q.z * q.w

	out[0] = {1 - 2 * (yy + zz), 2 * (xy + zw), 2 * (xz - yw)}
	out[1] = {2 * (xy - zw), 1 - 2 * (xx + zz), 2 * (yz + xw)}
	out[2] = {2 * (xz + yw), 2 * (yz - xw), 1 - 2 * (xx + yy)}
	return
}

// Get the AABB of a point cloud.
@(require_results)
MakeAABB :: proc "c" (points: []Vec3, radius: f32) -> AABB {
	assert_contextless(len(points) > 0)
	a := AABB{points[0], points[0]}
	for i in 1 ..< len(points) {
		a.lowerBound = Min(a.lowerBound, points[i])
		a.upperBound = Max(a.upperBound, points[i])
	}

	r := Vec3{radius, radius, radius}
	a.lowerBound -= r
	a.upperBound += r

	return a
}

// Does a fully contain b?
@(require_results)
AABB_Contains :: proc "c" (a, b: AABB) -> bool {
	if a.lowerBound.x > b.lowerBound.x || b.upperBound.x > a.upperBound.x {
		return false
	}
	if a.lowerBound.y > b.lowerBound.y || b.upperBound.y > a.upperBound.y {
		return false
	}
	if a.lowerBound.z > b.lowerBound.z || b.upperBound.z > a.upperBound.z {
		return false
	}

	return true
}

// Get the surface area of an axis-aligned bounding box.
@(require_results)
AABB_Area :: proc "c" (a: AABB) -> f32 {
	delta := a.upperBound - a.lowerBound
	return 2 * (delta.x * delta.y + delta.y * delta.z + delta.z * delta.x)
}

// Get the center of an axis-aligned bounding box.
@(require_results)
AABB_Center :: proc "c" (a: AABB) -> Vec3 {
	return 0.5 * (a.upperBound + a.lowerBound)
}

// Get the extents (half-widths) of an axis-aligned bounding box.
@(require_results)
AABB_Extents :: proc "c" (a: AABB) -> Vec3 {
	return 0.5 * (a.upperBound - a.lowerBound)
}

// Get the union of two axis-aligned bounding boxes.
@(require_results)
AABB_Union :: proc "c" (a, b: AABB) -> AABB {
	return {
		lowerBound = Min(a.lowerBound, b.lowerBound),
		upperBound = Max(a.upperBound, b.upperBound),
	}
}

// Add uniform padding to an axis-aligned bounding box.
@(require_results)
AABB_Inflate :: proc "c" (a: AABB, extension: f32) -> AABB {
	radius := Vec3{extension, extension, extension}
	return {
		lowerBound = a.lowerBound - radius,
		upperBound = a.upperBound + radius,
	}
}

// Do two axis-aligned boxes overlap?
@(require_results)
AABB_Overlaps :: proc "c" (a, b: AABB) -> bool {
	// No intersection if separated along one axis
	if a.upperBound.x < b.lowerBound.x || a.lowerBound.x > b.upperBound.x {
		return false
	}
	if a.upperBound.y < b.lowerBound.y || a.lowerBound.y > b.upperBound.y {
		return false
	}
	if a.upperBound.z < b.lowerBound.z || a.lowerBound.z > b.upperBound.z {
		return false
	}

	// Overlapping on all axis means bounds are intersecting
	return true
}

// Transform an axis-aligned bounding box. This can create a larger box
// than if you recomputed the AABB of the original shape with the transform
// applied.
@(require_results)
AABB_Transform :: #force_inline proc "c" (transform: Transform, a: AABB) -> AABB {
	center := TransformPoint(transform, AABB_Center(a))
	m := MakeMatrixFromQuat(transform.q)
	extent := AbsMatrix3(m) * AABB_Extents(a)
	return {center - extent, center + extent}
}

// Get the closest point on an axis-aligned bounding box.
@(require_results)
ClosestPointToAABB :: proc "c" (point: Vec3, a: AABB) -> Vec3 {
	return Clamp(point, a.lowerBound, a.upperBound)
}

// One-dimensional mass-spring-damper simulation. Returns the new velocity given the position and
// time step. You can then compute the new position using:
// position += timeStep * newVelocity
// This drives towards a zero position. By using implicit integration we get a stable solution that
// doesn't require transcendental functions.
@(require_results)
SpringDamper :: proc "c" (hertz, dampingRatio, position, velocity, timeStep: f32) -> f32 {
	omega := 2 * PI * hertz
	omegaH := omega * timeStep
	return (velocity - omega * omegaH * position) / (1 + 2 * dampingRatio * omegaH + omegaH * omegaH)
}
