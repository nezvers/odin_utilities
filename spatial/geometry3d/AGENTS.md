# geometry3d: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the piece list: [../AGENTS.md](../AGENTS.md). README.md has the API.

- Files: `shapes.odin` (types and small helpers), `closest.odin`, `contains.odin`, `overlaps.odin`, `raycast.odin`, `penetration.odin`; tests are in `geometry3d_test.odin` (`#+build !js`: the library builds for the web, `core:testing` does not).
- Vectors are `[3]f32` and `core:math/linalg` does the vector math (no own Vec3 procs, unlike geometry2d). Unit directions and normals are trusted, not renormalised.
- `RaycastBox` is the slab test, the entry axis gives the normal; a ray starting inside returns t = 0 and `-direction`. `OverlapsLineBox` is that raycast limited to the segment.
- `ClosestTrianglePoint` and `ClosestLineLine` are Ericson's (Real-Time Collision Detection 5.1.5, 5.1.9); `OverlapsBoxTriangle` is the 13 axis separating test. The tests compare them with sampling, so a change must keep those green.
- Contact convention: the normal points from the first shape to the second, moving the second by `normal * depth` separates them.
- `demo_common/demo_rays.odin` is a top view, so it needs no 3D backend; `cast` is an Odin keyword (the demo's proc is `castRay`).
- `frustum.odin`: `Frustum :: [6]Plane`, normals INTO the volume. `FrustumFromViewProjection` is Gribb and Hartmann from the rows of the matrix (`matrix[4, 4]f32`, clip = m * p); `linalg.matrix4_perspective_f32(..., true)` with `look_at` agrees with `FrustumFromCamera`, and a 0 to 1 depth matrix with `zero_to_one`. `OverlapsFrustumBox` is the plane test with the farthest corner: conservative at corners and edges, never culls a box that holds an inside point (random test).
