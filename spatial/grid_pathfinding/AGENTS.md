# grid_pathfinding: notes for agents

What is not obvious from the code. The rules for every library and the map of the libraries are in [../../AGENTS.md](../../AGENTS.md); the user facing description is README.md. The package is `astar` (names stay short, the folder says what it is). Was `astar_pathfinding` at the top level until 2026-12-20.

- `grid_pathfinding.odin`: `GridGraph` (the caller's cost slice, 0 solid), `GridSearch` (one entry per cell: g, f, parent, heap position, stamp; the open list is a binary heap of cell indices with decrease key by position), `GridPathFind`. Tests in `grid_pathfinding_test.odin` (`#+build !js`: the package builds for the web).
- Memory rules kept: no allocation in a search (a test with a tracking allocator checks), no pointers between cells, no map, no `core:container/priority_queue`; the arrays are made once (`GridSearchInit` from the caller's allocator, or `GridSearchStatic` in the caller's struct). The old version (node objects with neighbour pointers, a map from cell to node, a growing priority queue, every node reset per search) was replaced on 2026-12-20; its API (`CreateGridGraph`, `SolveGrid`, `GetPathSlice2D`, `ConnectionSet2D`) is gone.
- The stamp trick: `current` counts searches, an entry is valid when `stamp == current`; on wrap the stamps are cleared. `GridSearchStaticInit` clears the whole struct for the same reason (stale stamps over reused memory made the 8 way demo find no path).
- Corner rule: an 8 way diagonal is dropped when both cells beside it are solid inside the grid (the old rule). Heuristic: octile for 8 way (the old code used manhattan, which could overestimate), manhattan for 4 way, times `min_cost`.
- Tie break in the open list: lower f first, then higher g.
- Capture pictures are named `grid_pathfinding_*` (the picture names start with the piece name, see ../AGENTS.md).
