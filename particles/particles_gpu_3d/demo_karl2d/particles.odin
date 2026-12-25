package demo_karl2d

import "core:math/linalg"
import k2 "../../../karl2d"
import gp ".."
import gk "../glue_karl2d"
import kit_karl2d "../../../demo_kit/glue_karl2d"
import demo_common "../demo_common"

// The demo's drawer on the 3D layer of the Karl2D fork: render textures for the picture and the scene's depth, the layer's camera, the
// glue's one draw.
drawer: gk.Drawer
depth_shader: k2.R3d_Shader
cube: k2.R3d_Mesh
atlas: k2.Texture
target: k2.Render_Texture
depth_target: k2.Render_Texture
target_size: [2]int
depth_far: f32
uploaded: int
sync_target: k2.Render_Texture

particlesInstall :: proc() {
    demo_common.particles_drawer = {name = "Karl2D 3D layer, an instance buffer that keeps the ring", init = particlesInit, unload = particlesUnload, render = particlesRender, depth = particlesDepth, pixels = particlesPixels, uploaded = particlesUploaded, sync = particlesSync, gpu_ms = particlesGpuMs, sort_output = .ORDER}
}

particlesInit :: proc(pixels: []u8, width, height: int, capacity: int) -> bool {
    // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
    if !kit_karl2d.R3dStart() { return false }
    texture, ok := k2.create_texture(width, height, .RGBA_8_Norm)
    if !ok { return false }
    atlas = texture
    _ = k2.update_texture(atlas, pixels, {0, 0, f32(width), f32(height)})
    shader_ok: bool
    depth_shader, shader_ok = gk.DepthShaderCreate()
    if !shader_ok { return false }
    data: k2.R3d_Mesh_Data = k2.r3d_mesh_data_cube({1, 1, 1})
    defer k2.r3d_mesh_data_destroy(&data)
    mesh_ok: bool
    cube, mesh_ok = k2.r3d_mesh_create_from_data(data)
    return mesh_ok && gk.DrawerInit(&drawer, capacity)
}

particlesUnload :: proc() {
    gk.DrawerUnload(&drawer)
    if depth_shader != {} { k2.r3d_shader_destroy(depth_shader) }
    if cube != {} { k2.r3d_mesh_destroy(cube) }
    if atlas != k2.TEXTURE_NONE { k2.destroy_texture(atlas) }
    if target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(target) }
    if depth_target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(depth_target) }
    if sync_target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(sync_target) }
    depth_shader, cube = {}, {}
    atlas, target, depth_target, sync_target, target_size = k2.TEXTURE_NONE, {}, {}, {}, {}
}

// the scene's boxes, with `depth` the depth shader's material (for soft particles), else in their flat colours
// The depth target is a float texture with the distance in r as a share of far; `-define:PARTICLES_DEPTH_PACKED=true` makes it RGBA8 with
// the distance packed in 24 bits of rgb, the form raylib uses. Both cost the same: sixteen fires 0.33 to 0.35 ms of particle draw on
// D3D11 either way, 0.32 packed and 0.33 float on GL (2026-12-25, two launches each).
DEPTH_FLOAT :: !#config(PARTICLES_DEPTH_PACKED, false)

draw_scene :: proc(depth: bool, far: f32) {
    boxes: [3]demo_common.SceneBox = demo_common.SCENE_BOXES
    for box in boxes {
        material: k2.R3d_Material
        if depth {
            material = gk.DepthMaterial(depth_shader, far, DEPTH_FLOAT)
        } else {
            material = k2.r3d_material_default()
            material.unlit = true
            material.tint = {f32(box.color.r) / 255, f32(box.color.g) / 255, f32(box.color.b) / 255, 1}
        }
        transform: k2.Mat4 = linalg.matrix4_translate_f32(box.center) * linalg.matrix4_scale_f32(box.size)
        k2.r3d_draw_one(cube, material, transform)
    }
}

particlesRender :: proc(s: ^gp.ParticleSystem, view: demo_common.ParticlesView, width, height: int, background: [3]u8, softness, thickness: f32, sorted: []gp.GpuParticle = nil, order: []f32 = nil) -> (native: rawptr, flipped: bool) {
    if target.render_target == k2.RENDER_TARGET_NONE || target_size != {width, height} {
        if target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(target) }
        if depth_target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(depth_target) }
        // 8 bits a channel: the picture needs no more (a float target blended the big sprites at four times the bytes: sixteen fires 1.8 to
        // 2.7 ms of GPU time against 0.3 to 0.6 on raylib). The depth target is not blended, so float costs nothing there.
        target = k2.create_render_texture(width, height, format = .RGBA_8_Norm)
        depth_target = k2.create_render_texture(width, height, format = .RGBA_32_Float if DEPTH_FLOAT else .RGBA_8_Norm)
        target_size = {width, height}
    }
    camera: k2.R3d_Camera = {position = view.eye, target = view.target, up = {0, 1, 0}, fov_y_degrees = view.fov_degrees, near = view.near, far = view.far}
    depth_far = view.far

    // the scene's depth, for soft particles
    k2.set_render_texture(depth_target)
    k2.clear(gk.DEPTH_CLEAR)
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    draw_scene(true, view.far)
    k2.r3d_end_scene()

    k2.set_render_texture(target)
    k2.clear({background.r, background.g, background.b, 255})
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    draw_scene(false, view.far)
    scene: gk.SceneDepth = {texture = depth_target.texture, far = view.far, softness = softness, thickness = thickness, float = DEPTH_FLOAT} if softness > 0 else {}
    if order != nil {
        gk.DrawerDrawSorted(&drawer, s, order, atlas, scene = scene)
    } else {
        gk.DrawerDraw(&drawer, s, atlas, scene = scene)
    }
    uploaded = drawer.uploaded
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    // the 3D layer draws into a render texture as the 2D layer does on every backend (GL keeps its own row order and marks the texture),
    // so Karl2D's draw shows it upright
    return &target.texture, false
}

particlesDepth :: proc(x, y: int) -> f32 {
    // both readers hand the rows top first on every backend
    when DEPTH_FLOAT {
        values, value_width, _, float_ok := k2.r3d_read_pixels_float(depth_target, context.temp_allocator)
        if !float_ok { return -1 }
        return values[(y * value_width + x) * 4] * depth_far
    }
    read, width, _, ok := k2.r3d_read_pixels(depth_target, context.temp_allocator)
    if !ok { return -1 }
    at: int = (y * width + x) * 4
    return gp.ParticleDepthUnpack({read[at], read[at + 1], read[at + 2]}, depth_far)
}

particlesPixels :: proc(width, height: int, out: []u8) {
    read, _, _, ok := k2.r3d_read_pixels(target, context.temp_allocator)
    if !ok { return }
    // r3d_read_pixels hands the rows top first on every backend
    copy(out[:width * height * 4], read)
}

particlesUploaded :: proc() -> int {
    return uploaded
}

particlesGpuMs :: proc() -> (f32, bool) {
    return gk.DrawerGpuMs(&drawer)
}

// the GPU runs the commands in order, so the read of a clear after the frame's draws waits for them; one pixel keeps the read itself cheap
particlesSync :: proc() {
    if sync_target.render_target == k2.RENDER_TARGET_NONE { sync_target = k2.create_render_texture(1, 1) }
    k2.set_render_texture(sync_target)
    k2.clear(k2.BLACK)
    _, _, _, _ = k2.r3d_read_pixels(sync_target, context.temp_allocator)
    k2.set_render_texture(nil)
}
