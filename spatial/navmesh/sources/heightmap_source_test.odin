#+build !js
package navmesh_sources

import "core:math"
import "core:testing"
import nav ".."
import geo "../../geometry3d"
import hm "../../heightmap"

@(test)
test_a_heightmap_with_a_hole_bakes_a_mesh_that_walks_round_the_hole :: proc(t: ^testing.T) {
    heights: [41 * 41]f32
    holes: [40 * 40]u8
    map_: hm.Heightmap
    hm.HeightmapInit(&map_, heights[:], 41, 41, 0.5)
    for iz in 0 ..< 41 {
        for ix in 0 ..< 41 {
            dx: f32 = f32(ix) * 0.5 - 10
            dz: f32 = f32(iz) * 0.5 - 10
            heights[iz * 41 + ix] = 2 * math.exp(-(dx * dx + dz * dz) / 30)
        }
    }
    hm.HeightmapRefresh(&map_)
    hm.HeightmapSetHoles(&map_, holes[:])
    // a pit in the middle of the way from one corner to the other
    hm.HeightmapCutHole(&map_, {8, 8}, {12, 12})

    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.4
    config.agent_max_climb = 0.4
    config.agent_max_slope = 50
    config.edge_max_error = 0.3
    config.region_min_size = 1
    source: nav.Source = HeightmapSource(&map_)
    storage: nav.NavMeshStorage = nav.NavMeshStorageMake(60000, 300000, 60000)
    defer nav.NavMeshStorageFree(storage)
    mesh: nav.NavMesh
    nav.NavMeshInit(&mesh, storage)
    triangles: []geo.Triangle = make([]geo.Triangle, 20000)
    defer delete(triangles)
    scratch: []byte = make([]byte, 32 * 1024 * 1024)
    defer delete(scratch)
    err: nav.BakeError = nav.NavMeshBakeSource(&mesh, config, source, source.bounds, triangles, nil, scratch)
    testing.expect_value(t, err, nav.BakeError.NONE)
    testing.expect(t, mesh.polygon_count > 0)

    // nothing walkable in the pit, and the mesh lies on the ground
    for i in 0 ..< mesh.vertex_count {
        v: geo.vec3 = mesh.vertices[i]
        if v.x > 8.2 && v.x < 11.8 && v.z > 8.2 && v.z < 11.8 {
            testing.expect(t, false, "a vertex inside the hole")
            break
        }
        ground, inside := hm.HeightmapHeight(&map_, v.x, v.z)
        testing.expect(t, inside && math.abs(v.y - ground) < 0.4, "the mesh follows the ground")
    }
    paths: nav.PathStorage = nav.PathStorageMake(mesh.polygon_count)
    defer nav.PathStorageFree(paths)
    out: [128]geo.vec3
    result: nav.PathResult = nav.NavMeshPath(&mesh, &paths, {2, 0, 2}, {18, 0, 18}, out[:])
    testing.expect_value(t, result.status, nav.PathStatus.FOUND)
    testing.expect(t, result.length > 22.6 && result.length < 28, "the way round the pit is longer than the straight line")
}

@(test)
test_a_source_with_too_many_triangles_reports_it :: proc(t: ^testing.T) {
    heights: [41 * 41]f32
    map_: hm.Heightmap
    hm.HeightmapInit(&map_, heights[:], 41, 41, 0.5)
    source: nav.Source = HeightmapSource(&map_)
    storage: nav.NavMeshStorage = nav.NavMeshStorageMake(100, 500, 100)
    defer nav.NavMeshStorageFree(storage)
    mesh: nav.NavMesh
    nav.NavMeshInit(&mesh, storage)
    triangles: [100]geo.Triangle
    scratch: []byte = make([]byte, 1024 * 1024)
    defer delete(scratch)
    testing.expect_value(t, nav.NavMeshBakeSource(&mesh, nav.BakeConfigDefault(), source, source.bounds, triangles[:], nil, scratch), nav.BakeError.SOURCE_FULL)
}
