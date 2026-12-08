#+build !js
package astar

import "core:testing"

// Grid for the tests: '#' is a wall, anything else walks with cost 1.
@(private="file")
fill_nodes :: proc(nodes: []Node2D, size: vec2i, rows: []string) {
    for y in 0 ..< size.y {
        for x in 0 ..< size.x {
            cost: f32 = 1
            if rows[y][x] == '#' { cost = 0 }
            nodes[x + y * size.x] = {pos = {x, y}, cost = cost}
        }
    }
}

@(test)
test_grid_graph_neighbour_counts :: proc(t: ^testing.T) {
    size: vec2i = {3, 3}
    nodes: [9]Node2D
    buffer: [9 * 8]^Node2D
    fill_nodes(nodes[:], size, {"...", ".#.", "..."})

    graph: GridGraph2D = CreateGridGraph(size, nodes[:], buffer[:])
    testing.expect_value(t, len(nodes[0].neighbours), 2)         // corner
    testing.expect_value(t, len(nodes[1].neighbours), 2)         // edge next to a wall: the wall is not a neighbour
    testing.expect_value(t, len(nodes[4].neighbours), 0)         // the wall has none
    testing.expect_value(t, len(graph.neighbour_buffer), 16)     // 8 walkable cells x 2 neighbours

    open: [9]Node2D
    fill_nodes(open[:], size, {"...", "...", "..."})
    CreateGridGraph(size, open[:], buffer[:])
    testing.expect_value(t, len(open[4].neighbours), 4)          // centre
}

@(test)
test_grid_graph_eight_way_blocks_corner_cutting :: proc(t: ^testing.T) {
    size: vec2i = {3, 3}
    nodes: [9]Node2D
    buffer: [9 * 8]^Node2D
    fill_nodes(nodes[:], size, {"...", "...", "..."})
    CreateGridGraphEuclidian(size, nodes[:], buffer[:])
    testing.expect_value(t, len(nodes[4].neighbours), 8)
    testing.expect_value(t, len(nodes[0].neighbours), 3)

    // a diagonal step between two walls is not allowed
    pinched: [9]Node2D
    fill_nodes(pinched[:], size, {".#.", "#..", "..."})
    CreateGridGraphEuclidian(size, pinched[:], buffer[:])
    testing.expect_value(t, len(pinched[0].neighbours), 0)       // walls right and below, the open diagonal is not reachable

    // with only one side blocked the diagonal is fine
    fill_nodes(pinched[:], size, {".#.", "...", "..."})
    CreateGridGraphEuclidian(size, pinched[:], buffer[:])
    testing.expect_value(t, len(pinched[0].neighbours), 2)       // down and the diagonal
}

@(private="file")
solve :: proc(size: vec2i, rows: []string, from, to: vec2i, eight_way: bool, path: []Position2D) -> (found: []Position2D, ok: bool) {
    nodes := make([]Node2D, size.x * size.y)
    buffer := make([]^Node2D, size.x * size.y * 8)
    map_nodes := make(map[vec2i]^Node2D)
    queue := make([dynamic]^Node2D, 0, size.x * size.y)
    defer { delete(nodes); delete(buffer); delete(map_nodes); delete(queue) }

    fill_nodes(nodes, size, rows)
    graph: GridGraph2D
    if eight_way {
        graph = CreateGridGraphEuclidian(size, nodes, buffer, &map_nodes)
    } else {
        graph = CreateGridGraph(size, nodes, buffer, &map_nodes)
    }
    end, solved := SolveGrid(&graph, from, to, queue)
    if !solved { return }
    return GetPathSlice2D(end, path), true
}

@(test)
test_solve_straight_and_around_walls :: proc(t: ^testing.T) {
    path: [64]Position2D

    open: []string = {".....", ".....", ".....", ".....", "....."}
    found, ok := solve({5, 5}, open, {0, 0}, {4, 4}, false, path[:])
    testing.expect(t, ok)
    testing.expect_value(t, len(found), 9)                       // 4 right + 4 down, plus the start
    testing.expect_value(t, found[0].pos, vec2i{0, 0})
    testing.expect_value(t, found[len(found) - 1].pos, vec2i{4, 4})
    for i in 1 ..< len(found) {
        step: vec2i = found[i].pos - found[i - 1].pos
        testing.expect_value(t, abs(step.x) + abs(step.y), 1)    // every step is one cell, no diagonals
    }

    walled: []string = {"..#..", "..#..", "..#..", "..#..", "....."}
    around, around_ok := solve({5, 5}, walled, {0, 0}, {4, 0}, false, path[:])
    testing.expect(t, around_ok)
    testing.expect_value(t, len(around), 13)                     // down 4, across 4, up 4, plus the start
    for position in around {
        testing.expect(t, walled[position.pos.y][position.pos.x] != '#', "the path never enters a wall")
    }
}

@(test)
test_solve_eight_way_takes_the_diagonal :: proc(t: ^testing.T) {
    path: [64]Position2D
    open: []string = {".....", ".....", ".....", ".....", "....."}
    found, ok := solve({5, 5}, open, {0, 0}, {4, 4}, true, path[:])
    testing.expect(t, ok)
    testing.expect_value(t, len(found), 5)
}

@(test)
test_solve_fails_cleanly :: proc(t: ^testing.T) {
    path: [64]Position2D
    sealed: []string = {"..#..", "..#..", "..#..", "..#..", "..#.."}
    _, ok := solve({5, 5}, sealed, {0, 0}, {4, 0}, false, path[:])
    testing.expect(t, !ok, "no way through")

    _, into_wall := solve({5, 5}, sealed, {0, 0}, {2, 2}, false, path[:])
    testing.expect(t, !into_wall, "a wall is not a destination")

    start_wall: []string = {"#....", ".....", ".....", ".....", "....."}
    _, from_wall := solve({5, 5}, start_wall, {0, 0}, {4, 4}, false, path[:])
    testing.expect(t, !from_wall, "a wall is not a start")

    open: []string = {".....", ".....", ".....", ".....", "....."}
    same, same_ok := solve({5, 5}, open, {2, 2}, {2, 2}, false, path[:])
    testing.expect(t, same_ok)
    testing.expect_value(t, len(same), 1)
}

@(test)
test_solve_prefers_cheap_cells :: proc(t: ^testing.T) {
    size: vec2i = {3, 3}
    nodes: [9]Node2D
    buffer: [9 * 8]^Node2D
    map_nodes := make(map[vec2i]^Node2D)
    queue := make([dynamic]^Node2D, 0, 9)
    defer { delete(map_nodes); delete(queue) }
    fill_nodes(nodes[:], size, {"...", "...", "..."})
    nodes[1].cost = 10                                           // mud on the direct route over the top
    nodes[4].cost = 10                                           // and in the middle
    graph: GridGraph2D = CreateGridGraph(size, nodes[:], buffer[:], &map_nodes)

    end, ok := SolveGrid(&graph, {0, 0}, {2, 0}, queue)
    testing.expect(t, ok)
    path: [16]Position2D
    found: []Position2D = GetPathSlice2D(end, path[:])
    for position in found {
        testing.expect(t, position.pos != vec2i{1, 0} && position.pos != vec2i{1, 1}, "walks around the mud")
    }
    testing.expect_value(t, len(found), 7)                       // down 2, across 2, up 2, plus the start
}

@(test)
test_heuristics_and_connection_set :: proc(t: ^testing.T) {
    from, to: vec2i = {1, 2}, {4, 6}
    testing.expect_value(t, DistanceCost(&from, &to), f32(7))
    testing.expect_value(t, DistanceCostSquared(&from, &to), f32(25))

    size: vec2i = {3, 3}
    nodes: [9]Node2D
    buffer: [9 * 8]^Node2D
    fill_nodes(nodes[:], size, {"...", "...", "..."})
    CreateGridGraph(size, nodes[:], buffer[:])
    connections: ConnectionSet2D = CreateConnectionSet2D(nodes[:])
    defer delete(connections)
    testing.expect_value(t, len(connections), 12)                // each of the 12 edges of a 3x3 grid exactly once
}
