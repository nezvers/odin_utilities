# rendering TODO

- (low) Nothing in `spatial` fits `projected` today (checked 2026-12-22): the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree (the point of the demo), the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit when a `spatial` demo wants perspective and flat lit shapes.
- (medium) The GPU renderers draw shaded surfaces only: normal maps (raylib: own shader; Karl2D: the layer has no normal map, needs a change in the fork), triangle colors, normals as colors and edges stay with `software`.
- (low) GPU transparency (alpha mode Mask and Blend of a part) and double sided parts on Karl2D (the layer culls back faces).
- (low) Triangle-pierces-triangle ordering in `projected` (painter's algorithm only).
- (low) A viewer of its own for the pieces (the meshoptimizer viewer is the demo for now).
