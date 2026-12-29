package demo_raylib

import rl "vendor:raylib"
import splats ".."
import demo_common "../demo_common"
import sr "../glue_raylib"
import rr "../../rendering/glue_raylib"

drawer: sr.Drawer
target: rr.RenderTarget
sync_target: rr.RenderTarget
scratch: [demo_common.SPLATS_MAX]rl.Matrix
scene_color: rl.Texture2D // the picture of the objects, drawn under the splats
scene_softness: f32       // 0: no objects this frame

splatsInstall :: proc() {
    demo_common.splats_drawer = {name = "raylib instanced quads", init = splatsInit, unload = splatsUnload, render = splatsRender, pixels = splatsPixels, sh_set = splatsSetSh, sh_alloc = splatsAllocSh, sh_update = splatsUpdateSh, scene_set = splatsSetScene, scene_clear = splatsClearScene, sync = splatsSync}
}

splatsInit :: proc() -> bool {
    return sr.DrawerInit(&drawer)
}

splatsUnload :: proc() {
    sr.DrawerUnload(&drawer)
    rr.TargetUnload(&target)
    rr.TargetUnload(&sync_target)
    if scene_color.id != 0 { rl.UnloadTexture(scene_color) }
    scene_color = {}
}

splatsSetScene :: proc(color: []u8, depth: []f32, width, height: int, softness: f32) {
    if !sr.DrawerSetScene(&drawer, depth, width, height) { return }
    if scene_color.id != 0 && (int(scene_color.width) != width || int(scene_color.height) != height) {
        rl.UnloadTexture(scene_color)
        scene_color = {}
    }
    if scene_color.id == 0 {
        scene_color = rl.LoadTextureFromImage({data = raw_data(color), width = i32(width), height = i32(height), mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8})
        rl.SetTextureFilter(scene_color, .BILINEAR)
    } else {
        rl.UpdateTexture(scene_color, raw_data(color))
    }
    scene_softness = softness
}

splatsClearScene :: proc() {
    scene_softness = 0
}

splatsSetSh :: proc(coefficients: []f16, degree: int, splat_count: int) -> bool {
    return sr.DrawerSetSh(&drawer, coefficients, degree, splat_count)
}

splatsAllocSh :: proc(splat_count: int) -> bool {
    return sr.DrawerAllocSh(&drawer, splat_count)
}

splatsUpdateSh :: proc(coefficients: []f16, degree: int, first, count: int) {
    sr.DrawerUpdateSh(&drawer, coefficients, degree, first, count)
}

// The picture in the render target, upside down (OpenGL), alpha still opaque
splatsRender :: proc(all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, width, height: int, background: [3]u8, sh: ^splats.ShView) -> (native: rawptr, flipped: bool) {
    if !rr.TargetFit(&target, width, height) { return nil, false }
    rl.BeginTextureMode(target.texture)
    rl.ClearBackground({background.r, background.g, background.b, 255})
    if scene_softness > 0 {
        rl.DrawTexturePro(scene_color, {0, 0, f32(scene_color.width), f32(scene_color.height)}, {0, 0, f32(width), f32(height)}, {0, 0}, 0, rl.WHITE)
    }
    sr.DrawerDraw(&drawer, all, projected, order, view, scratch[:], sh, scene_softness)
    rl.EndTextureMode()
    return &target.texture.texture, true
}

// a read of a 1 x 1 target after a clear: the GPU runs in order, so it returns when the work sent before is done
splatsSync :: proc() {
    if !rr.TargetFit(&sync_target, 1, 1) { return }
    rl.BeginTextureMode(sync_target.texture)
    rl.ClearBackground(rl.BLACK)
    rl.EndTextureMode()
    pixel: [4]u8
    rr.TargetRead(&sync_target, pixel[:])
}

splatsPixels :: proc(all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, width, height: int, background: [3]u8, out: []u8, sh: ^splats.ShView) {
    _, _ = splatsRender(all, projected, order, view, width, height, background, sh)
    // the blend leaves the alpha of the target as it came out: the picture is opaque
    rr.TargetRead(&target, out, opaque = true)
}
