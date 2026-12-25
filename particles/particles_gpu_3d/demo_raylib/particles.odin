package demo_raylib

import rl "vendor:raylib"
import gp ".."
import gr "../glue_raylib"
import demo_common "../demo_common"

// The demo's drawer on raylib: render textures for the picture and the scene's depth, the scene's camera, the glue's one instanced draw.
drawer: gr.Drawer
depth_shader: gr.DepthShader
atlas: rl.Texture2D
target: rl.RenderTexture2D
depth_target: rl.RenderTexture2D
depth_far: f32
sync_target: rl.RenderTexture2D

particlesInstall :: proc() {
    demo_common.particles_drawer = {name = "raylib, a GPU buffer that keeps the ring", init = particlesInit, unload = particlesUnload, render = particlesRender, depth = particlesDepth, pixels = particlesPixels, uploaded = particlesUploaded, sync = particlesSync, gpu_ms = particlesGpuMs, sort_output = .ORDER}
}

particlesInit :: proc(pixels: []u8, width, height: int, capacity: int) -> bool {
    image: rl.Image = {data = raw_data(pixels), width = i32(width), height = i32(height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    atlas = rl.LoadTextureFromImage(image)
    rl.SetTextureFilter(atlas, .BILINEAR)
    shader_ok: bool
    depth_shader, shader_ok = gr.DepthShaderLoad()
    return atlas.id != 0 && shader_ok && gr.DrawerInit(&drawer, capacity)
}

particlesUnload :: proc() {
    gr.DrawerUnload(&drawer)
    gr.DepthShaderUnload(&depth_shader)
    if atlas.id != 0 { rl.UnloadTexture(atlas) }
    if target.id != 0 { rl.UnloadRenderTexture(target) }
    if depth_target.id != 0 { rl.UnloadRenderTexture(depth_target) }
    if sync_target.id != 0 { rl.UnloadRenderTexture(sync_target) }
    atlas, target, depth_target, sync_target = {}, {}, {}, {}
}

draw_scene :: proc() {
    boxes: [3]demo_common.SceneBox = demo_common.SCENE_BOXES
    for box in boxes {
        rl.DrawCubeV(box.center, box.size, {box.color.r, box.color.g, box.color.b, 255})
    }
}

// The picture in the render target, upside down (OpenGL)
particlesRender :: proc(s: ^gp.ParticleSystem, view: demo_common.ParticlesView, width, height: int, background: [3]u8, softness, thickness: f32, sorted: []gp.GpuParticle = nil, order: []f32 = nil) -> (native: rawptr, flipped: bool) {
    if target.id == 0 || int(target.texture.width) != width || int(target.texture.height) != height {
        if target.id != 0 { rl.UnloadRenderTexture(target) }
        if depth_target.id != 0 { rl.UnloadRenderTexture(depth_target) }
        target = rl.LoadRenderTexture(i32(width), i32(height))
        depth_target = rl.LoadRenderTexture(i32(width), i32(height))
    }
    camera: rl.Camera3D = {position = view.eye, target = view.target, up = {0, 1, 0}, fovy = view.fov_degrees, projection = .PERSPECTIVE}
    depth_far = view.far

    // the scene's depth, for soft particles
    rl.BeginTextureMode(depth_target)
    rl.ClearBackground(gr.DEPTH_CLEAR)
    rl.BeginMode3D(camera)
    gr.DepthShaderBegin(depth_shader, view.far)
    draw_scene()
    rl.EndShaderMode()
    rl.EndMode3D()
    rl.EndTextureMode()

    rl.BeginTextureMode(target)
    rl.ClearBackground({background.r, background.g, background.b, 255})
    rl.BeginMode3D(camera)
    draw_scene()
    scene: gr.SceneDepth = {texture = depth_target.texture, far = view.far, softness = softness, thickness = thickness} if softness > 0 else {}
    if order != nil {
        gr.DrawerDrawSorted(&drawer, s, order, atlas, scene)
    } else {
        gr.DrawerDraw(&drawer, s, atlas, scene)
    }
    rl.EndMode3D()
    rl.EndTextureMode()
    return &target.texture, true
}

particlesDepth :: proc(x, y: int) -> f32 {
    image: rl.Image = rl.LoadImageFromTexture(depth_target.texture)
    defer rl.UnloadImage(image)
    source: [^]u8 = cast([^]u8)image.data
    // a render texture is upside down
    at: int = ((int(image.height) - 1 - y) * int(image.width) + x) * 4
    return gp.ParticleDepthUnpack({source[at], source[at + 1], source[at + 2]}, depth_far)
}

particlesPixels :: proc(width, height: int, out: []u8) {
    image: rl.Image = rl.LoadImageFromTexture(target.texture)
    defer rl.UnloadImage(image)
    source: [^]u8 = cast([^]u8)image.data
    row: int = width * 4
    // a render texture is upside down
    for y in 0 ..< height { copy(out[y * row:][:row], source[(height - 1 - y) * row:][:row]) }
}

particlesUploaded :: proc() -> int {
    return drawer.uploaded
}

particlesGpuMs :: proc() -> (f32, bool) {
    return gr.DrawerGpuMs(&drawer)
}

// the GPU runs the commands in order, so the read of a clear after the frame's draws waits for them; one pixel keeps the read itself cheap
particlesSync :: proc() {
    if sync_target.id == 0 { sync_target = rl.LoadRenderTexture(1, 1) }
    rl.BeginTextureMode(sync_target)
    rl.ClearBackground(rl.BLACK)
    rl.EndTextureMode()
    image: rl.Image = rl.LoadImageFromTexture(sync_target.texture)
    rl.UnloadImage(image)
}
