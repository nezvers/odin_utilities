# rendering TODO

- (low) Nothing in `spatial` fits `projected` today (checked 2026-12-22): the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree (the point of the demo), the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit when a `spatial` demo wants perspective and flat lit shapes.
- (low) The GPU renderers draw shaded surfaces: triangle colors, normals as colors and edges stay with `software`; the metallic map is drawn by no renderer, and the emissive and occlusion maps only by `software` and raylib (the Karl2D layer has neither).
- (low) Double sided parts on Karl2D (the layer culls back faces) and blended parts there (the layer has no blend state: a Blend part is cut out at 0.5 when it has a texture, else opaque); the raylib glue sorts blended chunks, not their triangles.
- (low) Triangle-pierces-triangle ordering in `projected` (painter's algorithm only).
- (low) A viewer of its own for the pieces (the meshoptimizer viewer is the demo for now).
