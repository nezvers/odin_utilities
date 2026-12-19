package navmesh_sources

import nav ".."
import geo "../../geometry3d"
import mesh "../../mesh3d"

// A solid box as the twelve triangles a baker needs (normals outward). Colliders that are boxes (`grid_collision3d`, the boxes of an `octree`) hand their
// geometry over this way. A box that does not fit adds nothing and sets `overflow`.
SinkAddBox :: proc(sink: ^nav.TriangleSink, box: geo.Box) {
    mesh.BufferAddBox(sink, box)
}

BoxesOverlap :: proc(a, b: geo.Box) -> bool {
    return a.min.x <= b.max.x && a.max.x >= b.min.x && a.min.y <= b.max.y && a.max.y >= b.min.y && a.min.z <= b.max.z && a.max.z >= b.min.z
}
