#+build !js
package navmesh_sources

import "core:testing"
import nav ".."
import geo "../../geometry3d"
import bsp "../../bsp3d"
import grid3 "../../grid_collision3d"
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
