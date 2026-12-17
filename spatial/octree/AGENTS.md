# octree: notes for agents

Rules for every library: [../../AGENTS.md](../../AGENTS.md); the piece list: [../AGENTS.md](../AGENTS.md). README.md has the API and the numbers.

- One file, `octree.odin`; tests in `octree_test.odin` (`#+build !js`; every query is compared with a brute force over the same boxes, the ray with `geometry3d.RaycastBox`, nearest with sorted distances). Imports `../geometry3d` for the shapes and every overlap or ray test: the octree has no geometry of its own.
- A LOOSE octree on purpose, not the quadtree's design (element in every leaf it overlaps, links, owner rule for dedupe): an element sits in one node, so there are no links, no duplicates and no ownership test. Descent picks the child by the element's centre only, down to the level where the element's half size (largest axis) is at most the cell's half size; the loose box (twice the cell) then holds it. `looseBox(child_centre, parent_half)` is the child's loose box. Everything pruned by a loose box stays correct for elements of the node and below.
- Elements outside the root cell or larger than it stay in node 0. A group of eight nodes that cannot be taken stops the descent there (the element stays in the node reached): correct, slower. Insert therefore fails only for a full element array.
- Nodes with no elements and no children are skipped before their loose box is tested (`count == 0 && children < 0`).
- Names that are Odin keywords were hit twice here and in the demos: `where`, `cast`.
- `tool/bench` prints MISMATCH when a count differs from the loop; the first measured numbers are in README. At 1000 boxes the loop wins (the visit overhead of eight loose boxes a level): do not tune for the small case without a reason. The bench also times `grid_collision3d` on the same scenes (imports it, bench only; the grid is capped at 65 535 colliders by `Handle32`) and prints MISMATCH when its counts differ.
- Not built: retained tree, chunks, compaction, segment and frustum queries. The quadtree's `QuadtreeCompact` idea (contiguous leaves) would apply to the element chains.
