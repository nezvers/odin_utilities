# grid_collision3d: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the piece list: [../AGENTS.md](../AGENTS.md). README.md has the API.

- `grid_collision3d.odin` is `grid_collision2d.odin` in 3D: `GridMap($X,$Y,$Z,$N,$C)`, a static handle map and a `Slot` of handles per cell (cell index `x + y * X + z * X * Y`), boxes from `../geometry3d`. Tests in `grid_collision3d_test.odin` (`#+build !js`, the grid is allocated with `new`: a test grid is far too large for the stack).
- `GridMapRaycast` is the Amanatides-Woo walk: `next` is where the ray leaves the cell on each axis, `delta` the distance between two borders; each cell's colliders are tested with `geometry3d.RaycastBox` limited to the best hit so far, and the walk stops at the first cell that starts after the best hit. A ray from outside first enters the grid's box (`GridMapBox`); colliders clamped into border cells (those sticking out of the grid) are not seen by rays from outside, which the tests avoid by keeping boxes inside. Directions with a zero component never step on that axis.
- `GridMapMoveAndSlide`: per step, axes x, y, z in turn, `resolveAxis` snaps the box to the face it ran into (direction from the movement). The demo's jump relies on y being resolved after x: a high box passes over a low wall.
- The demo `slide` is a top view with a jump on Space; the slab at y 3 to 4 only blocks a box that is in the air.
- Odin keywords bit here already: do not name locals `where` or `cast`.
