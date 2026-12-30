package demo_karl2d

import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import rk "../glue_karl2d"
import rmesh "../mesh"
import rp "../projected"
import rtex "../texture"

// The scene drawer of the Scene demo on Karl2D: the glue's `SceneDrawer` in the fork's 3D layer, its render texture handed to the kit

// The face of the labels: the font every demo_kit demo draws its text with
@(private = "file")
SCENE_FONT :: #load("../../assets/fonts/FiraCode-Regular.ttf")
@(private = "file")
scene_glyphs: [demo_common.SCENE_GLYPHS]rp.TextGlyph

scene_drawer: rk.SceneDrawer
scene_models: [demo_common.SCENE_MODELS]rk.Model

sceneInstall :: proc() {
    demo_common.scene_drawer = {
        name = "Karl2D 3D layer", init = sceneInit, unload = sceneUnload, render = sceneRender,
        model_upload = proc(slot: int, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool {
            if scene_models[slot].chunks != nil { rk.ModelUnload(&scene_models[slot]) }
            return rk.ModelUpload(&scene_models[slot], vertices, indices, parts, images, context.allocator)
        },
        model_pose = proc(slot: int, vertices: []rmesh.Vertex) { rk.ModelPose(&scene_models[slot], vertices) },
        occlusion = proc() -> bool { return rk.SceneOcclusion(&scene_drawer) },
        occlusion_half = proc() -> bool { return rk.SceneOcclusionHalf(&scene_drawer) },
        tone_mapped = proc() -> bool { return rk.SceneToneMapped(&scene_drawer) },
        multisampled = proc() -> bool { return rk.SceneMultisampled(&scene_drawer) },
        prepassed = proc() -> bool { return rk.ScenePrepassed(&scene_drawer) },
        wait = proc() { rk.SceneDrawerWait(&scene_drawer) },
    }
}

sceneInit :: proc() -> (ok: bool, extras: demo_common.SceneExtras) {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    if !kit_karl2d.R3dStart() { return false, {} }
    config: rk.SceneConfig = {
        shape_capacity = demo_common.SCENE_SHAPES, triangle_capacity = demo_common.SCENE_TRIANGLES,
        highlight_capacity = demo_common.SCENE_HIGHLIGHT, highlight_triangle_capacity = demo_common.SCENE_HIGHLIGHT,
        overlay_capacity = demo_common.SCENE_OVERLAYS, edge_capacity = demo_common.SCENE_EDGES, font = SCENE_FONT, glyphs = scene_glyphs[:],
        model_capacity = demo_common.SCENE_MODELS,
    }
    ok = rk.SceneDrawerInit(&scene_drawer, config)
    return ok, {overlays = ok && scene_drawer.overlays_ok, outline = ok && scene_drawer.outline_ok, text = ok && scene_drawer.text_ok}
}

sceneUnload :: proc() {
    rk.SceneDrawerUnload(&scene_drawer)
    for &model in scene_models { if model.chunks != nil { rk.ModelUnload(&model) } }
}

sceneRender :: proc(inputs: demo_common.SceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    models: [demo_common.SCENE_MODELS]rk.SceneModel
    for place, i in inputs.models { models[i] = {model = &scene_models[place.slot], transform = place.transform} }
    scene_inputs: rk.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        overlays = inputs.overlays, labels = inputs.labels, outline = inputs.outline, models = models[:len(inputs.models)],
    }
    return rk.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), false
}
