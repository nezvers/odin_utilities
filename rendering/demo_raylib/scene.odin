package demo_raylib

import demo_common "../demo_common"
import rr "../glue_raylib"
import rmesh "../mesh"
import rp "../projected"
import rtex "../texture"
import rl "vendor:raylib"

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
        light_shadows = proc() -> bool { return rr.SceneLightShadows(&scene_drawer) },
        light_views = proc() -> int { return rr.SceneLightViewsDrawn(&scene_drawer) },
        multisampled = proc() -> bool { return rr.SceneMultisampled(&scene_drawer) },
        prepassed = proc() -> bool { return rr.ScenePrepassed(&scene_drawer) },
        wait = proc() { rr.SceneDrawerWait(&scene_drawer) },
        read = proc(pixels: []u8) -> bool { return rr.TargetRead(&scene_drawer.target, pixels, true) },
    }
    // the web build of the glue has no float target (its stub fails the load) and tone maps per fragment
    when ODIN_OS == .JS { demo_common.scene_drawer.tone_mapped = nil; demo_common.scene_drawer.multisampled = nil; demo_common.scene_drawer.prepassed = nil; demo_common.scene_drawer.light_shadows = nil; demo_common.scene_drawer.light_views = nil }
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
    if inputs.hook { scene_inputs.hook = {draw = sceneHookDraw, depth = true} }
    return rr.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), true
}

// The demo's markers (demo_common HOOK_*) with raylib's own 3D calls: the drawer has set rlgl's matrices to the scene's
@(private = "file")
sceneHookDraw :: proc(data: rawptr, view: rr.SceneHookView) {
    if view.stage != .OPAQUE && view.stage != .TRANSPARENT { return }
    seen: ^demo_common.SceneHookSeen = &demo_common.scene_hook_seen
    seen.linear = view.linear
    seen.depth = view.depth != 0
    edge: f32 = 2 * demo_common.HOOK_HALF
    if view.stage == .OPAQUE {
        seen.opaque = true
        c: [4]f32 = demo_common.HOOK_CUBE_COLOR
        color: rl.Color = {u8(c.r * 255), u8(c.g * 255), u8(c.b * 255), 255}
        rl.DrawCube(demo_common.HOOK_CUBE, edge, edge, edge, color)
        rl.DrawCube(demo_common.HOOK_CUBE_HIDDEN, edge, edge, edge, color)
    } else {
        seen.transparent = true
        // the stage blends premultiplied
        c: [4]f32 = demo_common.HOOK_PANE_COLOR
        color: rl.Color = {u8(c.r * c.a * 255), u8(c.g * c.a * 255), u8(c.b * c.a * 255), u8(c.a * 255)}
        rl.DrawCube(demo_common.HOOK_PANE, edge, edge, edge, color)
        rl.DrawCube(demo_common.HOOK_PANE_HIDDEN, edge, edge, edge, color)
    }
}
