# bsp2d: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the piece list: [../AGENTS.md](../AGENTS.md). README.md has the API.

- `bsp2d.odin`: solid leaf BSP over wall segments. A node is the line of its first stored piece (`first`, `count`: the pieces on that line facing the same way); children are node indices or `LEAF_EMPTY` / `LEAF_SOLID` (negative). Front = right of a to b, so the back of a splitter with nothing behind it is solid: an empty list on the front side is an empty leaf, on the back side a solid one (`buildNode`'s `front_side`).
- Build: `classify` puts each wall against the splitter (ON, FRONT, BACK, SPAN; pieces within `EPSILON` count as on the line; an opposite facing wall on the line goes BACK). The front and back lists are written into the caller's scratch above the current list (two passes: count, then place), so the scratch must hold the sum of all levels: `SCRATCH_PER_WALL` 8 per wall plus 64; the build fails cleanly (tree emptied) when anything runs out.
- `trace` cuts the ray at each line (near side first); the hit normal is the crossed wall's front toward the ray. `BspVisit` is the painter's order.
- Tests (`#+build !js`): points and rays against brute force on random disjoint boxes, empty and one box, running out of room, visit order, circle. Demo `sight` (rays from the mouse, line of sight marker). `tool/bench` compares with loops.
- Planned next: `bsp3d` (same idea with triangles and planes).
