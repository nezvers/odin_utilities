package demo_raylib

import rl "vendor:raylib"
import geo "../../geometry3d"
import demo_common "../demo_common"
import im ".."
import ir "../glue_raylib"
import rr "../../../rendering/glue_raylib"

cards: ir.Cards
trees: ir.Trees
cards_target: rr.RenderTarget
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
    rr.TargetUnload(&cards_target)
}

cardsPixels :: proc(view: demo_common.CardsView, quads: []im.CardQuad, starts: []int, meshes: []im.MeshInstance, width, height: int, background: [4]u8, pixels: []u8) {
    if !rr.TargetFit(&cards_target, width, height) { return }
    rl.BeginTextureMode(cards_target.texture)
    rl.ClearBackground({background.r, background.g, background.b, background.a})
    camera: rl.Camera3D = {position = view.eye, target = view.target, up = {0, 1, 0}, fovy = view.fov_degrees, projection = .PERSPECTIVE}
    rl.BeginMode3D(camera)
    ir.TreesDraw(&trees, meshes, trees_scratch[:], view.eye)
    ir.CardsDraw(&cards, quads, starts, cards_scratch[:], view.eye)
    rl.EndMode3D()
    rl.EndTextureMode()
    rr.TargetRead(&cards_target, pixels)
}
