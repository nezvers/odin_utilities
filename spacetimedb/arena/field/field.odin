package field

// The shape of the arena that the database and the clients must agree on, in one place: the size of the field, the walls inside it and how a player moves around them.
// The module (`module/`) moves everybody with `Move`, the client (`game/`) predicts its own dot with the same `Move`, so the dot never walks through a wall and is not pulled back.
// No imports: the module is built for freestanding wasm.

WIDTH :: 800.0
HEIGHT :: 600.0
RADIUS :: 14.0              // of a player (what the demo draws): the centre stays this far from a wall

Rect :: struct {
    x, y, w, h: f32,
}

OBSTACLES :: [?]Rect{
    {180, 120, 120, 24},
    {500, 110, 24, 170},
    {200, 400, 170, 24},
    {570, 380, 24, 150},
    {370, 262, 60, 76},
}

// Whether a player whose centre is here would be inside a wall (a wall is as big as it is plus the radius of the player).
Blocked :: proc(x, y: f32) -> bool {
    obstacles := OBSTACLES
    for wall in obstacles {
        if x > wall.x - RADIUS && x < wall.x + wall.w + RADIUS && y > wall.y - RADIUS && y < wall.y + wall.h + RADIUS { return true }
    }
    return false
}

// Whether this point is in a wall itself (the wall without the margin of a player).
InWall :: proc(x, y: f32) -> bool {
    obstacles := OBSTACLES
    for wall in obstacles {
        if x >= wall.x && x <= wall.x + wall.w && y >= wall.y && y <= wall.y + wall.h { return true }
    }
    return false
}

// The centre of the wall that a player at (x, y) touches (within a few units of it), for something that walks around it: it goes the way that leaves the centre behind.
Touching :: proc(x, y: f32) -> (cx: f32, cy: f32, found: bool) {
    obstacles := OBSTACLES
    reach: f32 = RADIUS + 6
    for wall in obstacles {
        if x > wall.x - reach && x < wall.x + wall.w + reach && y > wall.y - reach && y < wall.y + wall.h + reach {
            return wall.x + wall.w / 2, wall.y + wall.h / 2, true
        }
    }
    return
}

CELL :: 20.0
REACH :: 22.0               // a player takes a coin from this far (PICKUP of the module)
GOAL_RADIUS :: REACH + CELL / 2     // a square whose centre is this near the target ends the search: the last steps are straight (a square is 20 wide, a centre may be 10 off)
COLUMNS :: int(WIDTH / CELL)        // 40
ROWS :: int(HEIGHT / CELL)          // 30

// The direction (each -1, 0 or 1) for a player at (x, y) to walk towards the target around the walls, for a bot or a test that goes to a coin: a breadth first search over a grid of CELL
// squares from the target outwards (fixed arrays, no allocation), then the neighbour of the player's cell that is nearest to the target. Straight at the target when it is in the
// neighbouring cell. (0, 0) when the target cannot be reached.
Direction :: proc(x, y, target_x, target_y: f32) -> (dx: i8, dy: i8) {
    cell :: proc(value: f32, count: int) -> int { return clamp(int(value / CELL), 0, count - 1) }
    here_column, here_row: int = cell(x, COLUMNS), cell(y, ROWS)
    goal_column, goal_row: int = cell(target_x, COLUMNS), cell(target_y, ROWS)
    if abs(here_column - goal_column) <= 1 && abs(here_row - goal_row) <= 1 {
        if target_x - x > 4 { dx = 1 } else if target_x - x < -4 { dx = -1 }
        if target_y - y > 4 { dy = 1 } else if target_y - y < -4 { dy = -1 }
        moved_x, moved_y := Move(x, y, f32(dx) * 6, f32(dy) * 6)
        if abs(moved_x - x) + abs(moved_y - y) >= 3 || dx == 0 && dy == 0 { return }
        dx, dy = 0, 0                                   // a wall right there: the search below finds the way round it
    }
    steps: [ROWS][COLUMNS]i16
    for row in 0 ..< ROWS { for column in 0 ..< COLUMNS { steps[row][column] = -1 } }
    queue: [ROWS * COLUMNS][2]i8
    head, tail: int
    // A square is free when its centre is (a player stands at the centre), a step from one square to the next when the real `Move` of CELL units from the centre lands on the next centre:
    // no corner is cut and no wall is crossed, and a coin close to a wall is reachable from the squares beside it (a rule that wanted the whole square clear had no way to such a coin)
    free :: proc(column, row: int) -> bool {
        return column >= 0 && column < COLUMNS && row >= 0 && row < ROWS && !Blocked((f32(column) + 0.5) * CELL, (f32(row) + 0.5) * CELL)
    }
    walkable :: proc(column, row, step_column, step_row: int) -> bool {
        from_x, from_y: f32 = (f32(column) + 0.5) * CELL, (f32(row) + 0.5) * CELL
        to_x, to_y := Move(from_x, from_y, f32(step_column) * CELL, f32(step_row) * CELL)
        return abs(to_x - from_x - f32(step_column) * CELL) < 0.5 && abs(to_y - from_y - f32(step_row) * CELL) < 0.5
    }
    // The goal is every free square near the target (GOAL_RADIUS); the square of the target itself when no free one is that near.
    for row in 0 ..< ROWS {
        for column in 0 ..< COLUMNS {
            centre_x, centre_y: f32 = (f32(column) + 0.5) * CELL, (f32(row) + 0.5) * CELL
            if (centre_x - target_x) * (centre_x - target_x) + (centre_y - target_y) * (centre_y - target_y) > GOAL_RADIUS * GOAL_RADIUS || !free(column, row) { continue }
            steps[row][column] = 0
            queue[tail] = {i8(column), i8(row)}
            tail += 1
        }
    }
    if tail == 0 {
        steps[goal_row][goal_column] = 0
        queue[tail] = {i8(goal_column), i8(goal_row)}
        tail += 1
    }
    for head < tail {
        column, row: int = int(queue[head][0]), int(queue[head][1])
        head += 1
        for step_row in -1 ..= 1 {
            for step_column in -1 ..= 1 {
                if step_row == 0 && step_column == 0 { continue }
                next_column, next_row: int = column + step_column, row + step_row
                if !free(next_column, next_row) || steps[next_row][next_column] >= 0 { continue }
                // the walk goes from the new square towards the goal square: it has to be possible that way
                if !walkable(next_column, next_row, -step_column, -step_row) { continue }
                steps[next_row][next_column] = steps[row][column] + 1
                queue[tail] = {i8(next_column), i8(next_row)}
                tail += 1
            }
        }
    }
    if steps[here_row][here_column] == 0 {
        // in a goal square: the rest is straight at the target (a wall in the way is slid along by Move, and the search below does not apply)
        dx, dy = i8(clamp(int(target_x - x), -1, 1)), i8(clamp(int(target_y - y), -1, 1))
        moved_x, moved_y := Move(x, y, f32(dx) * 6, f32(dy) * 6)
        if abs(moved_x - x) + abs(moved_y - y) >= 3 { return }
        dx, dy = 0, 0
    }
    best: i16 = steps[here_row][here_column] if steps[here_row][here_column] >= 0 else max(i16)
    for step_row in -1 ..= 1 {
        for step_column in -1 ..= 1 {
            if step_row == 0 && step_column == 0 { continue }
            next_column, next_row: int = here_column + step_column, here_row + step_row
            if !free(next_column, next_row) || steps[next_row][next_column] < 0 || steps[next_row][next_column] >= best { continue }
            // the player is not at the centre of its square: the step has to really get somewhere from where it stands
            moved_x, moved_y := Move(x, y, f32(step_column) * 6, f32(step_row) * 6)
            if abs(moved_x - x) + abs(moved_y - y) < 3 { continue }
            best = steps[next_row][next_column]
            dx, dy = i8(step_column), i8(step_row)
        }
    }
    if dx != 0 || dy != 0 { return }
    // Last resort (the player stands in a place where no square step is possible, flush against a wall): of the directions that get anywhere, the one that ends nearest to the target
    nearest: f32 = 1e30
    for step_row in -1 ..= 1 {
        for step_column in -1 ..= 1 {
            if step_row == 0 && step_column == 0 { continue }
            moved_x, moved_y := Move(x, y, f32(step_column) * 6, f32(step_row) * 6)
            if abs(moved_x - x) + abs(moved_y - y) < 3 { continue }
            distance: f32 = (moved_x - target_x) * (moved_x - target_x) + (moved_y - target_y) * (moved_y - target_y)
            if distance < nearest { nearest, dx, dy = distance, i8(step_column), i8(step_row) }
        }
    }
    return
}

ROOM :: 60.0                // a start position leaves this much free space in all four directions

// Whether a player placed here can walk ROOM units every way: a start that is not squeezed against a wall or a corner.
Roomy :: proc(x, y: f32) -> bool {
    if Blocked(x, y) { return false }
    for direction in ([4][2]f32{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) {
        mx, my: f32 = direction[0] * ROOM, direction[1] * ROOM
        reached_x, reached_y := Move(x, y, mx, my)
        if abs(reached_x - x) < ROOM - 1 && abs(reached_y - y) < ROOM - 1 { return false }
    }
    return true
}

MOVE_STEP :: 4.0            // a move is made in steps of at most this many units, so that no wall is jumped over (the thinnest is 24 + 2 * RADIUS)

// Moves a centre by (mx, my), x first then y in every step, so that a player slides along a wall. Stays on the field.
Move :: proc(x, y, mx, my: f32) -> (nx: f32, ny: f32) {
    longest: f32 = max(abs(mx), abs(my))
    steps: int = int(longest / MOVE_STEP) + 1
    sx, sy: f32 = mx / f32(steps), my / f32(steps)
    nx, ny = x, y
    for _ in 0 ..< steps {
        if try: f32 = clamp(nx + sx, 0, WIDTH); !Blocked(try, ny) { nx = try }
        if try: f32 = clamp(ny + sy, 0, HEIGHT); !Blocked(nx, try) { ny = try }
    }
    return
}
