# Grid Collision 3D

## Build and run

Run from this folder (`cd spatial/grid_collision3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet              # tests
odin run demo_raylib                        # demo on raylib
odin run demo_karl2d                        # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet    # demo script, headless
```

<img src="demo_common/captures/karl2d/grid_collision3d_slide_end.png" alt="Grid collision demo: a box sliding along walls (Karl2D)." width="480">

A uniform grid broad phase with a simple box narrow phase for 3D collisions, no allocations: the 3D counterpart of [grid_collision2d](../grid_collision2d/README.md), on the `Box` and `Ray` of [geometry3d](../geometry3d/README.md). Colliders live in a static handle map (a stable `Handle` each), every cell holds a fixed list of the handles that touch it. `GridMap($X, $Y, $Z, $N, $C)`: cells along each axis, handles per cell, colliders (usable capacity is C - 1). Boxes outside of the grid are clamped into the border cells.

```odin
grid: grid_collision3d.GridMap(32, 8, 32, 16, 4096)           // a global or your own struct: it holds all of its memory
grid_collision3d.GridMapInit(&grid, {0, 0, 0}, {2, 2, 2})      // position of the minimum corner, cell size
handle, ok := grid_collision3d.GridMapAdd(&grid, geometry3d.Box{{1, 0, 1}, {2, 1, 2}})
result, _ := grid_collision3d.GridMapMoveAndSlide(&grid, handle, {0.2, -0.1, 0}, buffer[:])
```

## API

| Proc | What |
|---|---|
| `GridMapInit`, `GridMapClear`, `GridMapBox`, `GridMapCellRange` | placement and cells (a touching border does not cover the next cell) |
| `GridMapAdd`, `GridMapRemove`, `GridMapGet`, `GridMapLen`, `GridMapMove` | colliders; add and move fail when a cell is full and change nothing |
| `GridMapQueryBroad`, `GridMapQuery` | unique handles that share cells with a box, or really overlap it (touching does not count); `ignore` skips one |
| `GridMapRaycast` | the first collider a ray hits within `max_distance`: handle and `geometry3d.Hit`; the grid is walked cell by cell along the ray |
| `GridMapMoveAndSlide` | move by a delta, axes resolved one at a time (x, y, z) so the box slides along walls and floors; long moves are split into steps under half a cell |
| `BoxOverlaps`, `BoxContainsPoint`, `BoxPushOut` | narrow phase (touching faces do not overlap) |

## Known limits
- Colliders that stick out of the grid sit in the border cells: a ray that starts outside the grid only sees what the grid's own box holds, so keep colliders inside it when rays matter.
- `GridMapMoveAndSlide` resolves one axis at a time in the order x, y, z: no slopes, no rotation, no continuous collision beyond the step splitting. A collider larger than a cell fills many handles.
- A cell holds `N` handles at most; when one is full the add or move fails (and the mover stays where it was).
- `Handle` is a 64 bit handle (32 bit index): the collider count is limited by your memory, not by the handle; cells and the colliders array are the sizes you give.
- Against the octree on uniform scenes of 1 000 and 10 000 boxes the grid built and queried 3 to 8 times faster (up to 100 000 boxes) (table in the [octree README](../octree/README.md)); it needs a cell size that fits the scene.
