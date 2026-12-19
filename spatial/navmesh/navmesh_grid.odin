package navmesh

import "core:math"

// A uniform grid over the polygons' boxes (seen from above) that makes the two queries that run every frame, `NavMeshClosestPoint` (every path search starts
// with two) and `NavMeshFindPolygon`, look at the polygons near the point only. Without a grid they scan all polygons, which is fine for a few hundred; a
// tiled map of tens of thousands wants one. The caller owns the storage (`NavGridMake`), `NavMeshGridBuild` fills it and hangs it on the mesh; when polygons
// are added or removed afterwards the mesh's `revision` no longer matches, the queries fall back to the scan until the grid is built again.

NavGrid :: struct {
    starts:   []i32, // per cell the first entry of `items`, one more at the end
    items:    []i32, // polygon numbers, a polygon once in every cell its box touches
    origin:   [2]f32,
    cell:     f32,
    columns:  int,
    rows:     int,
    revision: u32,   // of the mesh it was built for
}

NavGridMake :: proc(max_cells, max_items: int, allocator := context.allocator) -> NavGrid {
    return NavGrid{starts = make([]i32, max_cells + 1, allocator), items = make([]i32, max_items, allocator)}
}

NavGridFree :: proc(grid: NavGrid, allocator := context.allocator) {
    delete(grid.starts, allocator)
    delete(grid.items, allocator)
}

// Build the grid for the polygons now in the mesh. `cell` of 0 picks about two polygons' width; a cell size that would need more cells than the storage has is
// made bigger. Gives false when the items do not fit (the mesh then keeps scanning).
NavMeshGridBuild :: proc(mesh: ^NavMesh, grid: ^NavGrid, cell: f32 = 0) -> bool {
    mesh.grid = nil
    if mesh.polygon_count == 0 {
        return false
    }
    lo: [2]f32 = {max(f32), max(f32)}
    hi: [2]f32 = {min(f32), min(f32)}
    for i in 0 ..< mesh.polygon_count {
        poly: Polygon = mesh.polygons[i]
        lo = {min(lo.x, poly.lo.x), min(lo.y, poly.lo.z)}
        hi = {max(hi.x, poly.hi.x), max(hi.y, poly.hi.z)}
    }
    size: [2]f32 = {max(hi.x - lo.x, 1e-3), max(hi.y - lo.y, 1e-3)}
    cell_size: f32 = cell
    if cell_size <= 0 {
        cell_size = 2 * math.sqrt(size.x * size.y / f32(mesh.polygon_count))
    }
    max_cells: int = len(grid.starts) - 1
    for int(math.ceil(size.x / cell_size)) * int(math.ceil(size.y / cell_size)) > max_cells {
        cell_size *= 1.25
    }
    grid.origin = lo
    grid.cell = cell_size
    grid.columns = max(1, int(math.ceil(size.x / cell_size)))
    grid.rows = max(1, int(math.ceil(size.y / cell_size)))
    cells: int = grid.columns * grid.rows
    for i in 0 ..= cells {
        grid.starts[i] = 0
    }
    // count, then prefix sums, then place
    total: int = 0
    for pass in 0 ..< 2 {
        for i in 0 ..< mesh.polygon_count {
            poly: Polygon = mesh.polygons[i]
            c0, c1, r0, r1: int = gridRange(grid, poly)
            for r in r0 ..= r1 {
                for c in c0 ..= c1 {
                    cell_index: int = c + r * grid.columns
                    if pass == 0 {
                        grid.starts[cell_index + 1] += 1
                        total += 1
                    } else {
                        grid.items[grid.starts[cell_index]] = i32(i)
                        grid.starts[cell_index] += 1
                    }
                }
            }
        }
        if pass == 0 {
            if total > len(grid.items) {
                return false
            }
            for i in 1 ..= cells {
                grid.starts[i] += grid.starts[i - 1]
            }
            // `starts` is used as a write cursor in the second pass: move it back afterwards
        }
    }
    for i := cells; i > 0; i -= 1 {
        grid.starts[i] = grid.starts[i - 1]
    }
    grid.starts[0] = 0
    grid.revision = mesh.revision
    mesh.grid = grid
    return true
}

// Bring a grid that the mesh has outgrown up to date (same storage, same cell size): the rebake calls do it after every change, so a game that built a grid once
// keeps the fast queries while it edits its level. A counting sort over the polygons, far cheaper than the bake that made the change. When the items no longer
// fit the mesh keeps scanning (false). Without a grid, or with a current one, nothing happens.
NavMeshGridRefresh :: proc(mesh: ^NavMesh) -> bool {
    grid: ^NavGrid = mesh.grid
    if grid == nil || grid.revision == mesh.revision {
        return grid != nil
    }
    return NavMeshGridBuild(mesh, grid, grid.cell)
}

gridRange :: proc(grid: ^NavGrid, poly: Polygon) -> (c0, c1, r0, r1: int) {
    c0 = clamp(int((poly.lo.x - grid.origin.x) / grid.cell), 0, grid.columns - 1)
    c1 = clamp(int((poly.hi.x - grid.origin.x) / grid.cell), 0, grid.columns - 1)
    r0 = clamp(int((poly.lo.z - grid.origin.y) / grid.cell), 0, grid.rows - 1)
    r1 = clamp(int((poly.hi.z - grid.origin.y) / grid.cell), 0, grid.rows - 1)
    return
}

// The grid when it is current
activeGrid :: proc(mesh: ^NavMesh) -> ^NavGrid {
    if mesh.grid != nil && mesh.grid.revision == mesh.revision {
        return mesh.grid
    }
    return nil
}

// The polygons of one cell
gridCell :: proc(grid: ^NavGrid, column, row: int) -> []i32 {
    if column < 0 || row < 0 || column >= grid.columns || row >= grid.rows {
        return nil
    }
    cell_index: int = column + row * grid.columns
    return grid.items[grid.starts[cell_index]:grid.starts[cell_index + 1]]
}

// The nearest point over the grid: rings of cells round the point's cell, until what is left unvisited is farther than the best found. Cells outside the grid
// count as empty, so a point far outside still ends (the ring count is bounded by the grid's extent plus the point's distance from it).
closestWithGrid :: proc(mesh: ^NavMesh, grid: ^NavGrid, p: vec3, layers: u32) -> ClosestPoint {
    result: ClosestPoint = {polygon = NONE, distance_squared = max(f32)}
    cx: int = int(math.floor((p.x - grid.origin.x) / grid.cell))
    cz: int = int(math.floor((p.z - grid.origin.y) / grid.cell))
    // the farthest ring that can hold a cell of the grid
    last: int = max(abs(cx), abs(cx - grid.columns), abs(cz), abs(cz - grid.rows)) + 1
    for ring in 0 ..= last {
        if result.polygon != NONE {
            // everything in this ring and beyond is at least (ring - 1) cells away from the point (it lies somewhere inside its own cell)
            reach: f32 = f32(ring - 1) * grid.cell
            if reach > 0 && reach * reach >= result.distance_squared {
                break
            }
        }
        for dz in -ring ..= ring {
            step: int = 1 if abs(dz) == ring else max(2 * ring, 1)
            for dx := -ring; dx <= ring; dx += step {
                for i in gridCell(grid, cx + dx, cz + dz) {
                    poly: Polygon = mesh.polygons[i]
                    if !polygonOn(mesh, int(i), layers) || boxDistanceSquared(p, poly.lo, poly.hi) >= result.distance_squared {
                        continue
                    }
                    q, d := polygonClosest(mesh, int(i), p)
                    if d < result.distance_squared {
                        result = ClosestPoint{point = q, polygon = int(i), distance_squared = d}
                    }
                }
            }
        }
    }
    return result
}
