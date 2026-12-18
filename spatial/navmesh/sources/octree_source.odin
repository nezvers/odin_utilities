package navmesh_sources

import nav ".."
import geo "../../geometry3d"
import octree "../../octree"

// The items of an `octree` as a navmesh `Source`. The tree stores boxes and item numbers only, so `box_of` gives the box of an item (a solid, as for the
// grid); `items` is the caller's buffer for one query, a full one counts as overflow.

OctreeSourceData :: struct($E: uint, $N: uint) {
    tree:   ^octree.Octree(E, N),
    items:  []octree.Item,
    user:   rawptr,
    box_of: proc(user: rawptr, item: octree.Item) -> geo.Box,
}

OctreeSource :: proc(data: ^OctreeSourceData($E, $N), tree: ^octree.Octree(E, N), items: []octree.Item, user: rawptr, box_of: proc(user: rawptr, item: octree.Item) -> geo.Box) -> nav.Source {
    data^ = {tree, items, user, box_of}
    half: geo.vec3 = {tree.half, tree.half, tree.half}
    return nav.Source{
        user = data, bounds = {tree.centre - half, tree.centre + half},
        collect = proc(user: rawptr, bounds: geo.Box, sink: ^nav.TriangleSink) {
            data: ^OctreeSourceData(E, N) = cast(^OctreeSourceData(E, N))user
            count: int = octree.OctreeQueryBox(data.tree, bounds, data.items)
            if count == len(data.items) {
                sink.overflow = true
            }
            for i in 0 ..< count {
                SinkAddBox(sink, data.box_of(data.user, data.items[i]))
            }
        },
    }
}
