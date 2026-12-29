package demo_raylib

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import gp ".."
import gr "../glue_raylib"
import demo_common "../demo_common"
import rr "../../../rendering/glue_raylib"

// The demo's drawer on raylib: a render texture in pixels (no camera), the glue's one instanced draw.
drawer: gr.Drawer
atlas: rl.Texture2D
target: rr.RenderTarget
sync_target: rr.RenderTarget

particlesInstall :: proc() {
    demo_common.particles_drawer = {name = "raylib, a GPU buffer that keeps the ring", init = particlesInit, unload = particlesUnload, render = particlesRender, pixels = particlesPixels, uploaded = particlesUploaded, sync = particlesSync}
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
    rr.TargetUnload(&target)
    rr.TargetUnload(&sync_target)
    atlas = {}
}

// The picture in the render target, upside down (OpenGL)
particlesRender :: proc(s: ^gp.ParticleSystem, width, height: int, snap: f32, background: [3]u8, y_up: bool) -> (native: rawptr, flipped: bool) {
    if !rr.TargetFit(&target, width, height) { return nil, false }
    rl.BeginTextureMode(target.texture)
    rl.ClearBackground({background.r, background.g, background.b, 255})
    if y_up {
        // a y up world from the bottom of the picture, what Karl2D's Camera.flip_y gives
        rlgl.PushMatrix()
        rlgl.Translatef(0, f32(height), 0)
        rlgl.Scalef(1, -1, 1)
    }
    gr.DrawerDraw(&drawer, s, atlas, snap, y_up = y_up)
    if y_up { rlgl.PopMatrix() }
    rl.EndTextureMode()
    return &target.texture.texture, true
}

particlesPixels :: proc(width, height: int, out: []u8) {
    rr.TargetRead(&target, out)
}

// a read of a 1 x 1 target after a clear: the GPU runs in order, so it returns when the work sent before is done
particlesSync :: proc() {
    if !rr.TargetFit(&sync_target, 1, 1) { return }
    rl.BeginTextureMode(sync_target.texture)
    rl.ClearBackground(rl.BLACK)
    rl.EndTextureMode()
    pixel: [4]u8
    rr.TargetRead(&sync_target, pixel[:])
}

particlesUploaded :: proc() -> int {
    return drawer.uploaded
}
