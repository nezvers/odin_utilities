package demo_karl2d

import k2 "../../karl2d"
import kit_karl2d "../../demo_kit/glue_karl2d"
import splats ".."
import demo_common "../demo_common"
import sk "../glue_karl2d"
import rk "../../rendering/glue_karl2d"

drawer: sk.Drawer
target: rk.RenderTarget
sync_target: rk.RenderTarget
scratch: [demo_common.SPLATS_MAX]sk.SplatInstance
scene_color: k2.Texture // the picture of the objects, drawn under the splats
scene_size: [2]int
scene_softness: f32     // 0: no objects this frame

// A value, so that main assigns it in one line (the web page tool carries such lines over to its host)
splatsDrawer :: proc() -> demo_common.SplatsDrawer {
    return {name = "Karl2D 3D layer, instanced quads", init = splatsInit, unload = splatsUnload, render = splatsRender, pixels = splatsPixels, sh_set = splatsSetSh, sh_alloc = splatsAllocSh, sh_update = splatsUpdateSh, scene_set = splatsSetScene, scene_clear = splatsClearScene, sync = splatsSync}
}

splatsInit :: proc() -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    ensure(kit_karl2d.R3dStart())
    return sk.DrawerInit(&drawer)
}

splatsUnload :: proc() {
    sk.DrawerUnload(&drawer)
    rk.TargetUnload(&target)
    rk.TargetUnload(&sync_target)
    if scene_color != k2.TEXTURE_NONE { k2.destroy_texture(scene_color) }
    scene_color = k2.TEXTURE_NONE
}

splatsSetScene :: proc(color: []u8, depth: []f32, width, height: int, softness: f32) {
    if !sk.DrawerSetScene(&drawer, depth, width, height) { return }
    if scene_color != k2.TEXTURE_NONE && scene_size != {width, height} {
        k2.destroy_texture(scene_color)
        scene_color = k2.TEXTURE_NONE
    }
    if scene_color == k2.TEXTURE_NONE {
        ok: bool
        scene_color, ok = k2.create_texture(width, height, .RGBA_8_Norm)
        if !ok { return }
        scene_size = {width, height}
    }
    if !k2.update_texture(scene_color, color[:width * height * 4], {0, 0, f32(width), f32(height)}) { return }
    scene_softness = softness
}

splatsClearScene :: proc() {
    scene_softness = 0
}

splatsSetSh :: proc(coefficients: []f16, degree: int, splat_count: int) -> bool {
    return sk.DrawerSetSh(&drawer, coefficients, degree, splat_count)
}

splatsAllocSh :: proc(splat_count: int) -> bool {
    return sk.DrawerAllocSh(&drawer, splat_count)
}

splatsUpdateSh :: proc(coefficients: []f16, degree: int, first, count: int) {
    _ = sk.DrawerUpdateSh(&drawer, coefficients, degree, first, count)
}

// The picture in the render target (the blend leaves the alpha of the target opaque)
splatsRender :: proc(all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, width, height: int, background: [3]u8, sh: ^splats.ShView) -> (native: rawptr, flipped: bool) {
    if !rk.TargetFit(&target, width, height) { return nil, false }
    k2.set_render_texture(target.texture)
    k2.clear({background.r, background.g, background.b, 255})
    // the shader places every quad itself, in pixels of the view: any camera will do
    camera: k2.R3d_Camera = {position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 100}
    if scene_softness > 0 {
        k2.draw_texture_fit(scene_color, {0, 0, f32(scene_size.x), f32(scene_size.y)}, {0, 0, f32(width), f32(height)}, {}, 0)
    }
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    sk.DrawerDraw(drawer, all, projected, order, view, scratch[:], sh, scene_softness)
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    return &target.texture.texture, false
}

// a read of a 1 x 1 target after a clear: the GPU runs in order, so it returns when the work sent before is done
splatsSync :: proc() {
    if !rk.TargetFit(&sync_target, 1, 1) { return }
    k2.set_render_texture(sync_target.texture)
    k2.clear(k2.BLACK)
    pixel: [4]u8
    rk.TargetRead(&sync_target, pixel[:])
    k2.set_render_texture(nil)
}

splatsPixels :: proc(all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, width, height: int, background: [3]u8, out: []u8, sh: ^splats.ShView) {
    _, _ = splatsRender(all, projected, order, view, width, height, background, sh)
    rk.TargetRead(&target, out, opaque = true)
}
