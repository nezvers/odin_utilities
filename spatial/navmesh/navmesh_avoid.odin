package navmesh

import "core:math"

// Agent avoidance as Godot's NavigationAgent has it: RVO2 (Optimal Reciprocal Collision Avoidance) in the ground plane. Every agent gives the velocity it wants
// (`preferred`, towards the next path point) and gets back `safe_velocity` that keeps it clear of the others for `time_horizon` seconds; the caller moves the
// body with it (Godot's `velocity_computed`). Godot's 3D server uses the 3D variant of RVO2: this one works in x and z, which is what ground agents need.
// A moving circle that must be avoided but does not avoid (a crate pushed by something, a vehicle) is an agent with `max_speed` 0: the others then take the whole
// share of the evasion. Static walls are not handled here: the mesh keeps agents inside, `NavMeshClosestPoint` puts one back.
//
// Limits: neighbours are found by a linear scan (fine for hundreds of agents), polygon obstacles (`NavigationObstacle` with vertices) are not done.

Vec2 :: [2]f32

AvoidAgent :: struct {
    position:          Vec2,
    velocity:          Vec2,   // the velocity it moves with now
    preferred:         Vec2,   // the velocity it wants, filled by the caller before the step
    radius:            f32,
    max_speed:         f32,    // 0 = it does not move for anybody
    neighbor_distance: f32,    // others farther than this are ignored (Godot: 50 m)
    max_neighbors:     int,    // the nearest this many are considered (Godot: 10)
    time_horizon:      f32,    // seconds of foresight (Godot: 1.0 for agents)
    layers:            u32,    // avoidance_layers: what this agent is, for the others' masks
    mask:              u32,    // avoidance_mask: which layers this agent avoids
    safe_velocity:     Vec2,   // the answer
}

OrcaLine :: struct {
    point, direction: Vec2,
}

// The caller's scratch: room for the lines of one agent (max_neighbors of the biggest agent) twice (the second for the projected lines), and its neighbours
AvoidStorage :: struct {
    lines:      []OrcaLine,
    projected:  []OrcaLine,
    neighbours: []AvoidNeighbour,
}

AvoidNeighbour :: struct {
    distance_squared: f32,
    index:            int,
}

AvoidStorageMake :: proc(max_neighbors: int, allocator := context.allocator) -> AvoidStorage {
    return AvoidStorage{
        lines      = make([]OrcaLine, max_neighbors, allocator),
        projected  = make([]OrcaLine, max_neighbors, allocator),
        neighbours = make([]AvoidNeighbour, max_neighbors, allocator),
    }
}

AvoidStorageFree :: proc(storage: AvoidStorage, allocator := context.allocator) {
    delete(storage.lines, allocator)
    delete(storage.projected, allocator)
    delete(storage.neighbours, allocator)
}

ORCA_EPSILON :: f32(1e-5)

det2 :: proc(a, b: Vec2) -> f32 {
    return a.x * b.y - a.y * b.x
}

dot2 :: proc(a, b: Vec2) -> f32 {
    return a.x * b.x + a.y * b.y
}

lengthSquared2 :: proc(a: Vec2) -> f32 {
    return a.x * a.x + a.y * a.y
}

normalize2 :: proc(a: Vec2) -> Vec2 {
    l: f32 = math.sqrt(lengthSquared2(a))
    if l < 1e-12 {
        return {}
    }
    return a / l
}

// Is the velocity on the allowed side of the line... the first of RVO2's three programs: the best point of line `line_index` that all earlier lines allow
linearProgram1 :: proc(lines: []OrcaLine, line_index: int, radius: f32, optimal: Vec2, direction_only: bool, result: ^Vec2) -> bool {
    line: OrcaLine = lines[line_index]
    dot_product: f32 = dot2(line.point, line.direction)
    discriminant: f32 = dot_product * dot_product + radius * radius - lengthSquared2(line.point)
    if discriminant < 0 {
        return false // the line is out of the speed circle
    }
    root: f32 = math.sqrt(discriminant)
    t_left: f32 = -dot_product - root
    t_right: f32 = -dot_product + root
    for i in 0 ..< line_index {
        denominator: f32 = det2(line.direction, lines[i].direction)
        numerator: f32 = det2(lines[i].direction, line.point - lines[i].point)
        if abs(denominator) <= ORCA_EPSILON {
            if numerator < 0 {
                return false
            }
            continue
        }
        t: f32 = numerator / denominator
        if denominator >= 0 {
            t_right = min(t_right, t)
        } else {
            t_left = max(t_left, t)
        }
        if t_left > t_right {
            return false
        }
    }
    if direction_only {
        if dot2(optimal, line.direction) > 0 {
            result^ = line.point + line.direction * t_right
        } else {
            result^ = line.point + line.direction * t_left
        }
    } else {
        t: f32 = dot2(line.direction, optimal - line.point)
        if t < t_left {
            result^ = line.point + line.direction * t_left
        } else if t > t_right {
            result^ = line.point + line.direction * t_right
        } else {
            result^ = line.point + line.direction * t
        }
    }
    return true
}

// The velocity closest to `optimal` inside the speed circle that every line allows; gives the number of lines when all hold, else the first it failed on
linearProgram2 :: proc(lines: []OrcaLine, radius: f32, optimal: Vec2, direction_only: bool, result: ^Vec2) -> int {
    if direction_only {
        result^ = optimal * radius
    } else if lengthSquared2(optimal) > radius * radius {
        result^ = normalize2(optimal) * radius
    } else {
        result^ = optimal
    }
    for i in 0 ..< len(lines) {
        if det2(lines[i].direction, lines[i].point - result^) > 0 {
            before: Vec2 = result^
            if !linearProgram1(lines, i, radius, optimal, direction_only, result) {
                result^ = before
                return i
            }
        }
    }
    return len(lines)
}

// No velocity satisfies every line: the one that goes least wrong (the largest violation made as small as possible)
linearProgram3 :: proc(lines: []OrcaLine, projected: []OrcaLine, begin_line: int, radius: f32, result: ^Vec2) {
    distance: f32 = 0
    for i in begin_line ..< len(lines) {
        if det2(lines[i].direction, lines[i].point - result^) > distance {
            count: int = 0
            for j in 0 ..< i {
                line: OrcaLine
                determinant: f32 = det2(lines[i].direction, lines[j].direction)
                if abs(determinant) <= ORCA_EPSILON {
                    if dot2(lines[i].direction, lines[j].direction) > 0 {
                        continue
                    }
                    line.point = (lines[i].point + lines[j].point) * 0.5
                } else {
                    line.point = lines[i].point + lines[i].direction * (det2(lines[j].direction, lines[i].point - lines[j].point) / determinant)
                }
                line.direction = normalize2(lines[j].direction - lines[i].direction)
                projected[count] = line
                count += 1
            }
            before: Vec2 = result^
            if linearProgram2(projected[:count], radius, {-lines[i].direction.y, lines[i].direction.x}, true, result) < count {
                result^ = before // only on rounding
            }
            distance = det2(lines[i].direction, lines[i].point - result^)
        }
    }
}

// The ORCA line one neighbour makes for an agent: the half plane of velocities that stay clear of it for the time horizon
orcaLine :: proc(agent, other: AvoidAgent, time_step: f32) -> OrcaLine {
    relative_position: Vec2 = other.position - agent.position
    relative_velocity: Vec2 = agent.velocity - other.velocity
    dist_sq: f32 = lengthSquared2(relative_position)
    combined: f32 = agent.radius + other.radius
    combined_sq: f32 = combined * combined
    line: OrcaLine
    u: Vec2
    if dist_sq > combined_sq {
        inv_horizon: f32 = 1 / agent.time_horizon
        w: Vec2 = relative_velocity - relative_position * inv_horizon
        w_sq: f32 = lengthSquared2(w)
        dot1: f32 = dot2(w, relative_position)
        if dot1 < 0 && dot1 * dot1 > combined_sq * w_sq {
            // the cutoff circle
            w_length: f32 = math.sqrt(w_sq)
            unit_w: Vec2 = w / w_length
            line.direction = {unit_w.y, -unit_w.x}
            u = unit_w * (combined * inv_horizon - w_length)
        } else {
            leg: f32 = math.sqrt(dist_sq - combined_sq)
            if det2(relative_position, w) > 0 {
                line.direction = Vec2{relative_position.x * leg - relative_position.y * combined, relative_position.x * combined + relative_position.y * leg} / dist_sq
            } else {
                line.direction = -Vec2{relative_position.x * leg + relative_position.y * combined, -relative_position.x * combined + relative_position.y * leg} / dist_sq
            }
            u = line.direction * dot2(relative_velocity, line.direction) - relative_velocity
        }
    } else {
        // already touching: get out within one step; a step shorter than a tenth of a second asks for speeds of tens of metres a second that the speed
        // limit makes impossible, and the linear program then gives up on the agent (random play found agents walking through each other at 60 Hz)
        inv_step: f32 = 1 / max(time_step, 0.1)
        w: Vec2 = relative_velocity - relative_position * inv_step
        w_length: f32 = math.sqrt(lengthSquared2(w))
        unit_w: Vec2 = w / max(w_length, 1e-9)
        line.direction = {unit_w.y, -unit_w.x}
        u = unit_w * (combined * inv_step - w_length)
    }
    // two agents share the evasion; one that does not move leaves all of it to this one
    share: f32 = 0.5 if other.max_speed > 0 else 1
    line.point = agent.velocity + u * share
    return line
}

// The safe velocity of every agent for a step of `time_step` seconds (`safe_velocity` is written; positions and velocities are not changed, so the order
// of the agents makes no difference). `storage` must hold the largest `max_neighbors`.
AvoidanceStep :: proc(agents: []AvoidAgent, storage: AvoidStorage, time_step: f32) {
    for &agent, i in agents {
        if agent.max_speed <= 0 {
            agent.safe_velocity = {}
            continue
        }
        limit: int = min(agent.max_neighbors, len(storage.neighbours))
        found: int = 0
        range_sq: f32 = agent.neighbor_distance * agent.neighbor_distance
        for other, j in agents {
            if j == i || agent.mask & other.layers == 0 {
                continue
            }
            d: f32 = lengthSquared2(other.position - agent.position)
            if d >= range_sq {
                continue
            }
            // the nearest `limit` kept in order (insertion into a short sorted list)
            if found < limit {
                found += 1
            } else if d >= storage.neighbours[found - 1].distance_squared {
                continue
            }
            k: int = found - 1
            for k > 0 && storage.neighbours[k - 1].distance_squared > d {
                storage.neighbours[k] = storage.neighbours[k - 1]
                k -= 1
            }
            storage.neighbours[k] = AvoidNeighbour{distance_squared = d, index = j}
        }
        for n in 0 ..< found {
            storage.lines[n] = orcaLine(agent, agents[storage.neighbours[n].index], time_step)
        }
        lines: []OrcaLine = storage.lines[:found]
        result: Vec2
        failed: int = linearProgram2(lines, agent.max_speed, agent.preferred, false, &result)
        if failed < found {
            linearProgram3(lines, storage.projected, failed, agent.max_speed, &result)
        }
        agent.safe_velocity = result
    }
}

// RVO2's cure for perfect symmetry (its own samples do the same): agents that meet exactly head on, or a ring of agents that all aim through the middle, only slow
// down and never choose a side. A tiny deterministic push of the preferred velocity, different for every agent and step, makes them choose. Call it after the
// preferred velocities were set and before `AvoidanceStep`.
AvoidanceNudge :: proc(agents: []AvoidAgent, step: u32) {
    for &agent, i in agents {
        h: u32 = (u32(i) + 1) * 0x9e3779b1 ~ (step + 1) * 0x85ebca6b
        h = (h ~ (h >> 15)) * 0x2c1b3c6d
        h = h ~ (h >> 12)
        angle: f32 = f32(h & 0xffff) / 65535 * 2 * math.PI
        agent.preferred += Vec2{math.cos(angle), math.sin(angle)} * 1e-3
    }
}
