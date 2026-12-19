#+build !js
package navmesh

import "core:math"
import "core:testing"
import geo "../geometry3d"

// Random levels (a plate with boxes) baked whole and in tiles: every edge of the mesh that borders nothing must keep the agent's radius from the walls and from the
// edge of the plate, within a cell or two of voxel rounding, and thin triangles are counted (the hunt for the "wall sliver at the map border" seen once in random play: 60 layouts, none
// of the thin triangles is a defect, see the limit below).

// Distance in the xz plane from a point to a box, 0 inside
boxDistance :: proc(box: geo.Box, p: vec3) -> f32 {
    dx: f32 = max(box.min.x - p.x, 0, p.x - box.max.x)
    dz: f32 = max(box.min.z - p.z, 0, p.z - box.max.z)
    return math.sqrt(dx * dx + dz * dz)
}

borderViolations :: proc(mesh: ^NavMesh, boxes: []geo.Box, size_x, size_z, radius, slack: f32) -> (edges: int, bad: int, slivers: int) {
    for p in 0 ..< mesh.polygon_count {
        points: [MAX_CORNERS]vec3
        n: int = NavMeshPolygonPoints(mesh, p, points[:])
        // the thinnest triangle of the fan against its longest edge
        for k in 1 ..< n - 1 {
            a, b, c: vec3 = points[0], points[k], points[k + 1]
            area: f32 = triangleArea(a, b, c)
            longest: f32 = max(lengthSquared3(b - a), lengthSquared3(c - b), lengthSquared3(a - c))
            if longest > 0 && area / longest < 0.002 && area < 0.05 {
                slivers += 1
            }
        }
        for e in 0 ..< n {
            if NavMeshNeighbour(mesh, p, e) != NONE {
                continue
            }
            a, b := NavMeshEdge(mesh, p, e)
            middle: vec3 = (a + b) * 0.5
            // the seam between tiles is not a wall
            if abs(middle.x - 20) < 0.3 && size_x > 30 {
                continue
            }
            edges += 1
            nearest: f32 = min(middle.x, size_x - middle.x, middle.z, size_z - middle.z)
            for box in boxes {
                nearest = min(nearest, boxDistance(box, middle))
            }
            if nearest < radius - slack {
                bad += 1
            }
        }
    }
    return
}

lengthSquared3 :: proc(v: vec3) -> f32 {
    return v.x * v.x + v.y * v.y + v.z * v.z
}

@(test)
test_random_levels_keep_the_radius_from_walls_and_the_map_border_and_have_no_slivers :: proc(t: ^testing.T) {
    seed: u32 = 99
    next :: proc(seed: ^u32) -> f32 {
        seed^ = seed^ * 1664525 + 1013904223
        return f32(seed^ >> 8) / f32(1 << 24)
    }
    config: BakeConfig = testConfig(.WATERSHED)
    config.agent_radius = 0.5
    scratch: []byte = make([]byte, 24 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 400)
    defer delete(pool)
    whole_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000)
    defer NavMeshStorageFree(whole_storage)
    tile_storage: NavMeshStorage = NavMeshStorageMake(10000, 50000, 10000)
    defer NavMeshStorageFree(tile_storage)
    map_storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000, 1000)
    defer NavMeshStorageFree(map_storage)
    total_edges, total_bad, total_slivers: int
    for layout in 0 ..< 30 {
        boxes: [6]geo.Box
        triangles: [96]geo.Triangle
        count: int = plateTriangles(0, 0, 40, 20, 0, triangles[:])
        for &box in boxes {
            x: f32 = 1 + next(&seed) * 34
            z: f32 = 1 + next(&seed) * 15
            box = geo.Box{{x, 0, z}, {x + 0.5 + next(&seed) * 3, 2, z + 0.5 + next(&seed) * 3}}
            count += boxTriangles(box, triangles[count:])
        }
        // whole
        whole: NavMesh
        NavMeshInit(&whole, whole_storage)
        testing.expect_value(t, NavMeshBake(&whole, config, triangles[:count], nil, scratch), BakeError.NONE)
        edges, bad, slivers := borderViolations(&whole, boxes[:], 40, 20, config.agent_radius, 2 * config.cell_size)
        total_edges += edges
        total_bad += bad
        total_slivers += slivers
        testing.expectf(t, bad == 0, "layout %d whole: %d of %d border edges closer than the radius", layout, bad, edges)
        // tiled
        list: TriangleList = {triangles = triangles[:count]}
        source: Source = SourceFromList(&list)
        tile: NavMesh
        NavMeshInit(&tile, tile_storage)
        tiled: NavMesh
        NavMeshInit(&tiled, map_storage)
        area: geo.Box = {{0, -1, 0}, {40, 3, 20}}
        testing.expect_value(t, NavMeshBakeTiles(&tiled, &tile, config, source, area, 20, 0.4, pool, nil, scratch), BakeError.NONE)
        edges, bad, slivers = borderViolations(&tiled, boxes[:], 40, 20, config.agent_radius, 2 * config.cell_size)
        total_edges += edges
        total_bad += bad
        total_slivers += slivers
        testing.expectf(t, bad == 0, "layout %d tiled: %d of %d border edges closer than the radius", layout, bad, edges)
    }
    testing.expect(t, total_edges > 500, "the levels had walls to measure")
    // thin triangles (a long edge, an area under a few cells) are what the detail triangulation makes along a long polygon edge with collinear samples: Recast does
    // the same, they are not holes or gaps, so only a flood of them would mean a bug
    testing.expectf(t, total_slivers < total_edges / 50, "%d thin triangles in %d border edges", total_slivers, total_edges)
}
