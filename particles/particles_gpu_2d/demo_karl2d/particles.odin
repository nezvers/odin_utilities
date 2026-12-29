package demo_karl2d

import k2 "../../../karl2d"
import gp ".."
import gk "../glue_karl2d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import rk "../../../rendering/glue_karl2d"

// The demo's drawer on the Karl2D fork: a render texture in pixels (a camera that changes nothing), the glue's one draw through the 3D layer.
drawer: gk.Drawer
atlas: k2.Texture
target: rk.RenderTarget
sync_target: rk.RenderTarget
uploaded: int

particlesInstall :: proc() {
    demo_common.particles_drawer = {name = "Karl2D through its 3D layer, an instance buffer that keeps the ring", init = particlesInit, unload = particlesUnload, render = particlesRender, pixels = particlesPixels, uploaded = particlesUploaded, sync = particlesSync}
}

particlesInit :: proc(pixels: []u8, width, height: int, capacity: int) -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    if !kit_karl2d.R3dStart() { return false }
    texture, ok := k2.create_texture(width, height, .RGBA_8_Norm)
    if !ok { return false }
    atlas = texture
    _ = k2.update_texture(atlas, pixels, {0, 0, f32(width), f32(height)})
    return gk.DrawerInit(&drawer, capacity)
}

particlesUnload :: proc() {
    gk.DrawerUnload(&drawer)
    if atlas != k2.TEXTURE_NONE { k2.destroy_texture(atlas) }
    rk.TargetUnload(&target)
    rk.TargetUnload(&sync_target)
    atlas = k2.TEXTURE_NONE
}

particlesRender :: proc(s: ^gp.ParticleSystem, width, height: int, snap: f32, background: [3]u8, y_up: bool) -> (native: rawptr, flipped: bool) {
    if !rk.TargetFit(&target, width, height, .RGBA_8_Norm) { return nil, false }
    k2.set_render_texture(target.texture)
    k2.clear({background.r, background.g, background.b, 255})
    // the shader places the quads in pixels of the 2D camera: the 3D camera of the scene does not matter
    camera3d: k2.R3d_Camera = {position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 100}
    k2.r3d_begin_scene(camera3d, k2.r3d_environment_default())
    gk.DrawerDraw(&drawer, s, atlas, k2.Camera{flip_y = y_up}, {f32(width), f32(height)}, snap)
    uploaded = drawer.uploaded
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    return &target.texture.texture, false
}

particlesPixels :: proc(width, height: int, out: []u8) {
    rk.TargetRead(&target, out)
}

// a read of a 1 x 1 target after a clear: the GPU runs in order, so it returns when the work sent before is done
particlesSync :: proc() {
    if !rk.TargetFit(&sync_target, 1, 1) { return }
    k2.set_render_texture(sync_target.texture)
    k2.clear(k2.BLACK)
    pixel: [4]u8
    rk.TargetRead(&sync_target, pixel[:])
    k2.set_render_texture(nil)
}

particlesUploaded :: proc() -> int {
    return uploaded
}
