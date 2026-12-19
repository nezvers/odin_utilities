package navmesh

import "core:math"

// Agent avoidance as Godot's NavigationAgent has it: RVO2 (Optimal Reciprocal Collision Avoidance) in the ground plane. Every agent gives the velocity it wants
// (`preferred`, towards the next path point) and gets back `safe_velocity` that keeps it clear of the others for `time_horizon` seconds; the caller moves the
// body with it (Godot's `velocity_computed`). Godot's 3D server uses the 3D variant of RVO2: this one works in x and z, which is what ground agents need.
// A moving circle that must be avoided but does not avoid (a crate pushed by something, a vehicle) is an agent with `max_speed` 0: the others then take the whole
// share of the evasion. Static walls are segments in `AvoidStorage.walls` (`AvoidanceWallsFromMesh` takes the border of a mesh, `AvoidanceWallsFromPolygon` an obstacle
// such as Godot's NavigationObstacle vertices): they are hard limits, a wall line is never given up for a neighbour's, so a crowd slides along an edge instead of
// pressing on it.
//
// Flying agents are not served on purpose: they have no surface to follow, so a game moves them by querying its physics (the collision library's sweeps and
// slides) and keeps the navmesh for walkers (decided 2026-12-19; real 3D ORCA is open if that changes).
// Limits: planar (x, z), with a floor filter by `elevation` and `height`; neighbours and walls are found by a linear scan unless `AvoidStorage.grid` is set (`AvoidGridMake`: the cells round an agent only, same answers), walls are solid from both sides.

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
    elevation:         f32,    // the height of its feet; with `height` > 0 it ignores agents and walls that are on another floor (0 = planar, as before)
    height:            f32,    // its extent upward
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
    wall_hits:  []AvoidNeighbour,
    walls:      []AvoidWall, // set by the caller: the filled part of its buffer; the nearest ones of each agent (as many as `max_walls`) count
    grid:       ^AvoidGrid,  // optional: the searches look at the cells round an agent (see navmesh_avoid_grid.odin)
}

// A segment no agent centre may cross. `margin` is the distance the centre keeps from it: 0 for the border of a mesh (Recast already eroded it by the agent
// radius), the agent radius for the outline of an obstacle (a negative margin lets it go a little past).
AvoidWall :: struct {
    a, b:   Vec2,
    margin: f32,
    y_low:  f32, // the heights the wall stands at; y_high <= y_low = every height. Only agents with a `height` look at it.
    y_high: f32,
}

// Agents whose bodies do not share a height (one on each floor) do not see each other; an agent without `height` sees everybody
verticalApart :: proc(a, b: AvoidAgent) -> bool {
    if a.height <= 0 || b.height <= 0 {
        return false
    }
    return a.elevation >= b.elevation + b.height || b.elevation >= a.elevation + a.height
}

wallApart :: proc(agent: AvoidAgent, wall: AvoidWall) -> bool {
    return agent.height > 0 && wall.y_high > wall.y_low && (agent.elevation < wall.y_low || agent.elevation > wall.y_high)
}

AvoidNeighbour :: struct {
    distance_squared: f32,
    index:            int,
}

AvoidStorageMake :: proc(max_neighbors: int, max_walls: int = 0, allocator := context.allocator) -> AvoidStorage {
    return AvoidStorage{
        lines      = make([]OrcaLine, max_neighbors + max_walls, allocator),
        projected  = make([]OrcaLine, max_neighbors + max_walls, allocator),
        neighbours = make([]AvoidNeighbour, max_neighbors, allocator),
        wall_hits  = make([]AvoidNeighbour, max_walls, allocator),
    }
}

AvoidStorageFree :: proc(storage: AvoidStorage, allocator := context.allocator) {
    delete(storage.lines, allocator)
    delete(storage.projected, allocator)
    delete(storage.neighbours, allocator)
    delete(storage.wall_hits, allocator)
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
linearProgram3 :: proc(lines: []OrcaLine, hard: int, projected: []OrcaLine, begin_line: int, radius: f32, result: ^Vec2) {
    distance: f32 = 0
    for i in begin_line ..< len(lines) {
        if det2(lines[i].direction, lines[i].point - result^) > distance {
            // the first `hard` lines (walls) stay as they are in every projection
            copy(projected[:hard], lines[:hard])
            count: int = hard
            for j in hard ..< i {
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

// Keep the nearest `limit` candidates in `list`, ordered by (distance, index): `found` is how many it holds. The index tie break makes the answer the same
// whatever order the candidates come in (a scan, a grid).
keepNearest :: proc(list: []AvoidNeighbour, found: ^int, limit: int, d: f32, index: int) {
    if limit == 0 {
        return
    }
    if found^ < limit {
        found^ += 1
    } else {
        last: AvoidNeighbour = list[found^ - 1]
        if d > last.distance_squared || (d == last.distance_squared && index > last.index) {
            return
        }
    }
    k: int = found^ - 1
    for k > 0 && (list[k - 1].distance_squared > d || (list[k - 1].distance_squared == d && list[k - 1].index > index)) {
        list[k] = list[k - 1]
        k -= 1
    }
    list[k] = AvoidNeighbour{distance_squared = d, index = index}
}

// The nearest walls of an agent within its neighbour distance into storage.wall_hits (sorted by distance), their number. `stamp` (the agent's number + 1) lets the
// grid take a wall that lies in several cells once.
nearestWalls :: proc(agent: AvoidAgent, storage: AvoidStorage, stamp: u32 = 0) -> int {
    limit: int = len(storage.wall_hits)
    found: int = 0
    range_sq: f32 = agent.neighbor_distance * agent.neighbor_distance
    consider := proc(agent: AvoidAgent, storage: AvoidStorage, j: int, range_sq: f32, found: ^int, limit: int) {
        if wallApart(agent, storage.walls[j]) {
            return
        }
        d: f32 = lengthSquared2(wallClosest(storage.walls[j], agent.position) - agent.position)
        if d < range_sq {
            keepNearest(storage.wall_hits, found, limit, d, j)
        }
    }
    grid: ^AvoidGrid = storage.grid
    if grid != nil && grid.active && stamp != 0 {
        c, r: int = avoidCellOf(grid, agent.position)
        for rr in max(r - 1, 0) ..= min(r + 1, grid.rows - 1) {
            for cc in max(c - 1, 0) ..= min(c + 1, grid.columns - 1) {
                index: int = cc + rr * grid.columns
                for item in grid.wall_items[grid.wall_starts[index]:grid.wall_starts[index + 1]] {
                    if grid.seen[item] == stamp {
                        continue
                    }
                    grid.seen[item] = stamp
                    consider(agent, storage, int(item), range_sq, &found, limit)
                }
            }
        }
        return found
    }
    for j in 0 ..< len(storage.walls) {
        consider(agent, storage, j, range_sq, &found, limit)
    }
    return found
}

wallClosest :: proc(wall: AvoidWall, p: Vec2) -> Vec2 {
    ab: Vec2 = wall.b - wall.a
    len_sq: f32 = lengthSquared2(ab)
    t: f32 = 0 if len_sq <= 0 else clamp(dot2(p - wall.a, ab) / len_sq, 0, 1)
    return wall.a + ab * t
}

// The half plane of velocities that do not reach the wall (plus its margin) within the time horizon. On the wall itself the side is the right of a to b, the
// outside of a counter clockwise mesh border.
wallLine :: proc(agent: AvoidAgent, wall: AvoidWall) -> OrcaLine {
    to_wall: Vec2 = wallClosest(wall, agent.position) - agent.position
    dist: f32 = math.sqrt(lengthSquared2(to_wall))
    normal: Vec2
    if dist > 1e-6 {
        normal = to_wall / dist
    } else {
        edge: Vec2 = normalize2(wall.b - wall.a)
        normal = {edge.y, -edge.x}
    }
    // already inside the margin: no movement towards the wall at all
    allowed: f32 = max(dist - wall.margin, 0) / agent.time_horizon
    return OrcaLine{point = normal * allowed, direction = {-normal.y, normal.x}}
}

// The border of the mesh as walls: polygon edges without a neighbour and without a bridge near them (`bridge_margin` is how far a bridge end may lie from the edge).
// `slack` lets the centre go that far past the border: a funnel path runs through the corners of the border, and a hard wall exactly there would stop the agent
// short of its path points. The walls stand at the height of their edge, `vertical_reach` metres up and down (steps and slopes), and only agents that have a
// `height` look at the height: a wall of another floor is not theirs. Gives how many were written; false when `out` was too small (the walls written are valid, the rest is missing).
AvoidanceWallsFromMesh :: proc(mesh: ^NavMesh, out: []AvoidWall, bridge_margin: f32 = 0.5, slack: f32 = 0.5, vertical_reach: f32 = 1.5) -> (count: int, ok: bool) {
    for p in 0 ..< mesh.polygon_count {
        first_bridge: int = bridgesOf(mesh, p)
        bridges: int = bridgeCount(mesh, p, first_bridge)
        for e in 0 ..< int(mesh.polygons[p].count) {
            if NavMeshNeighbour(mesh, p, e) != NONE {
                continue
            }
            a, b: vec3 = NavMeshEdge(mesh, p, e)
            wall: AvoidWall = {a = {a.x, a.z}, b = {b.x, b.z}, margin = -slack, y_low = min(a.y, b.y) - vertical_reach, y_high = max(a.y, b.y) + vertical_reach}
            bridged: bool = false
            for k in first_bridge ..< first_bridge + bridges {
                bridge: Bridge = mesh.bridges[k]
                for end in ([2]vec3{bridge.a, bridge.b}) {
                    c: Vec2 = wallClosest(wall, {end.x, end.z})
                    if lengthSquared2(c - Vec2{end.x, end.z}) <= bridge_margin * bridge_margin {
                        bridged = true
                    }
                }
            }
            if bridged {
                continue
            }
            if count == len(out) {
                return count, false
            }
            out[count] = wall
            count += 1
        }
    }
    return count, true
}

// A closed outline (an obstacle's vertices) as walls, appended to `out` at `count`; give the vertices counter clockwise. Returns the new count and false when
// `out` is full.
AvoidanceWallsFromPolygon :: proc(points: []Vec2, margin: f32, out: []AvoidWall, count: int) -> (new_count: int, ok: bool) {
    new_count = count
    for i in 0 ..< len(points) {
        if new_count == len(out) {
            return new_count, false
        }
        out[new_count] = AvoidWall{a = points[i], b = points[(i + 1) % len(points)], margin = margin}
        new_count += 1
    }
    return new_count, true
}

// The safe velocity of every agent for a step of `time_step` seconds (`safe_velocity` is written; positions and velocities are not changed, so the order
// of the agents makes no difference). `storage` must hold the largest `max_neighbors`.
AvoidanceStep :: proc(agents: []AvoidAgent, storage: AvoidStorage, time_step: f32) {
    if storage.grid != nil {
        AvoidGridBuild(storage.grid, agents, storage.walls)
    }
    for &agent, i in agents {
        if agent.max_speed <= 0 {
            agent.safe_velocity = {}
            continue
        }
        limit: int = min(agent.max_neighbors, len(storage.neighbours))
        found: int = 0
        range_sq: f32 = agent.neighbor_distance * agent.neighbor_distance
        grid: ^AvoidGrid = storage.grid
        if grid != nil && grid.active {
            c, r: int = avoidCellOf(grid, agent.position)
            for rr in max(r - 1, 0) ..= min(r + 1, grid.rows - 1) {
                for cc in max(c - 1, 0) ..= min(c + 1, grid.columns - 1) {
                    index: int = cc + rr * grid.columns
                    for item in grid.agent_items[grid.agent_starts[index]:grid.agent_starts[index + 1]] {
                        j: int = int(item)
                        if j == i || agent.mask & agents[j].layers == 0 || verticalApart(agent, agents[j]) {
                            continue
                        }
                        d: f32 = lengthSquared2(agents[j].position - agent.position)
                        if d < range_sq {
                            keepNearest(storage.neighbours, &found, limit, d, j)
                        }
                    }
                }
            }
        } else {
            for other, j in agents {
                if j == i || agent.mask & other.layers == 0 || verticalApart(agent, other) {
                    continue
                }
                d: f32 = lengthSquared2(other.position - agent.position)
                if d < range_sq {
                    keepNearest(storage.neighbours, &found, limit, d, j)
                }
            }
        }
        wall_count: int = nearestWalls(agent, storage, u32(i + 1))
        for n in 0 ..< wall_count {
            storage.lines[n] = wallLine(agent, storage.walls[storage.wall_hits[n].index])
        }
        for n in 0 ..< found {
            storage.lines[wall_count + n] = orcaLine(agent, agents[storage.neighbours[n].index], time_step)
        }
        total: int = wall_count + found
        lines: []OrcaLine = storage.lines[:total]
        result: Vec2
        failed: int = linearProgram2(lines, agent.max_speed, agent.preferred, false, &result)
        if failed < total {
            linearProgram3(lines, wall_count, storage.projected, failed, agent.max_speed, &result)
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
