# CSG 3D

## Build and run

Run from this folder (`cd spatial/csg3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet              # tests
odin run demo_raylib                        # demo on raylib
odin run demo_karl2d                        # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet    # demo script, headless
```

<img src="demo_common/captures/karl2d/csg3d_carve_end.png" alt="CSG tree demo: a block and a ball with a bore, carved by a drill, with a ray hit and its normal (Karl2D)." width="480">

Constructive solid geometry in two forms, no allocations. First the tree of primitives, which never builds a surface: a tree of convex primitives (sphere, box, turned box, capsule, half space) joined by union, intersection and subtraction. Build the tree in a buffer you give (`CsgInit`), then ask whether a point is inside, where a ray enters the solid (with the surface normal, also on the walls of a hole that was cut), and for a box around it. Changing the tree is cheap (a few node writes), so a drill that follows the mouse is rebuilt every frame. Shapes come from [geometry3d](../geometry3d/README.md).

```odin
buffer: [16]csg3d.Node
tree: csg3d.Csg
csg3d.CsgInit(&tree, buffer[:])
block := csg3d.CsgBox(&tree, geometry3d.Box{{-4, -3, -4}, {4, 3, 4}})
hole := csg3d.CsgSphere(&tree, geometry3d.Sphere{{0, 3, 0}, 2})
solid := csg3d.CsgSubtract(&tree, block, hole)
inside := csg3d.CsgContains(&tree, solid, point)
hit, ok, exact := csg3d.CsgRaycast(&tree, solid, origin, direction, 100)
```

Second the boolean of two closed triangle meshes, which does build the new surface: `CsgMesh(tree_a, tree_b, .UNION | .INTERSECT | .DIFFERENCE, out)` takes two [bsp3d](../bsp3d/README.md) trees built from closed meshes with outward normals and writes the triangles of the combined solid into your buffer. The result is a closed mesh again (build a `bsp3d` tree of it to go on, or to ask points and rays).

```odin
count, ok := csg3d.CsgMesh(&tree_a, &tree_b, .DIFFERENCE, out[:])     // a without b
```

## API

| Proc | What |
|---|---|
| `CsgInit`, `CsgClear`, `CsgCount` | use a buffer of `Node`s, empty the tree, nodes in use |
| `CsgSphere`, `CsgBox`, `CsgObb`, `CsgCapsule`, `CsgPlane` | a leaf; the plane is the half space behind it. Each gives the node index, or `NONE` when the buffer is full |
| `CsgUnion`, `CsgIntersect`, `CsgSubtract` | join two nodes (`NONE` in, `NONE` out); subtract is left minus right |
| `CsgContains` | a point is inside the solid of a node (the surface counts as inside) |
| `CsgBounds` | a box around the solid (a subtraction keeps its left side's, an intersection the overlap, a half space gives `HUGE`) |
| `CsgRaycast` | the first surface along a unit direction: `Hit{t, point, normal}` with the normal pointing out of the solid; a ray from inside hits at 0 with a zero normal; `exact` says no pairs were dropped |
| `CsgRayIntervals` | where the line is inside the solid: sorted pairs of parameters with the normal at each end (the building block of the ray cast) |

| `CsgDistance` | distance from a point to the solid of a node (negative inside): exact for primitives and unions, a lower bound for intersections and subtractions |
| `CsgSphereSweep`, `CsgSphereSlide` | move a sphere through the tree and get the first touch (t, point, normal) or slide along what it meets, without building any triangles (`exact` false when the 256 step budget ran out) |
| `CsgCapsuleSweep`, `CsgBoxSweep`, `CsgProbeSweep`, `CsgProbeSlide` | the same for a capsule or a turned box (`Probe`): the clearance of the probe (its least distance to the solid) is found by branch and bound; a box is called in contact up to 4 % of its half diagonal early (`SWEEP_SLACK`; the cells of its search grow 4 times per halving of it: 2 % took 7 s in the slide test, 4 % 2 s), never late |
| `SegmentBound` | the same for the segment of a capsule (the distance of the segment, the radius is yours); `CsgCapsuleSweep` touches at the true distance where it is exact |
| `BoxBound` | the distance from a turned box to a tree: exact (signed, the overlap depth when negative) for a leaf, for a union whose nearer part is exact, and for a subtraction or intersection when the nearest point of an exact part also satisfies the other part (outside the subtracted one, inside the intersected one), and for a body wholly inside a subtracted leaf (a bore) when the nearest point of that leaf's surface lies in the left part; otherwise a lower bound (`exact` false). The box sweep touches at the true distance where it is exact, else within 4 % of its half diagonal |
| `CsgMeshMerge`, `MergeIntsNeeded` | put the coplanar fragments of a boolean (or any mesh) together again: corners within a tolerance are welded, each flat face becomes its outline triangulated again; scratch from the caller (`MERGE_POINTS_PER_TRIANGLE` points and `MergeIntsNeeded(n)` ints) |
| `CsgMesh`, `MeshOp` | union, intersection or difference of two closed meshes (as `bsp3d` trees) into a triangle buffer; false when the buffer is full (the first triangles are in it) |

## Known limits
- Demos: `carve` (a drill subtracted from a block), `mesh` (the boolean of two meshes), `slide` (a sphere, capsule or turned box sliding on the carved block).
- `CsgSphereSweep` walks by the distance bound, so through an intersection or a subtraction it can stop early (a sphere too big for a bore stops at the face of the block, not at the ring of the bore); it never ends inside the solid. A path that skims along a surface uses many small steps and may stop at the budget.
- `CsgMesh`: the meshes must be closed with outward normals, each solid not overlapping itself; the pieces come out cut by the other mesh's planes (more triangles than a clean boolean, T junctions between neighbours, the solid is exact). Surfaces that coincide (a box on another box, a shared side, the same mesh twice) are handled: coincident faces are taken from one mesh only, touching opposite faces vanish. Run `CsgMeshMerge` over a result to cut the triangle count (a notch cut from a box falls to a few triangles; curved faces lose about half). A bored plate falls from 446 to 84 triangles (faces with holes are bridged into their outline and triangulated). Outlines that touch themselves, more than 16 outlines or 256 corners in one face are copied unchanged, and a face that loses straight-through corners leaves a T junction against a neighbour that keeps them (the solid is the same).
- A node belongs to one parent (the tree has no sharing: build a leaf twice to use it twice).
- A ray keeps at most `MAX_PAIRS` (16) separate entering and leaving pairs of any node; more are dropped and `exact` turns false (a union of many pieces along one line).
- Convex primitives only; a concave shape is a subtraction. No meshes: the surface is never built, only asked.
- The half space makes `CsgBounds` unbounded (`HUGE`): intersect it with something bounded for useful bounds.
