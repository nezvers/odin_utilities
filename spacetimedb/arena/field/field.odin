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

// Whether this point is in a wall itself (a coin must not be: nobody could stand there, a coin at the edge is taken from where a player can stand).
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
        return
    }
    steps: [ROWS][COLUMNS]i16
    for row in 0 ..< ROWS { for column in 0 ..< COLUMNS { steps[row][column] = -1 } }
    queue: [ROWS * COLUMNS][2]i8
    head, tail: int
    steps[goal_row][goal_column] = 0
    queue[tail] = {i8(goal_column), i8(goal_row)}
    tail += 1
    free :: proc(column, row: int) -> bool {
        if column < 0 || column >= COLUMNS || row < 0 || row >= ROWS { return false }
        // the whole square is clear (its four corners and its middle), so that any walk from square to square is possible
        left, top: f32 = f32(column) * CELL, f32(row) * CELL
        return !Blocked(left, top) && !Blocked(left + CELL, top) && !Blocked(left, top + CELL) && !Blocked(left + CELL, top + CELL) && !Blocked(left + CELL / 2, top + CELL / 2)
    }
    for head < tail {
        column, row: int = int(queue[head][0]), int(queue[head][1])
        head += 1
        for step_row in -1 ..= 1 {
            for step_column in -1 ..= 1 {
                if step_row == 0 && step_column == 0 { continue }
                next_column, next_row: int = column + step_column, row + step_row
                if !free(next_column, next_row) || steps[next_row][next_column] >= 0 { continue }
                // a diagonal step needs both of its sides free, or the player would clip a corner
                if step_row != 0 && step_column != 0 && (!free(column + step_column, row) || !free(column, row + step_row)) { continue }
                steps[next_row][next_column] = steps[row][column] + 1
                queue[tail] = {i8(next_column), i8(next_row)}
                tail += 1
            }
        }
    }
    best: i16 = steps[here_row][here_column] if steps[here_row][here_column] >= 0 else max(i16)
    for step_row in -1 ..= 1 {
        for step_column in -1 ..= 1 {
            if step_row == 0 && step_column == 0 { continue }
            next_column, next_row: int = here_column + step_column, here_row + step_row
            if !free(next_column, next_row) || steps[next_row][next_column] < 0 || steps[next_row][next_column] >= best { continue }
            if step_row != 0 && step_column != 0 && (!free(here_column + step_column, here_row) || !free(here_column, here_row + step_row)) { continue }
            best = steps[next_row][next_column]
            dx, dy = i8(step_column), i8(step_row)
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
