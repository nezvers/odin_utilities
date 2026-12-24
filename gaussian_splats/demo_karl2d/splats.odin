package demo_karl2d

import k2 "../../karl2d"
import kit_karl2d "../../demo_kit/glue_karl2d"
import splats ".."
import demo_common "../demo_common"
import sk "../glue_karl2d"

drawer: sk.Drawer
target: k2.Render_Texture
target_size: [2]int
scratch: [demo_common.SPLATS_MAX]k2.R3d_Instance

// A value, so that main assigns it in one line (the web page tool carries such lines over to its host)
splatsDrawer :: proc() -> demo_common.SplatsDrawer {
    return {name = "Karl2D 3D layer, instanced quads", init = splatsInit, unload = splatsUnload, render = splatsRender, pixels = splatsPixels, sh_set = splatsSetSh, sh_alloc = splatsAllocSh, sh_update = splatsUpdateSh}
}

splatsInit :: proc() -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    ensure(kit_karl2d.R3dStart())
    return sk.DrawerInit(&drawer)
}

splatsUnload :: proc() {
    sk.DrawerUnload(&drawer)
    if target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(target) }
    target = {}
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
    if target.render_target == k2.RENDER_TARGET_NONE || target_size != {width, height} {
        if target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(target) }
        target = k2.create_render_texture(width, height)
        target_size = {width, height}
    }
    k2.set_render_texture(target)
    k2.clear({background.r, background.g, background.b, 255})
    // the shader places every quad itself, in pixels of the view: any camera will do
    camera: k2.R3d_Camera = {position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 100}
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    sk.DrawerDraw(drawer, all, projected, order, view, scratch[:], sh)
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    return &target.texture, false
}

splatsPixels :: proc(all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, width, height: int, background: [3]u8, out: []u8, sh: ^splats.ShView) {
    _, _ = splatsRender(all, projected, order, view, width, height, background, sh)
    read, _, _, ok := k2.r3d_read_pixels(target, context.temp_allocator)
    if ok {
        copy(out[:width * height * 4], read)
        for i in 0 ..< width * height { out[i * 4 + 3] = 255 }
    }
}
