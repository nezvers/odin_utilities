package demo_karl2d

import k2 "../../../karl2d"
import gk "../glue_karl2d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import rk "../../../rendering/glue_karl2d"
import gp ".."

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
@(private = "file")
scene_half: rk.HookHalf
@(private = "file")
scene_half_ready: bool
@(private = "file")
scene_half_drawn: bool   // the .HALF stage of this frame drew the smoke

sceneInstall :: proc() {
    demo_common.particles_scene_drawer = {
        name = "Karl2D 3D layer", receives = true, casts = true, lamp_casts = true, halves = true, wait = proc() { rk.SceneDrawerWait(&scene_drawer) }, init = sceneInit, unload = sceneUnload, render = sceneRender,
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
    scene_half_ready = rk.HookHalfLoad(&scene_half)
    return rk.SceneDrawerInit(&scene_drawer, config)
}

@(private = "file")
sceneUnload :: proc() {
    rk.SceneDrawerUnload(&scene_drawer)
    rk.HookHalfUnload(&scene_half)
    for &d in scene_particles { if d.capacity > 0 { gk.DrawerUnload(&d) } }
    if scene_atlas != k2.TEXTURE_NONE { k2.destroy_texture(scene_atlas) }
    scene_atlas = k2.TEXTURE_NONE
}

@(private = "file")
sceneRender :: proc(inputs: demo_common.ParticlesSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    scene_frame = inputs
    demo_common.particles_scene_seen = {}
    scene_half_drawn = false
    scene_inputs: rk.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        hook = {draw = sceneHookDraw, depth = true, half = inputs.half && scene_half_ready, light_cast = true},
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
    if view.stage == .LIGHT_SHADOW {
        // the same smoke casts into the views of a lamp's shadow
        if scene_frame.lamp_casts {
            shade: gk.SceneDepth = gk.SceneCastFromHook(view, 0.4)
            for s, i in scene_frame.systems {
                if s != nil { gk.DrawerDraw(&scene_particles[i], s, scene_atlas, scene = shade) }
            }
            seen.light_casts += 1
        }
        return
    }
    if view.stage == .HALF_DEPTH {
        rk.HookHalfDepth(&scene_half, view)
        return
    }
    if view.stage == .HALF {
        // outside the layer's scene: the smoke into the half size target, in a scene of its own
        scene_half_drawn = false
        smoke: ^gp.ParticleSystem = scene_frame.systems[0]
        if smoke != nil && rk.HookHalfBegin(&scene_half, view) {
            full: gk.SceneDepth = gk.SceneDepthFromHook(view, scene_frame.softness, scene_frame.thickness, scene_frame.light, scene_frame.sun)
            k2.r3d_begin_scene(view.camera, view.environment)
            gk.DrawerDraw(&scene_particles[0], smoke, scene_atlas, scene = gk.HookHalfScene(&scene_half, full))
            k2.r3d_end_scene()
            scene_half_drawn = true
        }
        return
    }
    if view.stage != .TRANSPARENT { return }
    seen.transparent, seen.linear, seen.depth = true, view.linear, view.depth != {}
    scene: gk.SceneDepth = gk.SceneDepthFromHook(view, scene_frame.softness, scene_frame.thickness, scene_frame.light, scene_frame.sun)
    // the half size smoke laid over the picture first, the rest at full size over it
    if scene_half_drawn {
        rk.HookHalfComposite(&scene_half)
        seen.drawn += 1
    }
    seen.half = scene_half_drawn
    for s, i in scene_frame.systems {
        if s == nil || (scene_half_drawn && i == 0) { continue }
        gk.DrawerDraw(&scene_particles[i], s, scene_atlas, scene = scene)
        seen.drawn += 1
    }
}
