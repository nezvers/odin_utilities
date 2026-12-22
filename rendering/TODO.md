# rendering TODO

- (medium) A `projected` piece: the draw list that `box3d_physics/draw.odin` and the 3D demos of `spatial` (`heightmap` fly, `csg3d` mesh) each write by hand: project with a camera at once, store flat lit screen space triangles, lines, points and labels in fixed arrays, sort far to near (painter's algorithm), cut big faces near the camera, plus a `demo_kit` glue that draws the list. `box3d_physics` keeps its Box3D shapes on top of it. `render_camera` has `CameraProject` and `CameraPickRay` since 2026-12-22; the near plane stays with the caller.
- (medium) A GPU renderer as glue per framework on top of `mesh`, `texture` and `camera` (raylib and Karl2D): build it when a consumer needs it.
- (low) A per pixel level of detail in `software`, for large triangles seen at steep angles.
- (low) Clipping against the near plane in `software` (a triangle with a corner behind the camera is not drawn).
- (low) A viewer of its own for the pieces (the meshoptimizer viewer is the demo for now).
