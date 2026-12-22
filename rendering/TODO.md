# rendering TODO

- (medium) Move the 3D demos of `spatial` (`heightmap` fly, `csg3d` mesh) onto `projected` where it fits (they draw by hand and order by their own tree).
- (medium) A GPU renderer as glue per framework on top of `mesh`, `texture` and `camera` (raylib and Karl2D): build it when a consumer needs it.
- (low) A per pixel level of detail in `software`, for large triangles seen at steep angles.
- (low) Clipping against the near plane in `software` (a triangle with a corner behind the camera is not drawn).
- (low) Triangle-pierces-triangle ordering in `projected` (painter's algorithm only).
- (low) A viewer of its own for the pieces (the meshoptimizer viewer is the demo for now).
