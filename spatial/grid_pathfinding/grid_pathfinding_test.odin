#+build !js
package astar

import "base:runtime"
import "core:math"
import "core:math/rand"
import "core:mem"
import "core:testing"

// Grid for the tests: '#' is a wall, anything else walks with cost 1.
@(private = "file")
fillCost :: proc(cost: []f32, size: vec2i, rows: []string) {
    for y in 0 ..< size.y {
        for x in 0 ..< size.x {
            cost[x + y * size.x] = 0 if rows[y][x] == '#' else 1
        }
    }
}

@(private = "file")
find :: proc(size: vec2i, rows: []string, from, to: vec2i, eight_way: bool, path: []vec2i) -> (found: []vec2i, ok: bool) {
    cost: []f32 = make([]f32, size.x * size.y)
    defer delete(cost)
    fillCost(cost, size, rows)
    graph: GridGraph
    GridGraphInit(&graph, size, cost, eight_way)
    search: GridSearch
    inited: bool = GridSearchInit(&search, size.x * size.y)
    assert(inited)
    defer GridSearchDestroy(&search)
    length: int
    length, ok = GridPathFind(&search, &graph, from, to, path)
    return path[:length] if ok else nil, ok
}

@(test)
GridNeighboursTest :: proc(t: ^testing.T) {
    size: vec2i = {3, 3}
    cost: [9]f32
    graph: GridGraph
    out: [8]vec2i

    fillCost(cost[:], size, {"...", ".#.", "..."})
    GridGraphInit(&graph, size, cost[:], false)
    testing.expect_value(t, GridNeighbours(&graph, {0, 0}, &out), 2)          // corner
    testing.expect_value(t, GridNeighbours(&graph, {1, 0}, &out), 2)          // next to a wall: the wall is not a neighbour
    testing.expect_value(t, GridNeighbours(&graph, {1, 1}, &out), 0)          // the wall has none

    fillCost(cost[:], size, {"...", "...", "..."})
    testing.expect_value(t, GridNeighbours(&graph, {1, 1}, &out), 4)
    graph.eight_way = true
    testing.expect_value(t, GridNeighbours(&graph, {1, 1}, &out), 8)
    testing.expect_value(t, GridNeighbours(&graph, {0, 0}, &out), 3)

    // a diagonal step between two walls is not allowed
    fillCost(cost[:], size, {".#.", "#..", "..."})
    testing.expect_value(t, GridNeighbours(&graph, {0, 0}, &out), 0)          // walls right and below
    // with one side blocked the diagonal is fine
    fillCost(cost[:], size, {".#.", "...", "..."})
    testing.expect_value(t, GridNeighbours(&graph, {0, 0}, &out), 2)          // down and the diagonal
}

@(test)
GridPathStraightAndAroundTest :: proc(t: ^testing.T) {
    path: [64]vec2i
    open: []string = {".....", ".....", ".....", ".....", "....."}
    found, ok := find({5, 5}, open, {0, 0}, {4, 4}, false, path[:])
    testing.expect(t, ok)
    testing.expect_value(t, len(found), 9)                       // 4 right + 4 down, plus the start
    testing.expect_value(t, found[0], vec2i{0, 0})
    testing.expect_value(t, found[len(found) - 1], vec2i{4, 4})
    for i in 1 ..< len(found) {
        step: vec2i = found[i] - found[i - 1]
        testing.expect_value(t, abs(step.x) + abs(step.y), 1)    // every step is one cell, no diagonals
    }

    walled: []string = {"..#..", "..#..", "..#..", "..#..", "....."}
    around, around_ok := find({5, 5}, walled, {0, 0}, {4, 0}, false, path[:])
    testing.expect(t, around_ok)
    testing.expect_value(t, len(around), 13)                     // down 4, across 4, up 4, plus the start
    for position in around {
        testing.expect(t, walled[position.y][position.x] != '#', "the path never enters a wall")
    }
}

@(test)
GridPathEightWayTakesTheDiagonalTest :: proc(t: ^testing.T) {
    path: [64]vec2i
    open: []string = {".....", ".....", ".....", ".....", "....."}
    found, ok := find({5, 5}, open, {0, 0}, {4, 4}, true, path[:])
    testing.expect(t, ok)
    testing.expect_value(t, len(found), 5)
}

@(test)
GridPathFailsCleanlyTest :: proc(t: ^testing.T) {
    path: [64]vec2i
    sealed: []string = {"..#..", "..#..", "..#..", "..#..", "..#.."}
    _, ok := find({5, 5}, sealed, {0, 0}, {4, 0}, false, path[:])
    testing.expect(t, !ok, "no way through")
    _, into_wall := find({5, 5}, sealed, {0, 0}, {2, 2}, false, path[:])
    testing.expect(t, !into_wall, "a wall is not a destination")
    _, outside := find({5, 5}, sealed, {0, 0}, {9, 9}, false, path[:])
    testing.expect(t, !outside, "outside the grid is not a destination")

    start_wall: []string = {"#....", ".....", ".....", ".....", "....."}
    _, from_wall := find({5, 5}, start_wall, {0, 0}, {4, 4}, false, path[:])
    testing.expect(t, !from_wall, "a wall is not a start")

    open: []string = {".....", ".....", ".....", ".....", "....."}
    same, same_ok := find({5, 5}, open, {2, 2}, {2, 2}, false, path[:])
    testing.expect(t, same_ok)
    testing.expect_value(t, len(same), 1)
}

@(test)
GridPathPrefersCheapCellsTest :: proc(t: ^testing.T) {
    cost: [9]f32 = {1, 10, 1, 1, 10, 1, 1, 1, 1}                 // mud on the direct route over the top and in the middle
    graph: GridGraph
    GridGraphInit(&graph, {3, 3}, cost[:], false)
    search: GridSearchStatic(9)
    GridSearchStaticInit(&search)
    path: [16]vec2i
    length, ok := GridPathFind(&search.search, &graph, {0, 0}, {2, 0}, path[:])
    testing.expect(t, ok)
    for position in path[:length] {
        testing.expect(t, position != vec2i{1, 0} && position != vec2i{1, 1}, "walks around the mud")
    }
    testing.expect_value(t, length, 7)                           // down 2, across 2, up 2, plus the start
    testing.expect_value(t, search.search.path_cost, f32(6))
}

@(test)
GridPathBufferTooSmallTest :: proc(t: ^testing.T) {
    cost: [25]f32
    fillCost(cost[:], {5, 5}, {".....", ".....", ".....", ".....", "....."})
    graph: GridGraph
    GridGraphInit(&graph, {5, 5}, cost[:], false)
    search: GridSearchStatic(25)
    GridSearchStaticInit(&search)
    short: [4]vec2i
    length, ok := GridPathFind(&search.search, &graph, {0, 0}, {4, 4}, short[:])
    testing.expect(t, !ok, "a path that does not fit fails")
    testing.expect_value(t, length, 9)                           // and says how many cells it needs
}

// The costs change between searches (a door opens) with nothing to rebuild, and the same search runs again and again, also over the wrap
// of its stamp.
@(test)
GridPathReusesTheSearchTest :: proc(t: ^testing.T) {
    cost: [25]f32
    fillCost(cost[:], {5, 5}, {"..#..", "..#..", "..#..", "..#..", "..#.."})
    graph: GridGraph
    GridGraphInit(&graph, {5, 5}, cost[:], false)
    search: GridSearchStatic(25)
    GridSearchStaticInit(&search)
    path: [25]vec2i
    _, ok := GridPathFind(&search.search, &graph, {0, 0}, {4, 0}, path[:])
    testing.expect(t, !ok)
    cost[2 + 4 * 5] = 1                                          // a door in the wall
    length: int
    length, ok = GridPathFind(&search.search, &graph, {0, 0}, {4, 0}, path[:])
    testing.expect(t, ok)
    testing.expect_value(t, length, 13)
    search.search.current = max(u32) - 1
    for _ in 0 ..< 4 {
        length, ok = GridPathFind(&search.search, &graph, {0, 0}, {4, 0}, path[:])
        testing.expect(t, ok)
        testing.expect_value(t, length, 13)
    }
    // made again over memory that holds the stamps of the old searches: they must not look current
    GridSearchStaticInit(&search)
    length, ok = GridPathFind(&search.search, &graph, {0, 0}, {4, 0}, path[:])
    testing.expect(t, ok)
    testing.expect_value(t, length, 13)
}

// Checked against plain Dijkstra on random grids: the cost of the path is the cheapest one, in 4 and in 8 ways.
@(test)
GridPathIsCheapestTest :: proc(t: ^testing.T) {
    SIZE :: 12
    state: rand.Default_Random_State
    generator: rand.Generator = rand.default_random_generator(&state)
    rand.reset(7, generator)
    context.random_generator = generator
    for round in 0 ..< 200 {
        cost: [SIZE * SIZE]f32
        for i in 0 ..< len(cost) {
            roll: f32 = rand.float32()
            cost[i] = 0 if roll < 0.25 else 1 + f32(int(roll * 8) % 4)
        }
        eight: bool = round % 2 == 1
        graph: GridGraph
        GridGraphInit(&graph, {SIZE, SIZE}, cost[:], eight)
        search: GridSearchStatic(SIZE * SIZE)
        GridSearchStaticInit(&search)
        from: vec2i = {rand.int_max(SIZE), rand.int_max(SIZE)}
        to: vec2i = {rand.int_max(SIZE), rand.int_max(SIZE)}
        path: [SIZE * SIZE]vec2i
        length, ok := GridPathFind(&search.search, &graph, from, to, path[:])
        best: f32 = dijkstra(&graph, from, to)
        testing.expectf(t, ok == (best >= 0), "round %d: found %v, reference %v", round, ok, best >= 0)
        if ok && best >= 0 {
            testing.expectf(t, abs(search.search.path_cost - best) < 0.001, "round %d: cost %v, cheapest %v", round, search.search.path_cost, best)
            // the cells of the path are joined by single steps over open cells and add up to the cost
            total: f32
            for i in 1 ..< length {
                step: vec2i = path[i] - path[i - 1]
                testing.expect(t, max(abs(step.x), abs(step.y)) == 1 && (eight || abs(step.x) + abs(step.y) == 1))
                factor: f32 = math.SQRT_TWO if step.x != 0 && step.y != 0 else 1
                total += cost[path[i].x + path[i].y * SIZE] * factor
            }
            testing.expectf(t, abs(total - best) < 0.001, "round %d: the cells add up to %v, not %v", round, total, best)
        }
    }
}

@(private = "file")
dijkstra :: proc(graph: ^GridGraph, from, to: vec2i) -> f32 {
    cells: int = graph.size.x * graph.size.y
    distance: [dynamic]f32 = make([dynamic]f32, cells, context.temp_allocator)
    done: [dynamic]bool = make([dynamic]bool, cells, context.temp_allocator)
    for i in 0 ..< cells {
        distance[i] = -1
    }
    if !GridGraphWalkable(graph, from) || !GridGraphWalkable(graph, to) {
        return -1
    }
    distance[GridGraphIndex(graph, from)] = 0
    out: [8]vec2i
    for {
        best: int = -1
        for i in 0 ..< cells {
            if !done[i] && distance[i] >= 0 && (best < 0 || distance[i] < distance[best]) {
                best = i
            }
        }
        if best < 0 {
            return -1
        }
        done[best] = true
        cell: vec2i = {best % graph.size.x, best / graph.size.x}
        if cell == to {
            return distance[best]
        }
        count: int = GridNeighbours(graph, cell, &out)
        for i in 0 ..< count {
            index: int = GridGraphIndex(graph, out[i])
            step: f32 = graph.cost[index]
            if out[i].x != cell.x && out[i].y != cell.y {
                step *= math.SQRT_TWO
            }
            if distance[index] < 0 || distance[best] + step < distance[index] {
                distance[index] = distance[best] + step
            }
        }
    }
}

@(test)
GridHeuristicTest :: proc(t: ^testing.T) {
    cost: [1]f32 = {1}
    graph: GridGraph
    GridGraphInit(&graph, {1, 1}, cost[:], false)
    testing.expect_value(t, GridHeuristic(&graph, {1, 2}, {4, 6}), f32(7))
    graph.eight_way = true
    testing.expect(t, abs(GridHeuristic(&graph, {1, 2}, {4, 6}) - (7 - 3 * (2 - math.SQRT_TWO))) < 0.0001)
    graph.min_cost = 2
    testing.expect(t, abs(GridHeuristic(&graph, {0, 0}, {3, 0}) - 6) < 0.0001)
}

// The memory rule: a search never allocates (a tracking allocator sees no allocation, no free) and the arrays of `GridSearchInit` all come
// from the allocator that was given.
@(test)
GridSearchAllocatesOnlyInInitTest :: proc(t: ^testing.T) {
    track: mem.Tracking_Allocator
    mem.tracking_allocator_init(&track, context.allocator)
    defer mem.tracking_allocator_destroy(&track)
    allocator: runtime.Allocator = mem.tracking_allocator(&track)

    search: GridSearch
    testing.expect(t, GridSearchInit(&search, 64, allocator))
    testing.expect_value(t, len(track.allocation_map), 6)        // one array each
    cost: [64]f32
    for i in 0 ..< len(cost) {
        cost[i] = 1
    }
    graph: GridGraph
    GridGraphInit(&graph, {8, 8}, cost[:], true)
    before: i64 = track.total_allocation_count
    path: [64]vec2i
    for _ in 0 ..< 20 {
        _, ok := GridPathFind(&search, &graph, {0, 0}, {7, 7}, path[:])
        testing.expect(t, ok)
    }
    testing.expect_value(t, track.total_allocation_count, before)
    GridSearchDestroy(&search, allocator)
    testing.expect_value(t, len(track.allocation_map), 0)
}
