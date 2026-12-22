# rendering TODO

- (low) Nothing in `spatial` fits `projected` today (checked 2026-12-22): the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree (the point of the demo), the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit when a `spatial` demo wants perspective and flat lit shapes.
- (low) The GPU renderers draw shaded surfaces: triangle colors, normals as colors and edges stay with `software`; the emissive, occlusion and metallic roughness looks are drawn only by `software` and raylib (the Karl2D layer has none of them); the metal look is a Blinn Phong highlight from the camera direction, no reflections or image based light.
- (low) Double sided parts on Karl2D (the layer culls back faces) and blended parts there (the layer has no blend state: a Blend part is cut out at 0.5 when it has a texture, else opaque); the raylib glue sorts blended chunks, not their triangles.
- (low) Triangle-pierces-triangle ordering in `projected` (painter's algorithm only).
