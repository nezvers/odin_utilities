package navmesh_sources

import nav ".."
import geo "../../geometry3d"
import hm "../../heightmap"

// The heightmap as a navmesh `Source`: the triangles under the box, holes, rims and floors included (what a ray or a capsule meets is what is baked).

HeightmapSource :: proc(map_: ^hm.Heightmap) -> nav.Source {
    return nav.Source{user = map_, bounds = hm.HeightmapBounds(map_), collect = collectHeightmap}
}

collectHeightmap :: proc(user: rawptr, bounds: geo.Box, sink: ^nav.TriangleSink) {
    map_: ^hm.Heightmap = cast(^hm.Heightmap)user
    room: []geo.Triangle = sink.triangles[sink.count:]
    count: int = hm.HeightmapTriangles(map_, bounds, room)
    sink.count += count
    // a full buffer may have stopped the walk: no way to tell a perfect fit from a cut, so a full one counts as overflow
    if count == len(room) {
        sink.overflow = true
    }
}
