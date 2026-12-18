#+build !js
package navmesh

import "core:testing"

addRect :: proc(mesh: ^NavMesh, x0, z0, x1, z1: f32, region: i32, y: f32 = 0) -> int {
    return NavMeshAddPolygon(mesh, []vec3{{x0, y, z0}, {x0, y, z1}, {x1, y, z1}, {x1, y, z0}}, 1, region)
}

smallMap :: proc() -> (NavMeshStorage, NavMesh) {
    storage: NavMeshStorage = NavMeshStorageMake(200, 800, 100, 64)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    return storage, mesh
}

pathOn :: proc(mesh: ^NavMesh, from, to: vec3, out: []vec3) -> PathResult {
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    return NavMeshPath(mesh, &paths, from, to, out)
}

@(test)
test_regions_a_gap_apart_join_only_within_the_margin :: proc(t: ^testing.T) {
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 10.05, 0, 20, 10, 1)
    out: [16]vec3
    testing.expect_value(t, NavMeshLinkAll(&mesh, 0.01), 0)
    testing.expect_value(t, pathOn(&mesh, {5, 0, 5}, {15, 0, 5}, out[:]).status, PathStatus.PARTIAL)
    testing.expect_value(t, NavMeshLinkAll(&mesh, 0.1), 1)
    result: PathResult = pathOn(&mesh, {5, 0, 5}, {15, 0, 5}, out[:])
    testing.expect_value(t, result.status, PathStatus.FOUND)
    testing.expect(t, result.length > 9.99 && result.length < 10.2, "straight across the gap")
    testing.expect_value(t, mesh.bridge_count, 2) // one joint, a bridge each way
}

@(test)
test_a_path_crosses_a_joint_where_the_edges_overlap :: proc(t: ^testing.T) {
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 10.05, 6, 20, 16, 1)
    testing.expect_value(t, NavMeshLinkAll(&mesh, 0.1), 1)
    out: [16]vec3
    result: PathResult = pathOn(&mesh, {5, 0, 2}, {15, 0, 14}, out[:])
    testing.expect_value(t, result.status, PathStatus.FOUND)
    crossed: bool = false
    for k in 1 ..< result.count {
        p, q := out[k - 1], out[k]
        if p.x < 10.02 && q.x > 10.02 {
            crossed = true
            z: f32 = p.z + (q.z - p.z) * (10.02 - p.x) / (q.x - p.x)
            testing.expect(t, z >= 5.99 && z <= 10.01, "the path crosses where the two edges face each other")
        }
    }
    testing.expect(t, crossed, "a leg crosses the joint")
    // the first quad also reaches the edge of the second one only by the overlap: a point of the second quad outside it is not reached straight
    testing.expect(t, result.length > 14.4, "longer than the straight diagonal, which leaves the overlap")
}

@(test)
test_the_region_costs_choose_the_route :: proc(t: ^testing.T) {
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    addRect(&mesh, 0, 0, 4, 10, 0)       // start side
    addRect(&mesh, 4.02, 5, 8, 10, 1)    // north strip, on the straight line
    addRect(&mesh, 4.02, 0, 8, 5, 2)     // south strip
    addRect(&mesh, 8.04, 0, 12, 10, 3)   // goal side
    NavMeshLinkAll(&mesh, 0.1)
    out: [16]vec3
    straight: PathResult = pathOn(&mesh, {2, 0, 7.5}, {10, 0, 7.5}, out[:])
    testing.expect_value(t, straight.status, PathStatus.FOUND)
    for p in out[:straight.count] {
        testing.expect(t, p.z > 4.9, "without costs the straight way through the north strip")
    }
    regions: [4]NavRegion = {{1, 0}, {10, 0}, {1, 0}, {1, 0}}
    mesh.regions = regions[:]
    around: PathResult = pathOn(&mesh, {2, 0, 7.5}, {10, 0, 7.5}, out[:])
    testing.expect_value(t, around.status, PathStatus.FOUND)
    south: bool = false
    for p in out[:around.count] {
        south = south || p.z < 5.1
    }
    testing.expect(t, south, "a region ten times as costly is walked round")
    testing.expect(t, around.length > straight.length, "and the way is longer")
}

@(test)
test_removing_a_region_packs_the_map_and_welds_again :: proc(t: ^testing.T) {
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 10.02, 0, 20, 10, 1)
    addRect(&mesh, 20.04, 0, 30, 10, 2)
    NavMeshLinkAll(&mesh, 0.1)
    out: [16]vec3
    testing.expect_value(t, pathOn(&mesh, {5, 0, 5}, {25, 0, 5}, out[:]).status, PathStatus.FOUND)
    testing.expect_value(t, NavMeshRemoveRegion(&mesh, 1), 1)
    testing.expect_value(t, mesh.polygon_count, 2)
    testing.expect_value(t, mesh.vertex_count, 8)
    NavMeshLinkAll(&mesh, 0.1)
    testing.expect_value(t, pathOn(&mesh, {5, 0, 5}, {25, 0, 5}, out[:]).status, PathStatus.PARTIAL)
    // the rebuilt hash welds a quad at an old place onto the vertices that are left
    NavMeshAddPolygon(&mesh, []vec3{{0, 0, 0}, {0, 0, 10}, {10, 0, 10}}, 1, 3)
    testing.expect_value(t, mesh.vertex_count, 8)
    // and the gap closes when the region comes back
    addRect(&mesh, 10.02, 0, 20, 10, 1)
    NavMeshLinkAll(&mesh, 0.1)
    testing.expect_value(t, pathOn(&mesh, {5, 0, 5}, {25, 0, 5}, out[:]).status, PathStatus.FOUND)
}

@(test)
test_a_mesh_appended_as_two_regions_forms_one_map :: proc(t: ^testing.T) {
    piece_storage: NavMeshStorage = NavMeshStorageMake(50, 200, 20)
    defer NavMeshStorageFree(piece_storage)
    piece: NavMesh
    NavMeshInit(&piece, piece_storage)
    addRect(&piece, 0, 0, 5, 10, 0)
    addRect(&piece, 5, 0, 10, 10, 0)
    NavMeshLink(&piece)
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    testing.expect(t, NavMeshAppend(&mesh, &piece, 0))
    testing.expect(t, NavMeshAppend(&mesh, &piece, 1, {10.03, 0, 0}, 2))
    testing.expect_value(t, mesh.polygon_count, 4)
    testing.expect_value(t, mesh.polygons[3].layers, u32(2))
    testing.expect_value(t, NavMeshLinkAll(&mesh, 0.1), 3) // two inside the pieces, one between them
    out: [16]vec3
    result: PathResult = pathOn(&mesh, {1, 0, 5}, {19, 0, 5}, out[:])
    testing.expect_value(t, result.status, PathStatus.FOUND)
    testing.expect(t, result.length > 17.9 && result.length < 18.2)
    // the layer of the second piece is not in a query for the first
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    only_first: PathResult = NavMeshPath(&mesh, &paths, {1, 0, 5}, {19, 0, 5}, out[:], PathQuery{layers = 1})
    testing.expect(t, only_first.length < 10.1, "the goal is moved to the nearest point of the first piece")
    // a map that is too small says so
    tiny_storage: NavMeshStorage = NavMeshStorageMake(5, 12, 3)
    defer NavMeshStorageFree(tiny_storage)
    tiny: NavMesh
    NavMeshInit(&tiny, tiny_storage)
    testing.expect(t, !NavMeshAppend(&tiny, &mesh, 0))
}
