#+build !js
package navmesh_sources

import "core:testing"
import nav ".."
import geo "../../geometry3d"
import bsp "../../bsp3d"
import bsp2 "../../bsp2d"
import grid3 "../../grid_collision3d"
import grid2 "../../grid_collision2d"
import qt "../../quadtree"
import tm "../../../tilemap"
import octree "../../octree"

// A floor slab 20 x 20 with a wall across the middle that has a gap at one end: a path from one side to the other must go through the gap
BOXES :: [3]geo.Box{
    {{0, -1, 0}, {20, 0, 20}},
    {{9, 0, 0}, {11, 3, 14}},
    {{0, 0, 0}, {0.01, 0.01, 0.01}}, // a speck that changes nothing
}

bakeAndCheck :: proc(t: ^testing.T, source: nav.Source) {
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.4
    config.agent_max_climb = 0.4
    config.region_min_size = 1
    storage: nav.NavMeshStorage = nav.NavMeshStorageMake(20000, 100000, 20000)
    defer nav.NavMeshStorageFree(storage)
    mesh: nav.NavMesh
    nav.NavMeshInit(&mesh, storage)
    triangles: []geo.Triangle = make([]geo.Triangle, 2000)
    defer delete(triangles)
    scratch: []byte = make([]byte, 32 * 1024 * 1024)
    defer delete(scratch)
    testing.expect_value(t, nav.NavMeshBakeSource(&mesh, config, source, source.bounds, triangles, nil, scratch), nav.BakeError.NONE)
    paths: nav.PathStorage = nav.PathStorageMake(mesh.polygon_count)
    defer nav.PathStorageFree(paths)
    out: [128]geo.vec3
    result: nav.PathResult = nav.NavMeshPath(&mesh, &paths, {3, 0, 5}, {17, 0, 5}, out[:])
    testing.expect_value(t, result.status, nav.PathStatus.FOUND)
    // straight is 14, through the gap at z > 14 is about 14 + 2 * 9 + something
    testing.expect(t, result.length > 24 && result.length < 34, "the path goes round the wall")
}

@(test)
test_a_box_makes_twelve_outward_triangles :: proc(t: ^testing.T) {
    list: [12]geo.Triangle
    sink: nav.TriangleSink = {triangles = list[:]}
    SinkAddBox(&sink, {{1, 2, 3}, {3, 6, 9}})
    testing.expect_value(t, sink.count, 12)
    centre: geo.vec3 = {2, 4, 6}
    for tri in list {
        n: geo.vec3 = {
            (tri.b.y - tri.a.y) * (tri.c.z - tri.a.z) - (tri.b.z - tri.a.z) * (tri.c.y - tri.a.y),
            (tri.b.z - tri.a.z) * (tri.c.x - tri.a.x) - (tri.b.x - tri.a.x) * (tri.c.z - tri.a.z),
            (tri.b.x - tri.a.x) * (tri.c.y - tri.a.y) - (tri.b.y - tri.a.y) * (tri.c.x - tri.a.x),
        }
        m: geo.vec3 = (tri.a + tri.b + tri.c) / 3 - centre
        testing.expect(t, n.x * m.x + n.y * m.y + n.z * m.z > 0, "a normal points inward")
    }
    small: [5]geo.Triangle
    full: nav.TriangleSink = {triangles = small[:]}
    SinkAddBox(&full, {{0, 0, 0}, {1, 1, 1}})
    testing.expect(t, full.overflow && full.count == 0)
}

@(test)
test_a_grid_of_colliders_bakes :: proc(t: ^testing.T) {
    grid: ^grid3.GridMap(10, 2, 10, 8, 64) = new(grid3.GridMap(10, 2, 10, 8, 64))
    defer free(grid)
    grid3.GridMapInit(grid, {0, -2, 0}, {2, 3, 2})
    for box in BOXES {
        _, ok := grid3.GridMapAdd(grid, box)
        testing.expect(t, ok)
    }
    handles: [64]grid3.Handle
    data: GridSourceData(10, 2, 10, 8, 64)
    bakeAndCheck(t, GridSource(&data, grid, handles[:]))
}

@(test)
test_an_octree_of_boxes_bakes :: proc(t: ^testing.T) {
    tree: ^octree.Octree(64, 256) = new(octree.Octree(64, 256))
    defer free(tree)
    octree.OctreeInit(tree, {{0, -2, 0}, {20, 4, 20}})
    boxes: [3]geo.Box = BOXES
    for box, i in boxes {
        testing.expect(t, octree.OctreeInsert(tree, box, i))
    }
    items: [64]octree.Item
    data: OctreeSourceData(64, 256)
    bakeAndCheck(t, OctreeSource(&data, tree, items[:], &boxes, proc(user: rawptr, item: octree.Item) -> geo.Box {
        return (cast(^[3]geo.Box)user)[item]
    }))
}

@(test)
test_a_bsp_tree_of_boxes_bakes :: proc(t: ^testing.T) {
    list: [36]geo.Triangle
    sink: nav.TriangleSink = {triangles = list[:]}
    boxes: [3]geo.Box = BOXES
    SinkAddBox(&sink, boxes[0])
    SinkAddBox(&sink, boxes[1])
    tree: ^bsp.Bsp3(1024, 512) = new(bsp.Bsp3(1024, 512))
    defer free(tree)
    scratch: []geo.Triangle = make([]geo.Triangle, bsp.BspScratchSize(sink.count))
    defer delete(scratch)
    testing.expect(t, bsp.BspBuild(tree, list[:sink.count], scratch))
    data: BspSourceData(1024, 512)
    bakeAndCheck(t, BspSource(&data, tree))
}

// ------------------------------------------------------------------------------------------------------------------------
// 2D obstacles

// A 40 x 20 floor with a wall at x 19 to 21 from y 4 down: a path from the left to the right must go through the gap at the top (small y)
bake2DAndCheck :: proc(t: ^testing.T, obstacles: ^nav.Obstacles2D) {
    storage: nav.NavMeshStorage = nav.NavMeshStorageMake(20000, 100000, 20000)
    defer nav.NavMeshStorageFree(storage)
    mesh: nav.NavMesh
    nav.NavMeshInit(&mesh, storage)
    scratch: []byte = make([]byte, 16 * 1024 * 1024)
    defer delete(scratch)
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.region_min_size = 1
    testing.expect_value(t, nav.NavMesh2DBake(&mesh, config, {0, 0}, {40, 20}, obstacles, scratch), nav.BakeError.NONE)
    paths: nav.PathStorage = nav.PathStorageMake(mesh.polygon_count)
    defer nav.PathStorageFree(paths)
    out: [32][2]f32
    buffer: [32][3]f32
    result: nav.PathResult = nav.NavMeshPath2D(&mesh, &paths, {5, 10}, {35, 10}, out[:], buffer[:])
    testing.expect_value(t, result.status, nav.PathStatus.FOUND)
    testing.expect(t, result.length > 31, "round the wall")
}

@(test)
test_a_grid_of_2d_colliders_is_the_obstacles :: proc(t: ^testing.T) {
    grid: ^grid2.GridMap(20, 10, 8, 64) = new(grid2.GridMap(20, 10, 8, 64))
    defer free(grid)
    grid2.GridMapInit(grid, {0, 0}, {2, 2})
    _, ok := grid2.GridMapAdd(grid, grid2.Rect{19, 4, 2, 16})
    testing.expect(t, ok)
    obstacles: nav.Obstacles2D = nav.Obstacles2DMake(8)
    defer nav.Obstacles2DFree(obstacles)
    handles: [32]grid2.Handle
    GridMap2DObstacles(grid, {0, 0}, {40, 20}, handles[:], &obstacles)
    testing.expect_value(t, obstacles.count, 1)
    bake2DAndCheck(t, &obstacles)
}

@(test)
test_a_quadtree_of_rects_is_the_obstacles :: proc(t: ^testing.T) {
    tree: ^qt.Quadtree(32, 128, 128) = new(qt.Quadtree(32, 128, 128))
    defer free(tree)
    qt.QuadtreeInit(tree, qt.Rect{0, 0, 40, 20})
    rects: [1]qt.Rect = {{19, 4, 2, 16}}
    testing.expect(t, qt.QuadtreeInsert(tree, rects[0], 0))
    obstacles: nav.Obstacles2D = nav.Obstacles2DMake(8)
    defer nav.Obstacles2DFree(obstacles)
    items: [16]qt.Item
    QuadtreeObstacles(tree, {0, 0}, {40, 20}, items[:], &rects, proc(user: rawptr, item: qt.Item) -> qt.Rect {
        return (cast(^[1]qt.Rect)user)[item]
    }, &obstacles)
    testing.expect_value(t, obstacles.count, 1)
    bake2DAndCheck(t, &obstacles)
}

@(test)
test_solid_cells_become_one_rectangle_per_run :: proc(t: ^testing.T) {
    // 8 x 4 cells of 1 m; two rows with a run of 3 and a separate cell, one row empty
    cells: [4][8]bool
    cells[0] = {false, true, true, true, false, false, true, false}
    cells[2] = {true, false, false, false, false, false, false, true}
    obstacles: nav.Obstacles2D = nav.Obstacles2DMake(8)
    defer nav.Obstacles2DFree(obstacles)
    SolidCellObstacles(8, 4, {10, 20}, 1, &cells, proc(user: rawptr, column, row: int) -> bool {
        return (cast(^[4][8]bool)user)[row][column]
    }, &obstacles)
    testing.expect_value(t, obstacles.count, 4) // run of 3, single, then two singles in row 2
    testing.expect(t, !obstacles.overflow)
    // the first: columns 1..3 of row 0 = x 11 to 14, y 20 to 21
    c: []([3]f32) = obstacles.points[obstacles.starts[0]:][:obstacles.counts[0]]
    lo, hi: f32 = 1000, -1000
    for k in 0 ..< obstacles.counts[0] {
        lo, hi = min(lo, c[k].x), max(hi, c[k].x)
    }
    testing.expect_value(t, lo, f32(11))
    testing.expect_value(t, hi, f32(14))
}

@(test)
test_a_tilemap_of_walls_is_the_obstacles :: proc(t: ^testing.T) {
    // 20 x 10 tiles of 2 m: a wall of tile 3 in column 9 and 10 from row 2 down (the gap is at the top), tile 1 is floor decoration and no obstacle
    cells: [20 * 10]tm.TileID
    map_: tm.Tilemap = tm.TilemapInit({0, 0}, {20, 10}, {2, 2}, cells[:])
    tm.TilemapClear(&map_)
    for y in 2 ..< 10 {
        tm.TilemapSetTile(&map_, {9, i32(y)}, 3)
        tm.TilemapSetTile(&map_, {10, i32(y)}, 3)
    }
    tm.TilemapSetTile(&map_, {2, 2}, 1)
    obstacles: nav.Obstacles2D = nav.Obstacles2DMake(32)
    defer nav.Obstacles2DFree(obstacles)
    TilemapObstacles(&map_, nil, proc(user: rawptr, tile: tm.TileID) -> bool { return tile == 3 }, &obstacles)
    testing.expect_value(t, obstacles.count, 8) // one rectangle per row of the wall
    low, high := TilemapBounds(&map_)
    testing.expect_value(t, high, [2]f32{40, 20})
    // bake the floor of the tilemap with the tilemap's own units: the path goes round the top of the wall
    storage: nav.NavMeshStorage = nav.NavMeshStorageMake(20000, 100000, 20000)
    defer nav.NavMeshStorageFree(storage)
    mesh: nav.NavMesh
    nav.NavMeshInit(&mesh, storage)
    scratch: []byte = make([]byte, 16 * 1024 * 1024)
    defer delete(scratch)
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.region_min_size = 1
    testing.expect_value(t, nav.NavMesh2DBake(&mesh, config, low, high, &obstacles, scratch), nav.BakeError.NONE)
    paths: nav.PathStorage = nav.PathStorageMake(mesh.polygon_count)
    defer nav.PathStorageFree(paths)
    out: [32][2]f32
    buffer: [32][3]f32
    result: nav.PathResult = nav.NavMeshPath2D(&mesh, &paths, {5, 14}, {35, 14}, out[:], buffer[:])
    testing.expect_value(t, result.status, nav.PathStatus.FOUND)
    testing.expect(t, result.length > 34, "round the top of the wall (straight is 30)")
}

@(test)
test_a_bsp2d_tree_of_walls_bakes :: proc(t: ^testing.T) {
    // the wall of BOXES in 2D: x 9..11, z 0..14, outward facing walls
    walls: [4]bsp2.Wall = {{{9, 0}, {11, 0}}, {{11, 0}, {11, 14}}, {{11, 14}, {9, 14}}, {{9, 14}, {9, 0}}}
    tree: ^bsp2.Bsp2(64, 64) = new(bsp2.Bsp2(64, 64))
    defer free(tree)
    scratch: [128]bsp2.Wall
    testing.expect(t, bsp2.BspBuild(tree, walls[:], scratch[:]))
    data: Bsp2dSourceData(64, 64)
    bakeAndCheck(t, Bsp2dSource(&data, tree, {0, 0}, {20, 20}))
}
