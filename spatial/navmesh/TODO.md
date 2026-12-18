# navmesh TODO

What Godot has (NavigationMesh, NavigationRegion, NavigationLink, NavigationObstacle, NavigationAgent, NavigationServer, the editor plugins) and what of it is here. Order is the order of work.

- (done) 3D baker (`NavMeshBake`, `bake*.odin`): a port of Recast as Godot calls it, heightfield to polygon mesh, all three partitions, projected obstructions with and without carve, `BakeConfig` with the fields of `NavigationMesh`, scratch arena from the caller, `BakeError` instead of growth.
- (done) Detail mesh (`bake_detail.odin`, `RecastMeshDetail.cpp`): the NavMesh polygons are the detail triangles, as in Godot.
- (medium) `RecastLayers` (the layer partition is the regions only; tiles with layers are not built), and a check of `border_size` tiles against their neighbour tile.
- (done) Source adapter `sources/heightmap_source.odin` (`HeightmapSource`, holes, rims and floors included) and `NavMeshBakeSource` (collect a box, bake it).
- (done) Adapters `BspSource`, `GridSource`, `OctreeSource` (boxes of its items through a `box_of` callback) and `SinkAddBox`; a `csg3d` result is a bsp tree or a triangle list (`SourceFromList`).
- (medium) Adapter left: `geometry3d` shapes (obb, capsule, sphere as obstruction) and a ground plane helper.
- (done) Tiled bake (`bake_tiles.odin`, `NavMeshBakeTiles`): tiles with a border as regions, seams joined; the test compares the ways with one bake. Rebaking the tiles a change touches: `NavMeshRebakeTiles`, with the tiles demo.
- (done) The map (`navmap.odin`): regions in one mesh (`NavMeshAppend`, `NavMeshRemoveRegion`), joints within a margin as `Bridge`s with the overlap as portal, costs per region.
- (medium) Map leftovers: a ray that crosses bridges, an incremental relink (only the changed region) instead of a full `NavMeshLinkAll`, `link_connection_radius` (NavigationLink) joints.
- (done) Region `disabled` flag (`NavRegion.disabled`, queries skip it) and `PathQuery` options: `included_regions`, `excluded_regions`, `max_length` (`PathResult.cut`), `simplify_epsilon`.
- (medium) Path query options left: `path_return_max_radius`, `path_search_max_polygons`, `path_search_max_distance`, a true Ramer Douglas Peucker (the simplify is one forward pass), path metadata (the type of each point: start, end, link; the region it lies in).
- (medium) Links (`NavigationLink`): start and end position, bidirectional, enter and travel cost, layers; a jump or a ladder is a link the game walks itself.
- (done) Agent follower (`navmesh_agent.odin`) and RVO2 agent avoidance (`navmesh_avoid.odin`), agents demo.
- (done) Walls and polygon obstacles as hard avoidance lines (segments; mesh border, obstacle outlines).
- (medium) Obstacles left: carving the mesh by obstacles (`NavigationObstacle` affect_navigation_mesh), obstacle height, a spatial grid for the neighbour and wall search, avoidance in 3D (Godot's server uses RVO2-3D; this is the ground plane version).
- (medium) The agent follower of `NavigationAgent`: target position, `next_path_position`, `path_desired_distance`, `target_desired_distance`, `is_navigation_finished`, `is_target_reachable`, repath interval; headless and with the collision libraries moving the body.
- (medium) 2D: `NavigationPolygon` outlines (counter clockwise outer, clockwise holes) baked by polygon union and offset (Clipper2's job in Godot) and ear clipping into convex polygons, sources from `tilemap`, `grid_collision2d`, `bsp2d`, `quadtree`; a 2D map is a mesh with y = 0 and a vec2 wrapper for the path.
- (done) `navmesh/kit`: gizmos (`DrawNavMesh`: polygons, borders, bridges; `DrawPath`), `View`, `OutlineEditor` (add, move, insert on the nearest edge, delete) and `OutlineHull`, with the editor demo.
- (medium) Editor left: the bake button state (baking, failed with the message of the bake step), the gizmo for obstacles' height, several outlines, a 3D gizmo drawing.
- (done) Bake demo (`demo_common/demo_bake.odin`): the heightmap source with a ridge, a hill, a pit and a pillar, the parameters as sliders, the path between clicks; capture for raylib.
- (medium) More demos: moving obstacles for the agents, links in the editor; the Karl2D capture.
- (medium) Serialise the baked mesh with `binary_serialization` so a game loads it instead of baking.
- (medium) Baking on a worker (`thread_lanes`) with the bake state message Godot shows ("Creating heightfield...").
- (medium) Faster point queries on big meshes: a grid over the polygons (`NavMeshClosestPoint` and `NavMeshFindPolygon` are linear with a box reject).
- (low) A vertex hash that welds points across a cell border (the weld is a rounding grid, as Godot's merge rasterizer).
- (done) Joints (`NavigationLink`): `JointDef`, `NavMeshLinkJoints`, joints in the path search and the three post processes, editor demo with draggable ends.
- (medium) Joints left: joints between maps/meshes by region, ends that follow a moving node, a one off `link_connection_radius` per definition.
- (done) Async bake in slices: `RebakeJob` (queue of tiles, one tile per step, new changes join the queue).
- (medium) Async left: a worker thread wrapper (`thread_lanes`, behind `#+build !js`) with a double buffered map so queries never see a half swapped tile, and an abort for a job whose change was undone.
- (done) The follower knows joints: `Agent.on_joint`, `AgentJoint`, `AgentJointDone`.
- (done) Query acceleration: `NavGrid` for closest point and find polygon (200 times faster at 40,000 polygons).
- (medium) Acceleration left: the grid for `NavMeshRandomPoint` and the neighbour search of the avoidance, an incremental grid update for `RebakeJob` (it builds again after a swap now), the raycast starting polygon.
- (done) Serialisation: `NavMeshWrite` / `NavMeshRead` (chunk NAVM v1).
- (medium) Serialisation left: the `JointDef` list and the editor outlines as chunks, a pre-baked tiles file with one chunk per tile.
- (done) 2D navigation on the 3D baker: `NavMesh2DBake`, `Obstacles2D`, `NavMeshPath2D`, `NavMeshClosestPoint2D`, adapters for grid_collision2d, quadtree and solid cell runs.
- (medium) 2D left: a 2D demo (obstacles by mouse, `navmesh/kit` already draws on the ground plane), concave obstacle and floor outlines (`NavigationPolygon` outer and holes: needs polygon union/offset and convex decomposition), bsp2d as a source, a `tilemap` glue that calls `SolidCellObstacles`, agent avoidance with 2D obstacles as walls (`AvoidanceWallsFromPolygon` takes them).
