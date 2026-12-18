#+build !js
package navmesh

import "core:math/rand"
import "core:testing"

// The grid must give what the scan gives: closest points (inside, on the border and far outside) and polygons under a point, and stale grids are ignored
@(test)
test_the_grid_answers_like_the_scan :: proc(t: ^testing.T) {
    f: Field = {width = 30, height = 24, open = make([]bool, 30 * 24), slope = 0.05, jitter = 0.3}
    defer delete(f.open)
    r: rand.Default_Random_State
    context.random_generator = rand.default_random_generator(&r)
    rand.reset(7)
    for i in 0 ..< len(f.open) {
        f.open[i] = rand.float32() < 0.8
    }
    storage: NavMeshStorage = fieldStorage(f)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    buildField(&mesh, f)
    testing.expect(t, mesh.polygon_count > 100)
    grid: NavGrid = NavGridMake(4000, 20000)
    defer NavGridFree(grid)
    points: [400]vec3
    for &p in points {
        p = {rand.float32() * 40 - 5, rand.float32() * 3 - 1, rand.float32() * 34 - 5}
    }
    scan_closest: [400]ClosestPoint
    scan_find: [400]int
    for p, i in points {
        scan_closest[i] = NavMeshClosestPoint(&mesh, p)
        scan_find[i] = NavMeshFindPolygon(&mesh, p, 3, 3)
    }
    testing.expect(t, NavMeshGridBuild(&mesh, &grid))
    for p, i in points {
        c: ClosestPoint = NavMeshClosestPoint(&mesh, p)
        testing.expectf(t, abs(c.distance_squared - scan_closest[i].distance_squared) < 1e-5, "point %d: grid %v scan %v", i, c.distance_squared, scan_closest[i].distance_squared)
        testing.expect_value(t, NavMeshFindPolygon(&mesh, p, 3, 3), scan_find[i])
    }
    // the grid is dropped when the polygons change
    NavMeshAddPolygon(&mesh, []vec3{{100, 0, 100}, {100, 0, 101}, {101, 0, 101}, {101, 0, 100}})
    far: ClosestPoint = NavMeshClosestPoint(&mesh, {100.5, 0, 100.5})
    testing.expect(t, far.distance_squared < 1e-6, "a polygon added after the build is found (the grid is stale)")
    // too little room says so and leaves the scan
    small: NavGrid = NavGridMake(4, 10)
    defer NavGridFree(small)
    testing.expect(t, !NavMeshGridBuild(&mesh, &small))
    testing.expect(t, mesh.grid == nil)
}
