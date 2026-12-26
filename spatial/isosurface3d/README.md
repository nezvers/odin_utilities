# Isosurface 3D

## Build and run

Run from this folder (`cd spatial/isosurface3d`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet            # tests
odin run demo_raylib                      # demo on raylib
odin run demo_karl2d                      # the same demo on Karl2D (needs the Karl2D fork next to the libraries)
odin test demo_common -strict-style -vet  # demo script, headless
```

<img src="demo_common/captures/karl2d/isosurface3d_terrain_edited.png" alt="Isosurface demo: editable voxel terrain meshed in chunks (Karl2D)." width="480">

Editable 3D terrain, the 3D counterpart of [marching_squares](../marching_squares/README.md): the surface of a scalar field on a 3D grid as triangles, a ball brush that
builds and digs, chunks that are meshed again only when an edit touched them, and point queries. Caves, overhangs, tunnels and floating islands work, which a height
field (`heightmap`) cannot do. The field is your slice, one sample per grid point (index `x + y * W + z * W * H`), a sample is solid when it is >= the level. Every output goes into a slice of yours and nothing is allocated.

The mesher is surface nets (a marching cubes alternative): one vertex in each cell the surface crosses, one quad for every grid edge with a solid and an empty end.
That gives the same smooth surface without the 256 case table and its ambiguous cases, a mesh that is closed wherever the field is, vertices that depend only on the
eight samples of their cell (so chunks that share samples meet exactly), and about half the triangles. Sharp corners are rounded to about a cell.

```odin
import iso "spatial/isosurface3d"

SIZE :: iso.Vec3i{33, 25, 33}
field: [SIZE.x * SIZE.y * SIZE.z]f32
triangles: [20000]iso.Triangle                              // geometry3d triangles, fronts point out of the solid (counter clockwise from outside)
count, ok := iso.IsoSurface(field[:], SIZE, 0.5, triangles[:])         // triangles[:count]; !ok: count says how many it needed
```

## Terrain editing

```odin
CHUNK :: 8                                                    // cells a side
chunks := iso.IsoSurfaceChunks(SIZE, CHUNK)
dirty: [CHUNKS_X * CHUNKS_Y * CHUNKS_Z]bool                   // x + y * chunks.x + z * chunks.x * chunks.y

// a stroke from the last hit point to this one (no gaps), a soft ball, strength < 0 digs
hit := iso.IsoSurfaceRay(field[:], SIZE, 0.5, eye, direction, 200)
region := iso.IsoSurfaceBrush(field[:], SIZE, {from = last, to = hit.point, radius = 3.5, strength = -0.5, hardness = 0.3, low = 0, high = 1})
iso.IsoSurfaceMarkDirty(dirty[:], SIZE, CHUNK, region)

// then mesh only what changed, into the storage the chunk keeps
edges := iso.IsoSurfaceChunkEdges(SIZE, CHUNK, {cx, cy, cz})
n, _ := iso.IsoSurfaceIn(field[:], SIZE, 0.5, edges, chunk_triangles[chunk][:])      // IsoSurfaceTrianglesMax(edges) is the most it can need
```

- A chunk owns the grid edges whose lower sample lies in its range; the pieces of all the chunks are exactly the surface of the field (a test checks it). An edit near a border marks the neighbours too.
- More edits (`isosurface3d_edit.odin`): `IsoSurfaceSetBox` (a soft edged room or platform), `IsoSurfaceLevel` (hill and hole to a height along y) and `IsoSurfaceSmooth` (a blur, scratch `IsoSurfaceSmoothScratch(radius)`); each returns the touched region for `IsoSurfaceMarkDirty`.
- Materials: a `[]u8` with one id per sample. `IsoSurfaceBrush`, `SetBox` and `Level` take it and lay a material where they build (digging leaves what is below); `IsoSurfaceMesh` puts the material of the strongest inside corner of the cell into `Vertex.material` (the loose triangles of `IsoSurface` carry none).
- `IsoSurfaceScroll` moves the field as a window over a bigger world: the samples (and materials) that leave go to your `unload` callback, the new ones come from your `load` callback, and the rest is moved in place. You keep the world position of the corner. Every chunk is dirty afterwards (or shift by whole chunks and shift your chunk caches the same way). `IsoSurfaceWorldScroll` (isosurface3d_world.odin) is the same on a world store (`../chunk_store`): chunks are made and saved by your hooks, `IsoSurfaceWorldFill` reads the first window.
- `IsoSurfaceTetra` (isosurface3d_tetra.odin) is the second mesher, marching tetrahedra: the vertices lie on the grid edges where the field crosses the level (as in marching cubes), so a block keeps its corners where surface nets round them in. Same call and chunks as `IsoSurfaceIn`, about three times the triangles of surface nets. `IsoSurfaceTetraMesh` gives it as an indexed mesh like `IsoSurfaceMesh` (one vertex per edge crossing with the smooth normal and the material of the strongest inside sample; scratch table `IsoSurfaceTetraTable(edges)`, sizes `IsoSurfaceTetraVerticesMax`). It is what marching cubes gives without the 256 case table.
- `IsoSurfaceCubes` / `IsoSurfaceCubesMesh` (isosurface3d_cubes.odin) is marching cubes with a table built at program start from a face rule (a saddle face keeps its inside corners apart, decided from the face's four corners only, so neighbours agree): vertices on grid edges like the tetrahedra, about a third of their triangles (`IsoSurfaceCubesTrianglesMax` is 10 per cell), same chunks, dirty marks and scratch sizes as `IsoSurfaceTetraMesh`. Bigger loops are cut into fans, so triangles are less even than in the classic hand made table.
- Level of detail (rendering only; collision and edits use the full field): a `Lod` map gives every chunk a stride (a power of two that divides the chunk size). `IsoSurfaceLodSmooth` lowers strides until chunks that share a sample are at most one level apart (`IsoSurfaceLodValid` checks). `IsoSurfaceTetraLodMesh` and `IsoSurfaceCubesLodMesh` have EXACT seams: the fine side of a chunk plane takes the coarse neighbour's surface along the plane, so the fine vertices lie on the coarse edges (watertight, with T junctions). `IsoSurfaceMeshLod` (surface nets) cannot be exact (a vertex lies inside its cell): it uses the stride and an optional skirt strip hung by a vector from the boundary edges, hiding the cracks. `IsoSurfaceMeshLodMax` and `IsoSurfaceSkirtScratch` size the buffers. In the demo G switches far chunks to stride 2 and 4 for the three meshers.
- `IsoSurfaceChunkOf(size, chunk_cells, point)` gives the chunk of a ray's hit point or a character's position.
- `IsoSurfaceMesh` gives the same surface as an indexed mesh for rendering: `Vertex{position, normal}` stored once and `u32` indices, normals from the gradient of the field (smooth, equal on both sides of a chunk border). It needs a scratch table of `IsoSurfaceMeshTable(edges)` entries; loose triangles stay for collision.
- `IsoSurfaceValue` (trilinear), `IsoSurfaceSolid`, `IsoSurfaceNormal` (the smooth normal for a vertex, or where to push something out) and `IsoSurfaceRay` (steps a quarter cell, then halves the last step eight times).
- `IsoSurfaceSphereSweep` / `IsoSurfaceSphereSlide` and the capsule forms `IsoSurfaceCapsuleSweep` / `IsoSurfaceCapsuleSlide` (a standing character: segment `a` to `b` grown by a radius) move a sphere or capsule through the terrain: the triangles around the path go into a scratch of yours and every one is swept exactly (faces, edges, corners), so a dig or a build counts on the very next call, with no collider to rebuild. `fit` is false when the scratch was too small. For many movers in a frame, `IsoSurfaceArea` makes the triangles of one box once and `IsoSurfaceAreaSweep` / `IsoSurfaceAreaSlide` use them (`a == b` is a sphere).
- `IsoSurfaceCapsuleWalk` is one step of a walking character: it raises the capsule by `walk.step_height`, slides it along the ground, and comes down by the step height plus `walk.snap`. That climbs ledges, follows slopes down, and refuses ground steeper than `walk.min_ground`; it returns how far it moved and whether it stands. Gravity and jumping are yours (the demo does both).
- The output is `geometry3d` triangles, so it goes straight into `mesh3d` and `octree`. `bsp3d` wants closed solids, and a chunk of terrain is an open patch, so collision goes through the sweep above, not through a tree per chunk.
- Positions are in sample units: scale and offset them into your world.

## Known limits
- One level per call; the plain scroll has no store (the callbacks are yours), `IsoSurfaceWorldScroll` puts one behind it; sweeps are spheres and capsules (no box); the walk step has no moving ground, no crouching and no sliding down steep slopes by itself (see TODO).
- `IsoSurface` gives loose triangles (use `IsoSurfaceMesh` to share vertices); the level of detail is above.
- The surface is open where it reaches the border of the field: give the field an empty border to close it, as the demo does.
- A ray steps a quarter cell, so a feature thinner than that can be missed; a ray that starts in the solid hits at 0, and outside of the field the values of the border count.
- Sharp edges are rounded to about a cell.

## Demo and tests
`terrain 3d`: a field with ground, a cave and a floating island; left button digs, right button builds (keys 1 to 4: brush, level, smooth, box; M: the material that building lays, drawn as rock and sand), page up / down and home / end move the window over an endless world (your edits are kept), T cycles through the three meshers, G the level of detail, B drops a ball that falls and slides on the ground, C puts a walking character there (I J K L walk, space jumps), arrows turn the view, W / S zoom; the chunks that were meshed again are tinted and counted.
The demo draws from the indexed mesh (flat shaded with the average of the vertex normals, the kit has no gouraud triangles). The 3D view is drawn by the demo itself (projected points, far to near, flat shading), the kit has no 3D backend. The tests check that a ball is a closed mesh (every edge has its
opposite) that faces outwards with the volume of the ball, that the chunks add up to the whole field, the dirty marks, the brush, that an edit meshes a few chunks and what is kept plus what is new equals a full rebuild, the queries and the ray.
