package demo_karl2d

import k2 "../../../karl2d"
import gk "../glue_karl2d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import rk "../../../rendering/glue_karl2d"

// The scene demo on the Karl2D fork's 3D layer: rendering's scene drawer, and the particles drawn by this library's glue in its
// transparent stage (the hook runs inside the drawer's scene, so the glue's draws go into its target)

@(private = "file")
scene_drawer: rk.SceneDrawer
@(private = "file")
scene_particles: [demo_common.SCENE_SYSTEMS]gk.Drawer
@(private = "file")
scene_atlas: k2.Texture
@(private = "file")
scene_frame: demo_common.ParticlesSceneInputs   // what the hook of the frame being drawn draws

sceneInstall :: proc() {
    demo_common.particles_scene_drawer = {
        name = "Karl2D 3D layer", receives = true, casts = true, wait = proc() { rk.SceneDrawerWait(&scene_drawer) }, init = sceneInit, unload = sceneUnload, render = sceneRender,
        read = proc(pixels: []u8) -> bool { return rk.TargetRead(&scene_drawer.target, pixels, true) },
    }
}

@(private = "file")
sceneInit :: proc(pixels: []u8, width, height: int, capacities: [demo_common.SCENE_SYSTEMS]int) -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    if !kit_karl2d.R3dStart() { return false }
    texture, ok := k2.create_texture(width, height, .RGBA_8_Norm)
    if !ok { return false }
    scene_atlas = texture
    _ = k2.update_texture(scene_atlas, pixels, {0, 0, f32(width), f32(height)})
    for &d, i in scene_particles {
        if !gk.DrawerInit(&d, capacities[i]) { return false }
        // the layer has one timer, and the scene demo reads none
        d.untimed = true
    }
    config: rk.SceneConfig = {
        shape_capacity = demo_common.SCENE_SHAPES, triangle_capacity = 1, highlight_capacity = 1, highlight_triangle_capacity = 1,
        overlay_capacity = 16, edge_capacity = 16,
    }
    return rk.SceneDrawerInit(&scene_drawer, config)
}

@(private = "file")
sceneUnload :: proc() {
    rk.SceneDrawerUnload(&scene_drawer)
    for &d in scene_particles { if d.capacity > 0 { gk.DrawerUnload(&d) } }
    if scene_atlas != k2.TEXTURE_NONE { k2.destroy_texture(scene_atlas) }
    scene_atlas = k2.TEXTURE_NONE
}

@(private = "file")
sceneRender :: proc(inputs: demo_common.ParticlesSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    scene_frame = inputs
    demo_common.particles_scene_seen = {}
    scene_inputs: rk.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        hook = {draw = sceneHookDraw, depth = true},
    }
    return rk.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), false
}

@(private = "file")
sceneHookDraw :: proc(data: rawptr, view: rk.SceneHookView) {
    seen: ^demo_common.ParticlesSceneSeen = &demo_common.particles_scene_seen
    if view.stage == .SHADOW {
        // the smoke's core casts; the fire is additive and casts nothing
        if scene_frame.casts {
            shade: gk.SceneDepth = gk.SceneCastFromHook(view, 0.4)
            for s, i in scene_frame.systems {
                if s != nil { gk.DrawerDraw(&scene_particles[i], s, scene_atlas, scene = shade) }
            }
            seen.shadow_casts += 1
        }
        return
    }
    if view.stage != .TRANSPARENT { return }
    seen.transparent, seen.linear, seen.depth = true, view.linear, view.depth != {}
    scene: gk.SceneDepth = gk.SceneDepthFromHook(view, scene_frame.softness, scene_frame.thickness, scene_frame.light, scene_frame.sun)
    for s, i in scene_frame.systems {
        if s == nil { continue }
        gk.DrawerDraw(&scene_particles[i], s, scene_atlas, scene = scene)
        seen.drawn += 1
    }
}
