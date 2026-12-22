package demo_common

import geo "../../geometry3d"
import mesh "../../mesh3d"
import im ".."

// The tree both demos bake: a trunk and three crown blobs, one flat color a part
// `-define:TREE_SEGMENTS=32` makes a finer tree (more triangles) to see what the cards save when the mesh is heavy
TREE_SEGMENTS :: #config(TREE_SEGMENTS, 10)

tree_triangles: [16384]geo.Triangle
tree_colors: [16384][3]u8

// The textured source when a model was loaded (the generated tree stays flat colored)
tree_bake: [16384]im.BakeTriangle
tree_materials: [8]im.BakeMaterial
tree_material_count: int
tree_textured: bool

// Bakes the tree that treeBuild made, textured when it came from a model
treeBake :: proc(params: im.BakeParams, count: int, scratch: im.BakeScratch, color_atlas, surface_atlas: []u8) -> (im.Card, bool) {
    if tree_textured { return im.BakeTextured(params, tree_bake[:count], tree_materials[:tree_material_count], scratch, color_atlas, surface_atlas) }
    return im.Bake(params, tree_triangles[:count], tree_colors[:count], scratch, color_atlas, surface_atlas)
}

// Fills `tree_triangles` and `tree_colors` (from the model when there is one, else generated), returns the triangle count
treeBuild :: proc() -> int {
    loaded: int = treeLoadModel()
    tree_textured = loaded > 0
    if tree_textured { return loaded }
    buffer: mesh.Buffer = mesh.BufferMake(tree_triangles[:])
    paint :: proc(buffer: ^mesh.Buffer, from: int, color: [3]u8) {
        for i in from ..< buffer.count { tree_colors[i] = color }
    }
    from: int = buffer.count
    mesh.BufferAddCylinder(&buffer, {0, 0, 0}, {0, 3, 0}, 0.35, 8)
    paint(&buffer, from, {110, 76, 48})
    from = buffer.count
    mesh.BufferAddSphere(&buffer, {centre = {0, 4.2, 0}, radius = 2.2}, TREE_SEGMENTS)
    paint(&buffer, from, {50, 140, 60})
    from = buffer.count
    mesh.BufferAddSphere(&buffer, {centre = {1.3, 3.2, 0.6}, radius = 1.5}, TREE_SEGMENTS)
    paint(&buffer, from, {70, 160, 70})
    from = buffer.count
    mesh.BufferAddSphere(&buffer, {centre = {-1.2, 3.6, -0.8}, radius = 1.6}, TREE_SEGMENTS)
    paint(&buffer, from, {40, 120, 55})
    return buffer.count
}
