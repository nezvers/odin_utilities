#+build !js
package demo_common

import "core:mem/virtual"
import impostor_gltf "../glue_gltf"
import models3d "../../../rendering/gltf"
import im ".."
import "core:path/filepath"

// The model the demos bake instead of the generated tree, a file of the shared assets (`-define:TREE_MODEL=` an empty string keeps the generated tree)
TREE_MODEL :: #config(TREE_MODEL, #directory + "../../../assets/gltf/folliage/CommonTree_1.gltf")

tree_arena: virtual.Arena

// Loads TREE_MODEL into `tree_bake`, `tree_materials` and the flat `tree_triangles` / `tree_colors` of the near mesh; returns the triangle count, 0 when there is no model or it does not fit
treeLoadModel :: proc() -> int {
    if len(TREE_MODEL) == 0 { return 0 }
    virtual.arena_destroy(&tree_arena)
    if virtual.arena_init_growing(&tree_arena) != nil { return 0 }
    allocator := virtual.arena_allocator(&tree_arena)
    model, loaded := models3d.ModelLoadGltf(TREE_MODEL, allocator)
    if !loaded { return 0 }
    models3d.ModelUpdateNodes(&model)
    count: int = impostor_gltf.TriangleCount(&model)
    if count == 0 || count > len(tree_bake) || len(model.materials) > len(tree_materials) { return 0 }
    impostor_gltf.Triangles(&model, tree_bake[:count])
    impostor_gltf.Materials(&model, filepath.dir(TREE_MODEL), tree_materials[:len(model.materials)], allocator)
    tree_material_count = len(model.materials)
    for i in 0 ..< count {
        tree_triangles[i] = tree_bake[i].corners
        tree_colors[i] = im.BakeTriangleColor(tree_bake[i], tree_materials[:tree_material_count])
    }
    return count
}
