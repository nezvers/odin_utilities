package demo_raylib

import rl "vendor:raylib"
import gp ".."
import gr "../glue_raylib"
import demo_common "../demo_common"
import rr "../../../rendering/glue_raylib"

// The demo's drawer on raylib: render textures for the picture and the scene's depth, the scene's camera, the glue's one instanced draw.
drawer: gr.Drawer
depth_shader: gr.DepthShader
atlas: rl.Texture2D
target: rr.RenderTarget
depth_target: rr.RenderTarget
depth_far: f32
sync_target: rr.RenderTarget
half: gr.HalfPass

particlesInstall :: proc() {
    demo_common.particles_drawer = {name = "raylib, a GPU buffer that keeps the ring", init = particlesInit, unload = particlesUnload, render = particlesRender, depth = particlesDepth, pixels = particlesPixels, uploaded = particlesUploaded, sync = particlesSync, gpu_ms = particlesGpuMs, sort_output = .ORDER}
}

particlesInit :: proc(pixels: []u8, width, height: int, capacity: int) -> bool {
    image: rl.Image = {data = raw_data(pixels), width = i32(width), height = i32(height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    atlas = rl.LoadTextureFromImage(image)
    rl.SetTextureFilter(atlas, .BILINEAR)
    shader_ok: bool
    depth_shader, shader_ok = gr.DepthShaderLoad()
    return atlas.id != 0 && shader_ok && gr.HalfPassLoad(&half) && gr.DrawerInit(&drawer, capacity)
}

particlesUnload :: proc() {
    gr.DrawerUnload(&drawer)
    gr.DepthShaderUnload(&depth_shader)
    gr.HalfPassUnload(&half)
    if atlas.id != 0 { rl.UnloadTexture(atlas) }
    rr.TargetUnload(&target)
    rr.TargetUnload(&depth_target)
    rr.TargetUnload(&sync_target)
    atlas = {}
}

draw_scene :: proc() {
    boxes: [3]demo_common.SceneBox = demo_common.SCENE_BOXES
    for box in boxes {
        rl.DrawCubeV(box.center, box.size, {box.color.r, box.color.g, box.color.b, 255})
    }
}

// The picture in the render target, upside down (OpenGL)
particlesRender :: proc(s: ^gp.ParticleSystem, view: demo_common.ParticlesView, width, height: int, background: [3]u8, softness, thickness: f32, sorted: []gp.GpuParticle = nil, order: []f32 = nil) -> (native: rawptr, flipped: bool) {
    if !rr.TargetFit(&target, width, height) || !rr.TargetFit(&depth_target, width, height) { return nil, false }
    camera: rl.Camera3D = {position = view.eye, target = view.target, up = {0, 1, 0}, fovy = view.fov_degrees, projection = .PERSPECTIVE}
    depth_far = view.far

    // the scene's depth, for soft particles
    rl.BeginTextureMode(depth_target.texture)
    rl.ClearBackground(gr.DEPTH_CLEAR)
    rl.BeginMode3D(camera)
    gr.DepthShaderBegin(depth_shader, view.far)
    draw_scene()
    rl.EndShaderMode()
    rl.EndMode3D()
    rl.EndTextureMode()

    scene: gr.SceneDepth = {texture = depth_target.texture.texture, far = view.far, softness = softness, thickness = thickness} if softness > 0 else {}
    // the half pass draws the particles first, into its own target; the picture takes them after its scene
    half_drawn: bool = demo_common.particles_half && gr.HalfPassBegin(&half, depth_target.texture.texture, width, height, view.far)
    if half_drawn {
        rl.BeginMode3D(camera)
        draw_particles(s, order, gr.HalfPassScene(&half, scene))
        rl.EndMode3D()
        gr.HalfPassEnd()
    }

    rl.BeginTextureMode(target.texture)
    rl.ClearBackground({background.r, background.g, background.b, 255})
    rl.BeginMode3D(camera)
    draw_scene()
    if !half_drawn { draw_particles(s, order, scene) }
    rl.EndMode3D()
    if half_drawn { gr.HalfPassComposite(&half, depth_target.texture.texture) }
    rl.EndTextureMode()
    return &target.texture.texture, true
}

draw_particles :: proc(s: ^gp.ParticleSystem, order: []f32, scene: gr.SceneDepth) {
    if order != nil {
        gr.DrawerDrawSorted(&drawer, s, order, atlas, scene)
    } else {
        gr.DrawerDraw(&drawer, s, atlas, scene)
    }
}

particlesDepth :: proc(x, y: int) -> f32 {
    pixel, ok := rr.TargetReadPixel(&depth_target, x, y)
    if !ok { return -1 }
    return gp.ParticleDepthUnpack({pixel[0], pixel[1], pixel[2]}, depth_far)
}

particlesPixels :: proc(width, height: int, out: []u8) {
    rr.TargetRead(&target, out)
}

particlesUploaded :: proc() -> int {
    return drawer.uploaded
}

particlesGpuMs :: proc() -> (f32, bool) {
    return gr.DrawerGpuMs(&drawer)
}

// the GPU runs the commands in order, so the read of a clear after the frame's draws waits for them; one pixel keeps the read itself cheap
particlesSync :: proc() {
    if !rr.TargetFit(&sync_target, 1, 1) { return }
    rl.BeginTextureMode(sync_target.texture)
    rl.ClearBackground(rl.BLACK)
    rl.EndTextureMode()
    pixel: [4]u8
    rr.TargetRead(&sync_target, pixel[:])
}
