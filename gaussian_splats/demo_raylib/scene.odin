package demo_raylib

import splats ".."
import demo_common "../demo_common"
import sr "../glue_raylib"
import rr "../../rendering/glue_raylib"

// The scene demo on raylib: rendering's scene drawer, and the splats drawn by this library's glue in its transparent stage (the
// instance scratch is the splat demo's: one demo runs at a time)

@(private = "file")
scene_drawer: rr.SceneDrawer
@(private = "file")
scene_splats: sr.Drawer
@(private = "file")
scene_frame: demo_common.SplatsSceneInputs   // what the hook of the frame being drawn draws
@(private = "file")
scene_half: rr.HookHalf

sceneInstall :: proc() {
    demo_common.splats_scene_drawer = {
        name = "raylib", casts = true, halves = rr.AO_AVAILABLE, wait = proc() { rr.SceneDrawerWait(&scene_drawer) }, init = sceneInit, unload = sceneUnload, render = sceneRender,
        read = proc(pixels: []u8) -> bool { return rr.TargetRead(&scene_drawer.target, pixels, true) },
    }
}

@(private = "file")
sceneInit :: proc() -> bool {
    if !sr.DrawerInit(&scene_splats) { return false }
    if rr.AO_AVAILABLE { _ = rr.HookHalfLoad(&scene_half) }
    return rr.SceneDrawerInit(&scene_drawer, {instance_capacity = demo_common.SCENE_SHAPES, overlay_capacity = 16})
}

@(private = "file")
sceneUnload :: proc() {
    rr.HookHalfUnload(&scene_half)
    rr.SceneDrawerUnload(&scene_drawer)
    sr.DrawerUnload(&scene_splats)
}

@(private = "file")
sceneRender :: proc(inputs: demo_common.SplatsSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    scene_frame = inputs
    demo_common.splats_scene_seen = {}
    scene_inputs: rr.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        hook = {draw = sceneHookDraw, depth = true, light_cast = true, light_version = 1 if inputs.casts else 2},
    }
    return rr.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), true
}

// The splats in the transparent stage, with their own projection (the View of the frame) and blend
@(private = "file")
sceneHookDraw :: proc(data: rawptr, view: rr.SceneHookView) {
    seen: ^demo_common.SplatsSceneSeen = &demo_common.splats_scene_seen
    if view.stage == .SHADOW {
        // the solid core of the cloud casts, into every cascade; the first fills the instance buffer
        f: demo_common.SplatsSceneInputs = scene_frame
        casters: []splats.Splat = demo_common.SplatsSceneCastSet(f, view.width, view.height, view.cascade == 0)
        if f.casts && len(casters) > 0 {
            sr.DrawerCast(&scene_splats, casters, scratch[:], view, 0.5, view.cascade == 0)
            seen.shadow_casts += 1
            seen.cast_splats = len(casters)
        }
        return
    }
    if view.stage == .LIGHT_SHADOW {
        // the whole cloud casts into the views of the local lights; the first view fills the instance buffer
        f: demo_common.SplatsSceneInputs = scene_frame
        if f.casts && len(f.all) > 0 {
            sr.DrawerCast(&scene_splats, f.all, scratch[:], view, 0.5, view.light_view == 0)
            seen.light_casts += 1
        }
        return
    }
    if view.stage != .TRANSPARENT { return }
    seen.transparent, seen.linear, seen.depth = true, view.linear, view.depth != 0
    f: demo_common.SplatsSceneInputs = scene_frame
    if len(f.order) == 0 { return }
    seen.drawn = len(f.order)
    // a quarter of the fill: the splats into a target of half the size, laid over the picture with the depth aware upsample
    if f.half && rr.HookHalfBegin(&scene_half, view) {
        sr.DrawerDraw(&scene_splats, f.all, f.projected, f.order, splats.ViewHalf(f.view), scratch[:], nil, f.softness, sr.HookSceneHalf(&scene_half, view))
        rr.HookHalfEnd(&scene_half, view)
        rr.HookHalfComposite(&scene_half, view)
        seen.half = true
        return
    }
    sr.DrawerDraw(&scene_splats, f.all, f.projected, f.order, f.view, scratch[:], nil, f.softness, sr.HookSceneOf(view))
}
