# Terrain level of detail

## Build and run

Run from this folder (`cd spatial/terrain_lod`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo script, headless
```

<img src="demo_common/captures/karl2d/chunks_end.png" alt="Terrain LOD demo: chunks of different detail around the camera (Karl2D)." width="480">

<img src="demo_common/captures/karl2d/clipmap_end.png" alt="Terrain LOD demo: a clipmap of rings around the camera (Karl2D)." width="480">

The chunks of a big terrain to draw around a camera, with no engine and no allocation. The terrain is a grid of equal square cells; every cell gets a level of detail from its distance, neighbours are held to one level apart, and aligned squares of cells at one level are merged into one chunk (2, 4, 8 ... cells a side), so a far field is a few big draw calls. A chunk with a coarser neighbour carries a flag for that side, and `ChunkIndices` writes a chunk mesh whose flagged edge has the coarser neighbour's vertices, so seams have no cracks and need no skirts. The level and the culling use heights through one proc (`range`, the heightmap's `HeightmapRegionBounds`); imports `../geometry3d` for the frustum helper only.

```odin
import tl "terrain_lod"

levels: [W * D]u8;  taken: [W * D]bool;  chunks: [W * D]tl.Chunk      // your scratch and output
params := tl.Params{width = W, depth = D, cell = 16, max_cells_log2 = 3, range = my_range}    // range: the lowest and highest ground of a rectangle (nil: flat at y = 0)
tl.ParamsLods(&params, {80, 200, 420})                   // four levels: nearer than 80 m is level 0 ...
n := tl.Select(&params, {x, y, z}, levels[:], taken[:], chunks[:], visible_proc, user)   // visible is optional (a frustum test)

for chunk in chunks[:n] {
    segments := tl.ChunkSegments(chunk, 8)               // quads a side: 8 per base cell at level 0, halved per level
    count := tl.ChunkIndices(segments, chunk.edges, indices[:])    // the triangles of the stitched mesh
    // one vertex grid per `segments` (vertex (x, z) at z * (segments + 1) + x); the shader places it at chunk.x, chunk.z, scales it by chunk.cells * cell and reads the heights
}
```

## What it does

- **Levels from distance, one apart.** `LodAt(distance)` from the 3D distance to the cell's box (its heights from `Params.range`: a cell of a ridge the camera looks at from above stays fine, a high camera over a plain sees coarse chunks), then `lod(c) = min(lod(c), lod(neighbour) + 1)` as a forward and a backward pass (exact for the four neighbour rule, O(cells)). A seam between two levels is always one level, so one rule stitches all of them.
- **Merge.** From the largest size down, an aligned square of free cells at one level becomes a chunk when the neighbours along each of its sides are all one level coarser or none of them are (one flag per side is all a mesh can say). Cells that cannot merge stay single chunks.
- **Stitched mesh.** The mesh is 2 x 2 blocks of quads, each a fan of triangles around the middle vertex (8 triangles); on a flagged side the block's middle vertex of that side is left out, so the edge keeps the even vertices, the spacing of the coarser neighbour. The triangles face up (+y) and cover the square exactly; tests check area, winding and the kept vertices.
- **Culling after the levels.** `visible` drops chunks after the levels are fixed (`ViewVisible` with a `View{frustum, range, pad}` is the frustum test with the heights of the region and a margin for things that stand on it), so a culled chunk never changes a neighbour's seam.
- **Screen error rule** (`terrain_lod_error.odin`, from null3D's quadtree). `ParamsScreenError(&params, fov_y, screen_height, error, lods)` sets the ranges so that a cell of level 1 and up shows at most `error` pixels: range i is `cell * 2^(i+1) * ScreenScale(...)`, the distance where a cell of the next level reaches the error. A narrow field of view or a taller screen keeps detail farther out; `Select` is unchanged. `CellScreenError` gives the error a level shows at a distance.
- **Pyramid of height boxes.** `Bounds` keeps the lowest and highest ground of every cell and of every 2, 4, 8 ... cell square, made once from any range proc (`BoundsInit`, caller storage of `BoundsCapacity` floats; `BoundsRefresh` for a region after an edit). `BoundsRange` has the signature of `Params.range`, so `params.range = BoundsRange; params.range_user = &bounds` replaces reads of the height samples per cell and per chunk by a few reads; its box for a large rectangle can be larger than the exact one, never smaller.
- **Clipmap** (`terrain_lod_clipmap.odin`, the other way to cover a terrain, as Terrain3D does it). `ClipmapLayout(camera, spacing, mesh_size, lods, out)` lays out a fixed set of pieces around the camera: seven kinds of flat mesh (`Tile`, `EdgeA`/`EdgeB` strips, `FillA`/`FillB`, `TrimA`/`TrimB`; sizes from `ClipmapPieceSize`, grids from `GridIndices`), 24 pieces for the finest ring and 20 for each coarser one, each ring twice as coarse as the one inside it. The ring of level l is centred on the camera snapped to `2^(l+1)` steps; the two edge strips of each axis slide to one of three places by how the ring sits in the next one (the `test` of the original `snap()`), so ring and strips and the next ring touch with no gap and no overlap: a test counts the pieces under every cell of the plane for eight camera positions and gets exactly one. The layout changes only when `ClipmapLayoutNeeded` (the camera crossed a vertex step). `ClipmapMorph` is the factor the vertex shader uses to move a ring's outer vertices onto the coarser grid (the shift itself is `ClipmapMorphed`, with the heights left to the caller).
- **Clipmap vertices and meshes** (`terrain_lod_clipmap_mesh.odin`). `ClipmapMorphed(world, camera, scale, mesh_size, first_ring)` is the vertex shader's morph on the CPU: the vertex's own place `start`, the place `end` on the next ring's grid (an odd vertex moves onto an even one) and the factor `t`, so a CPU or compute path reads the height at both and blends them as the shader does (`mix(h(start), h(end), t)`). `ClipmapMeshes(mesh_size, vertices, indices, &meshes)` writes the seven kinds of mesh, with regular diagonals (ring 0) and alternating ones (ring 1 and up), into caller buffers sized by `ClipmapMeshCapacity`; `meshes[ClipmapPieceVariant(piece)][piece.kind]` says where each one is. Round of a half in the shift is half to even, what a GPU does.
- `ClipmapSnap` gives just the centre and spacing of each ring.

The demos: `clipmap` draws the pieces from above (the mouse is the camera, orange strips bridge two rings, 84 pieces and the same triangles wherever it is) and `chunks`: a top down terrain of 64 x 64 cells over a heightmap of hills, the mouse is the camera, E/Q change its height, chunk squares are shaded by level, orange edges are the flagged sides; the numbers compare the triangles with the whole terrain at level 0 (about 13 times fewer at the start view). W/S change the reach of the levels.

## Known limits

- Square cells in a grid and merges aligned to powers of two; not a quadtree of unequal sizes (a side that has finer and coarser neighbours both keeps its cells apart, so the ring of a level boundary is made of small chunks).
- The level is chosen from the distance to the cell's box; one `range` call per cell and frame (the heightmap's blocks make it cheap, a slow proc is the cost of `Select`).
- A mesh has an even number of quads a side (`ChunkSegments` makes it so); one flag per side, no partial edges, no corner flags (a corner is the two sides).
- The clipmap is the layout only: no height reading, no vertex morph shader, no mesh data beyond `GridIndices`; the camera is the centre in x and z (height is not in the layout).
