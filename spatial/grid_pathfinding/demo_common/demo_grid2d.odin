#+private file
package demo_common

import astar ".."
import kit "../../../demo_kit"

@(private="package")
demo_grid2d_manhattan: kit.Demo = {
    name = "grid 4 way",
    init = init_manhattan,
    finit = finit,
    update = update,
    draw = draw,
    script = script_manhattan, rules = rules_path,
}

@(private="package")
demo_grid2d_euclidian: kit.Demo = {
    name = "grid 8 way",
    init = init_euclidian,
    finit = finit,
    update = update,
    draw = draw,
    script = script_euclidian, rules = rules_path,
}

vec2i :: astar.vec2i

is_8way: bool
CELL_SIZE :: kit.Vec2{30, 30}
GRID_POSITION :: kit.Vec2{100, 100}
GRID_SIZE :: vec2i{8, 6}
GRID_LEN :: GRID_SIZE.x * GRID_SIZE.y

// Game map values. 0 is solid. Higher value is higher cost
grid_map: [GRID_LEN]f32 = {
    1, 1, 1, 0, 1, 0, 1, 1,
    1, 0, 1, 1, 1, 0, 1, 0,
    0, 1, 1, 0, 0, 0, 1, 1,
    1, 1, 0, 1, 1, 1, 0, 1,
    1, 0, 1, 1, 0, 1, 0, 1,
    1, 1, 1, 1, 1, 1, 1, 1,
}

// Astar grid: the costs above are the graph's, the search keeps its memory in this struct (nothing is allocated)
grid_graph: astar.GridGraph
grid_search: astar.GridSearchStatic(GRID_LEN)
grid_solve_ok: bool
path_buffer: [GRID_LEN]vec2i
path_result: []vec2i
start_cell: vec2i = {0, 1}
target_cell: vec2i = {7, 0}

astar_solve :: proc(from: vec2i, to: vec2i) {
    length: int
    length, grid_solve_ok = astar.GridPathFind(&grid_search.search, &grid_graph, from, to, path_buffer[:])
    path_result = path_buffer[:length] if grid_solve_ok else nil
}

get_cell :: proc(pos: kit.Vec2) -> (cell: vec2i, ok: bool) {
    // Out of bounds check
    if pos.x < GRID_POSITION.x || pos.y < GRID_POSITION.y { return }
    if pos.x >= GRID_POSITION.x + f32(GRID_SIZE.x) * CELL_SIZE.x { return }
    if pos.y >= GRID_POSITION.y + f32(GRID_SIZE.y) * CELL_SIZE.y { return }
    // Convert to cell position
    relative: kit.Vec2 = pos - GRID_POSITION
    cell = {int(relative.x / CELL_SIZE.x), int(relative.y / CELL_SIZE.y)}
    ok = true
    return
}

// the center of a cell on the screen
cell_center :: proc(cell: vec2i) -> kit.Vec2 {
    return GRID_POSITION + CELL_SIZE * 0.5 + {CELL_SIZE.x * f32(cell.x), CELL_SIZE.y * f32(cell.y)}
}

init_manhattan :: proc(ctx: ^kit.Context) {
    is_8way = false
    init(ctx)
}

init_euclidian :: proc(ctx: ^kit.Context) {
    is_8way = true
    init(ctx)
}

init :: proc(ctx: ^kit.Context) {
    start_cell = {0, 1}
    target_cell = {7, 0}
    astar.GridGraphInit(&grid_graph, GRID_SIZE, grid_map[:], is_8way)
    astar.GridSearchStaticInit(&grid_search)
    astar_solve(start_cell, target_cell)
}

finit :: proc(ctx: ^kit.Context) {
}

update :: proc(ctx: ^kit.Context) {
    if ctx.ui_hover { return }
    if kit.MousePressed(&ctx.input, .LEFT) {
        cell, ok := get_cell(ctx.input.mouse_position)
        if ok && cell != start_cell {
            start_cell = cell
            astar_solve(start_cell, target_cell)
        }
    }
    if kit.MousePressed(&ctx.input, .RIGHT) {
        cell, ok := get_cell(ctx.input.mouse_position)
        if ok && cell != target_cell {
            target_cell = cell
            astar_solve(start_cell, target_cell)
        }
    }
}

draw :: proc(ctx: ^kit.Context) {
    for y in 0 ..< GRID_SIZE.y {
        for x in 0 ..< GRID_SIZE.x {
            rect: kit.Rect = {GRID_POSITION.x + CELL_SIZE.x * f32(x), GRID_POSITION.y + CELL_SIZE.y * f32(y), CELL_SIZE.x, CELL_SIZE.y}
            kit.DrawRect(ctx, rect, kit.DARK_GRAY if grid_map[x + y * GRID_SIZE.x] == 0 else kit.GREEN)
        }
    }
    if grid_solve_ok {
        for i in 0 ..< len(path_result) - 1 {
            kit.DrawLine(ctx, cell_center(path_result[i]), cell_center(path_result[i + 1]), 1, kit.GRAY)
        }
    }
    kit.DrawCircleOutline(ctx, cell_center(start_cell), 10, 1, kit.RED)
    kit.DrawCircle(ctx, cell_center(target_cell), 7.5, kit.BLUE)
    kit.DrawText(ctx, "A star on a grid: green cells are open, dark ones are solid.  left click: start (red), right click: target (blue)", {10, 10}, 18, kit.DARK_GRAY)
}

path_valid :: proc(allow_diagonal: bool) -> bool {
    if !grid_solve_ok || len(path_result) < 2 { return false }
    if path_result[0] != start_cell && path_result[len(path_result) - 1] != start_cell { return false }
    for i in 0 ..< len(path_result) - 1 {
        a: vec2i = path_result[i]
        b: vec2i = path_result[i + 1]
        dx: int = abs(a.x - b.x)
        dy: int = abs(a.y - b.y)
        if dx > 1 || dy > 1 { return false }
        if !allow_diagonal && dx + dy != 1 { return false }
        if grid_map[b.x + b.y * GRID_SIZE.x] == 0 { return false }
    }
    return true
}

script_manhattan: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return path_valid(false) }, "a path is found from (0,1) to (7,0) with 4 way steps over open cells"),
    kit.Click(cell_pixel({5, 5}), .RIGHT),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return target_cell == vec2i{5, 5} && path_valid(false) }, "right click moves the target and the path is solved again"),
    kit.Click(cell_pixel({3, 0}), .RIGHT),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return target_cell == vec2i{3, 0} }, "the target can be a solid cell, the demo does not move it"),
    kit.Wait(2),
    kit.Capture("grid_pathfinding_grid2d_manhattan_end"),
    kit.Wait(1),
}

script_euclidian: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return path_valid(true) }, "a path is found with diagonal steps allowed"),
    kit.Click(cell_pixel({6, 5}), .LEFT),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return start_cell == vec2i{6, 5} && path_valid(true) }, "left click moves the start"),
    kit.Wait(2),
    kit.Capture("grid_pathfinding_grid2d_euclidian_end"),
    kit.Wait(1),
}

// a pixel inside of a cell, for a script (a constant expression: the grid is at 100,100 with 30 pixel cells)
cell_pixel :: proc "contextless" (cell: vec2i) -> kit.Vec2 {
    return {100 + 30 * f32(cell.x) + 15, 100 + 30 * f32(cell.y) + 15}
}

// whatever the input is (the script, or random play of demo_kit/tool/random)
rules_path: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        if !grid_solve_ok || len(path_result) < 2 { return true }
        first: vec2i = path_result[0]
        last: vec2i = path_result[len(path_result) - 1]
        if !(first == start_cell && last == target_cell || first == target_cell && last == start_cell) { return false }
        for i in 1 ..< len(path_result) {
            a: vec2i = path_result[i - 1]
            b: vec2i = path_result[i]
            dx: int = abs(a.x - b.x)
            dy: int = abs(a.y - b.y)
            if max(dx, dy) != 1 || !is_8way && dx + dy != 1 { return false }
            // the two ends may be solid: a click puts them anywhere
            if i + 1 < len(path_result) && grid_map[b.x + b.y * GRID_SIZE.x] == 0 { return false }
        }
        return true
    }, "a path joins the start and the target in single steps over open cells"),
}
