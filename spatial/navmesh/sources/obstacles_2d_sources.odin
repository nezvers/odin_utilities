package navmesh_sources

import nav ".."
import grid2 "../../grid_collision2d"
import qt "../../quadtree"

// Obstacles for `NavMesh2DBake` from the 2D libraries: every collider is a rectangle that the baker cuts out of the floor. A full `Obstacles2D` sets `overflow`.

// The colliders of a `grid_collision2d` map that touch the rectangle (low, high); `handles` is the caller's buffer for the query
GridMap2DObstacles :: proc(grid: ^grid2.GridMap($X, $Y, $N, $C), low, high: [2]f32, handles: []grid2.Handle, obstacles: ^nav.Obstacles2D) {
    count: int = grid2.GridMapQuery(grid, grid2.Rect{low.x, low.y, high.x - low.x, high.y - low.y}, handles)
    if count == len(handles) {
        obstacles.overflow = true
    }
    for i in 0 ..< count {
        collider, ok := grid2.GridMapGet(grid, handles[i])
        if ok {
            nav.Obstacles2DAddRect(obstacles, {collider.rect.x, collider.rect.y}, {collider.rect.x + collider.rect.w, collider.rect.y + collider.rect.h})
        }
    }
}

// The items of a `quadtree` that touch the rectangle; the tree keeps rectangles only, `rect_of` gives the rectangle of an item
QuadtreeObstacles :: proc(tree: ^qt.Quadtree($E, $N, $L), low, high: [2]f32, items: []qt.Item, user: rawptr, rect_of: proc(user: rawptr, item: qt.Item) -> qt.Rect, obstacles: ^nav.Obstacles2D) {
    count: int = qt.QuadtreeQuery(tree, qt.Rect{low.x, low.y, high.x - low.x, high.y - low.y}, items)
    if count == len(items) {
        obstacles.overflow = true
    }
    for i in 0 ..< count {
        r: qt.Rect = rect_of(user, items[i])
        nav.Obstacles2DAddRect(obstacles, {r.x, r.y}, {r.x + r.w, r.y + r.h})
    }
}

// A grid of cells (a tilemap's solid tiles) as rectangles: every run of solid cells in a row is one rectangle. `solid` answers for a column and row; the cell
// (0, 0) has its corner at `origin`. (Runs of consecutive rows are not joined: more obstacles, the same floor.)
SolidCellObstacles :: proc(columns, rows: int, origin: [2]f32, cell: f32, user: rawptr, solid: proc(user: rawptr, column, row: int) -> bool, obstacles: ^nav.Obstacles2D) {
    for row in 0 ..< rows {
        first: int = -1
        for column in 0 ..< columns + 1 {
            on: bool = column < columns && solid(user, column, row)
            if on && first < 0 {
                first = column
            }
            if !on && first >= 0 {
                nav.Obstacles2DAddRect(obstacles, {origin.x + f32(first) * cell, origin.y + f32(row) * cell}, {origin.x + f32(column) * cell, origin.y + f32(row + 1) * cell})
                first = -1
            }
        }
    }
}
