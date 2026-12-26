# Octree

## Build and run

Run from this folder (`cd spatial/octree`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet              # tests
odin run demo_raylib                        # demo on raylib
odin run demo_karl2d                        # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet    # demo script, headless
odin run tool/bench -o:speed                # against a loop over all boxes
```

<img src="demo_common/captures/karl2d/octree_query_end.png" alt="Octree query demo: 600 boxes, the boxes found by the query box in orange (Karl2D)." width="480">

<img src="demo_common/captures/karl2d/octree_frustum_end.png" alt="Retained octree demo: boxes inside a camera view volume in orange (Karl2D)." width="480">

A broad phase for 3D boxes: which of many boxes touch a box, a point or a sphere, what a ray hits first, which are nearest. The 3D counterpart of the [quadtree](../quadtree/README.md), built on [geometry3d](../geometry3d/README.md) (`Box`, `Sphere`, `Ray`). Two trees with the same queries: the immediate `Octree($E, $N)` (clear and insert everything every frame, no remove, no move, no handles) and the retained `OctreeRetained($E, $N)` (boxes stay between frames, each with a stable `Handle`: add, move, remove). No allocation: both are fixed arrays, E elements and N nodes.

```odin
tree: octree.Octree(10_000, 32_768)                      // in a global or your own struct
octree.OctreeInit(&tree, geometry3d.Box{{-100, -100, -100}, {100, 100, 100}})
// every frame:
octree.OctreeClear(&tree)
for body, i in bodies { octree.OctreeInsert(&tree, body.box, i) }
found: [64]octree.Item
count := octree.OctreeQueryBox(&tree, wanted, found[:])
```

## API

| Proc | What |
|---|---|
| `OctreeInit`, `OctreeClear`, `OctreeInsert`, `OctreeLen`, `OctreeUsage` | build; insert fails only when the elements are full; `OctreeUsage` sizes N |
| `OctreeRetainedInit`, `OctreeRetainedClear`, `OctreeRetainedAdd`, `OctreeRetainedRemove`, `OctreeRetainedMove`, `OctreeRetainedGet`, `OctreeRetainedLen`, `OctreeRetainedUsage`, `OctreeRetainedCompact` | the retained tree; add fails only when the elements are full (capacity E - 1), move never fails and is cheap when the box stays in its node |
| `OctreeQueryBox`, `OctreeQueryPoint`, `OctreeQuerySphere`, `OctreeQueryFrustum` | (all queries take either tree) the items touching the shape or inside the view volume (`geometry3d.Frustum`, conservative at its corners), each once, `omit` leaves one out, the result is cut at the size of `out` |
| `OctreeQuerySegment`, `OctreeQueryCapsule` | the items whose box a segment crosses, or a capsule (segment and radius) touches: laser, bullet path, the broad phase of a character or a swept sphere (exact against a loop with `geometry3d.OverlapsLineBox` / `OverlapsCapsuleBox`) |
| `OctreeRayFirst` | the nearest box a ray hits within `max_distance`: item and `geometry3d.Hit` |
| `OctreeNearest` | the k nearest boxes to a point with their distances |
| `OctreeVisit` | walk the nodes (for drawing or counting) |

Queries only read the tree, so several threads may query one tree that nobody changes.

```odin
camera := geometry3d.FrustumFromCamera(eye, forward, {0, 1, 0}, fov_y, aspect, 0.1, 500)   // or FrustumFromViewProjection(proj * view)
visible := octree.OctreeQueryFrustum(&tree, camera, found[:])

retained: octree.OctreeRetained(10_001, 32_768)
handle, _ := octree.OctreeRetainedAdd(&retained, box, id)
octree.OctreeRetainedMove(&retained, handle, new_box)       // every frame for what moved
```

## How it works

A loose octree: a box is stored in exactly one node, the deepest whose cell is at least as large as the box and that holds the box's centre. A node's boxes are twice as large as its cell, so the box sticks out of its cell but never out of the loose box. Insert is one path down, no duplicates and no links; a query visits the nodes whose loose box it reaches. Boxes with the centre outside of the bounds, or larger than the bounds, stay in the root and are tested by every query. When the nodes run out, boxes stay in the node where the descent stopped: slower, never wrong.

## Measured

`tool/bench`, -o:speed, uniform boxes, constant density, 2000 queries of a box 3 units wide (the ray column compares with a loop that stops at the first box any ray meets, so it is a fair floor for the loop, not the nearest):

| Boxes | build | box queries tree / loop | rays tree / loop |
|---|---|---|---|
| 1 000 | 0.02 ms | 3.7 / 2.5 ms | 7.9 / 4.1 ms |
| 10 000 | 0.38 ms | 5.3 / 18.2 ms | 14.7 / 31.8 ms |
| 100 000 | 4.6 ms | 7.1 / 160.6 ms | 24.6 / 183.7 ms |

Below a couple of thousand boxes a plain loop is as fast. The same scenes in a [grid_collision3d](../grid_collision3d/README.md) grid (cells 3 wide, same queries, equal counts; the bench prints both) are faster still on a uniform scene:

| Boxes | grid build | grid box queries | grid rays (nearest) |
|---|---|---|---|
| 1 000 | 0.03 ms | 0.8 ms | 1.0 ms |
| 10 000 | 0.29 ms | 1.0 ms | 1.4 ms |
| 100 000 | 3.2 ms | 1.3 ms | 1.7 ms |

(at 100 000 one box found its cell full, 16 handles a cell, and was refused: the bench says so and the counts then differ by it). Pick the octree when sizes and density vary a lot (one cell size would not fit), the world has no fixed extent, or boxes are many times larger than the others; pick the grid when the scene is roughly uniform and you tune the cell size.

The retained tree keeps one more number per node, the elements of its whole subtree, so a branch that removes and moves emptied costs a query one comparison; removing and moving do not give nodes back by themselves: `OctreeRetainedCompact` (call it now and then, or when `OctreeRetainedUsage` nears N) releases every group of eight whose subtree is empty, the next split reuses them, handles stay valid. `OctreeRetainedMove` writes only the box when the new box belongs to the same node (the usual small step), else it unlinks and links the element again. One frame of moves, 10 000 boxes, `tool/bench`:

| Share moving | retained moves | immediate rebuild (all boxes) |
|---|---|---|
| 1 % | 0.01 ms | 0.40 ms |
| 10 % | 0.07 ms | 0.40 ms |
| 100 % | 0.70 ms | 0.40 ms |

(100 000 boxes: 0.09, 0.9, 8.8 ms against 4.6 ms.) So the retained tree wins while fewer than about half of the boxes move in a frame, the rebuilt one when everything moves.

## Known limits
- No chunked world (the quadtree has one). Compaction is a call you make, not automatic (a descent in progress must not lose its nodes).
- Elements are boxes; spheres and shapes go in as their bounds (`geometry3d.SphereBounds`) and are tested exactly by you afterwards.
- Many boxes the size of the whole world stay in the root and make every query test them.
