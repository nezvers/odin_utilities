# bsp3d: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the piece list: [../AGENTS.md](../AGENTS.md). README.md has the API.

- `bsp3d.odin` is `bsp2d` in 3D, on `../geometry3d` types: a node stores its plane (`normal`, `distance`) and the triangles on it (`first`, `count`, same facing); children are node indices or `LEAF_EMPTY` / `LEAF_SOLID`. Front = the side of `(b - a) x (c - a)`, the back of an unmatched splitter is solid. A triangle on the plane facing the other way goes BACK.
- `classify` returns ON, FRONT, BACK or SPAN with the pieces: the polygon of each side is walked edge by edge (a vertex on the plane goes to both) and fanned into triangles (a spanning triangle makes one or two pieces on each side, three in all at most for a triangle that crosses). The build counts first and places second into the caller's scratch above the current list (`SCRATCH_PER_TRIANGLE` 12 per input triangle plus 64); it fails cleanly and empties the tree when anything runs out.
- `trace` is the same near side first walk as in 2D with `vec3`; `BspVisit` the painter's order. Tests (`#+build !js`): points and rays against brute force on random disjoint boxes, one box and empty, a slanted wedge next to a box (planes that cut), running out of room, visit order. Demo `sight` (top view, a slider for the height of the rays). `tool/bench` compares with loops.
- The box triangle helper is repeated in the test, the demo and the bench on purpose (a library does not build meshes).
