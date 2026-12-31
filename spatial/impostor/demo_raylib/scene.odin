package demo_raylib

import geo "../../geometry3d"
import demo_common "../demo_common"
import im ".."
import ir "../glue_raylib"
import rr "../../../rendering/glue_raylib"

// The scene demo on raylib: rendering's scene drawer, and the plants drawn by this library's glue in its opaque stage (the instance scratch
// is the forest demo's: one demo runs at a time)

@(private = "file")
scene_drawer: rr.SceneDrawer
@(private = "file")
scene_cards: ir.Cards
@(private = "file")
scene_trees: ir.Trees
@(private = "file")
scene_frame: demo_common.ImpostorSceneInputs   // what the hook of the frame being drawn draws

sceneInstall :: proc() {
    demo_common.impostor_scene_drawer = {
        name = "raylib", receives = true, init = sceneInit, unload = sceneUnload, render = sceneRender,
        read = proc(pixels: []u8) -> bool { return rr.TargetRead(&scene_drawer.target, pixels, true) },
    }
}

@(private = "file")
sceneInit :: proc(params: im.BakeParams, color_atlas, surface_atlas: []u8, triangles: []geo.Triangle, colors: [][3]u8, textured: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool {
    if !ir.CardsInit(&scene_cards, params, color_atlas, surface_atlas) { return false }
    if !(ir.TreesInitTextured(&scene_trees, textured, materials) if len(textured) > 0 else ir.TreesInit(&scene_trees, triangles, colors)) { return false }
    return rr.SceneDrawerInit(&scene_drawer, {instance_capacity = demo_common.SCENE_SHAPES, overlay_capacity = 16})
}

@(private = "file")
sceneUnload :: proc() {
    rr.SceneDrawerUnload(&scene_drawer)
    ir.CardsUnload(&scene_cards)
    ir.TreesUnload(&scene_trees)
}

@(private = "file")
sceneRender :: proc(inputs: demo_common.ImpostorSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    scene_frame = inputs
    demo_common.impostor_scene_seen = {}
    scene_inputs: rr.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        hook = {draw = sceneHookDraw, light_cast = true, light_version = 1 if inputs.casts else 2},
    }
    return rr.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), true
}

// The plants in the opaque stage: the drawer has set rlgl's matrices to the scene's, which the glue's draws read
@(private = "file")
sceneHookDraw :: proc(data: rawptr, view: rr.SceneHookView) {
    f: demo_common.ImpostorSceneInputs = scene_frame
    seen: ^demo_common.ImpostorSceneSeen = &demo_common.impostor_scene_seen
    #partial switch view.stage {
    case .SHADOW:
        // the plants cast into every cascade (their meshes with the hand over's near half, the cards the far half)
        if f.casts {
            ir.TreesCast(&scene_trees, f.meshes, trees_scratch[:], f.eye, view)
            if len(f.quads) > 0 { ir.CardsCast(&scene_cards, f.quads, f.starts, cards_scratch[:], f.eye, view) }
            seen.shadow_casts += 1
        }
        return
    case .LIGHT_SHADOW:
        // the plants cast into the views of the local lights (the cards' silhouette faces the camera)
        if f.casts {
            ir.TreesCast(&scene_trees, f.meshes, trees_scratch[:], f.eye, view)
            if len(f.quads) > 0 { ir.CardsCast(&scene_cards, f.quads, f.starts, cards_scratch[:], f.eye, view) }
            seen.light_casts += 1
        }
        return
    case .DEPTH:
        if f.casts {
            ir.TreesCast(&scene_trees, f.meshes, trees_scratch[:], f.eye, view)
            if len(f.quads) > 0 { ir.CardsCast(&scene_cards, f.quads, f.starts, cards_scratch[:], f.eye, view) }
            seen.depth_casts += 1
        }
        return
    case .OPAQUE:
    case: return
    }
    seen.opaque, seen.linear = true, view.linear
    light: ir.Light = ir.LightOfHook(view, f.sky)
    if !f.sunlit { light.sun = {} }
    if !f.takes { light.receive = false }
    ir.TreesDraw(&scene_trees, f.meshes, trees_scratch[:], f.eye, light)
    if len(f.quads) > 0 { ir.CardsDraw(&scene_cards, f.quads, f.starts, cards_scratch[:], f.eye, light) }
    seen.cards, seen.meshes = len(f.quads), len(f.meshes)
}
