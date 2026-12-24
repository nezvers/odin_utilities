package demo_karl2d

import k2 "../../../karl2d"
import gp ".."
import gk "../glue_karl2d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// The demo's drawer on the Karl2D fork: a render texture in pixels (a camera that changes nothing), the glue's one draw through the 3D layer.
drawer: gk.Drawer
mirror: [demo_common.CAPACITY]k2.R3d_Instance
atlas: k2.Texture
target: k2.Render_Texture
target_size: [2]int
uploaded: int

particlesInstall :: proc() {
    demo_common.particles_drawer = {name = "Karl2D through its 3D layer, the drawn ring copied each frame", init = particlesInit, unload = particlesUnload, render = particlesRender, pixels = particlesPixels, uploaded = particlesUploaded}
}

particlesInit :: proc(pixels: []u8, width, height: int, capacity: int) -> bool {
    assert(capacity == len(mirror))
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    if !kit_karl2d.R3dStart() { return false }
    texture, ok := k2.create_texture(width, height, .RGBA_8_Norm)
    if !ok { return false }
    atlas = texture
    _ = k2.update_texture(atlas, pixels, {0, 0, f32(width), f32(height)})
    return gk.DrawerInit(&drawer, mirror[:])
}

particlesUnload :: proc() {
    gk.DrawerUnload(&drawer)
    if atlas != k2.TEXTURE_NONE { k2.destroy_texture(atlas) }
    if target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(target) }
    atlas, target, target_size = k2.TEXTURE_NONE, {}, {}
}

particlesRender :: proc(s: ^gp.ParticleSystem, width, height: int, snap: f32, background: [3]u8) -> (native: rawptr, flipped: bool) {
    if target.render_target == k2.RENDER_TARGET_NONE || target_size != {width, height} {
        if target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(target) }
        target = k2.create_render_texture(width, height)
        target_size = {width, height}
    }
    k2.set_render_texture(target)
    k2.clear({background.r, background.g, background.b, 255})
    // the shader places the quads in pixels of the 2D camera: the 3D camera of the scene does not matter
    camera3d: k2.R3d_Camera = {position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 100}
    k2.r3d_begin_scene(camera3d, k2.r3d_environment_default())
    uploaded = gp.ParticleSystemDrawCount(s) * size_of(k2.R3d_Instance)   // the layer copies the drawn instances every draw
    gk.DrawerDraw(&drawer, s, atlas, k2.Camera{}, {f32(width), f32(height)}, snap)
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    return &target.texture, false
}

particlesPixels :: proc(width, height: int, out: []u8) {
    read, _, _, ok := k2.r3d_read_pixels(target, context.temp_allocator)
    if !ok { return }
    // GL and WebGL hand the rows of a render texture bottom first
    if k2.RENDER_BACKEND_NAME == "gl" || k2.RENDER_BACKEND_NAME == "webgl" {
        for y in 0 ..< height { copy(out[y * width * 4:][:width * 4], read[(height - 1 - y) * width * 4:][:width * 4]) }
    } else {
        copy(out[:width * height * 4], read)
    }
}

particlesUploaded :: proc() -> int {
    return uploaded
}
