#+build !js
package navmesh

import "core:testing"

config2D :: proc() -> BakeConfig {
    config: BakeConfig = BakeConfigDefault()
    config.cell_size = 0.25
    config.cell_height = 0.1
    config.agent_radius = 0.5
    config.region_min_size = 1
    return config
}

@(test)
test_a_2d_floor_with_a_wall_gives_a_path_round_it :: proc(t: ^testing.T) {
    obstacles: Obstacles2D = Obstacles2DMake(8)
    defer Obstacles2DFree(obstacles)
    // a wall across the middle with a gap at the top
    testing.expect(t, Obstacles2DAddRect(&obstacles, {19, 4}, {21, 20}))
    storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    scratch: []byte = make([]byte, 16 * 1024 * 1024)
    defer delete(scratch)
    testing.expect_value(t, NavMesh2DBake(&mesh, config2D(), {0, 0}, {40, 20}, &obstacles, scratch), BakeError.NONE)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [32]Vec2f
    buffer: [32]vec3
    result: PathResult = NavMeshPath2D(&mesh, &paths, {5, 10}, {35, 10}, out[:], buffer[:])
    testing.expect_value(t, result.status, PathStatus.FOUND)
    testing.expect(t, result.length > 31, "round the wall through the gap (straight would be 30)")
    // nobody inside the wall or its margin
    for i in 0 ..< result.count {
        testing.expect(t, !(out[i].x > 18.6 && out[i].x < 21.4 && out[i].y > 3.6 && out[i].y < 20), "a path point inside the wall")
    }
    // a point in the wall is moved to the nearest floor
    p, found := NavMeshClosestPoint2D(&mesh, {20, 10})
    testing.expect(t, found && (p.x < 18.6 || p.x > 21.4), "the closest floor lies outside the wall")
    // the follower and the avoidance work on it as on any mesh
    buffer_path: [32]vec3
    agent: Agent = AgentMake(buffer_path[:])
    AgentSetTarget(&agent, {35, 0, 10})
    next: vec3 = AgentNextPosition(&agent, &mesh, &paths, {5, 0, 10})
    testing.expect(t, agent.status == .FOUND && next.x > 5)
}

@(test)
test_a_carved_obstacle_is_cut_after_the_agent_radius :: proc(t: ^testing.T) {
    // the same wall twice: grown by the radius (the floor stops 0.5 m before it) and carved (the floor reaches the wall itself)
    nearest: [2]f32
    for carve in 0 ..< 2 {
        obstacles: Obstacles2D = Obstacles2DMake(4)
        defer Obstacles2DFree(obstacles)
        Obstacles2DAddRect(&obstacles, {19, 0}, {21, 20}, carve == 1)
        storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000)
        defer NavMeshStorageFree(storage)
        mesh: NavMesh
        NavMeshInit(&mesh, storage)
        scratch: []byte = make([]byte, 16 * 1024 * 1024)
        defer delete(scratch)
        testing.expect_value(t, NavMesh2DBake(&mesh, config2D(), {0, 0}, {40, 20}, &obstacles, scratch), BakeError.NONE)
        nearest[carve] = 100
        for i in 0 ..< mesh.vertex_count {
            v: vec3 = mesh.vertices[i]
            if v.x < 20 {
                nearest[carve] = min(nearest[carve], 20 - v.x)
            }
        }
    }
    testing.expect(t, nearest[0] > 1.4 && nearest[0] < 1.6, "grown: the floor ends about 1.5 m from the centre of the wall")
    testing.expect(t, nearest[1] > 0.9 && nearest[1] < 1.1, "carved: the floor ends at the wall")
}

@(test)
test_a_concave_floor_outline_with_a_hole :: proc(t: ^testing.T) {
    // an L shaped floor (30 x 30 with the corner x > 15, y > 15 cut away) and a pillar hole in the lower arm
    obstacles: Obstacles2D = Obstacles2DMake(4)
    defer Obstacles2DFree(obstacles)
    testing.expect(t, Obstacles2DSetFloor(&obstacles, []Vec2f{{0, 0}, {0, 30}, {15, 30}, {15, 15}, {30, 15}, {30, 0}}))
    // the hole is a concave U (six points), not a rectangle
    testing.expect(t, Obstacles2DAddPolygon(&obstacles, []Vec2f{{20, 3}, {20, 9}, {22, 9}, {22, 5}, {26, 5}, {26, 3}}))
    storage: NavMeshStorage = NavMeshStorageMake(20000, 100000, 20000)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    scratch: []byte = make([]byte, 16 * 1024 * 1024)
    defer delete(scratch)
    testing.expect_value(t, NavMesh2DBake(&mesh, config2D(), {0, 0}, {1, 1}, &obstacles, scratch), BakeError.NONE)
    // nothing of the mesh in the cut away corner
    for i in 0 ..< mesh.vertex_count {
        v: vec3 = mesh.vertices[i]
        testing.expect(t, !(v.x > 15.4 && v.z > 15.4), "a vertex in the part outside the outline")
    }
    // the floor outside the outline is not found, the arm is
    p, _ := NavMeshClosestPoint2D(&mesh, {25, 25})
    testing.expect(t, p.x < 15.1 || p.y < 15.1, "the closest floor to a point outside is on the outline side")
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    out: [32]Vec2f
    buffer: [32]vec3
    // from the top of the upright arm round the corner to the end of the other arm
    result: PathResult = NavMeshPath2D(&mesh, &paths, {5, 28}, {28, 3}, out[:], buffer[:])
    testing.expect_value(t, result.status, PathStatus.FOUND)
    // a point inside the concave hole (24, 4) is moved out of it: the nearest floor is more than the agent radius away
    moved, found := NavMeshClosestPoint2D(&mesh, {24, 4})
    d: Vec2f = moved - Vec2f{24, 4}
    testing.expect(t, found && d.x * d.x + d.y * d.y > 0.64, "a point in the hole is moved out of it")
}
