package demo_karl2d

import k2 "../../../karl2d"
import geo "../../geometry3d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import im ".."
import ik "../glue_karl2d"

cards: ik.Cards
trees: ik.Trees
cards_target: k2.Render_Texture
cards_size: [2]int
cards_scratch: [demo_common.CARDS_MAX]k2.R3d_Instance
trees_scratch: [demo_common.MESHES_MAX]k2.R3d_Instance

cardsInstall :: proc() {
    demo_common.cards_drawer = {name = "Karl2D 3D layer, 3 views blended and lit", init = cardsInit, unload = cardsUnload, pixels = cardsPixels}
}

cardsInit :: proc(params: im.BakeParams, color_atlas, surface_atlas: []u8, triangles: []geo.Triangle, colors: [][3]u8, textured: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    ensure(kit_karl2d.R3dStart())
    return ik.CardsInit(&cards, params, color_atlas, surface_atlas) && (ik.TreesInitTextured(&trees, textured, materials) if len(textured) > 0 else ik.TreesInit(&trees, triangles, colors))
}

cardsUnload :: proc() {
    ik.CardsUnload(&cards)
    ik.TreesUnload(&trees)
    if cards_target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(cards_target) }
    cards_target = {}
}

cardsPixels :: proc(view: demo_common.CardsView, quads: []im.CardQuad, starts: []int, meshes: []im.MeshInstance, width, height: int, background: [4]u8, pixels: []u8) {
    if cards_target.render_target == k2.RENDER_TARGET_NONE || cards_size != {width, height} {
        if cards_target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(cards_target) }
        cards_target = k2.create_render_texture(width, height)
        cards_size = {width, height}
    }
    k2.set_render_texture(cards_target)
    k2.clear({background.r, background.g, background.b, background.a})
    camera: k2.R3d_Camera = {position = view.eye, target = view.target, up = {0, 1, 0}, fov_y_degrees = view.fov_degrees, near = view.near, far = view.far}
    environment: k2.R3d_Environment = k2.r3d_environment_default()
    environment.fog_density = 0
    environment.sun_direction = {0.3995, 0.7990, 0.4494}
    environment.sun_color = {1, 1, 1}
    environment.ambient_sky, environment.ambient_ground = {}, {}
    k2.r3d_begin_scene(camera, environment)
    ik.TreesDraw(trees, meshes, trees_scratch[:])
    ik.CardsDraw(cards, quads, starts, cards_scratch[:])
    k2.r3d_end_scene()
    read, _, _, ok := k2.r3d_read_pixels(cards_target, context.temp_allocator)
    k2.set_render_texture(nil)
    if ok { copy(pixels[:width * height * 4], read) }
}
