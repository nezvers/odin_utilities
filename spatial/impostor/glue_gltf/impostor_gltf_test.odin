#+build !js
package impostor_gltf

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:testing"
import im ".."
import models3d "../../../rendering/gltf"

TREE_DIRECTORY :: #directory + "../../../assets/gltf/folliage"

@(test)
test_a_real_tree_bakes_with_leaf_holes_and_both_colors :: proc(t: ^testing.T) {
    // the models are not in git (assets/gltf/README.md): a fresh clone has none
    if !os.exists(TREE_DIRECTORY + "/CommonTree_1.gltf") {
        fmt.println("SKIPPED: no tree model in assets/gltf/folliage")
        return
    }
    arena: virtual.Arena
    if virtual.arena_init_growing(&arena) != nil { return }
    defer virtual.arena_destroy(&arena)
    allocator := virtual.arena_allocator(&arena)

    model, loaded := models3d.ModelLoadGltf(TREE_DIRECTORY + "/CommonTree_1.gltf", allocator)
    if !loaded {
        testing.expect(t, false, "the tree model did not load")
        return
    }
    models3d.ModelUpdateNodes(&model)
    triangles: []im.BakeTriangle = make([]im.BakeTriangle, TriangleCount(&model), allocator)
    testing.expect_value(t, Triangles(&model, triangles), len(triangles))
    materials: []im.BakeMaterial = make([]im.BakeMaterial, len(model.materials), allocator)
    testing.expect(t, Materials(&model, TREE_DIRECTORY, materials, allocator), "every texture decodes")
    textured: int
    for m in materials { if len(m.pixels) > 0 { textured += 1 } }
    testing.expect(t, textured >= 1, "at least the leaves carry a texture")

    params: im.BakeParams = {grid = im.GridMake(5), texels = 32, samples = 2}
    samples: []im.BakeSample = make([]im.BakeSample, im.BakeSampleCount(params), allocator)
    valid: []u8 = make([]u8, im.BakeTexelCount(params), allocator)
    size: [2]int = im.AtlasSize(params)
    color: []u8 = make([]u8, size.x * size.y * 4, allocator)
    surface: []u8 = make([]u8, size.x * size.y * 4, allocator)
    _, ok := im.BakeTextured(params, triangles, materials, {samples, valid}, color, surface)
    testing.expect(t, ok, "the bake runs")

    // a cut out crown is not a solid blob: in the side view some texels between its extremes are empty and the colors differ (bark and leaves)
    drawn, holes: int
    brightest, darkest: int = 0, 765
    for y in 0 ..< 32 {
        first, last: int = -1, -1
        for x in 0 ..< 32 {
            texel: im.Texel = im.AtlasRead(params, color, surface, 2, (f32(x) + 0.5) / 32, (f32(y) + 0.5) / 32)
            if texel.alpha == 0 { continue }
            drawn += 1
            if first < 0 { first = x }
            last = x
            sum: int = int(texel.color.r) + int(texel.color.g) + int(texel.color.b)
            brightest, darkest = max(brightest, sum), min(darkest, sum)
        }
        for x := max(first, 0); first >= 0 && x <= last; x += 1 {
            texel: im.Texel = im.AtlasRead(params, color, surface, 2, (f32(x) + 0.5) / 32, (f32(y) + 0.5) / 32)
            if texel.alpha == 0 { holes += 1 }
        }
    }
    testing.expect(t, drawn > 100, "the tree covers a good part of the view")
    testing.expect(t, holes >= 3, "the leaf texture cuts holes in the crown")
    testing.expect(t, brightest - darkest > 60, "bark and leaves are not one color")
}
