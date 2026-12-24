package demo_raylib

import rl "vendor:raylib"
import gp ".."
import gr "../glue_raylib"
import demo_common "../demo_common"

// The demo's drawer on raylib: a render texture in pixels (no camera), the glue's one instanced draw.
drawer: gr.Drawer
atlas: rl.Texture2D
target: rl.RenderTexture2D

particlesInstall :: proc() {
    demo_common.particles_drawer = {name = "raylib, a GPU buffer that keeps the ring", init = particlesInit, unload = particlesUnload, render = particlesRender, pixels = particlesPixels, uploaded = particlesUploaded}
}

particlesInit :: proc(pixels: []u8, width, height: int, capacity: int) -> bool {
    image: rl.Image = {data = raw_data(pixels), width = i32(width), height = i32(height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    atlas = rl.LoadTextureFromImage(image)
    rl.SetTextureFilter(atlas, .POINT)          // pixel art
    return atlas.id != 0 && gr.DrawerInit(&drawer, capacity)
}

particlesUnload :: proc() {
    gr.DrawerUnload(&drawer)
    if atlas.id != 0 { rl.UnloadTexture(atlas) }
    if target.id != 0 { rl.UnloadRenderTexture(target) }
    atlas, target = {}, {}
}

// The picture in the render target, upside down (OpenGL)
particlesRender :: proc(s: ^gp.ParticleSystem, width, height: int, snap: f32, background: [3]u8) -> (native: rawptr, flipped: bool) {
    if target.id == 0 || int(target.texture.width) != width || int(target.texture.height) != height {
        if target.id != 0 { rl.UnloadRenderTexture(target) }
        target = rl.LoadRenderTexture(i32(width), i32(height))
    }
    rl.BeginTextureMode(target)
    rl.ClearBackground({background.r, background.g, background.b, 255})
    gr.DrawerDraw(&drawer, s, atlas, snap)
    rl.EndTextureMode()
    return &target.texture, true
}

particlesPixels :: proc(width, height: int, out: []u8) {
    image: rl.Image = rl.LoadImageFromTexture(target.texture)
    defer rl.UnloadImage(image)
    source: [^]u8 = cast([^]u8)image.data
    row: int = width * 4
    for y in 0 ..< height { copy(out[y * row:][:row], source[(height - 1 - y) * row:][:row]) }
}

particlesUploaded :: proc() -> int {
    return drawer.uploaded
}
