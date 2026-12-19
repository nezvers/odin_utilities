#+build !js
package navmesh

import "core:math"
import "core:testing"
import geo "../geometry3d"

// A box as 12 triangles, every face wound so that its normal points out of the box (the top faces up)
boxTriangles :: proc(box: geo.Box, out: []geo.Triangle) -> int {
    lo: vec3 = box.min
    hi: vec3 = box.max
    c: [8]vec3 = {
        {lo.x, lo.y, lo.z}, {hi.x, lo.y, lo.z}, {hi.x, hi.y, lo.z}, {lo.x, hi.y, lo.z},
        {lo.x, lo.y, hi.z}, {hi.x, lo.y, hi.z}, {hi.x, hi.y, hi.z}, {lo.x, hi.y, hi.z},
    }
    // quads as corner indices, counter clockwise seen from outside
    quads: [6][4]int = {{0, 3, 2, 1}, {4, 5, 6, 7}, {0, 4, 7, 3}, {1, 2, 6, 5}, {0, 1, 5, 4}, {3, 7, 6, 2}}
    n: int = 0
    for q in quads {
        out[n] = geo.Triangle{c[q[0]], c[q[1]], c[q[2]]}
        out[n + 1] = geo.Triangle{c[q[0]], c[q[2]], c[q[3]]}
        n += 2
    }
    return n
}

// A flat plate facing up
plateTriangles :: proc(x0, z0, x1, z1, y: f32, out: []geo.Triangle) -> int {
    out[0] = geo.Triangle{{x0, y, z0}, {x0, y, z1}, {x1, y, z0}}
    out[1] = geo.Triangle{{x1, y, z0}, {x0, y, z1}, {x1, y, z1}}
    return 2
}

testConfig :: proc(partition: PartitionType) -> BakeConfig {
    config: BakeConfig = BakeConfigDefault()
    config.partition = partition
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.agent_height = 1.5
    config.agent_max_climb = 0.3
    config.edge_max_error = 0.3
    config.region_min_size = 1
    config.region_merge_size = 4
    config.filter_ledge_spans = true
    config.filter_walkable_low_height_spans = true
    return config
}

bakeScene :: proc(mesh: ^NavMesh, config: BakeConfig, triangles: []geo.Triangle, obstructions: []Obstruction = nil) -> BakeError {
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    return NavMeshBake(mesh, config, triangles, obstructions, scratch)
}

// The polygons that can be walked to from `start` (the closed box leaves a pocket under its top face that nothing leads into)
reachablePolygons :: proc(mesh: ^NavMesh, start: int) -> []bool {
    seen: []bool = make([]bool, mesh.polygon_count)
    stack: [dynamic]int
    defer delete(stack)
    append(&stack, start)
    seen[start] = true
    for len(stack) > 0 {
        p: int = pop(&stack)
        for e in 0 ..< int(mesh.polygons[p].count) {
            n: int = NavMeshNeighbour(mesh, p, e)
            if n != NONE && !seen[n] {
                seen[n] = true
                append(&stack, n)
            }
        }
    }
    return seen
}

// distance in the xz plane from a point to a box
distanceToBoxXZ :: proc(p: vec3, box: geo.Box) -> f32 {
    dx: f32 = max(box.min.x - p.x, 0, p.x - box.max.x)
    dz: f32 = max(box.min.z - p.z, 0, p.z - box.max.z)
    return math.sqrt(dx * dx + dz * dz)
}

totalArea :: proc(mesh: ^NavMesh) -> f32 {
    sum: f32 = 0
    for i in 0 ..< mesh.polygon_count {
        sum += NavMeshPolygonArea(mesh, i)
    }
    return sum
}

@(test)
test_a_floor_with_a_block_bakes_to_a_mesh_that_keeps_the_radius :: proc(t: ^testing.T) {
    triangles: [64]geo.Triangle
    count: int = plateTriangles(0, 0, 20, 20, 0, triangles[:])
    block: geo.Box = {{8, 0, 8}, {12, 2, 12}}
    count += boxTriangles(block, triangles[count:])
    for partition in PartitionType {
        storage: NavMeshStorage = NavMeshStorageMake(8000, 40000, 8000)
        defer NavMeshStorageFree(storage)
        mesh: NavMesh
        NavMeshInit(&mesh, storage)
        err: BakeError = bakeScene(&mesh, testConfig(partition), triangles[:count])
        testing.expect_value(t, err, BakeError.NONE)
        testing.expect(t, mesh.polygon_count > 0, "no polygon")
        // nothing closer to the block than the agent radius (less the simplification error and a cell), nothing outside the floor
        start: int = NavMeshFindPolygon(&mesh, {2, 0.1, 2}, 0.5, 0.5)
        testing.expect(t, start != NONE)
        reachable: []bool = reachablePolygons(&mesh, start)
        defer delete(reachable)
        // the top of the block is a floor of its own and so is the pocket under it: only what is walked to counts
        for p in 0 ..< mesh.polygon_count {
            if !reachable[p] {
                continue
            }
            points: [MAX_CORNERS]vec3
            n: int = NavMeshPolygonPoints(&mesh, p, points[:])
            for v in points[:n] {
                testing.expect(t, distanceToBoxXZ(v, block) >= 0.5 - 0.3, "a vertex lies inside the radius of the block")
                testing.expect(t, v.x >= 0.5 - 0.3 && v.x <= 19.5 + 0.3 && v.z >= 0.5 - 0.3 && v.z <= 19.5 + 0.3, "a vertex lies outside the floor")
                testing.expect(t, math.abs(v.y - 0.1) < 0.2, "the floor is flat")
            }
        }
        // the floor less the margin and the block with its margin: 19 x 19 - 5 x 5 = 336
        area: f32 = 0
        for p in 0 ..< mesh.polygon_count {
            if reachable[p] {
                area += NavMeshPolygonArea(&mesh, p)
            }
        }
        testing.expect(t, area > 300 && area < 370, "area of the walkable floor")
        // a path from one side to the other goes round the block
        paths: PathStorage = PathStorageMake(mesh.polygon_count)
        defer PathStorageFree(paths)
        out: [64]vec3
        result: PathResult = NavMeshPath(&mesh, &paths, {2, 0, 10}, {18, 0, 10}, out[:])
        testing.expect_value(t, result.status, PathStatus.FOUND)
        testing.expect(t, result.length > 16.5 && result.length < 20, "round the block, not through it")
        for k in 1 ..< result.count {
            testing.expect(t, legWalkable(&mesh, out[k - 1], out[k]), "a leg crosses the block")
        }
    }
}

@(test)
test_a_steep_ramp_is_not_walkable :: proc(t: ^testing.T) {
    triangles: [8]geo.Triangle
    count: int = plateTriangles(0, 0, 10, 20, 0, triangles[:])
    // a 60 degree ramp from x = 10 up to x = 12 (3.46 high), steeper than the 45 degrees of the config
    triangles[count] = geo.Triangle{{10, 0, 0}, {10, 0, 20}, {12, 3.46, 0}}
    triangles[count + 1] = geo.Triangle{{12, 3.46, 0}, {10, 0, 20}, {12, 3.46, 20}}
    count += 2
    storage: NavMeshStorage = NavMeshStorageMake(8000, 40000, 8000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    testing.expect_value(t, bakeScene(&mesh, testConfig(.WATERSHED), triangles[:count]), BakeError.NONE)
    testing.expect(t, mesh.polygon_count > 0)
    for i in 0 ..< mesh.vertex_count {
        testing.expect(t, mesh.vertices[i].x <= 10.01 && mesh.vertices[i].y < 0.4, "walkable on a slope that is too steep")
    }
    // the same ramp at 30 degrees is walkable: it leads up to a plateau
    triangles[count - 2] = geo.Triangle{{10, 0, 0}, {10, 0, 20}, {12, 1.1, 0}}
    triangles[count - 1] = geo.Triangle{{12, 1.1, 0}, {10, 0, 20}, {12, 1.1, 20}}
    testing.expect_value(t, bakeScene(&mesh, testConfig(.WATERSHED), triangles[:count]), BakeError.NONE)
    reaches: bool = false
    for i in 0 ..< mesh.vertex_count {
        reaches = reaches || mesh.vertices[i].y > 0.8
    }
    testing.expect(t, reaches, "a gentle ramp is walkable")
}

@(test)
test_a_low_ceiling_closes_the_floor_under_it :: proc(t: ^testing.T) {
    triangles: [8]geo.Triangle
    count: int = plateTriangles(0, 0, 20, 20, 0, triangles[:])
    // a ceiling at 1.0, lower than the agent (1.5), over the left half; its underside faces down
    count += plateTriangles(0, 0, 8, 20, 1.0, triangles[count:])
    for k in count - 2 ..< count {
        triangles[k] = geo.Triangle{triangles[k].a, triangles[k].c, triangles[k].b}
    }
    storage: NavMeshStorage = NavMeshStorageMake(8000, 40000, 8000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    testing.expect_value(t, bakeScene(&mesh, testConfig(.WATERSHED), triangles[:count]), BakeError.NONE)
    testing.expect(t, mesh.polygon_count > 0)
    for i in 0 ..< mesh.vertex_count {
        testing.expect(t, mesh.vertices[i].x > 7.9, "walkable under a ceiling that is too low")
    }
}

@(test)
test_two_floors_bake_into_polygons_at_different_heights :: proc(t: ^testing.T) {
    triangles: [64]geo.Triangle
    count: int = plateTriangles(0, 0, 10, 10, 0, triangles[:])
    count += plateTriangles(2, 2, 8, 8, 3, triangles[count:])
    storage: NavMeshStorage = NavMeshStorageMake(8000, 40000, 8000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    err: BakeError = bakeScene(&mesh, testConfig(.WATERSHED), triangles[:count])
    testing.expect_value(t, err, BakeError.NONE)
    low: int = NavMeshFindPolygon(&mesh, {5, 0, 5}, 0.3, 0.3)
    high: int = NavMeshFindPolygon(&mesh, {5, 3, 5}, 0.3, 0.3)
    testing.expect(t, low != NONE && high != NONE && low != high)
    // they are not joined: nothing climbs three metres
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [64]vec3
    result: PathResult = NavMeshPath(&mesh, &paths, {1.5, 0, 1.5}, {5, 3, 5}, out[:], PathQuery{layers = LAYERS_ALL})
    testing.expect_value(t, result.status, PathStatus.PARTIAL)
}

@(test)
test_an_obstruction_cuts_the_mesh_and_a_carve_cuts_after_the_radius :: proc(t: ^testing.T) {
    triangles: [8]geo.Triangle
    count: int = plateTriangles(0, 0, 20, 20, 0, triangles[:])
    outline: [4]vec3 = {{9, 0, 9}, {9, 0, 11}, {11, 0, 11}, {11, 0, 9}}
    boxes: geo.Box = {{9, 0, 9}, {11, 2, 11}}
    // eroded: the cut is 2 x 2 grown by the radius on every side (area 3 x 3 = 9 more than carved)
    areas: [2]f32
    for mode in 0 ..< 2 {
        storage: NavMeshStorage = NavMeshStorageMake(8000, 40000, 8000)
        defer NavMeshStorageFree(storage)
        mesh: NavMesh
        NavMeshInit(&mesh, storage)
        obstruction: Obstruction = {outline = outline[:], elevation = -1, height = 4, carve = mode == 1}
        err: BakeError = bakeScene(&mesh, testConfig(.WATERSHED), triangles[:count], []Obstruction{obstruction})
        testing.expect_value(t, err, BakeError.NONE)
        areas[mode] = totalArea(&mesh)
        for i in 0 ..< mesh.vertex_count {
            testing.expect(t, distanceToBoxXZ(mesh.vertices[i], boxes) >= (mode == 0 ? 0.5 : 0) - 0.3, "inside the obstruction")
        }
    }
    testing.expect(t, areas[0] < areas[1] - 3, "an eroded obstruction removes more than a carved one")
}

@(test)
test_a_bake_without_memory_or_with_a_full_mesh_says_so :: proc(t: ^testing.T) {
    triangles: [8]geo.Triangle
    count: int = plateTriangles(0, 0, 20, 20, 0, triangles[:])
    storage: NavMeshStorage = NavMeshStorageMake(8000, 40000, 8000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    tiny: []byte = make([]byte, 64 * 1024)
    defer delete(tiny)
    testing.expect_value(t, NavMeshBake(&mesh, testConfig(.WATERSHED), triangles[:count], nil, tiny), BakeError.OUT_OF_MEMORY)
    small: NavMeshStorage = NavMeshStorageMake(8, 24, 2)
    defer NavMeshStorageFree(small)
    little: NavMesh
    NavMeshInit(&little, small)
    testing.expect_value(t, bakeScene(&little, testConfig(.MONOTONE), triangles[:count]), BakeError.MESH_FULL)
    testing.expect_value(t, bakeScene(&mesh, testConfig(.WATERSHED), nil), BakeError.NO_GEOMETRY)
    config: BakeConfig = testConfig(.WATERSHED)
    config.max_cells = 100
    testing.expect_value(t, bakeScene(&mesh, config, triangles[:count]), BakeError.GRID_TOO_BIG)
}

// A smooth hill as a grid of triangles, 1 m cells, 20 x 20 m
hillHeight :: proc(x, z: f32) -> f32 {
    dx: f32 = x - 10
    dz: f32 = z - 10
    return 3 * math.exp(-(dx * dx + dz * dz) / 20)
}

hillTriangles :: proc(out: []geo.Triangle) -> int {
    n: int = 0
    for iz in 0 ..< 20 {
        for ix in 0 ..< 20 {
            x0, x1, z0, z1: f32 = f32(ix), f32(ix + 1), f32(iz), f32(iz + 1)
            a: vec3 = {x0, hillHeight(x0, z0), z0}
            b: vec3 = {x0, hillHeight(x0, z1), z1}
            c: vec3 = {x1, hillHeight(x1, z0), z0}
            d: vec3 = {x1, hillHeight(x1, z1), z1}
            out[n] = geo.Triangle{a, b, c}
            out[n + 1] = geo.Triangle{c, b, d}
            n += 2
        }
    }
    return n
}

hillError :: proc(t: ^testing.T, detail_distance: f32) -> (worst: f32, polygons: int) {
    triangles: [800]geo.Triangle
    count: int = hillTriangles(triangles[:])
    storage: NavMeshStorage = NavMeshStorageMake(60000, 300000, 60000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0
    config.agent_max_slope = 50
    config.agent_max_climb = 0.5
    config.detail_sample_distance = detail_distance
    testing.expect_value(t, bakeScene(&mesh, config, triangles[:count]), BakeError.NONE)
    for z: f32 = 2; z <= 18; z += 0.7 {
        for x: f32 = 2; x <= 18; x += 0.7 {
            p: int = NavMeshFindPolygon(&mesh, {x, hillHeight(x, z), z}, 0.5, 0.5)
            if p == NONE {
                continue
            }
            h, ok := NavMeshHeightAt(&mesh, p, x, z)
            if ok {
                worst = max(worst, abs(h - hillHeight(x, z)))
            }
        }
    }
    return worst, mesh.polygon_count
}

@(test)
test_the_detail_mesh_follows_a_hill_closer_than_the_flat_polygons :: proc(t: ^testing.T) {
    detailed, detailed_count := hillError(t, 6)
    flat, _ := hillError(t, 10000)
    testing.expect(t, detailed_count > 0)
    testing.expect(t, detailed < 0.45, "the detail mesh stays near the surface")
    testing.expect(t, detailed < flat, "sampling the surface beats the polygon frame")
}

@(test)
test_a_border_size_changes_the_grid_but_not_where_the_mesh_lies :: proc(t: ^testing.T) {
    triangles: [8]geo.Triangle
    count: int = plateTriangles(0, 0, 20, 20, 0, triangles[:])
    areas: [2]f32
    for mode in 0 ..< 2 {
        storage: NavMeshStorage = NavMeshStorageMake(8000, 40000, 8000)
        defer NavMeshStorageFree(storage)
        mesh: NavMesh
        NavMeshInit(&mesh, storage)
        config: BakeConfig = testConfig(.WATERSHED)
        config.border_size = mode == 1 ? 1 : 0
        testing.expect_value(t, bakeScene(&mesh, config, triangles[:count]), BakeError.NONE)
        areas[mode] = totalArea(&mesh)
        for i in 0 ..< mesh.vertex_count {
            v: vec3 = mesh.vertices[i]
            testing.expect(t, v.x > 0.1 && v.x < 19.9 && v.z > 0.1 && v.z < 19.9, "the mesh left the floor")
        }
    }
    testing.expect(t, areas[0] > 300 && areas[1] > 300, "both bakes cover the floor")
}

@(test)
test_every_bake_error_has_a_message :: proc(t: ^testing.T) {
    for error in BakeError {
        testing.expect(t, len(BakeErrorMessage(error)) > 0, "a bake error without a message")
    }
}

@(test)
test_the_ground_under_a_solid_is_shut_but_not_under_a_bridge :: proc(t: ^testing.T) {
    triangles: [64]geo.Triangle
    count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
    // a solid crate on the ground, and a thin slab floating 5 m up (a bridge: the ground under it stays)
    count += boxTriangles(geo.Box{{5, 0, 5}, {9, 3, 9}}, triangles[count:])
    count += boxTriangles(geo.Box{{25, 5, 5}, {35, 5.2, 15}}, triangles[count:])
    storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    testing.expect_value(t, bakeScene(&mesh, testConfig(.WATERSHED), triangles[:count]), BakeError.NONE)
    // queries, not vertices: a big flat polygon has its corners far from the middle
    crate: ClosestPoint = NavMeshClosestPoint(&mesh, {7, 0, 7})
    testing.expect(t, abs(crate.point.x - 7) > 1.5 || abs(crate.point.z - 7) > 1.5, "floor under a crate that stands on the ground")
    under: ClosestPoint = NavMeshClosestPoint(&mesh, {30, 0.2, 10})
    testing.expect(t, under.polygon != NONE && under.point.y < 0.5 && under.distance_squared < 0.01, "the ground under a bridge is still floor")
    on_top: ClosestPoint = NavMeshClosestPoint(&mesh, {30, 5.2, 10})
    testing.expect(t, on_top.polygon != NONE && on_top.point.y > 4.5 && on_top.distance_squared < 0.25, "the thin slab is walkable on top")
}
