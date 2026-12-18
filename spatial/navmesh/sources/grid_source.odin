package navmesh_sources

import nav ".."
import geo "../../geometry3d"
import grid3 "../../grid_collision3d"

// The colliders of a `grid_collision3d` map as a navmesh `Source`: every collider is a solid box. `handles` is the caller's buffer for one query (the most
// colliders a box can touch); a full one counts as overflow.

GridSourceData :: struct($X: uint, $Y: uint, $Z: uint, $N: uint, $C: uint) {
    grid:    ^grid3.GridMap(X, Y, Z, N, C),
    handles: []grid3.Handle,
}

GridSource :: proc(data: ^GridSourceData($X, $Y, $Z, $N, $C), grid: ^grid3.GridMap(X, Y, Z, N, C), handles: []grid3.Handle) -> nav.Source {
    data.grid = grid
    data.handles = handles
    return nav.Source{
        user = data, bounds = grid3.GridMapBox(grid),
        collect = proc(user: rawptr, bounds: geo.Box, sink: ^nav.TriangleSink) {
            data: ^GridSourceData(X, Y, Z, N, C) = cast(^GridSourceData(X, Y, Z, N, C))user
            count: int = grid3.GridMapQuery(data.grid, bounds, data.handles)
            if count == len(data.handles) {
                sink.overflow = true
            }
            for i in 0 ..< count {
                collider, ok := grid3.GridMapGet(data.grid, data.handles[i])
                if ok {
                    SinkAddBox(sink, collider.box)
                }
            }
        },
    }
}
