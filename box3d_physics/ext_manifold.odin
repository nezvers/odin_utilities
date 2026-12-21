package box3d_odin

// Collide procs of vendor:box3d for samples/manifold.
// vendor:box3d declares `LocalManifold.points` as a LocalManifoldPoint, in C it is a pointer to the point buffer: the Odin struct is 24 bytes
// bigger and every field behind it (pointCount ...) sits at the wrong offset. ManifoldLocal has the C layout; the wrappers cast the procs to it.
// The hull ones also take pointers because the vendor procs declare `#by_ptr hull: HullData` (see compat.odin).
import b3 "vendor:box3d"

ManifoldLocal :: struct {
    normal: b3.Vec3,
    triangleNormal: b3.Vec3,
    points: [^]b3.LocalManifoldPoint,
    pointCount: i32,
    triangleIndex: i32,
    i1: i32,
    i2: i32,
    i3: i32,
    squaredDistance: f32,
    feature: b3.TriangleFeature,
    triangleFlags: b3.MeshEdgeFlags,
}

ManifoldCollideSpheres :: proc(m: ^ManifoldLocal, capacity: i32, a: b3.Sphere, b: b3.Sphere, t: b3.Transform) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^b3.Sphere, ^b3.Sphere, b3.Transform))b3.CollideSpheres
    a, b := a, b
    f(m, capacity, &a, &b, t)
}

ManifoldCollideCapsuleAndSphere :: proc(m: ^ManifoldLocal, capacity: i32, a: b3.Capsule, b: b3.Sphere, t: b3.Transform) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^b3.Capsule, ^b3.Sphere, b3.Transform))b3.CollideCapsuleAndSphere
    a, b := a, b
    f(m, capacity, &a, &b, t)
}

ManifoldCollideCapsules :: proc(m: ^ManifoldLocal, capacity: i32, a: b3.Capsule, b: b3.Capsule, t: b3.Transform) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^b3.Capsule, ^b3.Capsule, b3.Transform))b3.CollideCapsules
    a, b := a, b
    f(m, capacity, &a, &b, t)
}

ManifoldCollideHullAndSphere :: proc(m: ^ManifoldLocal, capacity: i32, hull: ^b3.HullData, sphere: b3.Sphere, t: b3.Transform, cache: ^b3.SimplexCache) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^b3.HullData, ^b3.Sphere, b3.Transform, ^b3.SimplexCache))b3.CollideHullAndSphere
    sphere := sphere
    f(m, capacity, hull, &sphere, t, cache)
}

ManifoldCollideHullAndCapsule :: proc(m: ^ManifoldLocal, capacity: i32, hull: ^b3.HullData, capsule: b3.Capsule, t: b3.Transform, cache: ^b3.SimplexCache) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^b3.HullData, ^b3.Capsule, b3.Transform, ^b3.SimplexCache))b3.CollideHullAndCapsule
    capsule := capsule
    f(m, capacity, hull, &capsule, t, cache)
}

ManifoldCollideHulls :: proc(m: ^ManifoldLocal, capacity: i32, a: ^b3.HullData, b: ^b3.HullData, t: b3.Transform, cache: ^b3.SATCache) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^b3.HullData, ^b3.HullData, b3.Transform, ^b3.SATCache))b3.CollideHulls
    f(m, capacity, a, b, t, cache)
}

ManifoldCollideTriangleAndSphere :: proc(m: ^ManifoldLocal, capacity: i32, triangle: ^[3]b3.Vec3, sphere: b3.Sphere) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^[3]b3.Vec3, ^b3.Sphere))b3.CollideTriangleAndSphere
    sphere := sphere
    f(m, capacity, triangle, &sphere)
}

ManifoldCollideTriangleAndCapsule :: proc(m: ^ManifoldLocal, capacity: i32, triangle: ^[3]b3.Vec3, capsule: b3.Capsule, cache: ^b3.SimplexCache) {
    f := cast(proc "c" (^ManifoldLocal, i32, ^[3]b3.Vec3, ^b3.Capsule, ^b3.SimplexCache))b3.CollideTriangleAndCapsule
    capsule := capsule
    f(m, capacity, triangle, &capsule, cache)
}

ManifoldCollideTriangleAndHull :: proc(m: ^ManifoldLocal, capacity: i32, v1, v2, v3: b3.Vec3, flags: i32, hull: ^b3.HullData, cache: ^b3.SATCache, speculative: bool) {
    f := cast(proc "c" (^ManifoldLocal, i32, b3.Vec3, b3.Vec3, b3.Vec3, i32, ^b3.HullData, ^b3.SATCache, bool))b3.CollideTriangleAndHull
    f(m, capacity, v1, v2, v3, flags, hull, cache, speculative)
}

// The getters of vendor:box3d return Maybe(^T); the samples index them as arrays.
ManifoldHullPoints :: proc(hull: ^b3.HullData) -> [^]b3.Vec3 { return cast([^]b3.Vec3)b3.GetHullPoints(hull).? }
ManifoldHullEdges :: proc(hull: ^b3.HullData) -> [^]b3.HullHalfEdge { return cast([^]b3.HullHalfEdge)b3.GetHullEdges(hull).? }
ManifoldHullPlanes :: proc(hull: ^b3.HullData) -> [^]b3.Plane { return cast([^]b3.Plane)b3.GetHullPlanes(hull).? }
ManifoldHullFaces :: proc(hull: ^b3.HullData) -> [^]b3.HullFace { return cast([^]b3.HullFace)b3.GetHullFaces(hull).? }
