package demo_karl2d

import geo "../../geometry3d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import im ".."
import ik "../glue_karl2d"
import rk "../../../rendering/glue_karl2d"

// The scene demo on the Karl2D fork's 3D layer: rendering's scene drawer, and the plants drawn by this library's glue in its opaque stage
// (the hook runs inside the drawer's scene, so the glue's draws go into its target; the instance scratch is the forest demo's: one demo
// runs at a time)

@(private = "file")
scene_drawer: rk.SceneDrawer
@(private = "file")
scene_cards: ik.Cards
@(private = "file")
scene_trees: ik.Trees
@(private = "file")
scene_frame: demo_common.ImpostorSceneInputs   // what the hook of the frame being drawn draws

sceneInstall :: proc() {
    demo_common.impostor_scene_drawer = {
        name = "Karl2D 3D layer", receives = true, init = sceneInit, unload = sceneUnload, render = sceneRender,
        read = proc(pixels: []u8) -> bool { return rk.TargetRead(&scene_drawer.target, pixels, true) },
    }
}

@(private = "file")
sceneInit :: proc(params: im.BakeParams, color_atlas, surface_atlas: []u8, triangles: []geo.Triangle, colors: [][3]u8, textured: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    if !kit_karl2d.R3dStart() { return false }
    if !ik.CardsInit(&scene_cards, params, color_atlas, surface_atlas) { return false }
    if !(ik.TreesInitTextured(&scene_trees, textured, materials) if len(textured) > 0 else ik.TreesInit(&scene_trees, triangles, colors)) { return false }
    config: rk.SceneConfig = {
        shape_capacity = demo_common.SCENE_SHAPES, triangle_capacity = 1, highlight_capacity = 1, highlight_triangle_capacity = 1,
        overlay_capacity = 16, edge_capacity = 16,
    }
    return rk.SceneDrawerInit(&scene_drawer, config)
}

@(private = "file")
sceneUnload :: proc() {
    rk.SceneDrawerUnload(&scene_drawer)
    ik.CardsUnload(&scene_cards)
    ik.TreesUnload(&scene_trees)
}

@(private = "file")
sceneRender :: proc(inputs: demo_common.ImpostorSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    scene_frame = inputs
    demo_common.impostor_scene_seen = {}
    scene_inputs: rk.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        hook = {draw = sceneHookDraw, light_cast = true, light_version = 1 if inputs.casts else 2},
    }
    return rk.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), false
}

@(private = "file")
sceneHookDraw :: proc(data: rawptr, view: rk.SceneHookView) {
    f: demo_common.ImpostorSceneInputs = scene_frame
    seen: ^demo_common.ImpostorSceneSeen = &demo_common.impostor_scene_seen
    #partial switch view.stage {
    case .SHADOW, .DEPTH, .LIGHT_SHADOW:
        // the plants cast into every cascade and enter the occlusion's depth (the cards' silhouette faces the camera)
        if f.casts {
            pass: ik.Pass = ik.PassOfHook(view)
            ik.TreesDraw(scene_trees, f.meshes, trees_scratch[:], pass = pass)
            if len(f.quads) > 0 { ik.CardsDraw(scene_cards, f.quads, f.starts, cards_scratch[:], pass = pass) }
            #partial switch view.stage {
            case .SHADOW: seen.shadow_casts += 1
            case .LIGHT_SHADOW: seen.light_casts += 1
            case: seen.depth_casts += 1
            }
        }
        return
    case .OPAQUE:
    case: return
    }
    seen.opaque, seen.linear = true, view.linear
    light: ik.Light = ik.LightOfHook(view, f.sky)
    if !f.sunlit { light.sun = {} }
    if !f.takes { light.receive = false }
    ik.TreesDraw(scene_trees, f.meshes, trees_scratch[:], light)
    if len(f.quads) > 0 { ik.CardsDraw(scene_cards, f.quads, f.starts, cards_scratch[:], light) }
    seen.cards, seen.meshes = len(f.quads), len(f.meshes)
}
