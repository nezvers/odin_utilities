# navmesh TODO

What Godot has (NavigationMesh, NavigationRegion, NavigationLink, NavigationObstacle, NavigationAgent, NavigationServer, the editor plugins) and what of it is here. Order is the order of work.

- (done) 3D baker (`NavMeshBake`, `bake*.odin`): a port of Recast as Godot calls it, heightfield to polygon mesh, all three partitions, projected obstructions with and without carve, `BakeConfig` with the fields of `NavigationMesh`, scratch arena from the caller, `BakeError` instead of growth.
- (done) Detail mesh (`bake_detail.odin`, `RecastMeshDetail.cpp`): the NavMesh polygons are the detail triangles, as in Godot.
- (medium) `RecastLayers` (the layer partition is the regions only; tiles with layers are not built), and a check of `border_size` tiles against their neighbour tile.
- (done) Source adapter `sources/heightmap_source.odin` (`HeightmapSource`, holes, rims and floors included) and `NavMeshBakeSource` (collect a box, bake it).
- (high) The other adapters in `navmesh/sources`, each answering `Source.collect` for a box: `bsp3d` (the solid's triangles), `csg3d` (a result mesh), `octree` (the boxes of its items as obstacles or floors), `grid_collision3d` (solid cells), `geometry3d` shapes (box, obb, triangle, capsule as obstruction). 
- (done) Tiled bake (`bake_tiles.odin`, `NavMeshBakeTiles`): tiles with a border as regions, seams joined; the test compares the ways with one bake. Not yet: rebaking one tile when the world changed (remove its region, bake it, link), a demo of it.
- (done) The map (`navmap.odin`): regions in one mesh (`NavMeshAppend`, `NavMeshRemoveRegion`), joints within a margin as `Bridge`s with the overlap as portal, costs per region.
- (medium) Map leftovers: a region `enabled` flag, a ray that crosses bridges, an incremental relink (only the changed region) instead of a full `NavMeshLinkAll`, `link_connection_radius` (NavigationLink) joints.
- (medium) Path query options of `NavigationPathQueryParameters`: excluded and included regions, `path_return_max_length`, `path_return_max_radius`, `path_search_max_polygons`, `path_search_max_distance`, path simplification (Ramer Douglas Peucker, `simplify_epsilon`), path metadata (the type of each point: start, end, link; the region it lies in).
- (medium) Links (`NavigationLink`): start and end position, bidirectional, enter and travel cost, layers; a jump or a ladder is a link the game walks itself.
- (done) Agent follower (`navmesh_agent.odin`) and RVO2 agent avoidance (`navmesh_avoid.odin`), agents demo.
- (done) Walls and polygon obstacles as hard avoidance lines (segments; mesh border, obstacle outlines).
- (medium) Obstacles left: carving the mesh by obstacles (`NavigationObstacle` affect_navigation_mesh), obstacle height, a spatial grid for the neighbour and wall search, avoidance in 3D (Godot's server uses RVO2-3D; this is the ground plane version).
- (medium) The agent follower of `NavigationAgent`: target position, `next_path_position`, `path_desired_distance`, `target_desired_distance`, `is_navigation_finished`, `is_target_reachable`, repath interval; headless and with the collision libraries moving the body.
- (medium) 2D: `NavigationPolygon` outlines (counter clockwise outer, clockwise holes) baked by polygon union and offset (Clipper2's job in Godot) and ear clipping into convex polygons, sources from `tilemap`, `grid_collision2d`, `bsp2d`, `quadtree`; a 2D map is a mesh with y = 0 and a vec2 wrapper for the path.
- (medium) Editor helpers like the tilemap ones (`tilemap/editing.odin`): input state in, edit out, no framework: outline editing for regions and obstacles (add, move, insert, delete a point, close the outline; Godot's `NavigationRegion2DEditorPlugin` and `NavigationObstacle2DEditorPlugin`), link end points (`NavigationLink2DEditorPlugin`), the bake button state (baking, finished, failed with the message of the bake step), the gizmo drawing as data (`navmesh/kit` draws polygons, edges, links and the path through `demo_kit`: Godot's `NavigationRegion3DGizmoPlugin` and `NavigationLink3DGizmoPlugin`).
- (done) Bake demo (`demo_common/demo_bake.odin`): the heightmap source with a ridge, a hill, a pit and a pillar, the parameters as sliders, the path between clicks; capture for raylib.
- (medium) More demos: an agents demo (many agents, avoidance, moving obstacles), an editor demo (outline painting and links); the Karl2D capture.
- (medium) Serialise the baked mesh with `binary_serialization` so a game loads it instead of baking.
- (medium) Baking on a worker (`thread_lanes`) with the bake state message Godot shows ("Creating heightfield...").
- (medium) Faster point queries on big meshes: a grid over the polygons (`NavMeshClosestPoint` and `NavMeshFindPolygon` are linear with a box reject).
- (low) A vertex hash that welds points across a cell border (the weld is a rounding grid, as Godot's merge rasterizer).
