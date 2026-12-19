package navmesh

import "core:math"

// A uniform grid that makes the two searches of `AvoidanceStep` (the nearest neighbours and the nearest walls of each agent) look at the cells round the agent
// instead of every agent and every wall. The cell is as wide as the largest `neighbor_distance`, so everything an agent can see lies in the 3 x 3 cells round
// it. The grid is built again at the start of every step (a counting sort, linear in agents and wall cells) in the caller's storage, and gives the same answer as
// the scan: both choose by (distance, index), so a tie is decided the same way. When the storage does not hold the scene the step scans.

AvoidGrid :: struct {
    agent_starts: []i32, // per cell the first entry of `agent_items`, one more at the end
    agent_items:  []i32,
    wall_starts:  []i32,
    wall_items:   []i32, // a wall once in every cell its box touches
    seen:         []u32, // per wall: the last agent that took it (a wall in two cells of the block counts once)
    origin:       Vec2,
    cell:         f32,
    columns:      int,
    rows:         int,
    active:       bool,  // built for this step
}

AvoidGridMake :: proc(max_cells, max_agents, max_wall_items, max_walls: int, allocator := context.allocator) -> AvoidGrid {
    return AvoidGrid{
        agent_starts = make([]i32, max_cells + 1, allocator),
        agent_items  = make([]i32, max_agents, allocator),
        wall_starts  = make([]i32, max_cells + 1, allocator),
        wall_items   = make([]i32, max_wall_items, allocator),
        seen         = make([]u32, max_walls, allocator),
    }
}

AvoidGridFree :: proc(grid: AvoidGrid, allocator := context.allocator) {
    delete(grid.agent_starts, allocator)
    delete(grid.agent_items, allocator)
    delete(grid.wall_starts, allocator)
    delete(grid.wall_items, allocator)
    delete(grid.seen, allocator)
}

avoidCellOf :: proc(grid: ^AvoidGrid, p: Vec2) -> (column, row: int) {
    column = clamp(int(math.floor((p.x - grid.origin.x) / grid.cell)), 0, grid.columns - 1)
    row = clamp(int(math.floor((p.y - grid.origin.y) / grid.cell)), 0, grid.rows - 1)
    return
}

// Fill the grid for these agents and walls. False (and `active` unset) when they do not fit the storage: the step then scans.
AvoidGridBuild :: proc(grid: ^AvoidGrid, agents: []AvoidAgent, walls: []AvoidWall) -> bool {
    grid.active = false
    if len(agents) == 0 || len(agents) > len(grid.agent_items) || len(walls) > len(grid.seen) {
        return false
    }
    lo: Vec2 = {max(f32), max(f32)}
    hi: Vec2 = {min(f32), min(f32)}
    cell: f32 = 0
    for agent in agents {
        lo = {min(lo.x, agent.position.x), min(lo.y, agent.position.y)}
        hi = {max(hi.x, agent.position.x), max(hi.y, agent.position.y)}
        cell = max(cell, agent.neighbor_distance)
    }
    for wall in walls {
        for p in ([2]Vec2{wall.a, wall.b}) {
            lo = {min(lo.x, p.x), min(lo.y, p.y)}
            hi = {max(hi.x, p.x), max(hi.y, p.y)}
        }
    }
    if cell <= 0 {
        cell = 1
    }
    max_cells: int = min(len(grid.agent_starts), len(grid.wall_starts)) - 1
    for int(math.ceil((hi.x - lo.x) / cell + 1)) * int(math.ceil((hi.y - lo.y) / cell + 1)) > max_cells {
        cell *= 1.25
    }
    grid.origin, grid.cell = lo, cell
    grid.columns = max(1, int(math.floor((hi.x - lo.x) / cell)) + 1)
    grid.rows = max(1, int(math.floor((hi.y - lo.y) / cell)) + 1)
    cells: int = grid.columns * grid.rows
    for i in 0 ..= cells {
        grid.agent_starts[i], grid.wall_starts[i] = 0, 0
    }
    wall_total: int = 0
    for pass in 0 ..< 2 {
        for agent, i in agents {
            c, r: int = avoidCellOf(grid, agent.position)
            index: int = c + r * grid.columns
            if pass == 0 {
                grid.agent_starts[index + 1] += 1
            } else {
                grid.agent_items[grid.agent_starts[index]] = i32(i)
                grid.agent_starts[index] += 1
            }
        }
        for wall, i in walls {
            c0, r0: int = avoidCellOf(grid, {min(wall.a.x, wall.b.x), min(wall.a.y, wall.b.y)})
            c1, r1: int = avoidCellOf(grid, {max(wall.a.x, wall.b.x), max(wall.a.y, wall.b.y)})
            for r in r0 ..= r1 {
                for c in c0 ..= c1 {
                    index: int = c + r * grid.columns
                    if pass == 0 {
                        grid.wall_starts[index + 1] += 1
                        wall_total += 1
                    } else {
                        grid.wall_items[grid.wall_starts[index]] = i32(i)
                        grid.wall_starts[index] += 1
                    }
                }
            }
        }
        if pass == 0 {
            if wall_total > len(grid.wall_items) {
                return false
            }
            for i in 1 ..= cells {
                grid.agent_starts[i] += grid.agent_starts[i - 1]
                grid.wall_starts[i] += grid.wall_starts[i - 1]
            }
        }
    }
    // the second pass advanced every start to the end of its cell: shift back
    for i := cells; i > 0; i -= 1 {
        grid.agent_starts[i], grid.wall_starts[i] = grid.agent_starts[i - 1], grid.wall_starts[i - 1]
    }
    grid.agent_starts[0], grid.wall_starts[0] = 0, 0
    for i in 0 ..< len(walls) {
        grid.seen[i] = 0
    }
    grid.active = true
    return true
}
