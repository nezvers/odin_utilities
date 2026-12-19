package navmesh_sources

import nav ".."
import geo "../../geometry3d"
import bsp "../../bsp2d"

// A `bsp2d` tree as the geometry of a bake: a flat ground over `ground_low`..`ground_high` at y 0 and every wall piece of the tree stood up as a vertical quad
// (from just under the ground to `height`). The baker reads a quad as a wall, so the agent keeps its radius from every piece. The solid inside a closed outline
// is not filled: it is cut off by its own walls, a start point inside it is on an island (use `BspPointSolid` to refuse such a target). 2D y is 3D z.

Bsp2dSourceData :: struct($S: uint, $N: uint) {
    tree:        ^bsp.Bsp2(S, N),
    ground_low:  [2]f32,
    ground_high: [2]f32,
    height:      f32,
}

Bsp2dSource :: proc(data: ^Bsp2dSourceData($S, $N), tree: ^bsp.Bsp2(S, N), ground_low, ground_high: [2]f32, height: f32 = 3) -> nav.Source {
    data.tree, data.ground_low, data.ground_high, data.height = tree, ground_low, ground_high, height
    return nav.Source{
        user = data,
        bounds = geo.Box{{ground_low.x, -0.5, ground_low.y}, {ground_high.x, height, ground_high.y}},
        collect = proc(user: rawptr, query: geo.Box, sink: ^nav.TriangleSink) {
            Visit :: struct {
                bounds: geo.Box,
                sink:   ^nav.TriangleSink,
                height: f32,
            }
            data: ^Bsp2dSourceData(S, N) = cast(^Bsp2dSourceData(S, N))user
            low: [2]f32 = {max(data.ground_low.x, query.min.x), max(data.ground_low.y, query.min.z)}
            high: [2]f32 = {min(data.ground_high.x, query.max.x), min(data.ground_high.y, query.max.z)}
            if low.x < high.x && low.y < high.y && query.min.y <= 0 && query.max.y >= 0 {
                SinkAddGround(sink, low, high, 0)
            }
            visit: Visit = {query, sink, data.height}
            bsp.BspVisit(data.tree, {}, &visit, proc(user: rawptr, w: bsp.Wall) {
                visit: ^Visit = cast(^Visit)user
                lo: geo.vec3 = {min(w.a.x, w.b.x), -0.5, min(w.a.y, w.b.y)}
                hi: geo.vec3 = {max(w.a.x, w.b.x), visit.height, max(w.a.y, w.b.y)}
                if !BoxesOverlap(visit.bounds, {lo, hi}) {
                    return
                }
                a0: geo.vec3 = {w.a.x, -0.5, w.a.y}
                b0: geo.vec3 = {w.b.x, -0.5, w.b.y}
                a1: geo.vec3 = {w.a.x, visit.height, w.a.y}
                b1: geo.vec3 = {w.b.x, visit.height, w.b.y}
                nav.SinkAdd(visit.sink, geo.Triangle{a0, b0, b1})
                nav.SinkAdd(visit.sink, geo.Triangle{a0, b1, a1})
            })
        },
    }
}
