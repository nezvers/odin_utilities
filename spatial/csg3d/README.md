# CSG 3D

## Build and run

Run from this folder (`cd spatial/csg3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet              # tests
odin run demo_raylib                        # demo on raylib
odin run demo_karl2d                        # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet    # demo script, headless
```

Constructive solid geometry without meshes, no allocations: a tree of convex primitives (sphere, box, turned box, capsule, half space) joined by union, intersection and subtraction. Build the tree in a buffer you give (`CsgInit`), then ask whether a point is inside, where a ray enters the solid (with the surface normal, also on the walls of a hole that was cut), and for a box around it. Changing the tree is cheap (a few node writes), so a drill that follows the mouse is rebuilt every frame. Shapes come from [geometry3d](../geometry3d/README.md).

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

## Known limits
- A node belongs to one parent (the tree has no sharing: build a leaf twice to use it twice).
- A ray keeps at most `MAX_PAIRS` (16) separate entering and leaving pairs of any node; more are dropped and `exact` turns false (a union of many pieces along one line).
- Convex primitives only; a concave shape is a subtraction. No meshes: the surface is never built, only asked.
- The half space makes `CsgBounds` unbounded (`HUGE`): intersect it with something bounded for useful bounds.
