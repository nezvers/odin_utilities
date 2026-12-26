# BSP 3D

## Build and run

Run from this folder (`cd spatial/bsp3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet              # tests
odin run demo_raylib                        # demo on raylib
odin run demo_karl2d                        # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin run tool/bench -o:speed                # build time and queries against a loop over the triangles
odin test demo_common -strict-style -vet    # demo script, headless
```

<img src="demo_common/captures/karl2d/bsp3d_sight_end.png" alt="BSP demo: rays stopping at the first surface of the level (Karl2D)." width="480">

A solid leaf BSP tree for 3D triangle meshes, no allocations: [bsp2d](../bsp2d/README.md) with planes. The space is cut by the planes of the triangles until every cell is empty or solid. Build it once from a list of triangles (a level) and ask: is this point inside a solid, what does this ray hit first, can A see B, and walk the triangles near to far from a viewpoint.

A triangle's front is the side its normal `(b - a) x (c - a)` points to and is empty, the back is solid: a closed mesh with outward normals is an obstacle, with inward normals a room you stand in. Solids must not overlap. Triangles that cross a cutting plane are split into up to three pieces. `Bsp3($S, $N)` is a fixed struct (S triangle pieces, N nodes); building needs a scratch slice of `BspScratchSize(count)` triangles. Types come from [geometry3d](../geometry3d/README.md) (`Triangle`, `Hit`).

```odin
tree: bsp3d.Bsp3(65536, 65536)
scratch := make([]geometry3d.Triangle, bsp3d.BspScratchSize(len(triangles)))
ok := bsp3d.BspBuild(&tree, triangles, scratch)
hit, got := bsp3d.BspRaycast(&tree, origin, direction, 100)
```

## API

| Proc | What |
|---|---|
| `BspBuild`, `BspScratchSize` | build from triangles (degenerate ones are dropped); false (tree left empty) when pieces, nodes or the scratch run out |
| `BspPointSolid` | the point is inside a solid (on a surface counts as empty) |
| `BspRaycast` | first solid entered: `Hit{t, point, normal}`; a ray from inside hits at 0 with a zero normal |
| `BspLineOfSight` | nothing solid between two points |
| `BspSphereBlocked` | a sphere touches a solid (may also report a near miss past the edge of a surface's plane, never the opposite) |
| `BspSphereSweep` | the first contact of a sphere moving by `delta`: fraction of the move, the touching point and the surface normal (exact for faces, edges and corners of the stored triangles) |
| `BspSphereSlide` | move a sphere by `delta` and slide along what it meets (a few iterations), keeps a small skin off the surface |
| `BspBoxSweep`, `BspBoxSlide` | the same for a box, axis aligned or turned (`geometry3d.Obb`, it does not turn on the way): tested with `geometry3d.SweepObbTriangle`; the slide returns how far the box moved |
| `BspCapsuleSweep`, `BspCapsuleSlide` | the same for a capsule (segment `a` to `b` and a radius, a character): tested with `geometry3d.SweepCapsuleTriangle`; the slide returns how far the capsule moved |
| `BspClipTriangle` | cut a triangle by the tree and give each piece with its region (outside, inside, on a stored face facing the same or the other way): the block of a boolean of meshes (`csg3d.CsgMesh`) |
| `BspVisit` | every triangle piece near to far from a viewpoint, or far to near for the painter's order |
| `BspTriangleCount`, `BspNodeCount` | sizes |

## Demos

`sight` (a top view, rays from the mouse and the height of the rays), `slide` (a sphere follows the mouse and slides along the surfaces, a height slider) `box` (a crate of 3 x 3 x 1.5 with sliders for the height of its feet and its turn about the vertical axis: it slides along the surfaces with `BspBoxSlide`, a setting that would put it into a box is refused) and `capsule` (a character capsule with sliders for the height of its feet and the length of its body: boxes outside its height range are passed over, the others stop it and it slides along them).

## Measured

`odin run tool/bench -o:speed`, 5000 queries on a field of boxes (points against a loop over the boxes' planes, rays of length 30 against a loop with `RaycastTriangle`, sweeps of radius 0.5 along 4 units against a loop with `geometry3d.SweepSphereTriangle` / `SweepCapsuleTriangle`, the capsule 1.5 long; the sweep loops are timed on 500 queries and scaled):

| Boxes | Pieces | Build | Points tree / loop | Rays tree / loop | Sphere sweeps tree / loop | Capsule sweeps tree / loop | Box sweeps tree / loop |
|---|---|---|---|---|---|---|---|
| 64 | 956 | 0.6 ms | 0.25 / 2.9 ms | 1.3 / 19.1 ms | 1.7 / 59.9 ms | 4.9 / 73.5 ms | 5.4 / 171 ms |
| 512 | 8,110 | 4.6 ms | 0.34 / 18.1 ms | 1.7 / 120.7 ms | 2.2 / 468 ms | 5.9 / 556 ms | 6.1 / 1,295 ms |
| 1,000 | 14,524 | 8.4 ms | 0.38 / 33.8 ms | 1.8 / 220 ms | 2.3 / 909 ms | 5.9 / 1,080 ms | 6.1 / 2,532 ms |

Every node stores the bounds of the triangle pieces of its subtree; a sweep skips a subtree and a piece that the box around its whole path cannot reach (the sphere sweeps at 1,000 boxes went from 4.3 to 2.3 ms, the capsule sweeps from 6.6 to 5.9 ms: about 0.5 us of a capsule sweep is the one or two triangle sweeps that do reach).

## Known limits
- Static: a change of the level is a new build. Overlapping solids give a wrong tree.
- The splitter is chosen among up to 24 candidates (few cuts, even sides) judged on a sample of about 256 triangles of a long list (`SPLITTER_SAMPLE`; the build is 1.5 to 3 times faster for a tree 0.4 % larger) and abandoned early when its cuts alone lose: not an optimal tree; a mesh of many small cuts can run out of the scratch (`SCRATCH_PER_TRIANGLE` 12), the build then fails cleanly.
- Only spheres, capsules and boxes sweep (a box does not turn on the way), no portals. A box that starts overlapping a piece gets the piece's face normal. A capsule that starts overlapping a piece gets an approximate normal, and a segment inside a solid with both ends outside it is not noticed. A sweep visits every node whose plane is within the radius of the path and tests its triangles exactly, so a very long path through a dense level costs more than a ray. Triangles thousands of times larger than the sphere lose precision in the closest point test (f32).
- A ray exactly through an edge of two triangles is decided by the rounding.
