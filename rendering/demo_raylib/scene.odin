package demo_raylib

import demo_common "../demo_common"
import rr "../glue_raylib"
import rmesh "../mesh"
import rp "../projected"
import rtex "../texture"

// The scene drawer of the Scene demo on raylib: the glue's `SceneDrawer`, its render texture handed to the kit

// The face of the labels: the font every demo_kit demo draws its text with
@(private = "file")
SCENE_FONT :: #load("../../assets/fonts/FiraCode-Regular.ttf")
@(private = "file")
scene_glyphs: [demo_common.SCENE_GLYPHS]rp.TextGlyph

scene_drawer: rr.SceneDrawer
scene_models: [demo_common.SCENE_MODELS]rr.Model

sceneInstall :: proc() {
    demo_common.scene_drawer = {
        name = "raylib", init = sceneInit, unload = sceneUnload, render = sceneRender,
        model_upload = proc(slot: int, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool {
            if scene_models[slot].chunks != nil { rr.ModelUnload(&scene_models[slot]) }
            return rr.ModelUpload(&scene_models[slot], vertices, indices, parts, images, context.allocator)
        },
        model_pose = proc(slot: int, vertices: []rmesh.Vertex) { rr.ModelPose(&scene_models[slot], vertices) },
        occlusion = proc() -> bool { return rr.SceneOcclusion(&scene_drawer) },
        occlusion_half = proc() -> bool { return rr.SceneOcclusionHalf(&scene_drawer) },
        tone_mapped = proc() -> bool { return rr.SceneToneMapped(&scene_drawer) },
        multisampled = proc() -> bool { return rr.SceneMultisampled(&scene_drawer) },
        prepassed = proc() -> bool { return rr.ScenePrepassed(&scene_drawer) },
        wait = proc() { rr.SceneDrawerWait(&scene_drawer) },
    }
    // the web build of the glue has no float target (its stub fails the load) and tone maps per fragment
    when ODIN_OS == .JS { demo_common.scene_drawer.tone_mapped = nil; demo_common.scene_drawer.multisampled = nil; demo_common.scene_drawer.prepassed = nil }
}

sceneInit :: proc() -> (ok: bool, extras: demo_common.SceneExtras) {
    config: rr.SceneConfig = {
        instance_capacity = max(demo_common.SCENE_SHAPES, demo_common.SCENE_TRIANGLES), overlay_capacity = demo_common.SCENE_OVERLAYS,
        font = SCENE_FONT, glyphs = scene_glyphs[:],
    }
    ok = rr.SceneDrawerInit(&scene_drawer, config)
    return ok, {overlays = ok && scene_drawer.overlays_ok, outline = ok && scene_drawer.outline_ok, text = ok && scene_drawer.text_ok}
}

sceneUnload :: proc() {
    rr.SceneDrawerUnload(&scene_drawer)
    for &model in scene_models { if model.chunks != nil { rr.ModelUnload(&model) } }
}

sceneRender :: proc(inputs: demo_common.SceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    models: [demo_common.SCENE_MODELS]rr.SceneModel
    for place, i in inputs.models { models[i] = {model = &scene_models[place.slot], transform = place.transform} }
    scene_inputs: rr.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        overlays = inputs.overlays, labels = inputs.labels, outline = inputs.outline, models = models[:len(inputs.models)],
    }
    return rr.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), true
}
