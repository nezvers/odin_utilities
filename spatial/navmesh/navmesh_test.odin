#+build !js
package navmesh

import "core:math"
import "core:math/rand"
import "core:testing"
import geo "../geometry3d"

// A W x H field of unit cells, each an open quad or a wall (no polygon). The corners are moved a little (deterministically, shared by the cells around them) so
// nothing lines up exactly, and the floor slopes along x, so the heights count.
Field :: struct {
    width, height: int,
    open:          []bool,
    slope:         f32,
    jitter:        f32,
}

cornerAt :: proc(f: Field, ix, iz: int) -> vec3 {
    h: u32 = u32(ix) * 73856093 ~ u32(iz) * 19349663
    jx: f32 = f32(h % 1000) / 1000 - 0.5
    jz: f32 = f32((h / 1000) % 1000) / 1000 - 0.5
    return {f32(ix) + jx * f.jitter, f.slope * f32(ix), f32(iz) + jz * f.jitter}
}

buildField :: proc(mesh: ^NavMesh, f: Field, layers: proc(ix, iz: int) -> u32 = nil) {
    NavMeshClear(mesh)
    for iz in 0 ..< f.height {
        for ix in 0 ..< f.width {
            if !f.open[iz * f.width + ix] {
                continue
            }
            quad: [4]vec3 = {cornerAt(f, ix, iz), cornerAt(f, ix, iz + 1), cornerAt(f, ix + 1, iz + 1), cornerAt(f, ix + 1, iz)}
            mask: u32 = 1
            if layers != nil {
                mask = layers(ix, iz)
            }
            NavMeshAddPolygon(mesh, quad[:], mask)
        }
    }
    NavMeshLink(mesh)
}

// Two open cells that touch only at a corner (the other two cells around the corner are walls) are not joined by an edge, so no path goes between them,
// though a straight line through the corner would: the fixture closes one of them.
removePinches :: proc(f: Field) {
    at := proc(f: Field, x, z: int) -> bool {return f.open[z * f.width + x]}
    // closing a cell can make a new pinch next to it: go on until nothing changes
    for changed: bool = true; changed; {
        changed = false
        for iz in 0 ..< f.height - 1 {
            for ix in 0 ..< f.width - 1 {
                if at(f, ix, iz) && at(f, ix + 1, iz + 1) && !at(f, ix + 1, iz) && !at(f, ix, iz + 1) {
                    f.open[iz * f.width + ix] = false
                    changed = true
                }
                if at(f, ix + 1, iz) && at(f, ix, iz + 1) && !at(f, ix, iz) && !at(f, ix + 1, iz + 1) {
                    f.open[iz * f.width + ix + 1] = false
                    changed = true
                }
            }
        }
    }
}

// Can the surface be walked from a to b: from any polygon that holds a (a corner belongs to several)
legWalkable :: proc(mesh: ^NavMesh, a, b: vec3) -> bool {
    for p in 0 ..< mesh.polygon_count {
        if _, ok := NavMeshHeightAt(mesh, p, a.x, a.z); ok && NavMeshRaycast(mesh, p, a, b).t >= 0.9999 {
            return true
        }
    }
    return false
}

fieldStorage :: proc(f: Field) -> NavMeshStorage {
    cells: int = f.width * f.height
    return NavMeshStorageMake((f.width + 1) * (f.height + 1), cells * 4, cells)
}

centre :: proc(f: Field, ix, iz: int) -> vec3 {
    p: vec3 = (cornerAt(f, ix, iz) + cornerAt(f, ix + 1, iz + 1) + cornerAt(f, ix + 1, iz) + cornerAt(f, ix, iz + 1)) * 0.25
    return p
}

@(test)
test_polygons_share_vertices_and_edges :: proc(t: ^testing.T) {
    f: Field = {width = 3, height = 3, open = make([]bool, 9), slope = 0, jitter = 0}
    defer delete(f.open)
    for i in 0 ..< 9 {
        f.open[i] = true
    }
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    buildField(&mesh, f)
    testing.expect_value(t, mesh.polygon_count, 9)
    testing.expect_value(t, mesh.vertex_count, 16)
    testing.expect_value(t, mesh.link_count, 12)
    // the middle cell has four neighbours, a corner cell two
    middle: int = 4
    for e in 0 ..< 4 {
        testing.expect(t, NavMeshNeighbour(&mesh, middle, e) != NONE)
    }
    border: int = 0
    for e in 0 ..< 4 {
        if NavMeshNeighbour(&mesh, 0, e) == NONE {
            border += 1
        }
    }
    testing.expect_value(t, border, 2)
    // every neighbour points back
    for p in 0 ..< mesh.polygon_count {
        for e in 0 ..< 4 {
            n: int = NavMeshNeighbour(&mesh, p, e)
            if n == NONE {
                continue
            }
            back: bool = false
            for k in 0 ..< 4 {
                back = back || NavMeshNeighbour(&mesh, n, k) == p
            }
            testing.expect(t, back)
        }
    }
}

@(test)
test_a_clockwise_polygon_is_turned_and_a_wall_refused :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(16, 16, 4)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    clockwise: [3]vec3 = {{0, 0, 0}, {1, 0, 0}, {0, 0, 1}}
    p: int = NavMeshAddPolygon(&mesh, clockwise[:])
    testing.expect(t, p == 0 && NavMeshPolygonArea(&mesh, 0) > 0)
    wall: [3]vec3 = {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}}
    testing.expect_value(t, NavMeshAddPolygon(&mesh, wall[:]), NONE)
    testing.expect_value(t, NavMeshAddPolygon(&mesh, clockwise[:2]), NONE)
    testing.expect_value(t, mesh.polygon_count, 1)
}

@(test)
test_a_full_mesh_refuses_instead_of_growing :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(6, 6, 2)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    a: [3]vec3 = {{0, 0, 0}, {0, 0, 1}, {1, 0, 0}}
    b: [3]vec3 = {{5, 0, 5}, {5, 0, 6}, {6, 0, 5}}
    c: [3]vec3 = {{9, 0, 9}, {9, 0, 10}, {10, 0, 9}}
    testing.expect(t, NavMeshAddPolygon(&mesh, a[:]) == 0)
    testing.expect(t, NavMeshAddPolygon(&mesh, b[:]) == 1)
    testing.expect_value(t, NavMeshAddPolygon(&mesh, c[:]), NONE)
}

@(test)
test_closest_point_height_and_layers :: proc(t: ^testing.T) {
    f: Field = {width = 4, height = 1, open = make([]bool, 4), slope = 0.5, jitter = 0}
    defer delete(f.open)
    for i in 0 ..< 4 {
        f.open[i] = true
    }
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    buildField(&mesh, f, proc(ix, iz: int) -> u32 {return ix == 3 ? 2 : 1})
    // a point just above the middle of cell 1: the nearest point is under it, on the slope
    near: ClosestPoint = NavMeshClosestPoint(&mesh, {1.5, 0.76, 0.5})
    testing.expect_value(t, near.polygon, 1)
    testing.expect(t, math.abs(near.point.y - 0.75) < 0.01 && math.abs(near.point.x - 1.5) < 0.01)
    // off the mesh: clamped to its edge
    off: ClosestPoint = NavMeshClosestPoint(&mesh, {-3, 0, 0.5})
    testing.expect(t, math.abs(off.point.x) < 1e-5)
    // cell 3 is layer 2: a query for layer 1 never answers there, a query for layer 2 does
    testing.expect_value(t, NavMeshClosestPoint(&mesh, {3.5, 0, 0.5}, 2).polygon, 3)
    testing.expect(t, NavMeshClosestPoint(&mesh, {3.5, 0, 0.5}, 1).polygon != 3)
    y, ok := NavMeshHeightAt(&mesh, 2, 2.25, 0.5)
    testing.expect(t, ok && math.abs(y - 1.125) < 1e-5)
    _, outside := NavMeshHeightAt(&mesh, 2, 0.5, 0.5)
    testing.expect(t, !outside)
    testing.expect_value(t, NavMeshFindPolygon(&mesh, {2.25, 1.2, 0.5}, 0.3, 0.3), 2)
    testing.expect_value(t, NavMeshFindPolygon(&mesh, {2.25, 3.0, 0.5}, 0.3, 0.3), NONE)
}

@(test)
test_a_surface_ray_stops_at_the_border :: proc(t: ^testing.T) {
    f: Field = {width = 5, height = 3, open = make([]bool, 15), slope = 0, jitter = 0}
    defer delete(f.open)
    for i in 0 ..< 15 {
        f.open[i] = true
    }
    f.open[1 * 5 + 3] = false // a wall cell in the middle row
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    buildField(&mesh, f)
    start: int = NavMeshFindPolygon(&mesh, {0.5, 0, 1.5}, 1, 1)
    free: SurfaceHit = NavMeshRaycast(&mesh, start, {0.5, 0, 1.5}, {2.5, 0, 1.5})
    testing.expect(t, free.t == 1 && free.edge == NONE)
    blocked: SurfaceHit = NavMeshRaycast(&mesh, start, {0.5, 0, 1.5}, {4.5, 0, 1.5})
    // the wall cell starts at x = 3: the walk of 4 stops after 2.5 of it
    testing.expect(t, blocked.edge != NONE && math.abs(blocked.t - 0.625) < 1e-5)
    testing.expect(t, math.abs(blocked.point.x - 3) < 1e-5 && math.abs(blocked.normal.x - 1) < 1e-5)
}

// The shortest path through the mesh found independently: Dijkstra over the vertices of the mesh, an edge wherever the surface ray between two vertices (from
// any polygon that has the first one) reaches the second. The shortest path bends only at vertices, so this is the optimum.
visibilityOptimum :: proc(mesh: ^NavMesh, from, to: vec3) -> f32 {
    count: int = mesh.vertex_count + 2
    points: []vec3 = make([]vec3, count)
    owners: [][dynamic]int = make([][dynamic]int, count)
    defer {
        for o in owners {
            delete(o)
        }
        delete(owners)
        delete(points)
    }
    for i in 0 ..< mesh.vertex_count {
        points[i] = mesh.vertices[i]
    }
    points[count - 2] = from
    points[count - 1] = to
    for p in 0 ..< mesh.polygon_count {
        poly: Polygon = mesh.polygons[p]
        for k in 0 ..< int(poly.count) {
            append(&owners[mesh.corners[int(poly.first) + k]], p)
        }
        // start and goal are inside polygons of the mesh
        if _, ok := NavMeshHeightAt(mesh, p, from.x, from.z); ok {
            append(&owners[count - 2], p)
        }
        if _, ok := NavMeshHeightAt(mesh, p, to.x, to.z); ok {
            append(&owners[count - 1], p)
        }
    }
    seen := proc(mesh: ^NavMesh, owners: []int, a, b: vec3) -> bool {
        for p in owners {
            hit: SurfaceHit = NavMeshRaycast(mesh, p, a, b)
            if hit.t >= 0.9999 {
                return true
            }
        }
        return false
    }
    dist: []f32 = make([]f32, count)
    done: []bool = make([]bool, count)
    defer {
        delete(dist)
        delete(done)
    }
    for i in 0 ..< count {
        dist[i] = max(f32)
    }
    dist[count - 2] = 0
    for _ in 0 ..< count {
        u: int = -1
        for i in 0 ..< count {
            if !done[i] && (u == -1 || dist[i] < dist[u]) {
                u = i
            }
        }
        if u == -1 || dist[u] == max(f32) {
            break
        }
        done[u] = true
        if u == count - 1 {
            break
        }
        for v in 0 ..< count {
            if done[v] || v == u {
                continue
            }
            d: f32 = dist[u] + length3(points[u], points[v])
            if d < dist[v] && seen(mesh, owners[u][:], points[u], points[v]) {
                dist[v] = d
            }
        }
    }
    return dist[count - 1]
}

// the walked length counts the heights too (the floor slopes), the ray walks seen from above: the test floor is flat enough in z that both agree
@(test)
test_funnel_paths_are_valid_and_near_the_optimum :: proc(t: ^testing.T) {
    state: rand.Default_Random_State = rand.create(11)
    gen: rand.Generator = rand.default_random_generator(&state)
    worst: f32 = 1
    found: int = 0
    for _ in 0 ..< 120 {
        f: Field = {width = 9, height = 9, open = make([]bool, 81), slope = 0, jitter = 0.35}
        defer delete(f.open)
        for i in 0 ..< 81 {
            f.open[i] = rand.float32(gen) > 0.28
        }
        removePinches(f)
        storage: NavMeshStorage = fieldStorage(f)
        defer NavMeshStorageFree(storage)
        mesh: NavMesh
        NavMeshInit(&mesh, storage)
        buildField(&mesh, f)
        paths: PathStorage = PathStorageMake(mesh.polygon_count)
        defer PathStorageFree(paths)
        a, b: int = rand.int_max(81, gen), rand.int_max(81, gen)
        if !f.open[a] || !f.open[b] {
            continue
        }
        from: vec3 = centre(f, a % 9, a / 9)
        to: vec3 = centre(f, b % 9, b / 9)
        out: [128]vec3
        result: PathResult = NavMeshPath(&mesh, &paths, from, to, out[:])
        optimum: f32 = visibilityOptimum(&mesh, from, to)
        if optimum == max(f32) {
            testing.expect(t, result.status == .PARTIAL, "no route: the path must say partial")
            continue
        }
        found += 1
        testing.expect_value(t, result.status, PathStatus.FOUND)
        testing.expect(t, result.count >= (a == b ? 1 : 2) && length3(out[0], from) < 1e-4 && length3(out[result.count - 1], to) < 1e-4)
        // every leg must be walkable on the surface
        for i in 1 ..< result.count {
            testing.expect(t, legWalkable(&mesh, out[i - 1], out[i]), "a leg of the path leaves the mesh")
        }
        testing.expect(t, result.length >= optimum - 2e-3, "shorter than the optimum: impossible")
        testing.expect(t, result.length <= optimum * 1.3 + 1e-3, "much longer than the optimum")
        worst = max(worst, result.length / optimum)
    }
    testing.expect(t, found > 30)
}

@(test)
test_an_unreachable_target_gives_the_nearest_reachable_point :: proc(t: ^testing.T) {
    f: Field = {width = 7, height = 3, open = make([]bool, 21), slope = 0, jitter = 0}
    defer delete(f.open)
    for i in 0 ..< 21 {
        f.open[i] = true
    }
    for z in 0 ..< 3 {
        f.open[z * 7 + 3] = false // a wall across the field
    }
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    buildField(&mesh, f)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [32]vec3
    result: PathResult = NavMeshPath(&mesh, &paths, {0.5, 0, 1.5}, {6.5, 0, 1.5}, out[:])
    testing.expect_value(t, result.status, PathStatus.PARTIAL)
    last: vec3 = out[result.count - 1]
    testing.expect(t, math.abs(last.x - 3) < 1e-4 && math.abs(last.z - 1.5) < 1e-4, "ends at the wall, nearest to the target")
}

@(test)
test_layers_close_a_route :: proc(t: ^testing.T) {
    f: Field = {width = 5, height = 1, open = make([]bool, 5), slope = 0, jitter = 0}
    defer delete(f.open)
    for i in 0 ..< 5 {
        f.open[i] = true
    }
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    // the middle cell is a door that only layer 2 may use
    buildField(&mesh, f, proc(ix, iz: int) -> u32 {return ix == 2 ? 2 : 3})
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [16]vec3
    open: PathResult = NavMeshPath(&mesh, &paths, {0.5, 0, 0.5}, {4.5, 0, 0.5}, out[:], PathQuery{layers = 3})
    testing.expect_value(t, open.status, PathStatus.FOUND)
    shut: PathResult = NavMeshPath(&mesh, &paths, {0.5, 0, 0.5}, {4.5, 0, 0.5}, out[:], PathQuery{layers = 1})
    testing.expect_value(t, shut.status, PathStatus.PARTIAL)
}

@(test)
test_the_postprocess_modes_walk_the_same_corridor :: proc(t: ^testing.T) {
    f: Field = {width = 6, height = 3, open = make([]bool, 18), slope = 0, jitter = 0}
    defer delete(f.open)
    for i in 0 ..< 18 {
        f.open[i] = true
    }
    f.open[1 * 6 + 2] = false
    f.open[1 * 6 + 3] = false
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    buildField(&mesh, f)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    funnel_out, centred, plain: [64]vec3
    from: vec3 = {0.5, 0, 1.5}
    to: vec3 = {5.5, 0, 1.5}
    a: PathResult = NavMeshPath(&mesh, &paths, from, to, funnel_out[:])
    b: PathResult = NavMeshPath(&mesh, &paths, from, to, centred[:], PathQuery{layers = LAYERS_ALL, postprocess = .EDGE_CENTERED})
    c: PathResult = NavMeshPath(&mesh, &paths, from, to, plain[:], PathQuery{layers = LAYERS_ALL, postprocess = .NONE})
    testing.expect(t, a.status == .FOUND && b.status == .FOUND && c.status == .FOUND)
    testing.expect(t, a.length <= b.length + 1e-4 && a.length <= c.length + 1e-4, "the funnel is never longer")
    // the funnel bends at the corners of the block: x = 2 and x = 4 at z = 1 or 2
    testing.expect(t, a.count >= 4)
    for p in ([3]vec3{funnel_out[0], centred[0], plain[0]}) {
        testing.expect(t, length3(p, from) < 1e-5)
    }
}

@(test)
test_many_queries_reuse_the_storage_and_a_short_output_says_full :: proc(t: ^testing.T) {
    f: Field = {width = 8, height = 8, open = make([]bool, 64), slope = 0, jitter = 0.2}
    defer delete(f.open)
    for i in 0 ..< 64 {
        f.open[i] = (i % 8) != 4 || (i / 8) == 6
    }
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    buildField(&mesh, f)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [64]vec3
    first: PathResult = NavMeshPath(&mesh, &paths, centre(f, 0, 0), centre(f, 7, 0), out[:])
    for _ in 0 ..< 50 {
        again: PathResult = NavMeshPath(&mesh, &paths, centre(f, 0, 0), centre(f, 7, 0), out[:])
        testing.expect(t, again.count == first.count && math.abs(again.length - first.length) < 1e-5)
    }
    testing.expect(t, first.count >= 3, "the route goes round the wall through the gap")
    short: [2]vec3
    cut: PathResult = NavMeshPath(&mesh, &paths, centre(f, 0, 0), centre(f, 7, 0), short[:])
    testing.expect_value(t, cut.status, PathStatus.FULL)
    testing.expect_value(t, cut.count, 2)
}

@(test)
test_random_points_lie_on_the_mesh_and_follow_the_surface :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(16, 16, 4)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    // a big square (area 9) and a small one (area 1) far apart
    big: [4]vec3 = {{0, 0, 0}, {0, 0, 3}, {3, 0, 3}, {3, 0, 0}}
    small: [4]vec3 = {{10, 2, 10}, {10, 2, 11}, {11, 2, 11}, {11, 2, 10}}
    NavMeshAddPolygon(&mesh, big[:])
    NavMeshAddPolygon(&mesh, small[:])
    NavMeshLink(&mesh)
    state: rand.Default_Random_State = rand.create(3)
    gen: rand.Generator = rand.default_random_generator(&state)
    in_big: int = 0
    in_small: int = 0
    even_small: int = 0
    for _ in 0 ..< 4000 {
        r: [4]f32 = {rand.float32(gen), rand.float32(gen), rand.float32(gen), rand.float32(gen)}
        p, poly := NavMeshRandomPoint(&mesh, r)
        near: ClosestPoint = NavMeshClosestPoint(&mesh, p)
        testing.expect(t, near.distance_squared < 1e-8, "a random point is on the mesh")
        if poly == 0 {
            in_big += 1
        } else {
            in_small += 1
        }
        _, q := NavMeshRandomPoint(&mesh, r, LAYERS_ALL, false)
        if q == 1 {
            even_small += 1
        }
    }
    // by surface the small square gets a tenth of the points, by polygon half
    testing.expect(t, math.abs(f32(in_small) / 4000 - 0.1) < 0.03)
    testing.expect(t, math.abs(f32(even_small) / 4000 - 0.5) < 0.04)
    _, none := NavMeshRandomPoint(&mesh, {0.5, 0.5, 0.5, 0.5}, 4)
    testing.expect_value(t, none, NONE)
}

@(test)
test_a_source_gives_the_triangles_in_a_box_and_says_when_it_overflowed :: proc(t: ^testing.T) {
    tris: [3]geo.Triangle = {
        {{0, 0, 0}, {1, 0, 0}, {0, 0, 1}},
        {{5, 0, 5}, {6, 0, 5}, {5, 0, 6}},
        {{0.5, 0, 0.5}, {1.5, 0, 0.5}, {0.5, 0, 1.5}},
    }
    list: TriangleList = {triangles = tris[:]}
    source: Source = SourceFromList(&list)
    testing.expect(t, source.bounds.min == (vec3{0, 0, 0}) && source.bounds.max == (vec3{6, 0, 6}))
    store: [8]geo.Triangle
    sink: TriangleSink = {triangles = store[:]}
    SourceCollect(source, geo.Box{{-1, -1, -1}, {2, 1, 2}}, &sink)
    testing.expect(t, sink.count == 2 && !sink.overflow)
    small: TriangleSink = {triangles = store[:1]}
    SourceCollect(source, source.bounds, &small)
    testing.expect(t, small.count == 1 && small.overflow)
}

@(test)
test_simplify_keeps_every_point_that_matters_and_none_that_does_not :: proc(t: ^testing.T) {
    // a straight run with a bump of 0.5 in the middle and a tiny wobble of 0.05 before it
    points: [9]vec3 = {{0, 0, 0}, {1, 0, 0.05}, {2, 0, 0}, {3, 0, 0}, {4, 0, 0.5}, {5, 0, 0}, {6, 0, 0}, {7, 0, 0}, {8, 0, 0}}
    count: int = simplifyPath(points[:], 0.1)
    // the wobble goes; the bump keeps its foot points (3 and 5 are 0.37 from the line 0 to the peak, well over 0.1)
    testing.expect_value(t, count, 5)
    testing.expect_value(t, points[0], vec3{0, 0, 0})
    testing.expect_value(t, points[1], vec3{3, 0, 0})
    testing.expect_value(t, points[2], vec3{4, 0, 0.5})
    testing.expect_value(t, points[3], vec3{5, 0, 0})
    testing.expect_value(t, points[4], vec3{8, 0, 0})
    // a corner at the end of a long run stays whatever the number of points before it
    run: [50]vec3
    for i in 0 ..< 49 {
        run[i] = {f32(i), 0, 0}
    }
    run[49] = {48, 0, 10}
    count = simplifyPath(run[:], 0.01)
    testing.expect_value(t, count, 3)
    testing.expect_value(t, run[1], vec3{48, 0, 0})
    testing.expect_value(t, run[2], vec3{48, 0, 10})
}

@(test)
test_path_search_limits_and_the_return_radius :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(400, 1600, 200)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    // a corridor of ten 10 m rooms in a row
    for i in 0 ..< 10 {
        addRect(&mesh, f32(i) * 10, 0, f32(i + 1) * 10, 10, 0)
    }
    NavMeshLink(&mesh)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [32]vec3
    from, to: vec3 = {5, 0, 5}, {95, 0, 5}
    free: PathResult = NavMeshPath(&mesh, &paths, from, to, out[:], PathQuery{layers = LAYERS_ALL})
    testing.expect_value(t, free.status, PathStatus.FOUND)
    // only a few polygons may be expanded: the search ends short and answers with the nearest it reached
    few: PathResult = NavMeshPath(&mesh, &paths, from, to, out[:], PathQuery{layers = LAYERS_ALL, search_max_polygons = 3})
    testing.expect_value(t, few.status, PathStatus.PARTIAL)
    testing.expect(t, few.length < free.length && few.length > 10)
    // nothing is entered farther than 30 m from the start (the edge at x 40 is 35 away)
    near: PathResult = NavMeshPath(&mesh, &paths, from, to, out[:], PathQuery{layers = LAYERS_ALL, search_max_distance = 30})
    testing.expect_value(t, near.status, PathStatus.PARTIAL)
    testing.expectf(t, out[near.count - 1].x < 45, "ends at %v after %d points", out[near.count - 1], near.count)
    // the full path is cut at 30 m from the start, on the sphere
    cut: PathResult = NavMeshPath(&mesh, &paths, from, to, out[:], PathQuery{layers = LAYERS_ALL, return_max_radius = 30})
    testing.expect_value(t, cut.status, PathStatus.FOUND)
    testing.expect(t, cut.cut)
    testing.expect(t, abs(length3(out[0], out[cut.count - 1]) - 30) < 0.01)
}

@(test)
test_the_sampler_picks_what_the_scan_picks :: proc(t: ^testing.T) {
    // a field of 300 quads of different sizes on two layers
    storage: NavMeshStorage = NavMeshStorageMake(2000, 2000, 400)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    for i in 0 ..< 300 {
        size: f32 = 0.5 + f32(i % 7)
        x: f32 = f32(i % 20) * 9
        z: f32 = f32(i / 20) * 9
        addRect(&mesh, x, z, x + size, z + size, 0, 0)
        mesh.polygons[mesh.polygon_count - 1].layers = 1 if i % 3 != 0 else 2
    }
    NavMeshLink(&mesh)
    sampler: NavSampler = NavSamplerMake(400)
    defer NavSamplerFree(sampler)
    state: rand.Default_Random_State = rand.create(11)
    gen: rand.Generator = rand.default_random_generator(&state)
    for layers in ([3]u32{LAYERS_ALL, 1, 2}) {
        for uniformly in ([2]bool{true, false}) {
            testing.expect(t, NavSamplerBuild(&mesh, &sampler, layers, uniformly))
            for _ in 0 ..< 500 {
                r: [4]f32 = {rand.float32(gen), rand.float32(gen), rand.float32(gen), rand.float32(gen)}
                p, poly := NavMeshRandomPoint(&mesh, r, layers, uniformly)
                q, other := NavMeshRandomPointSampled(&mesh, &sampler, r)
                testing.expect_value(t, other, poly)
                testing.expect_value(t, q, p)
            }
        }
    }
    // a table that no longer fits the mesh is noticed and the answer is still right
    NavSamplerBuild(&mesh, &sampler, 1)
    addRect(&mesh, 500, 500, 502, 502, 0, 0)
    testing.expect(t, !NavSamplerCurrent(&mesh, &sampler))
    r: [4]f32 = {0.3, 0.2, 0.7, 0.4}
    p, poly := NavMeshRandomPoint(&mesh, r, 1)
    q, other := NavMeshRandomPointSampled(&mesh, &sampler, r)
    testing.expect_value(t, other, poly)
    testing.expect_value(t, q, p)
    // none matching
    NavSamplerBuild(&mesh, &sampler, 8)
    _, none := NavMeshRandomPointSampled(&mesh, &sampler, r)
    testing.expect_value(t, none, NONE)
    small: NavSampler = NavSamplerMake(2)
    defer NavSamplerFree(small)
    testing.expect(t, !NavSamplerBuild(&mesh, &small))
}
