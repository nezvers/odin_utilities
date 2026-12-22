# rendering TODO

- (low) Nothing in `spatial` fits `projected` today (checked 2026-12-22): the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree (the point of the demo), the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit when a `spatial` demo wants perspective and flat lit shapes.
- (medium) A GPU renderer as glue per framework on top of `mesh`, `texture` and `camera` (raylib and Karl2D): build it when a consumer needs it.
- (low) A per pixel level of detail in `software`, for large triangles seen at steep angles.
- (low) Clipping against the near plane in `software` (a triangle with a corner behind the camera is not drawn).
- (low) Triangle-pierces-triangle ordering in `projected` (painter's algorithm only).
- (low) A viewer of its own for the pieces (the meshoptimizer viewer is the demo for now).
