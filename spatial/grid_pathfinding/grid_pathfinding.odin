package astar

// A* on a grid of cells, 4 or 8 ways. The caller owns every byte: the cost of each cell is a slice of the caller (`GridGraph`), the working
// memory of a search is a `GridSearch` (arrays of one entry per cell, made once, `GridSearchStatic` for a size known at compile time), and the
// path comes out in a slice of the caller. A search allocates nothing and never grows: a path that does not fit the buffer fails.
//
//   cost: [W * H]f32                                          // 0 is solid, anything above is what stepping onto the cell costs
//   graph: GridGraph;  GridGraphInit(&graph, {W, H}, cost[:], eight_way = true)
//   search: GridSearchStatic(W * H);  GridSearchStaticInit(&search)
//   path: [W * H]vec2i
//   length, ok := GridPathFind(&search.search, &graph, from, to, path[:])      // path[:length], start first
//
// Cell index is x + y * width. There are no node objects and no pointers between cells: the neighbours of a cell are worked out from the cost
// array when a search needs them, so a cost may change between two searches (a door opens) with nothing to rebuild. A search only touches the
// cells it reaches: the arrays are not cleared, a stamp says which entries belong to the current search.
//
// Limits: every cost must be at least `min_cost` (1 unless said otherwise, the heuristic uses it, a smaller cost can make a path not the
// cheapest); one search at a time per `GridSearch` (make one per thread); a diagonal step cuts a corner unless both cells beside it are solid
// (the same rule as the old node graph); 2D only; no jump point search, no hierarchical search.

import "base:runtime"
import "core:math"

vec2i :: [2]int

// 0 in `cost` is solid. The cost slice is the caller's and may change between searches.
GridGraph :: struct {
    size: vec2i,
    cost: []f32,                    // size.x * size.y entries, at least
    eight_way: bool,
    min_cost: f32,                  // the lowest cost above 0 that `cost` holds: the heuristic scales with it
}

GridGraphInit :: proc(graph: ^GridGraph, size: vec2i, cost: []f32, eight_way: bool, min_cost: f32 = 1) {
    assert(size.x > 0 && size.y > 0)
    assert(len(cost) >= size.x * size.y)
    assert(min_cost > 0)
    graph^ = {size = size, cost = cost, eight_way = eight_way, min_cost = min_cost}
}

GridGraphIndex :: proc(graph: ^GridGraph, cell: vec2i) -> int {
    return cell.x + cell.y * graph.size.x
}

GridGraphInside :: proc(graph: ^GridGraph, cell: vec2i) -> bool {
    return cell.x >= 0 && cell.y >= 0 && cell.x < graph.size.x && cell.y < graph.size.y
}

// Inside the grid and not solid.
GridGraphWalkable :: proc(graph: ^GridGraph, cell: vec2i) -> bool {
    return GridGraphInside(graph, cell) && graph.cost[GridGraphIndex(graph, cell)] > 0
}

// The cells one step from `cell` (none from a solid cell), in `out`; returns how many. 4 way: left, up, right, down. 8 way adds the
// diagonals, which are left out when both cells beside them are solid. What a search walks, for drawing a graph or for another use.
GridNeighbours :: proc(graph: ^GridGraph, cell: vec2i, out: ^[8]vec2i) -> int {
    if !GridGraphWalkable(graph, cell) {
        return 0
    }
    count: int
    blocked: u8                                 // bit 0 left, 1 up, 2 right, 3 down: inside the grid and solid
    sides: [4]vec2i = {{-1, 0}, {0, -1}, {1, 0}, {0, 1}}
    for side, bit in sides {
        next: vec2i = cell + side
        if !GridGraphInside(graph, next) {
            continue
        }
        if graph.cost[GridGraphIndex(graph, next)] > 0 {
            out[count] = next
            count += 1
        } else {
            blocked |= 1 << u8(bit)
        }
    }
    if !graph.eight_way {
        return count
    }
    // top left, top right, bottom right, bottom left, each beside two of the sides above
    corners: [4]vec2i = {{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}
    masks: [4]u8 = {3, 6, 12, 9}
    for corner, i in corners {
        next: vec2i = cell + corner
        if blocked & masks[i] != masks[i] && GridGraphWalkable(graph, next) {
            out[count] = next
            count += 1
        }
    }
    return count
}

// ------------------------------------------------------------------------------------------------------------------ the search

@(private)
CLOSED :: i32(-2)                               // heap_pos of a cell that was taken from the open list
@(private)
OPEN_NONE :: i32(-1)

// The working memory of searches on a grid of `cells` cells: one entry per cell in each array, plus the open list (a binary heap of cell
// indices, never more entries than cells). Made once (`GridSearchInit`, or `GridSearchStatic`), used for any number of searches.
GridSearch :: struct {
    g: []f32,                                   // cost from the start
    f: []f32,                                   // g + heuristic: the order of the open list
    parent: []i32,                              // the cell the path came from
    heap_pos: []i32,                            // position in `heap`, CLOSED after it was taken out
    stamp: []u32,                               // equal to `current` when the entries above belong to the running search
    heap: []i32,
    heap_count: int,
    current: u32,
    path_cost: f32,                             // cost of the path the last search found
    expanded: int,                              // cells taken from the open list by the last search (a measure of the work)
}

// Allocates the arrays once from `allocator` (an arena: nothing to free, or `GridSearchDestroy`). False when an allocation failed.
GridSearchInit :: proc(search: ^GridSearch, cells: int, allocator: runtime.Allocator = context.allocator) -> bool {
    assert(cells > 0)
    search^ = {}
    search.g = allocSlice(f32, cells, allocator)
    search.f = allocSlice(f32, cells, allocator)
    search.parent = allocSlice(i32, cells, allocator)
    search.heap_pos = allocSlice(i32, cells, allocator)
    search.stamp = allocSlice(u32, cells, allocator)
    search.heap = allocSlice(i32, cells, allocator)
    if len(search.g) == 0 || len(search.f) == 0 || len(search.parent) == 0 || len(search.heap_pos) == 0 || len(search.stamp) == 0 || len(search.heap) == 0 {
        GridSearchDestroy(search, allocator)
        return false
    }
    return true
}

@(private)
allocSlice :: proc($T: typeid, count: int, allocator: runtime.Allocator) -> []T {
    data, _ := make([]T, count, allocator)               // nil when it failed: GridSearchInit looks at all of them
    return data
}

// Gives the arrays back to the allocator they came from (not needed for an arena that is reset, or for a `GridSearchStatic`).
GridSearchDestroy :: proc(search: ^GridSearch, allocator: runtime.Allocator = context.allocator) {
    delete(search.g, allocator)
    delete(search.f, allocator)
    delete(search.parent, allocator)
    delete(search.heap_pos, allocator)
    delete(search.stamp, allocator)
    delete(search.heap, allocator)
    search^ = {}
}

// A search whose memory is part of the struct itself: for a grid size that is known when compiling (a global, a field of the game state).
GridSearchStatic :: struct($CELLS: int) {
    search: GridSearch,
    g: [CELLS]f32,
    f: [CELLS]f32,
    parent: [CELLS]i32,
    heap_pos: [CELLS]i32,
    stamp: [CELLS]u32,
    heap: [CELLS]i32,
}

// Clears the struct and points the search at its arrays. Call it where the struct will stay: a copy of the struct would still point at the original.
GridSearchStaticInit :: proc(static: ^GridSearchStatic($CELLS)) {
    static^ = {}                                // the stamps start at zero again: an old search must not look current
    static.search = {
        g = static.g[:], f = static.f[:], parent = static.parent[:], heap_pos = static.heap_pos[:], stamp = static.stamp[:], heap = static.heap[:],
    }
}

// The cost the heuristic expects at least from `from` to `to`: manhattan, or octile (a diagonal step costs sqrt 2) for 8 way, times the lowest cost.
GridHeuristic :: proc(graph: ^GridGraph, from, to: vec2i) -> f32 {
    dx: f32 = f32(abs(to.x - from.x))
    dy: f32 = f32(abs(to.y - from.y))
    if graph.eight_way {
        return graph.min_cost * (dx + dy + (math.SQRT_TWO - 2) * min(dx, dy))
    }
    return graph.min_cost * (dx + dy)
}

// Open list order: the lower f first, among equals the one that is further along (higher g: fewer cells to look at).
@(private)
heapBefore :: proc(search: ^GridSearch, a, b: i32) -> bool {
    if search.f[a] != search.f[b] {
        return search.f[a] < search.f[b]
    }
    return search.g[a] > search.g[b]
}

@(private)
heapPlace :: proc(search: ^GridSearch, position: int, cell: i32) {
    search.heap[position] = cell
    search.heap_pos[cell] = i32(position)
}

// Puts `cell` in the open list at the end and lets it rise.
@(private)
heapUpFrom :: proc(search: ^GridSearch, position: int, cell: i32) {
    at: int = position
    for at > 0 {
        above: int = (at - 1) / 2
        if !heapBefore(search, cell, search.heap[above]) {
            break
        }
        heapPlace(search, at, search.heap[above])
        at = above
    }
    heapPlace(search, at, cell)
}

@(private)
heapPop :: proc(search: ^GridSearch) -> i32 {
    top: i32 = search.heap[0]
    search.heap_count -= 1
    if search.heap_count > 0 {
        last: i32 = search.heap[search.heap_count]
        at: int
        for {
            child: int = at * 2 + 1
            if child >= search.heap_count {
                break
            }
            if child + 1 < search.heap_count && heapBefore(search, search.heap[child + 1], search.heap[child]) {
                child += 1
            }
            if !heapBefore(search, search.heap[child], last) {
                break
            }
            heapPlace(search, at, search.heap[child])
            at = child
        }
        heapPlace(search, at, last)
    }
    search.heap_pos[top] = CLOSED
    return top
}

// Finds the cheapest path from `from` to `to` and writes its cells, start first, into `path`. Returns how many cells: `path[:length]`.
// ok is false when there is no way (a solid or outside end counts), or when the path has more cells than `path` holds (length then says
// how many it needs). `search.path_cost` holds the cost of the path found. Allocates nothing.
GridPathFind :: proc(search: ^GridSearch, graph: ^GridGraph, from, to: vec2i, path: []vec2i) -> (length: int, ok: bool) {
    cells: int = graph.size.x * graph.size.y
    assert(len(search.g) >= cells && len(search.heap) >= cells, "the search was made for a smaller grid")
    search.path_cost = 0
    search.expanded = 0
    if !GridGraphWalkable(graph, from) || !GridGraphWalkable(graph, to) {
        return
    }
    search.current += 1
    if search.current == 0 {                                     // the stamp wrapped: nothing may look current by accident
        for i in 0 ..< len(search.stamp) {
            search.stamp[i] = 0
        }
        search.current = 1
    }
    search.heap_count = 0
    start: i32 = i32(GridGraphIndex(graph, from))
    target: i32 = i32(GridGraphIndex(graph, to))
    search.stamp[start] = search.current
    search.g[start] = 0
    search.f[start] = GridHeuristic(graph, from, to)
    search.parent[start] = -1
    search.heap_count = 1
    heapPlace(search, 0, start)

    neighbours: [8]vec2i
    for search.heap_count > 0 {
        current: i32 = heapPop(search)
        search.expanded += 1
        if current == target {
            return pathBuild(search, graph, target, path)
        }
        cell: vec2i = {int(current) % graph.size.x, int(current) / graph.size.x}
        count: int = GridNeighbours(graph, cell, &neighbours)
        for i in 0 ..< count {
            next: vec2i = neighbours[i]
            index: i32 = i32(GridGraphIndex(graph, next))
            known: bool = search.stamp[index] == search.current
            if known && search.heap_pos[index] == CLOSED {
                continue
            }
            step: f32 = graph.cost[index]
            if next.x != cell.x && next.y != cell.y {
                step *= math.SQRT_TWO
            }
            tentative: f32 = search.g[current] + step
            if known && tentative >= search.g[index] {
                continue
            }
            search.stamp[index] = search.current
            search.g[index] = tentative
            search.f[index] = tentative + GridHeuristic(graph, next, to)
            search.parent[index] = current
            if known {
                heapUpFrom(search, int(search.heap_pos[index]), index)       // its f only got smaller: it can only rise
            } else {
                search.heap_count += 1
                heapUpFrom(search, search.heap_count - 1, index)
            }
        }
    }
    return
}

@(private)
pathBuild :: proc(search: ^GridSearch, graph: ^GridGraph, target: i32, path: []vec2i) -> (length: int, ok: bool) {
    search.path_cost = search.g[target]
    for cell := target; cell >= 0; cell = search.parent[cell] {
        length += 1
    }
    if length > len(path) {
        return length, false
    }
    at: int = length - 1
    for cell := target; cell >= 0; cell = search.parent[cell] {
        path[at] = {int(cell) % graph.size.x, int(cell) / graph.size.x}
        at -= 1
    }
    return length, true
}
