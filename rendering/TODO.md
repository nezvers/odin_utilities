# rendering TODO

- (low) Nothing in `spatial` fits `projected` today (checked 2026-12-22): the `csg3d` mesh demo is an orthographic top view in the painter order of its own BSP tree (the point of the demo), the `heightmap` fly demo has per vertex fog colors and three levels of detail of ground. Revisit when a `spatial` demo wants perspective and flat lit shapes.
- (low) The GPU renderers draw shaded surfaces: triangle colors, normals as colors and edges stay with `software`; the metal look is a Blinn Phong highlight from the camera direction, no reflections or image based light.
- (low) A blended Karl2D part is one piece: its own back and front faces are not ordered (the torus of the Glassy sample looks patchy); the raylib glue sorts blended chunks, not their triangles.
- (out of scope) Triangle-pierces-triangle ordering in `projected`: exact depth means splitting triangles at their intersections (pairwise tests or a BSP per frame), which costs what the list exists to avoid; a scene that needs it draws with `software` (per pixel depth). Decided 2026-12-22.
