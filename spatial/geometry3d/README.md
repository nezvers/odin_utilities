# Geometry3D

## Build and run

Run from this folder (`cd spatial/geometry3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run tool/bench -o:speed              # ns per sweep call
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo script, headless
```

<img src="demo_common/captures/karl2d/geometry3d_rays_end.png" alt="Ray queries against boxes, spheres and a triangle, hit points and normals (Karl2D)." width="480">

Shapes and queries in 3D, on plain `[3]f32` vectors (`vec3`) and `core:math/linalg`, nothing allocated, builds for the web. The counterpart of [geometry2d](../geometry2d/README.md); the same procedure names (`Contains...`, `Overlaps...`, `Closest...`) with the shapes of 3D.

## Shapes

`Line` (segment a to b), `Ray` (origin and unit direction), `Plane` (unit normal and distance), `Sphere`, `Box` (axis aligned, min and max), `Triangle`, `Capsule` (segment and radius), `Obb` (oriented box: centre, half size, three unit axes; `ObbFromBox`, `ObbFromQuaternion`). `Hit` (distance, point, normal), `Contact` (normal, depth) and `SweepHit` (fraction of the move, point, normal) are what the queries return.

## Queries

| Family | Procs |
|---|---|
| Closest point of a shape to a point | `ClosestLinePoint`, `ClosestPlanePoint`, `ClosestSpherePoint`, `ClosestBoxPoint`, `ClosestCapsulePoint`, `ClosestTrianglePoint`; `ClosestLineLine` (both points and the squared distance) |
| Contains | points in a sphere, box, capsule, triangle, line, plane; box, sphere and sphere in box and the other way |
| Overlaps (touching counts) | sphere/sphere, box/box, sphere/box, sphere/plane, box/plane, sphere/triangle, box/triangle (separating axes), triangle/plane, capsule/sphere, capsule/capsule, capsule/box, capsule/obb, capsule/triangle, capsule/plane, triangle/triangle (separating axes, also in one plane), obb/triangle (`OverlapsObbTriangle`), line/sphere, line/plane, line/box |
| Raycast (nearest hit within `max_distance`) | plane, sphere, box (slab), triangle (both faces), capsule; `RaycastSpheres` over a slice |
| Penetration (push the second shape out) | sphere/sphere, sphere/box, box/box, `PenetrationCapsuleTriangle`, `PenetrationObbTriangle` (exact; `prefer` names the side a plate cut through pushes to, a terrain passes up) |
| Oriented box (`obb.odin`) | `ObbToLocal`, `ObbToWorld`, `ObbBounds`, `ObbCorners`, `ClosestObbPoint`, `ContainsObbPoint`, `RaycastObb`, `OverlapsSphereObb`, `OverlapsObbObb` (15 separating axes), `PenetrationSphereObb`, `PenetrationObbObb` |
| Sweep (a moving shape against a still one, first contact, `t` is the fraction of `delta`) | `SweepSphereSphere`, `SweepSphereCapsule`, `SweepSpherePlane`, `SweepSphereBox`, `SweepSphereTriangle`, `SweepSphereObb`, `SweepBoxBox`; the same for a moving capsule: `SweepCapsuleSphere`, `SweepCapsuleCapsule`, `SweepCapsulePlane`, `SweepCapsuleBox`, `SweepCapsuleTriangle`, `SweepCapsuleObb`; solids against solids: `SweepObbObb`, `SweepObbBox`, `SweepObbTriangle`, `SweepTriangleObb`, `SweepTriangleTriangle` |
| Frustum (view volume, normals inward) | `FrustumFromCamera`, `FrustumFromViewProjection` (a matrix, OpenGL or 0 to 1 depth), `ContainsFrustumPoint`, `OverlapsFrustumSphere`, `OverlapsFrustumBox` (conservative at the corners: for culling) |
| Helpers | `RayMake`, `RayAt`, `PlaneFromPoints`, `PlaneFromPointNormal`, `PlaneDistance`, `TriangleNormal`, `TriangleBounds`, `Box*`, `SphereBounds`, `CapsuleBounds`, `BoxCorners` |

Sweeps are exact on faces, edges and corners (each is a ray against the still shape grown by the radius). A sphere already touching a surface is stopped only by a move into it, so sliding along a wall is free; a centre inside a solid hits at 0 with a zero normal. `point` is on the still shape, `normal` points toward the mover, the mover stops at `centre + delta * t`.

A ray that starts inside a solid hits at t = 0 with the normal against the ray. Normals of hits always face the ray.

## Demo

`rays`: a top view of a small scene; a fan of rays at an adjustable height shows what each ray hits and the normal there.

## Known limits
- Sweeps move spheres, capsules, oriented boxes and triangles; no rotation during the move. A capsule that starts overlapping gets an approximate normal (nearest end or edge), a pair with a triangle that starts touching gets the triangle's face normal; `PenetrationObbObb` gives the push out along one axis, no contact points.
- Directions of rays and normals of planes must be unit length (`RayMake`, `PlaneFromPoints` make them).
- `f32` only; a ray starting very far from a small shape loses precision.

## Sweep cost

`odin run tool/bench -o:speed`, ns per call on one core of the development PC; "far" is a pair whose bounds the move does not reach (a box test rejects it first, most broad phase candidates are like that):

| Sweep | meets | far |
|---|---|---|
| sphere / box | 46 | 33 |
| sphere / triangle | 160 | 34 |
| capsule / box | 310 | 33 |
| capsule / triangle | 300 | 35 |
| capsule / capsule | 200 | 47 |
| axis aligned box / box | 33 | 32 |
| obb / obb | 600 | 53 |
| obb / triangle | 360 | 55 |
| triangle / triangle | 230 | 65 |

The first versions took 1 560 (capsule / box, 780 after the first round), 14 200 (obb / obb) and 3 780 (obb / triangle) ns: the box reject, skipping the capsules of a radius 0 edge pair and skipping edges the move cannot reach before the best contact gave the rest.
