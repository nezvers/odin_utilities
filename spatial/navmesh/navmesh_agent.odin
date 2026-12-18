package navmesh

import "core:math"

// A path follower with the settings of Godot's NavigationAgent: give it a target, ask `AgentNextPosition` every frame with where the body is, and steer towards
// what it returns. It asks the path again when the target changed or the body is farther than `path_max_distance` from the path (pushed away), advances over
// the path points it has come within `path_desired_distance` of, and is finished within `target_desired_distance` of the last one. The path is kept in the
// caller's buffer: nothing is allocated.

Agent :: struct {
    path:                    []vec3,   // the caller's buffer; the path is `path[:path_count]`
    path_count:              int,
    path_index:              int,      // the point being walked to
    target:                  vec3,
    has_target:              bool,
    needs_path:              bool,
    finished:                bool,
    status:                  PathStatus, // of the last search: PARTIAL means the target could not be reached
    path_desired_distance:   f32,      // Godot's default 1.0
    target_desired_distance: f32,      // 1.0
    path_max_distance:       f32,      // 5.0: farther from the path than this and it is searched again
    layers:                  u32,
    postprocess:             PathPostprocess,
}

AgentMake :: proc(path_buffer: []vec3) -> Agent {
    return Agent{path = path_buffer, path_desired_distance = 1, target_desired_distance = 1, path_max_distance = 5, layers = LAYERS_ALL}
}

AgentSetTarget :: proc(agent: ^Agent, target: vec3) {
    agent.target = target
    agent.has_target = true
    agent.needs_path = true
    agent.finished = false
}

AgentClearTarget :: proc(agent: ^Agent) {
    agent.has_target = false
    agent.path_count = 0
    agent.path_index = 0
    agent.finished = false
}

// How far the body is from the path leg it is on
distanceToPath :: proc(agent: ^Agent, position: vec3) -> f32 {
    if agent.path_count == 0 {
        return 0
    }
    index: int = clamp(agent.path_index, 0, agent.path_count - 1)
    if index == 0 {
        return length3(position, agent.path[0])
    }
    return segmentDistance(position, agent.path[index - 1], agent.path[index])
}

// The point to walk to next, or `position` itself when there is nothing to do (no target, or finished). Searches the path when it has to.
AgentNextPosition :: proc(agent: ^Agent, mesh: ^NavMesh, storage: ^PathStorage, position: vec3) -> vec3 {
    if !agent.has_target {
        return position
    }
    if !agent.needs_path && distanceToPath(agent, position) > agent.path_max_distance {
        agent.needs_path = true
    }
    if agent.needs_path {
        agent.needs_path = false
        result: PathResult = NavMeshPath(mesh, storage, position, agent.target, agent.path, PathQuery{layers = agent.layers, postprocess = agent.postprocess})
        agent.path_count = result.count
        agent.status = result.status
        agent.path_index = 1 if agent.path_count > 1 else 0
        agent.finished = false
    }
    if agent.path_count == 0 {
        return position
    }
    last: int = agent.path_count - 1
    // the points already reached are skipped, the last is not: arriving is the target's distance
    for agent.path_index < last && length3(position, agent.path[agent.path_index]) <= agent.path_desired_distance {
        agent.path_index += 1
    }
    if length3(position, agent.path[last]) <= agent.target_desired_distance {
        agent.finished = true
        return position
    }
    return agent.path[agent.path_index]
}

// The velocity towards `next` at `speed`, in the ground plane (the height is the mesh's business)
AgentVelocity :: proc(position, next: vec3, speed: f32) -> Vec2 {
    d: Vec2 = {next.x - position.x, next.z - position.z}
    return normalize2(d) * speed
}

// The distance left to walk along the path from `position` (Godot's distance_to_target is the straight one; this is the way there)
AgentDistanceLeft :: proc(agent: ^Agent, position: vec3) -> f32 {
    if agent.path_count == 0 {
        return math.INF_F32
    }
    sum: f32 = length3(position, agent.path[agent.path_index])
    for i in agent.path_index + 1 ..< agent.path_count {
        sum += length3(agent.path[i - 1], agent.path[i])
    }
    return sum
}
