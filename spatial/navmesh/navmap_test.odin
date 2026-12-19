#+build !js
package navmesh

import "core:testing"
import geo "../geometry3d"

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
    regions: [4]NavRegion = {{travel_cost = 1}, {travel_cost = 10}, {travel_cost = 1}, {travel_cost = 1}}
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

@(test)
test_a_world_baked_in_tiles_gives_the_same_ways_as_one_bake :: proc(t: ^testing.T) {
    triangles: [64]geo.Triangle
    count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
    // a wall across the seam of the two tiles (x = 20), open at the far end
    count += boxTriangles(geo.Box{{19, 0, 0}, {21, 2, 12}}, triangles[count:])
    list: TriangleList = {triangles = triangles[:count]}
    source: Source = SourceFromList(&list)
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0.4
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 200)
    defer delete(pool)

    whole_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(whole_storage)
    whole: NavMesh
    NavMeshInit(&whole, whole_storage)
    testing.expect_value(t, NavMeshBake(&whole, config, triangles[:count], nil, scratch), BakeError.NONE)

    tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(tile_storage)
    tile: NavMesh
    NavMeshInit(&tile, tile_storage)
    map_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(map_storage)
    tiled: NavMesh
    NavMeshInit(&tiled, map_storage)
    area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
    testing.expect_value(t, NavMeshBakeTiles(&tiled, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
    // the seam is joined: by shared vertices where both tiles put one on the same cell, by bridges elsewhere
    joined: int = tiled.bridge_count
    for p in 0 ..< tiled.polygon_count {
        for e in 0 ..< int(tiled.polygons[p].count) {
            n: int = NavMeshNeighbour(&tiled, p, e)
            if n != NONE && tiled.polygons[n].region != tiled.polygons[p].region {
                joined += 1
            }
        }
    }
    testing.expect(t, joined > 0, "the two tiles are joined")
    // every polygon lies in its own tile (region 0: x up to 20, region 1: from 20)
    for p in 0 ..< tiled.polygon_count {
        points: [MAX_CORNERS]vec3
        n: int = NavMeshPolygonPoints(&tiled, p, points[:])
        for v in points[:n] {
            if tiled.polygons[p].region == 0 {
                testing.expect(t, v.x <= 20.01, "a vertex of the first tile outside it")
            } else {
                testing.expect(t, v.x >= 19.99, "a vertex of the second tile outside it")
            }
        }
    }
    out: [64]vec3
    a: PathResult = pathOn(&whole, {5, 0, 5}, {35, 0, 5}, out[:])
    b: PathResult = pathOn(&tiled, {5, 0, 5}, {35, 0, 5}, out[:])
    testing.expect_value(t, a.status, PathStatus.FOUND)
    testing.expect_value(t, b.status, PathStatus.FOUND)
    testing.expect(t, b.length > 30.5, "the tiled map goes round the wall too")
    testing.expect(t, abs(a.length - b.length) < 0.06 * a.length, "the same length within 6 percent")
}

@(test)
test_a_changed_wall_rebakes_only_the_tiles_it_touches :: proc(t: ^testing.T) {
    triangles: [96]geo.Triangle
    count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
    plain: int = count
    // a wall deep inside the second tile (x 20 to 40), 11 m from the seam
    count += boxTriangles(geo.Box{{30, 0, 0}, {32, 2, 14}}, triangles[count:])
    list: TriangleList = {triangles = triangles[:plain]}
    source: Source = SourceFromList(&list)
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0.4
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 200)
    defer delete(pool)
    tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(tile_storage)
    tile: NavMesh
    NavMeshInit(&tile, tile_storage)
    map_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(map_storage)
    live: NavMesh
    NavMeshInit(&live, map_storage)
    area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
    testing.expect_value(t, NavMeshBakeTiles(&live, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
    first_tile_polygons: int
    for p in 0 ..< live.polygon_count {
        if live.polygons[p].region == 0 { first_tile_polygons += 1 }
    }
    out: [64]vec3
    before: PathResult = pathOn(&live, {25, 0, 5}, {38, 0, 5}, out[:])
    testing.expect(t, before.length < 13.5, "straight before the wall")

    // the wall appears; only its tile is baked again
    list.triangles = triangles[:count]
    baked, err := NavMeshRebakeTiles(&live, &tile, config, source, area, 20, 0.4, geo.Box{{30, 0, 0}, {32, 2, 14}}, pool, nil, scratch)
    testing.expect_value(t, err, BakeError.NONE)
    testing.expect_value(t, baked, 1)
    kept: int
    for p in 0 ..< live.polygon_count {
        if live.polygons[p].region == 0 { kept += 1 }
    }
    testing.expect_value(t, kept, first_tile_polygons)
    after: PathResult = pathOn(&live, {25, 0, 5}, {38, 0, 5}, out[:])
    testing.expect_value(t, after.status, PathStatus.FOUND)
    testing.expect(t, after.length > 20, "round the new wall")

    // the same as baking everything with the wall
    fresh_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(fresh_storage)
    fresh: NavMesh
    NavMeshInit(&fresh, fresh_storage)
    testing.expect_value(t, NavMeshBakeTiles(&fresh, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
    testing.expect_value(t, live.polygon_count, fresh.polygon_count)

    // a change far from both seams and tiles bakes nothing; one on the seam bakes both
    baked, err = NavMeshRebakeTiles(&live, &tile, config, source, area, 20, 0.4, geo.Box{{100, 0, 100}, {101, 1, 101}}, pool, nil, scratch)
    testing.expect_value(t, baked, 0)
    baked, err = NavMeshRebakeTiles(&live, &tile, config, source, area, 20, 0.4, geo.Box{{19.5, 0, 5}, {20.5, 1, 6}}, pool, nil, scratch)
    testing.expect_value(t, baked, 2)
    testing.expect_value(t, live.polygon_count, fresh.polygon_count)
}

@(test)
test_a_rebake_job_bakes_one_tile_per_step_and_takes_new_changes :: proc(t: ^testing.T) {
    triangles: [96]geo.Triangle
    count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
    plain: int = count
    count += boxTriangles(geo.Box{{30, 0, 0}, {32, 2, 14}}, triangles[count:])
    list: TriangleList = {triangles = triangles[:plain]}
    source: Source = SourceFromList(&list)
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0.4
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 200)
    defer delete(pool)
    tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(tile_storage)
    tile: NavMesh
    NavMeshInit(&tile, tile_storage)
    map_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(map_storage)
    live: NavMesh
    NavMeshInit(&live, map_storage)
    area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
    testing.expect_value(t, NavMeshBakeTiles(&live, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
    queue: [4]i32
    grid: NavGrid = NavGridMake(4000, 100000)
    defer NavGridFree(grid)
    testing.expect(t, NavMeshGridBuild(&live, &grid))
    job: RebakeJob = RebakeJobMake(queue[:], area, 20, 0.4)
    list.triangles = triangles[:count]
    wall: geo.Box = {{30, 0, 0}, {32, 2, 14}}
    testing.expect_value(t, RebakeJobAdd(&job, config, wall), 1)
    testing.expect_value(t, RebakeJobAdd(&job, config, wall), 0) // already waiting
    // a change on the seam joins the queue: the tile already there is not counted again
    testing.expect_value(t, RebakeJobAdd(&job, config, geo.Box{{19.5, 0, 5}, {20.5, 1, 6}}), 1)
    testing.expect_value(t, RebakeJobPending(&job), 2)
    testing.expect(t, !RebakeJobStep(&job, &live, &tile, config, source, pool, nil, scratch), "one tile is left")
    testing.expect_value(t, RebakeJobPending(&job), 1)
    testing.expect(t, activeGrid(&live) != nil, "the grid follows a tile swap, queries between steps stay fast")
    testing.expect(t, RebakeJobStep(&job, &live, &tile, config, source, pool, nil, scratch), "done")
    testing.expect_value(t, job.baked, 2)
    testing.expect(t, activeGrid(&live) != nil)
    // and it answers as the scan does
    for p in ([3]vec3{{25, 0, 5}, {31, 0, 16}, {-4, 0, 30}}) {
        with_grid: ClosestPoint = NavMeshClosestPoint(&live, p)
        saved: ^NavGrid = live.grid
        live.grid = nil
        scan: ClosestPoint = NavMeshClosestPoint(&live, p)
        live.grid = saved
        testing.expect_value(t, with_grid.polygon, scan.polygon)
    }
    testing.expect_value(t, job.error, BakeError.NONE)
    testing.expect(t, RebakeJobStep(&job, &live, &tile, config, source, pool, nil, scratch), "an empty job is done")
    out: [64]vec3
    testing.expect(t, pathOn(&live, {25, 0, 5}, {38, 0, 5}, out[:]).length > 20, "round the wall")
    // a new change after the job ended starts a fresh queue
    testing.expect_value(t, RebakeJobAdd(&job, config, wall), 1)
}

// A corridor of three rooms, one region each: the middle one can be shut, excluded, or the path cut short
roomsMap :: proc() -> (NavMeshStorage, NavMesh) {
    storage: NavMeshStorage = NavMeshStorageMake(200, 800, 100, 16)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 10, 0, 20, 10, 1)
    addRect(&mesh, 20, 0, 30, 10, 2)
    NavMeshLinkAll(&mesh, 0.1)
    return storage, mesh
}

@(test)
test_a_disabled_region_is_not_walked_and_not_found :: proc(t: ^testing.T) {
    storage, mesh := roomsMap()
    defer NavMeshStorageFree(storage)
    regions: [3]NavRegion = {{travel_cost = 1}, {travel_cost = 1}, {travel_cost = 1}}
    mesh.regions = regions[:]
    out: [16]vec3
    testing.expect_value(t, pathOn(&mesh, {2, 0, 5}, {28, 0, 5}, out[:]).status, PathStatus.FOUND)
    regions[1].disabled = true
    testing.expect_value(t, pathOn(&mesh, {2, 0, 5}, {28, 0, 5}, out[:]).status, PathStatus.PARTIAL)
    testing.expect_value(t, NavMeshClosestPoint(&mesh, {15, 0, 5}).polygon != 1, true)
    regions[1].disabled = false
    testing.expect_value(t, pathOn(&mesh, {2, 0, 5}, {28, 0, 5}, out[:]).status, PathStatus.FOUND)
}

@(test)
test_excluded_and_included_regions_limit_a_query :: proc(t: ^testing.T) {
    storage, mesh := roomsMap()
    defer NavMeshStorageFree(storage)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [16]vec3
    excluded: [1]i32 = {1}
    testing.expect_value(t, NavMeshPath(&mesh, &paths, {2, 0, 5}, {28, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL, excluded_regions = excluded[:]}).status, PathStatus.PARTIAL)
    included: [2]i32 = {0, 1}
    testing.expect_value(t, NavMeshPath(&mesh, &paths, {2, 0, 5}, {28, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL, included_regions = included[:]}).status, PathStatus.PARTIAL)
    all: [3]i32 = {0, 1, 2}
    testing.expect_value(t, NavMeshPath(&mesh, &paths, {2, 0, 5}, {28, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL, included_regions = all[:]}).status, PathStatus.FOUND)
}

@(test)
test_a_path_is_cut_to_a_maximum_length_and_simplified :: proc(t: ^testing.T) {
    storage, mesh := roomsMap()
    defer NavMeshStorageFree(storage)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [16]vec3
    cut: PathResult = NavMeshPath(&mesh, &paths, {2, 0, 5}, {28, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL, max_length = 12})
    testing.expect(t, cut.cut && cut.length > 11.99 && cut.length < 12.01, "cut to 12 m")
    testing.expect_value(t, out[cut.count - 1].x, f32(14))
    // the straight way over three rooms in the no postprocess mode has a point in every room; simplified they are a line
    plain: PathResult = NavMeshPath(&mesh, &paths, {2, 0, 5}, {28, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL, postprocess = .EDGE_CENTERED})
    simple: PathResult = NavMeshPath(&mesh, &paths, {2, 0, 5}, {28, 0, 5}, out[:], PathQuery{layers = LAYERS_ALL, postprocess = .EDGE_CENTERED, simplify_epsilon = 0.1})
    testing.expect(t, plain.count > 2 && simple.count == 2, "the middle points were on the line")
    testing.expect(t, abs(plain.length - simple.length) < 0.01)
}

@(test)
test_obstacles_placed_moved_and_removed_rebake_only_their_tiles :: proc(t: ^testing.T) {
    triangles: [8]geo.Triangle
    count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
    list: TriangleList = {triangles = triangles[:count]}
    source: Source = SourceFromList(&list)
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0.4
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 200)
    defer delete(pool)
    tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(tile_storage)
    tile: NavMesh
    NavMeshInit(&tile, tile_storage)
    map_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(map_storage)
    live: NavMesh
    NavMeshInit(&live, map_storage)
    area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
    set: ObstacleSet = ObstacleSetMake(4)
    defer ObstacleSetFree(set)
    obstructions: [4]Obstruction
    testing.expect_value(t, NavMeshBakeTiles(&live, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
    out: [64]vec3
    open: f32 = pathOn(&live, {25, 0, 5}, {38, 0, 5}, out[:]).length

    // a wall across x 30 to 32, z 0 to 14: the path goes round its top
    wall: [4]vec3 = {{30, 0, 0}, {30, 0, 14}, {32, 0, 14}, {32, 0, 0}}
    id, changed, ok := ObstacleAdd(&set, wall[:], -1, 4)
    testing.expect(t, ok)
    n: int = ObstacleObstructions(&set, obstructions[:])
    baked, err := NavMeshRebakeTiles(&live, &tile, config, source, area, 20, 0.4, changed, pool, obstructions[:n], scratch)
    testing.expect_value(t, err, BakeError.NONE)
    testing.expect(t, baked >= 1 && baked <= 4)
    testing.expect(t, pathOn(&live, {25, 0, 5}, {38, 0, 5}, out[:]).length > open + 10, "round the wall")

    // moved to the far end: the old place and the new one are rebaked, the path is open again at x 30
    changed, ok = ObstacleMove(&set, id, {-18, 0, 0})
    testing.expect(t, ok)
    testing.expect(t, changed.min.x < 13 && changed.max.x > 31, "the box holds the old and the new place")
    n = ObstacleObstructions(&set, obstructions[:])
    _, err = NavMeshRebakeTiles(&live, &tile, config, source, area, 20, 0.4, changed, pool, obstructions[:n], scratch)
    testing.expect_value(t, err, BakeError.NONE)
    testing.expect(t, abs(pathOn(&live, {25, 0, 5}, {38, 0, 5}, out[:]).length - open) < 1, "the way is open again")

    // removed: the old id is dead, a new obstacle in its slot has a new id
    changed, ok = ObstacleRemove(&set, id)
    testing.expect(t, ok)
    _, ok = ObstacleRemove(&set, id)
    testing.expect(t, !ok, "an id works once")
    id2, _, ok2 := ObstacleAdd(&set, wall[:], -1, 4)
    testing.expect(t, ok2 && id2.index == id.index && id2.generation != id.generation)
    _, moved := ObstacleMove(&set, id, {1, 0, 0})
    testing.expect(t, !moved, "the old id does not move the new obstacle")
}

@(test)
test_a_rebake_job_queue_does_not_run_off_its_end :: proc(t: ^testing.T) {
    queue: [4]i32
    area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
    job: RebakeJob = RebakeJobMake(queue[:], area, 20, 0.4)
    config: BakeConfig = testConfig(.WATERSHED)
    // a change every frame while a tile is taken off the queue every frame (the step is not run: the queue is advanced by hand)
    for i in 0 ..< 100 {
        RebakeJobAdd(&job, config, geo.Box{{f32(i % 40), 0, 5}, {f32(i % 40) + 1, 1, 6}})
        if RebakeJobPending(&job) > 0 && i % 2 == 0 {
            job.next += 1
        }
        testing.expect(t, job.count <= len(queue))
    }
}

@(test)
test_a_surface_ray_crosses_a_bridge_between_regions :: proc(t: ^testing.T) {
    storage, mesh := smallMap()
    defer NavMeshStorageFree(storage)
    first: int = addRect(&mesh, 0, 0, 10, 10, 0)
    second: int = addRect(&mesh, 10.05, 0, 20, 10, 1)
    third: int = addRect(&mesh, 10.05, 10, 20, 20, 1) // above the second, shares its edge
    NavMeshLinkAll(&mesh, 0.1)
    testing.expect(t, mesh.bridge_count > 0)
    // straight across the gap
    hit: SurfaceHit = NavMeshRaycast(&mesh, first, {2, 0, 5}, {18, 0, 5})
    testing.expect(t, hit.t >= 0.9999, "the ray reaches the far side")
    testing.expect_value(t, hit.polygon, second)
    // a slanted ray that crosses the gap and then the shared edge of the two region 1 polygons
    hit = NavMeshRaycast(&mesh, first, {2, 0, 2}, {18, 0, 14})
    testing.expect(t, hit.t >= 0.9999, "a slanted ray")
    testing.expect_value(t, hit.polygon, third)
    // a ray that leaves the first polygon where no bridge is (above the second region's extent) stops at the border
    hit = NavMeshRaycast(&mesh, first, {2, 0, 5}, {18, 0, 25})
    testing.expect(t, hit.t < 0.9999)
    // layers: a polygon of another layer blocks it
    mesh.polygons[second].layers = 2
    hit = NavMeshRaycast(&mesh, first, {2, 0, 5}, {18, 0, 5}, 1)
    testing.expect(t, hit.t < 0.9999, "the other layer stops the ray at the gap")
}

// The length of the polygon edges of `region` that lie on the line x = `seam` (within half a cell): where that tile stops at the seam (an edge may have a neighbour of the other tile, when both put a vertex on the same cell)
seamCoverage :: proc(mesh: ^NavMesh, region: i32, seam: f32) -> f32 {
    total: f32 = 0
    for p in 0 ..< mesh.polygon_count {
        if mesh.polygons[p].region != region {
            continue
        }
        for e in 0 ..< int(mesh.polygons[p].count) {
            a, b := NavMeshEdge(mesh, p, e)
            if abs(a.x - seam) < 0.125 && abs(b.x - seam) < 0.125 {
                total += abs(a.z - b.z)
            }
        }
    }
    return total
}

@(test)
test_two_tiles_end_on_the_same_line_and_cover_the_same_stretch_of_the_seam :: proc(t: ^testing.T) {
    for wall_x in ([3]f32{-1, 22, 17}) {
        triangles: [64]geo.Triangle
        count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
        // a wall near the seam on one side or the other (or none): the border of the tiles has to see it from both
        if wall_x > 0 {
            count += boxTriangles(geo.Box{{wall_x, 0, 0}, {wall_x + 1.5, 2, 12}}, triangles[count:])
        }
        list: TriangleList = {triangles = triangles[:count]}
        source: Source = SourceFromList(&list)
        config: BakeConfig = testConfig(.WATERSHED)
        config.agent_radius = 0.4
        scratch: []byte = make([]byte, 24 * 1024 * 1024)
        defer delete(scratch)
        pool: []geo.Triangle = make([]geo.Triangle, 200)
        defer delete(pool)
        tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
        defer NavMeshStorageFree(tile_storage)
        tile: NavMesh
        NavMeshInit(&tile, tile_storage)
        map_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
        defer NavMeshStorageFree(map_storage)
        tiled: NavMesh
        NavMeshInit(&tiled, map_storage)
        area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
        testing.expect_value(t, NavMeshBakeTiles(&tiled, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
        left: f32 = seamCoverage(&tiled, 0, 20)
        right: f32 = seamCoverage(&tiled, 1, 20)
        testing.expectf(t, left > 5, "wall at %v: the first tile reaches the seam (%v m)", wall_x, left)
        // the same stretch of the seam is walkable from both tiles, give or take a cell
        testing.expectf(t, abs(left - right) <= 0.5, "wall at %v: seam coverage %v m on the left, %v m on the right", wall_x, left, right)
    }
}
