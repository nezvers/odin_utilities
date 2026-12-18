package navmesh_sources

import nav ".."
import geo "../../geometry3d"

// A solid box as the twelve triangles a baker needs (normals outward). Colliders that are boxes (`grid_collision3d`, the boxes of an `octree`) hand their
// geometry over this way. A box that does not fit adds nothing and sets `overflow`.
SinkAddBox :: proc(sink: ^nav.TriangleSink, box: geo.Box) {
    if sink.count + 12 > len(sink.triangles) {
        sink.overflow = true
        return
    }
    lo, hi: geo.vec3 = box.min, box.max
    centre: geo.vec3 = (lo + hi) * 0.5
    c: [8]geo.vec3
    for i in 0 ..< 8 {
        c[i] = {hi.x if i & 1 != 0 else lo.x, hi.y if i & 2 != 0 else lo.y, hi.z if i & 4 != 0 else lo.z}
    }
    // the corners of each face in a ring
    faces: [6][4]int = {{0, 1, 3, 2}, {4, 6, 7, 5}, {0, 4, 5, 1}, {2, 3, 7, 6}, {0, 2, 6, 4}, {1, 5, 7, 3}}
    for face in faces {
        for pair in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
            t: geo.Triangle = {c[face[pair[0]]], c[face[pair[1]]], c[face[pair[2]]]}
            n: geo.vec3 = {
                (t.b.y - t.a.y) * (t.c.z - t.a.z) - (t.b.z - t.a.z) * (t.c.y - t.a.y),
                (t.b.z - t.a.z) * (t.c.x - t.a.x) - (t.b.x - t.a.x) * (t.c.z - t.a.z),
                (t.b.x - t.a.x) * (t.c.y - t.a.y) - (t.b.y - t.a.y) * (t.c.x - t.a.x),
            }
            m: geo.vec3 = (t.a + t.b + t.c) / 3 - centre
            if n.x * m.x + n.y * m.y + n.z * m.z < 0 {
                t.b, t.c = t.c, t.b
            }
            sink.triangles[sink.count] = t
            sink.count += 1
        }
    }
}

BoxesOverlap :: proc(a, b: geo.Box) -> bool {
    return a.min.x <= b.max.x && a.max.x >= b.min.x && a.min.y <= b.max.y && a.max.y >= b.min.y && a.min.z <= b.max.z && a.max.z >= b.min.z
}
