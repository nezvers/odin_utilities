package demo_common

import geo "../../geometry3d"
import mesh "../../mesh3d"

// The tree both demos bake: a trunk and three crown blobs, one flat color a part
tree_triangles: [2048]geo.Triangle
tree_colors: [2048][3]u8

// Fills `tree_triangles` and `tree_colors`, returns the triangle count
treeBuild :: proc() -> int {
    buffer: mesh.Buffer = mesh.BufferMake(tree_triangles[:])
    paint :: proc(buffer: ^mesh.Buffer, from: int, color: [3]u8) {
        for i in from ..< buffer.count { tree_colors[i] = color }
    }
    from: int = buffer.count
    mesh.BufferAddCylinder(&buffer, {0, 0, 0}, {0, 3, 0}, 0.35, 8)
    paint(&buffer, from, {110, 76, 48})
    from = buffer.count
    mesh.BufferAddSphere(&buffer, {centre = {0, 4.2, 0}, radius = 2.2}, 10)
    paint(&buffer, from, {50, 140, 60})
    from = buffer.count
    mesh.BufferAddSphere(&buffer, {centre = {1.3, 3.2, 0.6}, radius = 1.5}, 10)
    paint(&buffer, from, {70, 160, 70})
    from = buffer.count
    mesh.BufferAddSphere(&buffer, {centre = {-1.2, 3.6, -0.8}, radius = 1.6}, 10)
    paint(&buffer, from, {40, 120, 55})
    return buffer.count
}
