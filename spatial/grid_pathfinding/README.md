# Grid pathfinding

## Build and run

Run from this folder (`cd spatial/grid_pathfinding`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demos on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo scripts, headless
```

<img src="demo_common/captures/karl2d/grid_pathfinding_grid2d_euclidian_end.png" alt="Grid pathfinding demo: an A* path between two cells on a grid with walls (Karl2D)." width="480">

A* on a grid of cells, 4 way (manhattan) or 8 way (diagonals, no corner cutting between two walls). The package is `astar`.
Nothing is allocated by a search and nothing grows: the costs are your slice, the working memory is one `GridSearch` made once (or a
`GridSearchStatic(CELLS)` inside your own struct), the path is your slice.

```odin
import astar "spatial/grid_pathfinding"

cost: [W * H]f32                     // 0 is solid, above 0 is what stepping onto the cell costs (at least 1)
graph: astar.GridGraph
astar.GridGraphInit(&graph, {W, H}, cost[:], eight_way = true)

search: astar.GridSearchStatic(W * H)
astar.GridSearchStaticInit(&search)  // where it stays; or astar.GridSearchInit(&s, W * H, allocator) for a size known at run time

path: [W * H]astar.vec2i
length, ok := astar.GridPathFind(&search.search, &graph, from, to, path[:])   // path[:length], start first; search.search.path_cost
```

- A cell index is `x + y * width`. A cost may change between two searches (a door opens): there is nothing to rebuild.
- `GridNeighbours(&graph, cell, &out)` lists the steps from a cell (to draw a graph); `GridHeuristic` is the estimate (manhattan, or octile for 8 way, times `min_cost`).
- A search touches only the cells it reaches. The arrays are not cleared between searches: a stamp says which entries are of the running one.

## Known limits
- Every cost is at least `min_cost` (1 unless given to `GridGraphInit`): the heuristic scales with it, a cheaper cell can make a path that is not the cheapest.
- One search at a time per `GridSearch`; make one per thread.
- A path longer than the buffer fails (`ok` false, `length` says how many cells it needs).
- 2D only. No jump point search, no hierarchical search, no weighted turns.

## Demos and tests
`odin run demo_raylib`, `odin run demo_karl2d` (Karl2D needs to be next to the other libraries): the same demos from `demo_common`, written once against the
demo kit (`odin_utilities/demo_kit`). Each demo has a script of simulated input with checks:
`odin test demo_common -strict-style -vet` plays it headless, `odin run demo_raylib -define:DEMO_TEST=true` plays it in the window.
The tests check the paths against a plain Dijkstra on random grids, and that a search allocates nothing.
