# BSP 2D

## Build and run

Run from this folder (`cd spatial/bsp2d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet              # tests
odin run demo_raylib                        # demo on raylib
odin run demo_karl2d                        # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin run tool/bench -o:speed                # build time and queries against a loop over the walls
odin test demo_common -strict-style -vet    # demo script, headless
```

<img src="demo_common/captures/karl2d/bsp2d_sight_end.png" alt="BSP 2D demo: rays from the mouse stop at the first wall (Karl2D)." width="480">

A solid leaf BSP tree for 2D walls, no allocations. The space is cut by the lines of the walls until every cell is empty or solid. Build it once from a list of walls (a level) and ask: is this point inside a solid, what does this ray hit first, can A see B, and walk the walls near to far from a viewpoint.

A wall is a segment `a` to `b`. Its front is the right hand side of the direction `a` to `b` and is empty, the back is solid. Walls that bound a box in the order (x0,y0) (x1,y0) (x1,y1) (x0,y1) have their fronts outward: an obstacle. The same walls the other way round are a room you stand in. Solids must not overlap each other. `Bsp2($S, $N)` is a fixed struct (S wall pieces, N nodes); building needs a scratch slice of `BspScratchSize(count)` walls.

```odin
tree: bsp2d.Bsp2(4096, 4096)
scratch := make([]bsp2d.Wall, bsp2d.BspScratchSize(len(walls)))
ok := bsp2d.BspBuild(&tree, walls, scratch)
hit, got := bsp2d.BspRaycast(&tree, origin, direction, 100)
```

## API

| Proc | What |
|---|---|
| `BspBuild`, `BspScratchSize` | build from walls; false (tree left empty) when pieces, nodes or the scratch run out |
| `BspPointSolid` | the point is inside a solid (on a wall counts as empty) |
| `BspRaycast` | first solid entered: `Hit{t, point, normal}`; a ray from inside hits at 0 |
| `BspLineOfSight` | nothing solid between two points |
| `BspCircleBlocked` | a circle touches a solid (may also report a near miss past the end of a wall's line, never the opposite) |
| `BspCircleSweep` | the first contact of a circle moving by `delta`: fraction of the move, the touching point and the wall normal (exact for faces and ends of the stored walls) |
| `BspCircleSlide` | move a circle by `delta` and slide along the walls it meets (a few iterations), keeps a small skin off the wall |
| `BspBoxSweep`, `BspBoxSlide` | the same for an axis aligned box (centre and half size): its leading corner against the walls and the wall ends against the box, exact; a box that overlaps a wall is stopped by a move into it with the wall's normal (approximate when only the wall's end is inside) |
| `BspVisit` | every wall piece near to far from a viewpoint, or far to near for the painter's order |
| `BspWallCount`, `BspNodeCount`, `WallNormal` | sizes and the unit front normal |

## Demos

`sight` (rays from the mouse and a line of sight marker), `slide` (a circle follows the mouse and slides along the walls) and `box` (a box with sliders for its half width and half height slides along the walls with `BspBoxSlide`; a size that would put it into a wall is refused).

## Measured

`odin run tool/bench -o:speed`, 20000 queries on a field of boxes (point tests against a loop over the boxes, rays of length 60 against a loop over the walls, circle sweeps of radius 0.5 along 4 units, which have no loop to compare with):

| Boxes | Pieces | Build | Points tree / loop | Rays tree / loop | Circle sweeps | Box sweeps (0.5 half size) |
|---|---|---|---|---|---|---|
| 64 | 268 | 0.10 ms | 1.95 / 5.1 ms | 4.9 / 9.9 ms | 4.6 ms | 5.0 ms |
| 1,024 | 4,319 | 1.5 ms | 3.1 / 65.2 ms | 7.3 / 141 ms | 7.2 ms | 7.7 ms |
| 4,096 | 17,334 | 6.4 ms | 3.8 / 257 ms | 7.9 / 557 ms | 8.6 ms | 9.0 ms |

Every node stores the box around the wall pieces of its subtree; a circle sweep skips a subtree and a piece that the box around its whole path cannot reach (4,096 boxes: 9.8 to 8.6 ms for 20,000 sweeps, a smaller gain than in 3D, the 2D walk is already short; the rest of a sweep is the random direction and the point test of the bench itself).

## Known limits
- Static: a change of the level is a new build. Overlapping solids give a wrong tree.
- The splitter is chosen among up to 24 candidates (few cuts, even sides) judged on a sample of about 256 walls of a long list (`SPLITTER_SAMPLE`; the build is 1.5 to 3 times faster for a tree 0.4 % larger) and abandoned early when its cuts alone lose: not an optimal tree.
- Only circles and axis aligned boxes sweep (no turned boxes in 2D), no portals, no point-in-leaf numbering. A sweep visits every node whose line is within the radius of the path and tests its walls exactly.
- A ray exactly through a corner of two walls is decided by the rounding.
