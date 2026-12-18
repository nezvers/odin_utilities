package navmesh_sources

import nav ".."
import geo "../../geometry3d"
import bsp "../../bsp3d"

// A `bsp3d` tree (and so a `csg3d` result, which is built as one) as a navmesh `Source`: the stored triangle pieces that touch the box. The normals are the
// surfaces of the solids (the front is the empty side), which is what the baker reads as floor and wall. `BspSource` walks the pieces once for the extent.

BspSourceData :: struct($S: uint, $N: uint) {
    tree: ^bsp.Bsp3(S, N),
}

BspSource :: proc(data: ^BspSourceData($S, $N), tree: ^bsp.Bsp3(S, N)) -> nav.Source {
    data.tree = tree
    Extent :: struct {
        box: geo.Box,
    }
    extent: Extent = {box = {{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}}
    bsp.BspVisit(tree, {}, &extent, proc(user: rawptr, t: geo.Triangle) {
        extent: ^Extent = cast(^Extent)user
        for p in ([3]geo.vec3{t.a, t.b, t.c}) {
            extent.box.min = {min(extent.box.min.x, p.x), min(extent.box.min.y, p.y), min(extent.box.min.z, p.z)}
            extent.box.max = {max(extent.box.max.x, p.x), max(extent.box.max.y, p.y), max(extent.box.max.z, p.z)}
        }
    })
    return nav.Source{
        user = data, bounds = extent.box,
        collect = proc(user: rawptr, bounds: geo.Box, sink: ^nav.TriangleSink) {
            Visit :: struct {
                bounds: geo.Box,
                sink:   ^nav.TriangleSink,
            }
            visit: Visit = {bounds, sink}
            data: ^BspSourceData(S, N) = cast(^BspSourceData(S, N))user
            bsp.BspVisit(data.tree, {}, &visit, proc(user: rawptr, t: geo.Triangle) {
                visit: ^Visit = cast(^Visit)user
                lo: geo.vec3 = {min(t.a.x, t.b.x, t.c.x), min(t.a.y, t.b.y, t.c.y), min(t.a.z, t.b.z, t.c.z)}
                hi: geo.vec3 = {max(t.a.x, t.b.x, t.c.x), max(t.a.y, t.b.y, t.c.y), max(t.a.z, t.b.z, t.c.z)}
                if BoxesOverlap(visit.bounds, {lo, hi}) {
                    nav.SinkAdd(visit.sink, t)
                }
            })
        },
    }
}
