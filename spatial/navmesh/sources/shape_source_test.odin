#+build !js
package navmesh_sources

import "core:math"
import "core:testing"
import nav ".."
import geo "../../geometry3d"

@(test)
test_a_capsule_and_a_sphere_have_outward_triangles :: proc(t: ^testing.T) {
    buffer: [2000]geo.Triangle
    sink: nav.TriangleSink = {triangles = buffer[:]}
    capsule: geo.Capsule = {a = {0, 0.5, 0}, b = {0, 3, 1}, radius = 0.5}
    SinkAddCapsule(&sink, capsule, 12)
    testing.expect(t, sink.count > 100 && !sink.overflow)
    for tri in buffer[:sink.count] {
        n: geo.vec3 = {
            (tri.b.y - tri.a.y) * (tri.c.z - tri.a.z) - (tri.b.z - tri.a.z) * (tri.c.y - tri.a.y),
            (tri.b.z - tri.a.z) * (tri.c.x - tri.a.x) - (tri.b.x - tri.a.x) * (tri.c.z - tri.a.z),
            (tri.b.x - tri.a.x) * (tri.c.y - tri.a.y) - (tri.b.y - tri.a.y) * (tri.c.x - tri.a.x),
        }
        mid: geo.vec3 = (tri.a + tri.b + tri.c) / 3
        axis: geo.vec3 = capsule.b - capsule.a
        s: f32 = clamp(((mid - capsule.a).x * axis.x + (mid - capsule.a).y * axis.y + (mid - capsule.a).z * axis.z) / (axis.x * axis.x + axis.y * axis.y + axis.z * axis.z), 0, 1)
        away: geo.vec3 = mid - (capsule.a + axis * s)
        testing.expect(t, n.x * away.x + n.y * away.y + n.z * away.z > 0, "a triangle faces into the capsule")
        // every corner lies on the capsule surface (the mesh is inscribed)
        for p in ([3]geo.vec3{tri.a, tri.b, tri.c}) {
            q: f32 = clamp(((p - capsule.a).x * axis.x + (p - capsule.a).y * axis.y + (p - capsule.a).z * axis.z) / (axis.x * axis.x + axis.y * axis.y + axis.z * axis.z), 0, 1)
            d: geo.vec3 = p - (capsule.a + axis * q)
            testing.expect(t, abs(math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z) - 0.5) < 1e-3, "a corner off the surface")
        }
    }
    nav.SinkClear(&sink)
    SinkAddSphere(&sink, geo.Sphere{centre = {5, 1, 5}, radius = 1}, 12)
    testing.expect(t, sink.count > 50)
}

@(test)
test_a_level_of_primitives_bakes_with_a_walkable_ground :: proc(t: ^testing.T) {
    // a 40 x 20 ground, a wall of two boxes with a gap, a turned box, a pillar sphere and a capsule post
    boxes: [2]geo.Box = {{{19, 0, 0}, {21, 3, 8}}, {{19, 0, 12}, {21, 3, 20}}}
    turned: [1]geo.Obb = {geo.ObbFromBox(geo.Box{{8, 0, 8}, {10, 2, 10}})}
    spheres: [1]geo.Sphere = {{centre = {30, 1, 10}, radius = 1}}
    capsules: [1]geo.Capsule = {{a = {30, 0.5, 4}, b = {30, 2.5, 4}, radius = 0.5}}
    data: ShapeSourceData = {boxes = boxes[:], obbs = turned[:], spheres = spheres[:], capsules = capsules[:], has_ground = true, ground_low = {0, 0}, ground_high = {40, 20}}
    source: nav.Source = ShapeSource(&data)
    testing.expect_value(t, source.bounds.min.x, f32(0))
    testing.expect_value(t, source.bounds.max.x, f32(40))
    config: nav.BakeConfig = nav.BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.region_min_size = 1
    storage: nav.NavMeshStorage = nav.NavMeshStorageMake(20000, 100000, 20000)
    defer nav.NavMeshStorageFree(storage)
    mesh: nav.NavMesh
    nav.NavMeshInit(&mesh, storage)
    scratch: []byte = make([]byte, 16 * 1024 * 1024)
    defer delete(scratch)
    pool: []geo.Triangle = make([]geo.Triangle, 4000)
    defer delete(pool)
    testing.expect_value(t, nav.NavMeshBakeSource(&mesh, config, source, source.bounds, pool, nil, scratch), nav.BakeError.NONE)
    paths: nav.PathStorage = nav.PathStorageMake(mesh.polygon_count)
    defer nav.PathStorageFree(paths)
    out: [32][3]f32
    result: nav.PathResult = nav.NavMeshPath(&mesh, &paths, {5, 0, 3}, {35, 0, 3}, out[:])
    testing.expect_value(t, result.status, nav.PathStatus.FOUND)
    testing.expect(t, result.length > 31, "through the gap, not through the wall")
    // the ground under a solid is not floor (the underside of the solid shuts it), the top of a solid is a walkable island at its own height: every vertex at
    // ground level lies outside the footprints
    for i in 0 ..< mesh.vertex_count {
        v: [3]f32 = mesh.vertices[i]
        if v.y > 0.5 {
            continue
        }
        testing.expectf(t, !(v.x > 19.6 && v.x < 20.4 && (v.z < 7.5 || v.z > 12.5)), "a ground vertex in the wall %v", v)
        testing.expectf(t, !(abs(v.x - 30) < 0.7 && abs(v.z - 10) < 0.7), "a ground vertex in the pillar %v", v)
        testing.expectf(t, !(v.x > 8.3 && v.x < 9.7 && v.z > 8.3 && v.z < 9.7), "a ground vertex under the turned box %v", v)
    }
    for i in 0 ..< result.count {
        testing.expect(t, out[i].y < 0.5, "a path point up on a solid")
    }
    // a point inside the pillar is moved out to the ground round it, not into a pocket under it
    point: nav.ClosestPoint = nav.NavMeshClosestPoint(&mesh, {30, 0, 10})
    testing.expect(t, point.polygon != nav.NONE && abs(point.point.x - 30) + abs(point.point.z - 10) > 1)
}
