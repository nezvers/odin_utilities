# navmesh

## Build and run

Run from this folder (`cd spatial/navmesh`); the commands for checking the whole repository are in the root [README](../../README.md).

```sh
odin test . -strict-style -vet              # tests
odin run demo_raylib                        # the demos: bake, agents, editor, tiles, flat, obstacles, async (native only; demo_karl2d for Karl2D)
```

<img src="demo_common/captures/karl2d/agents.png" alt="Navmesh demo: thirty agents walking a path around an obstacle (Karl2D)." width="480">

A navigation mesh in the way Godot has it (NavigationMesh, the path queries of NavigationServer), for every piece of [spatial](../README.md): convex polygons an agent can stand on, joined along shared edges, with the path search, the nearest point, the height and a ray along the surface. Nothing is allocated: you give the arrays. It imports only [geometry3d](../geometry3d/README.md) (and [binary_serialization](../../binary_serialization/README.MD) for `navmesh_serial.odin`); `NavMeshBake` makes a mesh out of triangles (a port of Recast as Godot uses it, with the detail mesh); `navmesh/sources` has the adapters (`HeightmapSource`, `BspSource` (also for a `csg3d` result), `GridSource`, `OctreeSource`, `SinkAddBox` for solid boxes, `ShapeSource` for `geometry3d` boxes, oriented boxes, spheres and capsules with a flat ground (`SinkAddGround`): `NavMeshBakeSource(mesh, config, HeightmapSource(&map), box, ...)`); the editor tools are planned, see [TODO.md](TODO.md).

```odin
storage := navmesh.NavMeshStorageMake(max_vertices, max_corners, max_polygons)   // once, at setup
mesh: navmesh.NavMesh
navmesh.NavMeshInit(&mesh, storage)
navmesh.NavMeshAddPolygon(&mesh, {a, b, c, d})      // convex, any winding, vertices are welded
navmesh.NavMeshLink(&mesh)                          // polygons that share an edge become neighbours

paths := navmesh.PathStorageMake(mesh.polygon_count)
out: [64]navmesh.vec3
result := navmesh.NavMeshPath(&mesh, &paths, from, to, out[:])    // result.status FOUND, PARTIAL (nearest reachable), NO_START or FULL
near := navmesh.NavMeshClosestPoint(&mesh, point)                  // point, polygon, distance
hit := navmesh.NavMeshRaycast(&mesh, near.polygon, near.point, target)   // walk the surface until the mesh ends
```

| | |
|---|---|
| `NavMeshPath` | A* over polygons, then Godot's three postprocess modes: `CORRIDOR_FUNNEL` (shortest path inside the corridor), `EDGE_CENTERED`, `NONE`; layers mask |
| `NavMeshClosestPoint`, `NavMeshFindPolygon`, `NavMeshHeightAt` | nearest point; the polygon under a point by height (several floors); the surface height |
| `NavMeshRaycast` | line of walk over the surface: how far a straight walk gets, with the border edge and its normal |
| `NavMeshRandomPoint` | a random point (by surface or by polygon), from numbers you supply |
| `NavMeshAppend`, `NavMeshLinkAll`, `NavMeshRemoveRegion` | the map: regions (a baked tile, a placed piece) added to one mesh, joined by shared vertices and by edges within a margin (Godot's `edge_connection_margin`), costs per region (`NavMesh.regions`) |
| `NavMeshBakeTiles`, `NavMeshRebakeTiles` | bake a world in tiles; after a change only the tiles the changed box touches (grown by the border) are baked again, a failed bake leaves the map as it was |
| `NavMesh2DBake`, `Obstacles2D`, `NavMeshPath2D`, `NavMeshClosestPoint2D` | 2D navigation on the 3D baker: a rectangle floor at y = 0, obstacles (rectangles, any polygon, a concave floor outline with `Obstacles2DSetFloor`; `carve` cuts after the agent radius) cut out, the result an ordinary `NavMesh` (2D point (x, y) = 3D (x, 0, y)); `sources`: `GridMap2DObstacles`, `QuadtreeObstacles`, `SolidCellObstacles` (tile runs), `TilemapObstacles` (the solid tiles of a `tilemap`, `solid(tile)` is yours) and `TilemapBounds` |
| `NavMeshWrite`, `NavMeshRead` | a baked mesh (polygons, links, bridges, joints, region costs) as a chunk of a `binary_serialization` file; reading checks every index and size first and fills the storage you made, nothing allocates |
| `AsyncBake`, `AsyncBakeStart/Poll/Front/Abort` | Godot's bake on a thread with the result swapped in: two maps, the game queries the front one, a worker bakes the back one, the poll swaps (not on the web) |
| `ObstacleSet`, `ObstacleAdd/Move/SetOutline/Remove`, `ObstacleObstructions` | Godot's NavigationObstacle with `affect_navigation_mesh`: obstacles in your storage (ids with a generation), every change answers the box to rebake; give it to `NavMeshRebakeTiles` or `RebakeJobAdd` with `ObstacleObstructions` as the obstructions |
| `AvoidAgent.elevation/height`, `AvoidWall.y_low/y_high` | agents and walls of other floors are not seen (set a height to use it) |
| `AvoidGrid`, `AvoidGridMake`, `AvoidStorage.grid` | an optional grid for the neighbour and wall search of `AvoidanceStep` (5,000 agents: 11 ms by scan, 0.63 ms with the grid; the same answers) |
| `JointDefsWrite/Read`, `TileLayoutWrite/Read`, `OutlineWrite/Read` | the other chunks of a shipped bake: the joint definitions, the tile layout and the editor outlines (several by id) next to the mesh chunk |
| `NavSampler`, `NavSamplerBuild`, `NavMeshRandomPointSampled` | random points from a table of running sums: the same point as `NavMeshRandomPoint`, 0.16 us instead of 256 us on 40,000 polygons |
| `Bsp2dSource` (package `navmesh_sources`) | a `bsp2d` tree as walls over a flat ground, for `NavMeshBakeSource` |
| `AsyncBakeStartChanged`, `NavMeshCopy` | the threaded bake of only the tiles a changed box touches |
| `OrbitView`, `OrbitProject`, `DrawNavMesh3D`, `DrawPrism3D`, `DrawBox3D`, `DrawPath3D`, `DrawJoints3D` | a perspective wireframe view over the 2D kit lines: how high obstacles are, where a joint goes between floors |
| `OutlinesPick` | which of several `OutlineEditor`s owns the point under the mouse |
| `HeightGizmo`, `HeightGizmoUpdate/Draw/ValueAt` (package `navmesh_kit`) | a handle dragged up and down for the height of an obstacle |
| `NavTileWrite`, `NavTileLoad`, `NavTileUnload`, `NavTileCount` | a streamed map: one chunk per tile, load the tiles near the player and drop the far ones |
| `JointDef.start_region/end_region` | pin a joint end to one region (region + 1; 0 = nearest of any) |
| `NavMeshRelinkJoint` | link one joint definition again after its ends moved (a lift, a boat), the others stay |
| `NavGrid`, `NavMeshGridBuild` | an optional grid over the polygon boxes: `NavMeshClosestPoint` and `NavMeshFindPolygon` look at the nearby polygons only (40,000 polygons: 68 µs per closest point by scan, 0.34 µs with the grid); the storage is yours, a change of the polygons makes the mesh scan again until you build it again (`NavMeshGridRefresh`; the rebake calls do it themselves) |
| `PathQuery`, `NavRegion.disabled` | query options of Godot's NavigationPathQueryParameters: layers, `included_regions`, `excluded_regions`, `max_length` (cut the path, `PathResult.cut`), `simplify_epsilon`, `search_max_polygons`, `search_max_distance`, `return_max_radius`, `meta` (what each path point is: start, end, joint from/to with the joint index, its region); a disabled region (a shut door) is skipped by every query without a rebake |
| `RebakeJob`, `RebakeJobAdd`, `RebakeJobStep` | the tile rebake over several frames: changes queue their tiles, every step bakes one (call it from a worker thread when nothing queries the map meanwhile) |
| `JointDef`, `NavMeshLinkJoints` | Godot's NavigationLink: two end points joined across any gap (a jump, a ladder), one way or both, with `enter_cost`, `travel_cost` and layers; the path writes the start and the landing point one after the other, the game plays the jump between them |
| `navmesh/kit`: `DrawNavMesh`, `DrawPath`, `DrawJoints`, `View`, `OutlineEditor`, `OutlineHull` | the editor tools over the demo kit: gizmos for polygons, borders, joints and a path; an outline editor (click adds a point, drag moves, right click deletes) and the convex hull a baker obstruction needs |
| `Agent`, `AgentNextPosition` | the follower of Godot's NavigationAgent: target, path_desired_distance, target_desired_distance, path_max_distance (asks again when pushed off), layers; the path lives in your buffer; `AgentJoint` says when the body stands at a joint and has to cross it (`AgentJointDone` when the game finished the jump) |
| `AvoidAgent`, `AvoidanceStep` | RVO2 avoidance in the ground plane (neighbour distance, max neighbours, time horizon, avoidance layers and mask): preferred velocity in, safe velocity out; `max_speed` 0 makes a standing obstacle; `AvoidanceNudge` breaks perfect symmetry |
| `AvoidWall`, `AvoidanceWallsFromMesh`, `AvoidanceWallsFromPolygon` | static walls as hard lines of the avoidance (set `AvoidStorage.walls`): the border of a mesh, or the outline of an obstacle like Godot's NavigationObstacle vertices; agents slide along them |
| `NavMeshBakeTiles` | bake a big area tile by tile (one region per tile, a border so walls outside still count), then join the seams |
| `Source`, `TriangleSink` | how a collision library hands triangles to a baker (the interface the adapters implement) |

Known limits: queries are linear in the polygon count (with a box reject per polygon); polygons must be convex; a surface ray stops at a joint between regions (it does not cross the margin); an edge joined across regions needs room in `bridges` (`NavMeshStorageMake(..., max_bridges)`, two per joint).
