package demo_raylib

import rl "vendor:raylib"
import geo "../../geometry3d"
import demo_common "../demo_common"
import im ".."
import ir "../glue_raylib"

cards: ir.Cards
trees: ir.Trees
cards_target: rl.RenderTexture2D
cards_scratch: [demo_common.CARDS_MAX]rl.Matrix
trees_scratch: [demo_common.MESHES_MAX]rl.Matrix

cardsInstall :: proc() {
    demo_common.cards_drawer = {name = "raylib shader, 3 views blended and lit", init = cardsInit, unload = cardsUnload, pixels = cardsPixels}
}

cardsInit :: proc(params: im.BakeParams, color_atlas, surface_atlas: []u8, triangles: []geo.Triangle, colors: [][3]u8, textured: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool {
    return ir.CardsInit(&cards, params, color_atlas, surface_atlas) && (ir.TreesInitTextured(&trees, textured, materials) if len(textured) > 0 else ir.TreesInit(&trees, triangles, colors))
}

cardsUnload :: proc() {
    ir.CardsUnload(&cards)
    ir.TreesUnload(&trees)
    if cards_target.id != 0 { rl.UnloadRenderTexture(cards_target) }
    cards_target = {}
}

cardsPixels :: proc(view: demo_common.CardsView, quads: []im.CardQuad, starts: []int, meshes: []im.MeshInstance, width, height: int, background: [4]u8, pixels: []u8) {
    if cards_target.id == 0 || int(cards_target.texture.width) != width || int(cards_target.texture.height) != height {
        if cards_target.id != 0 { rl.UnloadRenderTexture(cards_target) }
        cards_target = rl.LoadRenderTexture(i32(width), i32(height))
    }
    rl.BeginTextureMode(cards_target)
    rl.ClearBackground({background.r, background.g, background.b, background.a})
    camera: rl.Camera3D = {position = view.eye, target = view.target, up = {0, 1, 0}, fovy = view.fov_degrees, projection = .PERSPECTIVE}
    rl.BeginMode3D(camera)
    ir.TreesDraw(&trees, meshes, trees_scratch[:], view.eye)
    ir.CardsDraw(&cards, quads, starts, cards_scratch[:], view.eye)
    rl.EndMode3D()
    rl.EndTextureMode()
    image: rl.Image = rl.LoadImageFromTexture(cards_target.texture)
    defer rl.UnloadImage(image)
    source: [^]u8 = cast([^]u8)image.data
    row: int = width * 4
    // a render texture is upside down
    for y in 0 ..< height { copy(pixels[y * row:][:row], source[(height - 1 - y) * row:][:row]) }
}
