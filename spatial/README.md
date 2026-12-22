# Spatial

## Build and run

Each piece is a package of its own with its own tests and demos. From this folder (`cd spatial`) or inside the piece's own folder:

```sh
odin test geometry2d -strict-style -vet
odin run quadtree/demo_raylib
```

One folder for everything that answers "what is near, inside or hit" in space. Import only the piece you need; the pieces that depend on another say so below.

| Piece | What it is | State |
|---|---|---|
| [geometry2d](geometry2d/README.md) | shapes (point, line, circle, rectangle, triangle, ray), overlaps, intersections, closest points, projection | done |
| [quadtree](quadtree/README.md) | immediate, retained and chunked quadtrees with ray, radius and nearest queries | done |
| [grid_collision2d](grid_collision2d/README.md) | grid collision map: movers against a tile grid | done |
| [geometry3d](geometry3d/README.md) | the shapes in 3D: closest points, overlaps, ray casts, penetration, oriented boxes, sphere sweeps, frustum | done |
| [octree](octree/README.md) | loose octree for 3D boxes, immediate and retained (add, move, remove): box, point, sphere, frustum queries, first ray hit, nearest | done |
| [grid_collision3d](grid_collision3d/README.md) | the grid collision map in 3D: box queries, ray casts through the grid, move and slide | done |
| [bsp2d](bsp2d/README.md) | BSP tree for 2D walls: point in solid, ray cast, line of sight, circle sweep and slide, near to far walk | done |
| [bsp3d](bsp3d/README.md) | the same with triangles and planes, with sphere, capsule and box sweeps and slides | done |
| [csg3d](csg3d/README.md) | constructive solid geometry: a tree of primitives with point test, ray cast and bounds, and the boolean of two closed triangle meshes | done |
| [heightmap](heightmap/README.md) | height field terrain: height, normal and slope, ray cast, line of sight, sphere contact, region bounds, thermal erosion; the demo draws biomes from noise | done |
| [mesh3d](mesh3d/README.md) | triangle meshes in your storage and the shape generators (box, oriented box, sphere, capsule, cylinder, ground) with outward fronts, plus bounds, flip, translate, volume | done |
| [grid_pathfinding](grid_pathfinding/README.md) | A* on a grid, 4 or 8 way, on your cost slice and your search memory, nothing allocated (package `astar`; was `astar_pathfinding`) | done |
| [marching_squares](marching_squares/README.md) | editable terrain on a scalar field: brush strokes, chunked rebuild of the outline and fill, point queries, metaballs; all on your buffers | done |
| [chunk_store](chunk_store/README.md) | a fixed size cache of world chunks on your slots, with generate and evict hooks: the world behind the scrolling windows of the two terrain pieces | done |
| [isosurface3d](isosurface3d/README.md) | editable 3D terrain on a scalar field: surface nets mesh in chunks, ball brush, ray and point queries (caves and overhangs); the 3D counterpart of marching_squares | done |
| [foliage](foliage/README.md) | millions of plants without storing them: a hash per world cell makes the plants, levels of detail, a density mask with a brush, frustum culling within an instance budget, a cache, 3x4 transforms for an instanced draw | done |
| [terrain_lod](terrain_lod/README.md) | chunks of a big terrain around a camera: levels from distance one apart, merged power of two chunks, edge flags and stitched mesh indices without cracks, culling hook; the Terrain3D clipmap (tiles, edge strips, fills, trims laid out around the camera) | done |
| [impostor](impostor/README.md) | far plants as pictures: octahedral view atlas, nearest views and their blend, billboard quad, a CPU bake of your triangles into color and surface atlases, mesh to card hand-over distances and fades | done |
| [navmesh](navmesh/README.md) | navigation mesh as in Godot: polygons joined by edges, path search with funnel, nearest point, surface ray, the source interface for bakers; baker, regions, agents and editor tools follow (see its TODO) | in progress |

Which structure when: a uniform grid (`grid_collision2d`, `grid_collision3d`) is the fastest for roughly uniform scenes whose cell size you can tune and gives move and slide; the trees (`quadtree`, `octree`) need no cell size and cope with mixed sizes and densities (the quadtree also has a retained and a chunked world); the height field (`heightmap`) is for terrain given as a grid of heights; the BSP trees (`bsp2d`, `bsp3d`) are for static walls and meshes: point in solid, ray cast and line of sight against a whole level.

Pieces keep their package names (`package quadtree`, imported as `import qt "../spatial/quadtree"`), so the names inside code did not change when the folders were merged; only `grid_collision_map` became `grid_collision2d`.
