package render_karl2d

// The half resolution pass of a hook (`SceneHook.half`), for any draw that blends big fills in the TRANSPARENT stage: particles, splats. The
// scene drawer calls the hook in `.HALF_DEPTH` (before the shadows) and `.HALF` (after them), both outside the layer's scenes:
//
//     .HALF_DEPTH:  rk.HookHalfDepth(&half, view)
//     .HALF:        if rk.HookHalfBegin(&half, view) {                 // the cleared half colour target is the render texture
//                       k2.r3d_begin_scene(view.camera, view.environment)
//                       ... draw with the half depth `half.depth.texture.texture` (the linear view depth of the nearest surface of each 2 x 2 block) ...
//                       k2.r3d_end_scene()
//                   }
//     .TRANSPARENT: rk.HookHalfComposite(&half)                        // when the .HALF stage drew, before the full size draws
//
// The arithmetic of the depth test and the composite is shaders/half.glsl.

import k2 "../../karl2d"
import "core:strings"
import rshaders "../shaders"

HOOK_HALF_GLSL :: #load("shaders/hook_half_karl2d.glsl", string)
HOOK_HALF_HLSL :: #load("shaders/hook_half_karl2d.hlsl", string)

HookHalf :: struct {
    colour, depth: RenderTarget,       // half the picture's size (rounded up): the draws (the scene's colour format), the nearest depth of each block (RGBA_32_Float)
    shader:        k2.R3d_Shader,      // both whole target passes, material_user[0].z picks one
    mesh:          k2.R3d_Mesh,        // a quad, put over the whole target by the shader
    // one instance of its own, never written (the shader ignores it): r3d_draw maps the layer's whole shared instance texture on D3D11,
    // about 0.2 ms a call
    instance:      k2.R3d_Instance_Buffer,
    scene_depth:   k2.Texture,         // the drawer's linear view depth of this frame
    ready:         bool,               // `HookHalfDepth` made the half depth of this frame
}

// Compiles the shader and makes the quad. False when one failed (or the layer was not started).
HookHalfLoad :: proc(h: ^HookHalf) -> bool {
    h^ = {}
    glsl, _ := strings.replace(HOOK_HALF_GLSL, "//R_HALF", rshaders.HALF_GLSL, 1, context.temp_allocator)
    hlsl, _ := strings.replace(HOOK_HALF_HLSL, "//R_HALF", rshaders.HALF_HLSL, 1, context.temp_allocator)
    ok: bool
    h.shader, ok = k2.r3d_shader_create({glsl = glsl, hlsl = hlsl})
    if !ok { return false }
    vertices: [4]k2.R3d_Vertex = {
        {position = {-1, -1, 0}, normal = {0, 0, 1}, uv = {0, 1}, color = k2.WHITE},
        {position = {1, -1, 0}, normal = {0, 0, 1}, uv = {1, 1}, color = k2.WHITE},
        {position = {1, 1, 0}, normal = {0, 0, 1}, uv = {1, 0}, color = k2.WHITE},
        {position = {-1, 1, 0}, normal = {0, 0, 1}, uv = {0, 0}, color = k2.WHITE},
    }
    indices: [6]u32 = {0, 1, 2, 0, 2, 3}
    h.mesh, ok = k2.r3d_mesh_create(vertices[:], indices[:])
    if ok { h.instance, ok = k2.r3d_instance_buffer_create(1) }
    if !ok {
        HookHalfUnload(h)
        return false
    }
    return true
}

HookHalfUnload :: proc(h: ^HookHalf) {
    if h.shader != {} { k2.r3d_shader_destroy(h.shader) }
    if h.mesh != {} { k2.r3d_mesh_destroy(h.mesh) }
    if h.instance != {} { k2.r3d_instance_buffer_destroy(h.instance) }
    TargetUnload(&h.colour)
    TargetUnload(&h.depth)
    h^ = {}
}

// The `.HALF_DEPTH` stage: fits the half targets and writes the nearest depth of each 2 x 2 block of `view.depth`
HookHalfDepth :: proc(h: ^HookHalf, view: SceneHookView) {
    h.ready = false
    if view.stage != .HALF_DEPTH || view.depth == k2.TEXTURE_NONE { return }
    half_w, half_h: int = (view.width + 1) / 2, (view.height + 1) / 2
    colour: k2.Pixel_Format = .RGBA_16_Float if view.linear else .RGBA_8_Norm
    if !TargetFit(&h.colour, half_w, half_h, colour) || !TargetFit(&h.depth, half_w, half_h, .RGBA_32_Float) { return }
    h.scene_depth = view.depth
    k2.set_render_texture(h.depth.texture)
    k2.clear({0, 0, 0, 0})
    k2.r3d_begin_scene(HOOK_WHOLE_TARGET_CAMERA, k2.r3d_environment_default())
    k2.r3d_draw_buffer(h.mesh, hookHalfMaterial(h, 0), h.instance, 1)
    k2.r3d_end_scene()
    h.ready = true
}

// The `.HALF` stage: the cleared half colour target is the render texture. False when `HookHalfDepth` made nothing.
HookHalfBegin :: proc(h: ^HookHalf, view: SceneHookView) -> bool {
    if view.stage != .HALF || !h.ready { return false }
    k2.set_render_texture(h.colour.texture)
    k2.clear({0, 0, 0, 0})
    return true
}

// Lays the half picture over the picture: call it in the `.TRANSPARENT` stage, inside the picture's scene (the quad is drawn at the nearest
// depth, so the scene's depth test passes it), premultiplied.
HookHalfComposite :: proc(h: ^HookHalf) {
    material: k2.R3d_Material = hookHalfMaterial(h, 1)
    material.blend = true
    material.blend_mode = .Premultiplied
    material.albedo = h.colour.texture.texture
    material.occlusion_map = h.depth.texture.texture
    k2.r3d_draw_buffer(h.mesh, material, h.instance, 1)
}

// the passes ignore the camera: the quad is put over the whole target in clip space
@(private = "file")
HOOK_WHOLE_TARGET_CAMERA :: k2.R3d_Camera{position = {0, 0, 1}, target = {0, 0, 0}, up = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 10}

@(private = "file")
hookHalfMaterial :: proc(h: ^HookHalf, pass: f32) -> k2.R3d_Material {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = h.shader
    material.unlit = true
    material.double_sided = true
    material.emissive_map = h.scene_depth
    material.user[0] = {0, 0, pass, 0}
    return material
}
