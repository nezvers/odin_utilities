# mesh3d

## Build and run

Run from this folder (`cd spatial/mesh3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet   # tests
```

Triangle meshes in the caller's storage and the generators for the shapes of [geometry3d](../geometry3d/README.md). The mesh type of every `spatial` piece is a list of `geometry3d.Triangle`; this package writes the common shapes into one and has the few tools every user of a mesh needs. Imports only `geometry3d`, nothing allocates, builds for the web.

A closed shape has its fronts (the side a counter clockwise triangle faces) pointing outward, which is what `bsp3d`, `csg3d` and the navmesh baker expect. A shape that does not fit its buffer adds nothing and sets `overflow`, so a half shape never ends up in a mesh.

| Name | What |
|---|---|
| `Buffer`, `BufferMake`, `BufferClear`, `BufferTriangles`, `BufferAdd`, `BufferReserve` | the caller's array, how much is used, `overflow` |
| `BufferAddBox`, `BufferAddObb` | twelve triangles |
| `BufferAddSphere`, `BufferAddCapsule` | rings of `segments` points (default 12) with half spheres at the ends; the points lie on the true surface, so a coarse mesh is slightly smaller than the shape |
| `BufferAddCylinder` | sides and flat caps |
| `BufferAddGround` | a rectangle at one height, facing up |
| `BufferAddPrism` | an outline (x, z) of a simple polygon, either winding, convex or concave, lifted to a bottom and a top, caps by ear clipping (the caller gives an int scratch) |
| `Weld`, `IndexedMesh`, `BufferAddIndexed` | triangles to shared vertices and indices (a rounding grid and the caller's hash table), and back |
| `Bounds`, `FlipWinding`, `Translate`, `Volume`, `Area` | tools on a `[]Triangle` (`Volume` is negative for a mesh turned inside out) |

## Known limits

- `Weld` joins vertices on a rounding grid: two points that straddle a cell border stay two vertices.
- Shapes: no cone or torus; a prism's outline must not cross itself.
- Count needed per shape: box and oriented box 12, ground 2, cylinder 4 x segments, prism 2n + 2(n - 2) for n points, capsule (2 x (segments / 4 + 1) - 1) x segments x 2 (a sphere with 24 segments: 624).
