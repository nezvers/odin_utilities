package navmesh

import "core:math"

// A path follower with the settings of Godot's NavigationAgent: give it a target, ask `AgentNextPosition` every frame with where the body is, and steer towards
// what it returns. It asks the path again when the target changed or the body is farther than `path_max_distance` from the path (pushed away), advances over
// the path points it has come within `path_desired_distance` of, and is finished within `target_desired_distance` of the last one. The path is kept in the
// caller's buffer: nothing is allocated.
//
// A path over a joint (`NavMeshLinkJoints`) has the start of the jump and the landing point as consecutive points. When the body has come to the start the agent
// sets `on_joint`: the game plays its jump or ladder (`AgentJoint` says which) and either moves the body to the landing itself and calls `AgentJointDone`, or
// walks to the point `AgentNextPosition` keeps returning (the landing); arriving there within `path_desired_distance` ends the joint by itself.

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
    on_joint:                bool,     // the body stands at the start of a joint (a jump, a ladder) and has to cross it: see `AgentJoint`
    joint:                   Joint,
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
    agent.on_joint = false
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
    if agent.on_joint {
        if length3(position, agent.joint.to) > agent.path_desired_distance {
            return agent.joint.to
        }
        AgentJointDone(agent)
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
        agent.on_joint = false
    }
    if agent.path_count == 0 {
        return position
    }
    last: int = agent.path_count - 1
    // the points already reached are skipped, the last is not: arriving is the target's distance
    // the walk stops at a landing: the jump is made by the joint, not by walking over it
    for agent.path_index < last && length3(position, agent.path[agent.path_index]) <= agent.path_desired_distance && !jointLeg(agent, mesh, agent.path_index) {
        agent.path_index += 1
    }
    if joint, is_joint := jointBetween(agent, mesh, agent.path_index); is_joint && agent.path_index > 0 {
        if length3(position, agent.path[agent.path_index - 1]) <= agent.path_desired_distance {
            agent.on_joint = true
            agent.joint = joint
            return joint.to
        }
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

// The joint of the leg that ends at path point `index`, if that leg is one: the path writes a joint's `from` and `to` as consecutive points
jointBetween :: proc(agent: ^Agent, mesh: ^NavMesh, index: int) -> (joint: Joint, is_joint: bool) {
    if index < 1 || index >= agent.path_count {
        return {}, false
    }
    a, b: vec3 = agent.path[index - 1], agent.path[index]
    for k in 0 ..< mesh.joint_count {
        if mesh.joints[k].from == a && mesh.joints[k].to == b {
            return mesh.joints[k], true
        }
    }
    return {}, false
}

jointLeg :: proc(agent: ^Agent, mesh: ^NavMesh, index: int) -> bool {
    _, is_joint := jointBetween(agent, mesh, index)
    return is_joint
}

// The joint the body has to cross now (the game plays its jump from `from` to `to`; `enter_cost`, `travel_cost` and `layers` come along), false when the agent walks
AgentJoint :: proc(agent: ^Agent) -> (joint: Joint, on_joint: bool) {
    return agent.joint, agent.on_joint
}

// The game finished the crossing (the body is at the landing): the walk goes on after the landing point. Called by `AgentNextPosition` itself when the body
// came within `path_desired_distance` of the landing.
AgentJointDone :: proc(agent: ^Agent) {
    if !agent.on_joint {
        return
    }
    agent.on_joint = false
    if agent.path_index < agent.path_count - 1 {
        agent.path_index += 1
    }
}
