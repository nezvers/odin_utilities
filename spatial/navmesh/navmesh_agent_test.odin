#+build !js
package navmesh

import "core:math"
import "core:testing"

// A wide open floor of 40 x 40 as one quad
openFloor :: proc() -> (NavMeshStorage, NavMesh) {
    storage: NavMeshStorage = NavMeshStorageMake(100, 400, 50)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    addRect(&mesh, 0, 0, 40, 40, 0)
    NavMeshLink(&mesh)
    return storage, mesh
}

@(test)
test_an_agent_walks_an_l_shaped_corridor_to_its_target :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(100, 400, 50)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    addRect(&mesh, 0, 0, 16, 4, 0)
    addRect(&mesh, 16, 0, 20, 4, 0)
    addRect(&mesh, 16, 4, 20, 20, 0)
    NavMeshLink(&mesh)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    buffer: [32]vec3
    agent: Agent = AgentMake(buffer[:])
    AgentSetTarget(&agent, {18, 0, 18})
    position: vec3 = {2, 0, 2}
    steps: int = 0
    for !agent.finished && steps < 1000 {
        next: vec3 = AgentNextPosition(&agent, &mesh, &paths, position)
        v: Vec2 = AgentVelocity(position, next, 4)
        position += {v.x, 0, v.y} * 0.05
        steps += 1
        // the corner is cut by up to the path distance: the funnel path touches the reflex vertex, the agent turns early
        testing.expect(t, NavMeshClosestPoint(&mesh, position).distance_squared < 1.0, "the agent leaves the corridor")
    }
    testing.expect(t, agent.finished, "arrived")
    testing.expect(t, length3(position, {18, 0, 18}) <= 1.2)
    testing.expect_value(t, agent.status, PathStatus.FOUND)
    // 16 m along then 16 m up, about 30 with the corner cut
    testing.expect(t, f32(steps) * 0.2 > 24 && f32(steps) * 0.2 < 32, "the walk is about as long as the path")
}

@(test)
test_an_agent_pushed_off_its_path_asks_again :: proc(t: ^testing.T) {
    storage, mesh := openFloor()
    defer NavMeshStorageFree(storage)
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    buffer: [8]vec3
    agent: Agent = AgentMake(buffer[:])
    agent.path_max_distance = 3
    AgentSetTarget(&agent, {38, 0, 2})
    AgentNextPosition(&agent, &mesh, &paths, {2, 0, 2})
    testing.expect_value(t, agent.path_count, 2)
    // thrown 20 m sideways: farther than the maximum from the leg
    next: vec3 = AgentNextPosition(&agent, &mesh, &paths, {2, 0, 22})
    testing.expect(t, length3(agent.path[0], {2, 0, 22}) < 0.01, "the new path starts where the agent is")
    testing.expect(t, next.x > 30, "and leads to the target")
    // a new target is searched at once
    AgentSetTarget(&agent, {2, 0, 38})
    next = AgentNextPosition(&agent, &mesh, &paths, {2, 0, 22})
    testing.expect(t, next.z > 30)
    AgentClearTarget(&agent)
    testing.expect(t, AgentNextPosition(&agent, &mesh, &paths, {2, 0, 22}) == vec3{2, 0, 22})
}

// A crowd: every agent walks to its goal with the safe velocity; gives the deepest overlap seen and how many arrived
simulate :: proc(agents: []AvoidAgent, goals: []Vec2, steps: int) -> (worst: f32, arrived: int) {
    storage: AvoidStorage = AvoidStorageMake(16)
    defer AvoidStorageFree(storage)
    dt: f32 = 0.1
    for step in 0 ..< steps {
        for &agent, i in agents {
            to_goal: Vec2 = goals[i] - agent.position
            speed: f32 = min(agent.max_speed, math.sqrt(lengthSquared2(to_goal)) / dt)
            agent.preferred = normalize2(to_goal) * speed
        }
        AvoidanceNudge(agents, u32(step))
        AvoidanceStep(agents, storage, dt)
        for &agent in agents {
            agent.velocity = agent.safe_velocity
            agent.position += agent.velocity * dt
        }
        for a, i in agents {
            for j in i + 1 ..< len(agents) {
                gap: f32 = math.sqrt(lengthSquared2(agents[j].position - a.position)) - (a.radius + agents[j].radius)
                worst = max(worst, -gap)
            }
        }
    }
    for a, i in agents {
        if lengthSquared2(goals[i] - a.position) < 0.3 * 0.3 {
            arrived += 1
        }
    }
    return
}

crowdAgent :: proc(position: Vec2) -> AvoidAgent {
    return AvoidAgent{position = position, radius = 0.5, max_speed = 2, neighbor_distance = 15, max_neighbors = 10, time_horizon = 5, layers = 1, mask = 1}
}

@(test)
test_two_agents_meeting_head_on_pass_each_other :: proc(t: ^testing.T) {
    agents: [2]AvoidAgent = {crowdAgent({0, 0}), crowdAgent({20, 0.05})}
    goals: [2]Vec2 = {{20, 0}, {0, 0}}
    worst, arrived := simulate(agents[:], goals[:], 400)
    testing.expect(t, worst < 0.05, "they did not overlap")
    testing.expect_value(t, arrived, 2)
}

@(test)
test_a_ring_of_agents_crosses_to_the_other_side :: proc(t: ^testing.T) {
    agents: [12]AvoidAgent
    goals: [12]Vec2
    for i in 0 ..< 12 {
        angle: f32 = f32(i) / 12 * 2 * math.PI
        // three ring radii: agents that all reach the middle at the same instant freeze there, as every ORCA crowd does (the avoidance slows them
        // all and none picks a side); arriving in turns is what a real crowd does
        radius: f32 = 8 + 1.1 * f32(i % 3)
        p: Vec2 = {math.cos(angle) * radius, math.sin(angle) * radius}
        agents[i] = crowdAgent(p)
        goals[i] = -p
    }
    worst, arrived := simulate(agents[:], goals[:], 1200)
    testing.expect(t, worst < 0.1, "a crowd through the middle stays apart")
    testing.expect_value(t, arrived, 12)
}

@(test)
test_a_standing_agent_is_walked_round_and_masks_decide_who_avoids :: proc(t: ^testing.T) {
    // the second agent does not move: the first must go round it, taking all the evasion
    agents: [2]AvoidAgent = {crowdAgent({0, 0.01}), crowdAgent({10, 0})}
    agents[1].max_speed = 0
    goals: [2]Vec2 = {{20, 0}, {10, 0}}
    worst, arrived := simulate(agents[:], goals[:], 400)
    testing.expect(t, worst < 0.05, "it does not walk into the one that stands")
    testing.expect_value(t, arrived, 2)
    // with masks that do not meet, agents walk through each other
    a: [2]AvoidAgent = {crowdAgent({0, 0}), crowdAgent({20, 0})}
    a[0].layers, a[0].mask = 1, 2
    a[1].layers, a[1].mask = 4, 8
    goals2: [2]Vec2 = {{20, 0}, {0, 0}}
    worst2, _ := simulate(a[:], goals2[:], 150)
    testing.expect(t, worst2 > 0.9, "without a shared layer they overlap fully")
}

// Walking straight at a wall (and at an obstacle outline) the agent slides along it and never reaches it
@(test)
test_walls_stop_agents_and_let_them_slide :: proc(t: ^testing.T) {
    walls: [8]AvoidWall
    count: int
    ok: bool
    // a wall along x = 10 for z in 0..20, and a square obstacle at (4..6, 4..6) that keeps the radius as margin
    walls[0] = AvoidWall{a = {10, 20}, b = {10, 0}}
    count = 1
    count, ok = AvoidanceWallsFromPolygon([]Vec2{{4, 4}, {6, 4}, {6, 6}, {4, 6}}, 0.5, walls[:], count)
    testing.expect(t, ok)
    storage: AvoidStorage = AvoidStorageMake(4, 4)
    defer AvoidStorageFree(storage)
    storage.walls = walls[:count]
    agents: [2]AvoidAgent
    agents[0] = AvoidAgent{position = {8, 8}, radius = 0.5, max_speed = 3, neighbor_distance = 10, max_neighbors = 4, time_horizon = 1.5, layers = 1, mask = 1}
    agents[1] = AvoidAgent{position = {0, 5}, radius = 0.5, max_speed = 3, neighbor_distance = 10, max_neighbors = 4, time_horizon = 1.5, layers = 2, mask = 0}
    deepest: f32 = 0
    for _ in 0 ..< 300 {
        agents[0].preferred = {3, 1}
        agents[1].preferred = {3, 0}
        AvoidanceStep(agents[:], storage, 1.0 / 30)
        for &agent in agents {
            agent.velocity = agent.safe_velocity
            agent.position += agent.velocity / 30
        }
        deepest = max(deepest, agents[0].position.x)
    }
    // the first reached the wall at x = 10 side and slid up along it
    testing.expect(t, deepest <= 10.01, "crossed the wall")
    testing.expect(t, agents[0].position.y > 12, "did not slide along the wall")
    // the second walked at the obstacle: it stays out of the margin box 3.5..6.5 (its own centre) until it slid round
    inside: bool = agents[1].position.x > 3.5 && agents[1].position.x < 6.5 && agents[1].position.y > 3.5 && agents[1].position.y < 6.5
    testing.expect(t, !inside, "walked into the obstacle")
}

// A follower on a path with a ladder between two floors stops at the ladder's foot, says it is on a joint, and walks on after the landing
@(test)
test_a_follower_crosses_a_joint :: proc(t: ^testing.T) {
    storage: NavMeshStorage = NavMeshStorageMake(200, 800, 100, 0, 8)
    defer NavMeshStorageFree(storage)
    mesh: NavMesh
    NavMeshInit(&mesh, storage)
    addRect(&mesh, 0, 0, 10, 10, 0)
    addRect(&mesh, 20, 0, 30, 10, 0, 4)
    NavMeshLink(&mesh)
    defs: [1]JointDef = {{start = {10, 0, 5}, end = {20, 4, 5}, bidirectional = true, travel_cost = 1, layers = 1}}
    NavMeshLinkJoints(&mesh, defs[:])
    paths: PathStorage = PathStorageMake(mesh.polygon_count)
    defer PathStorageFree(paths)
    buffer: [16]vec3
    agent: Agent = AgentMake(buffer[:])
    AgentSetTarget(&agent, {28, 4, 5})
    position: vec3 = {2, 0, 5}
    jumped: bool = false
    for _ in 0 ..< 400 {
        next: vec3 = AgentNextPosition(&agent, &mesh, &paths, position)
        joint, on_joint := AgentJoint(&agent)
        if on_joint {
            // the game plays the ladder: here the body is simply put on the landing after a few frames
            testing.expect(t, length3(position, joint.from) < 1.01, "the jump starts at the foot")
            jumped = true
            position = joint.to
            continue
        }
        if agent.finished {
            break
        }
        d: vec3 = next - position
        n: f32 = length3(next, position)
        position += d / max(n, 1e-6) * min(0.2, n)
    }
    testing.expect(t, jumped, "the agent reported the joint")
    testing.expect(t, agent.finished, "and walked on to the target")
    testing.expect(t, position.x > 26, "on the upper floor")
}

@(test)
test_the_avoidance_grid_gives_the_answers_of_the_scan :: proc(t: ^testing.T) {
    COUNT :: 400
    agents: [COUNT]AvoidAgent
    seed: u32 = 12345
    next := proc(seed: ^u32) -> f32 {
        seed^ = seed^ * 1664525 + 1013904223
        return f32(seed^ >> 8) / f32(1 << 24)
    }
    for &a in agents {
        a = AvoidAgent{
            position = {next(&seed) * 60, next(&seed) * 60}, radius = 0.4, max_speed = 3, neighbor_distance = 3 + next(&seed) * 5, max_neighbors = 8,
            time_horizon = 1.5, layers = 1, mask = 1,
            preferred = {next(&seed) * 4 - 2, next(&seed) * 4 - 2},
        }
    }
    // equal distances on purpose: a row of agents spaced exactly 1 m
    for i in 0 ..< 20 {
        agents[i].position = {10 + f32(i), 30}
        agents[i].neighbor_distance = 6
    }
    walls: [150]AvoidWall
    for &w in walls {
        a: Vec2 = {next(&seed) * 60, next(&seed) * 60}
        w = AvoidWall{a = a, b = a + Vec2{next(&seed) * 8 - 4, next(&seed) * 8 - 4}, margin = 0.4}
    }
    scan: AvoidStorage = AvoidStorageMake(8, 6)
    defer AvoidStorageFree(scan)
    scan.walls = walls[:]
    fast: AvoidStorage = AvoidStorageMake(8, 6)
    defer AvoidStorageFree(fast)
    fast.walls = walls[:]
    grid: AvoidGrid = AvoidGridMake(4000, COUNT, 4000, len(walls))
    defer AvoidGridFree(grid)
    fast.grid = &grid
    a: [COUNT]AvoidAgent = agents
    b: [COUNT]AvoidAgent = agents
    AvoidanceStep(a[:], scan, 1.0 / 60)
    AvoidanceStep(b[:], fast, 1.0 / 60)
    testing.expect(t, grid.active, "the grid was built")
    for i in 0 ..< COUNT {
        testing.expectf(t, a[i].safe_velocity == b[i].safe_velocity, "agent %d: scan %v grid %v", i, a[i].safe_velocity, b[i].safe_velocity)
    }
    // a grid too small for the scene is not used and the step scans
    tiny: AvoidGrid = AvoidGridMake(4, 2, 2, 1)
    defer AvoidGridFree(tiny)
    fast.grid = &tiny
    c: [COUNT]AvoidAgent = agents
    AvoidanceStep(c[:], fast, 1.0 / 60)
    testing.expect(t, !tiny.active)
    for i in 0 ..< COUNT {
        testing.expect(t, a[i].safe_velocity == c[i].safe_velocity)
    }
}

@(test)
test_agents_on_different_floors_do_not_avoid_each_other_and_walls_have_a_floor :: proc(t: ^testing.T) {
    storage: AvoidStorage = AvoidStorageMake(4, 4)
    defer AvoidStorageFree(storage)
    // head on over the same ground position: on one floor they swerve, on two floors the first keeps its wish
    make_pair :: proc(second_elevation: f32, height: f32) -> [2]AvoidAgent {
        a: [2]AvoidAgent = {crowdAgent({0, 0}), crowdAgent({3, 0.05})}
        a[0].preferred, a[1].preferred = {2, 0}, {-2, 0}
        a[0].velocity, a[1].velocity = a[0].preferred, a[1].preferred
        a[0].height, a[1].height = height, height
        a[1].elevation = second_elevation
        return a
    }
    same: [2]AvoidAgent = make_pair(0, 1.8)
    AvoidanceStep(same[:], storage, 1.0 / 30)
    testing.expect(t, same[0].safe_velocity != same[0].preferred, "one floor: it avoids")
    apart: [2]AvoidAgent = make_pair(4, 1.8)
    AvoidanceStep(apart[:], storage, 1.0 / 30)
    testing.expect_value(t, apart[0].safe_velocity, apart[0].preferred)
    // height 0 is the old planar behaviour whatever the elevation
    planar: [2]AvoidAgent = make_pair(4, 0)
    AvoidanceStep(planar[:], storage, 1.0 / 30)
    testing.expect(t, planar[0].safe_velocity != planar[0].preferred)
    // overlapping heights (a step up of 1 m with bodies 1.8 m tall) still see each other
    near: [2]AvoidAgent = make_pair(1, 1.8)
    AvoidanceStep(near[:], storage, 1.0 / 30)
    testing.expect(t, near[0].safe_velocity != near[0].preferred)

    // a wall of the upper floor is not in the way of an agent on the lower one
    walls: [1]AvoidWall = {{a = {1, 5}, b = {1, -5}, y_low = 3, y_high = 5}}
    storage.walls = walls[:]
    low: AvoidAgent = crowdAgent({0, 0})
    low.preferred, low.velocity, low.height, low.elevation = {2, 0}, {2, 0}, 1.8, 0
    high: AvoidAgent = low
    high.elevation = 4
    one: [1]AvoidAgent = {low}
    AvoidanceStep(one[:], storage, 1.0 / 30)
    testing.expect_value(t, one[0].safe_velocity, Vec2{2, 0})
    one[0] = high
    AvoidanceStep(one[:], storage, 1.0 / 30)
    testing.expect(t, one[0].safe_velocity.x < 2, "the wall of its own floor slows it")
    // an agent without a height sees every wall
    one[0] = low
    one[0].height = 0
    AvoidanceStep(one[:], storage, 1.0 / 30)
    testing.expect(t, one[0].safe_velocity.x < 2)
}

@(test)
test_walls_from_a_mesh_stand_at_the_height_of_their_edge :: proc(t: ^testing.T) {
    storage, mesh := jointMap()
    defer NavMeshStorageFree(storage)
    walls: [16]AvoidWall
    count, ok := AvoidanceWallsFromMesh(&mesh, walls[:], 0.5, 0, 1)
    testing.expect(t, ok)
    testing.expect_value(t, count, 8)
    for wall in walls[:count] {
        testing.expect(t, wall.y_high > wall.y_low)
        // the floors are at 0 and 4
        testing.expect(t, (wall.y_low == -1 && wall.y_high == 1) || (wall.y_low == 3 && wall.y_high == 5))
    }
}
