package demo_karl2d

import kit_karl2d "../../demo_kit/glue_karl2d"
import splats ".."
import demo_common "../demo_common"
import sk "../glue_karl2d"
import rk "../../rendering/glue_karl2d"
import k2 "../../karl2d"

// The scene demo on the Karl2D fork's 3D layer: rendering's scene drawer, and the splats drawn by this library's glue in its transparent
// stage (the hook runs inside the drawer's scene, so the glue's draw goes into its target; the instance scratch is the splat demo's: one
// demo runs at a time)

@(private = "file")
scene_drawer: rk.SceneDrawer
@(private = "file")
scene_splats: sk.Drawer
@(private = "file")
scene_frame: demo_common.SplatsSceneInputs   // what the hook of the frame being drawn draws
@(private = "file")
scene_half: rk.HookHalf
@(private = "file")
scene_half_ready: bool
@(private = "file")
scene_half_drawn: bool   // the .HALF stage of this frame drew the splats

sceneInstall :: proc() {
    demo_common.splats_scene_drawer = {
        name = "Karl2D 3D layer", casts = true, halves = true, wait = proc() { rk.SceneDrawerWait(&scene_drawer) }, init = sceneInit, unload = sceneUnload, render = sceneRender,
        read = proc(pixels: []u8) -> bool { return rk.TargetRead(&scene_drawer.target, pixels, true) },
    }
}

@(private = "file")
sceneInit :: proc() -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    if !kit_karl2d.R3dStart() { return false }
    if !sk.DrawerInit(&scene_splats) { return false }
    scene_half_ready = rk.HookHalfLoad(&scene_half)
    config: rk.SceneConfig = {
        shape_capacity = demo_common.SCENE_SHAPES, triangle_capacity = 1, highlight_capacity = 1, highlight_triangle_capacity = 1,
        overlay_capacity = 16, edge_capacity = 16,
    }
    return rk.SceneDrawerInit(&scene_drawer, config)
}

@(private = "file")
sceneUnload :: proc() {
    rk.HookHalfUnload(&scene_half)
    rk.SceneDrawerUnload(&scene_drawer)
    sk.DrawerUnload(&scene_splats)
}

@(private = "file")
sceneRender :: proc(inputs: demo_common.SplatsSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    scene_frame = inputs
    demo_common.splats_scene_seen = {}
    scene_half_drawn = false
    scene_inputs: rk.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        hook = {draw = sceneHookDraw, depth = true, light_cast = true, light_version = 1 if inputs.casts else 2, half = inputs.half && scene_half_ready},
    }
    return rk.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), false
}

@(private = "file")
sceneHookDraw :: proc(data: rawptr, view: rk.SceneHookView) {
    seen: ^demo_common.SplatsSceneSeen = &demo_common.splats_scene_seen
    if view.stage == .SHADOW {
        // the solid core of the cloud casts, into every cascade
        f: demo_common.SplatsSceneInputs = scene_frame
        casters: []splats.Splat = demo_common.SplatsSceneCastSet(f, view.width, view.height, view.cascade == 0)
        if f.casts && len(casters) > 0 {
            sk.DrawerCast(&scene_splats, casters, scratch[:], 0.5, view.cascade == 0)
            seen.shadow_casts += 1
            seen.cast_splats = len(casters)
        }
        return
    }
    if view.stage == .LIGHT_SHADOW {
        // the whole cloud casts into the views of the local lights; the first view fills the instance buffer
        f: demo_common.SplatsSceneInputs = scene_frame
        if f.casts && len(f.all) > 0 {
            sk.DrawerCast(&scene_splats, f.all, scratch[:], 0.5, view.light_view == 0, view.light_tile)
            seen.light_casts += 1
        }
        return
    }
    if view.stage == .HALF_DEPTH {
        rk.HookHalfDepth(&scene_half, view)
        return
    }
    if view.stage == .HALF {
        // outside the layer's scene: the splats into the half size target, in a scene of its own
        scene_half_drawn = false
        f: demo_common.SplatsSceneInputs = scene_frame
        if len(f.order) > 0 && (!demo_common.HALF_EMPTY || demo_common.HALF_PARTS & 1 != 0) && rk.HookHalfBegin(&scene_half, view) {
            k2.r3d_begin_scene(view.camera, view.environment)
            if !demo_common.HALF_EMPTY { sk.DrawerDraw(scene_splats, f.all, f.projected, f.order, splats.ViewHalf(f.view), scratch[:], nil, f.softness, sk.HookSceneHalf(&scene_half, view)) }
            k2.r3d_end_scene()
            scene_half_drawn = true
        }
        return
    }
    if view.stage != .TRANSPARENT { return }
    seen.transparent, seen.linear, seen.depth = true, view.linear, view.depth != {}
    f: demo_common.SplatsSceneInputs = scene_frame
    if len(f.order) == 0 { return }
    seen.drawn = len(f.order)
    if scene_half_drawn {
        if !demo_common.HALF_EMPTY || demo_common.HALF_PARTS & 2 != 0 { rk.HookHalfComposite(&scene_half) }
        seen.half = true
        return
    }
    if demo_common.HALF_EMPTY { return }
    sk.DrawerDraw(scene_splats, f.all, f.projected, f.order, f.view, scratch[:], nil, f.softness, sk.HookSceneOf(view))
}
