package demo_raylib

import rl "vendor:raylib"
import gr "../glue_raylib"
import demo_common "../demo_common"
import rr "../../../rendering/glue_raylib"

// The scene demo on raylib: rendering's scene drawer, and the particles drawn by this library's glue in its transparent stage

@(private = "file")
scene_drawer: rr.SceneDrawer
@(private = "file")
scene_particles: [demo_common.SCENE_SYSTEMS]gr.Drawer
@(private = "file")
scene_atlas: rl.Texture2D
@(private = "file")
scene_frame: demo_common.ParticlesSceneInputs   // what the hook of the frame being drawn draws
@(private = "file")
scene_half: rr.HookHalf

sceneInstall :: proc() {
    demo_common.particles_scene_drawer = {
        name = "raylib", receives = true, casts = true, lamp_casts = rr.SHADOWS_AVAILABLE, halves = rr.AO_AVAILABLE, wait = proc() { rr.SceneDrawerWait(&scene_drawer) }, init = sceneInit, unload = sceneUnload, render = sceneRender,
        read = proc(pixels: []u8) -> bool { return rr.TargetRead(&scene_drawer.target, pixels, true) },
    }
}

@(private = "file")
sceneInit :: proc(pixels: []u8, width, height: int, capacities: [demo_common.SCENE_SYSTEMS]int) -> bool {
    image: rl.Image = {data = raw_data(pixels), width = i32(width), height = i32(height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    scene_atlas = rl.LoadTextureFromImage(image)
    rl.SetTextureFilter(scene_atlas, .BILINEAR)
    if scene_atlas.id == 0 { return false }
    for &d, i in scene_particles {
        if !gr.DrawerInit(&d, capacities[i]) { return false }
    }
    if rr.AO_AVAILABLE { _ = rr.HookHalfLoad(&scene_half) }
    return rr.SceneDrawerInit(&scene_drawer, {instance_capacity = demo_common.SCENE_SHAPES, overlay_capacity = 16})
}

@(private = "file")
sceneUnload :: proc() {
    rr.SceneDrawerUnload(&scene_drawer)
    rr.HookHalfUnload(&scene_half)
    for &d in scene_particles { if d.capacity > 0 { gr.DrawerUnload(&d) } }
    if scene_atlas.id != 0 { rl.UnloadTexture(scene_atlas) }
    scene_atlas = {}
}

@(private = "file")
sceneRender :: proc(inputs: demo_common.ParticlesSceneInputs, width, height: int, background: [4]u8) -> (native: rawptr, flipped: bool) {
    scene_frame = inputs
    demo_common.particles_scene_seen = {}
    scene_inputs: rr.SceneInputs = {
        scene = inputs.scene, frame = inputs.frame, sky = inputs.sky, shadow = inputs.shadow, ao_auto = inputs.ao_auto,
        hook = {draw = sceneHookDraw, depth = true, light_cast = true},
    }
    return rr.SceneDraw(&scene_drawer, scene_inputs, width, height, {background.r, background.g, background.b, background.a}), true
}

// The particles in the transparent stage: the drawer has set rlgl's matrices to the scene's, which the glue's draw reads
@(private = "file")
sceneHookDraw :: proc(data: rawptr, view: rr.SceneHookView) {
    seen: ^demo_common.ParticlesSceneSeen = &demo_common.particles_scene_seen
    if view.stage == .SHADOW {
        // the smoke's core casts; the fire is additive and casts nothing
        if scene_frame.casts {
            shade: gr.SceneDepth = gr.SceneCastFromHook(view, 0.4)
            for s, i in scene_frame.systems {
                if s != nil { gr.DrawerDraw(&scene_particles[i], s, scene_atlas, shade) }
            }
            seen.shadow_casts += 1
        }
        return
    }
    if view.stage == .LIGHT_SHADOW {
        // the same smoke casts into the views of a lamp's shadow
        if scene_frame.lamp_casts {
            shade: gr.SceneDepth = gr.SceneCastFromHook(view, 0.4)
            for s, i in scene_frame.systems {
                if s != nil { gr.DrawerDraw(&scene_particles[i], s, scene_atlas, shade) }
            }
            seen.light_casts += 1
        }
        return
    }
    if view.stage != .TRANSPARENT { return }
    seen.transparent, seen.linear, seen.depth = true, view.linear, view.depth != 0
    scene: gr.SceneDepth = gr.SceneDepthFromHook(view, scene_frame.softness, scene_frame.thickness, scene_frame.light, scene_frame.sun)
    // the smoke at half size first (its own target, then laid over the picture), the fire at full size over it
    halved: bool = scene_frame.half && scene_frame.systems[0] != nil && rr.HookHalfBegin(&scene_half, view)
    if halved {
        gr.DrawerDraw(&scene_particles[0], scene_frame.systems[0], scene_atlas, gr.HookHalfScene(&scene_half, scene))
        rr.HookHalfEnd(&scene_half, view)
        rr.HookHalfComposite(&scene_half, view)
        seen.drawn += 1
    }
    seen.half = halved
    for s, i in scene_frame.systems {
        if s == nil || (halved && i == 0) { continue }
        gr.DrawerDraw(&scene_particles[i], s, scene_atlas, scene)
        seen.drawn += 1
    }
}

