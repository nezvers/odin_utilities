# mesh3d: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the piece list: [../AGENTS.md](../AGENTS.md). README.md has the API.

- Why it exists (2026-12-19): `boxTriangles` was written eight times (the `bsp3d` tests, bench and four demos, the `heightmap` demo, the `navmesh` tests) and the navmesh adapters had the only box, oblique box, capsule, sphere and ground generators. They all live here now; the old names stay as thin wrappers where call sites are many (`boxTriangles` in demos and tests, `navmesh` `SinkAdd*`). `nav.TriangleSink` is an alias of `Buffer`.
- `addOutward` turns each triangle by the side its centroid lies on relative to a point known to be inside (the box centre, the nearest axis point of a capsule) and drops slivers; the generators never trust the winding of their own index tables, so a table error cannot make an inside out shape. `BufferReserve` is checked once per shape (all or nothing).
- Capsule: points on the true surface (a coarse sphere is inside the real one), `n = max(segments, 6)`, `half_rings = max(n / 4, 2)`; a sphere is a capsule with equal ends and an arbitrary axis frame.
- Tests (`#+build !js`): closed (every edge used twice, once each way), volume and area against the exact value (box, oriented box exact, sphere/capsule/cylinder within 10 %/2 %, never above the exact: the polyhedron lies inside), overflow adds nothing, flip and translate.
- Imports only `geometry3d`. No demo and no `tool/`: the shapes are seen in the demos of `navmesh` (shapes bake), `bsp3d` and `heightmap`.
