# rendering TODO

- (medium) Make ox3d_physics/draw.odin and the 3D demos of spatial draw with endering/software where it fits (they draw by hand today).
- (medium) A GPU renderer as glue per framework on top of mesh, 	exture and camera (raylib and Karl2D): build it when a consumer needs it.
- (low) A per pixel level of detail in software, for large triangles seen at steep angles.
- (low) Clipping against the near plane in software (a triangle with a corner behind the camera is not drawn).
- (low) A viewer of its own for the pieces (the meshoptimizer viewer is the demo for now).
