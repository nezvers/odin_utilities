package gpu_particles_karl2d

// The half resolution pass (the core's shaders/particle_half.glsl says how it works): big blended sprites drawn into a target of half the
// width and height, a quarter of the fill, and laid over the picture with a depth aware upsample. Per frame, after the scene's depth texture:
//
//     gk.HalfPassBegin(&half, &drawer, scene)        // the nearest depth of each 2 x 2 block, then the cleared half target is the render texture
//     k2.r3d_begin_scene(camera, environment)
//     gk.DrawerDraw(&drawer, system, atlas, scene = gk.HalfPassScene(&half, scene))
//     k2.r3d_end_scene()
//     ... the picture: set_render_texture, clear, r3d_begin_scene, the scene ...
//     gk.HalfPassComposite(&half, &drawer)            // inside the picture's scene, after its opaque draws
//
// `scene` is the SceneDepth of the full picture (its texture is the depth texture the glue's depth materials wrote); its softness may be 0
// (the hard edge: the shader tests the depth then).

import k2 "../../../karl2d"
import "core:strings"
import gp ".."
import rsh "../../../rendering/shaders"
import rk "../../../rendering/glue_karl2d"

HALF_KARL2D_GLSL :: #load("shaders/half_karl2d.glsl", string)
HALF_KARL2D_HLSL :: #load("shaders/half_karl2d.hlsl", string)

HalfPass :: struct {
    colour, depth: rk.RenderTarget, // half the picture's size (rounded up): the particles, the nearest depth of each block
    shader:        k2.R3d_Shader,   // both whole target passes, material_user[0].z picks one
    // one instance of its own, never written (the shader ignores it): r3d_draw / r3d_draw_one map the layer's whole shared instance
    // texture on D3D11, about 0.2 ms a call here (the downsample and the composite each cost that until they drew from this)
    instance:      k2.R3d_Instance_Buffer,
    scene:         SceneDepth,      // the full picture's depth, from HalfPassBegin
    ready:         bool,            // `HookHalfDepth` made the half depth of this frame
}

// Compiles the shader of the pass. False when it did not compile (or the layer was not started).
HalfPassLoad :: proc(h: ^HalfPass) -> bool {
    h^ = {}
    glsl, _ := strings.replace(HALF_KARL2D_GLSL, "//PARTICLE_DEPTH", gp.PARTICLE_DEPTH_GLSL, 1, context.temp_allocator)
    glsl, _ = strings.replace(glsl, "//PARTICLE_HALF", rsh.HALF_GLSL, 1, context.temp_allocator)
    hlsl, _ := strings.replace(HALF_KARL2D_HLSL, "//PARTICLE_DEPTH", PARTICLE_DEPTH_HLSL, 1, context.temp_allocator)
    hlsl, _ = strings.replace(hlsl, "//PARTICLE_HALF", rsh.HALF_HLSL, 1, context.temp_allocator)
    ok: bool
    h.shader, ok = k2.r3d_shader_create({glsl = glsl, hlsl = hlsl})
    if !ok { return false }
    h.instance, ok = k2.r3d_instance_buffer_create(1)
    if !ok {
        HalfPassUnload(h)
        return false
    }
    return true
}

HalfPassUnload :: proc(h: ^HalfPass) {
    if h.shader != {} { k2.r3d_shader_destroy(h.shader) }
    if h.instance != {} { k2.r3d_instance_buffer_destroy(h.instance) }
    rk.TargetUnload(&h.colour)
    rk.TargetUnload(&h.depth)
    h^ = {}
}

// Fits the half targets to the `width` x `height` picture whose depth is `scene` (a float or packed depth texture, `scene.float`), writes
// the nearest depth of each 2 x 2 block into the half depth and leaves the half colour target, cleared to 0, as the render texture. Call
// outside a scene. False when a target was not made (nothing was drawn).
HalfPassBegin :: proc(h: ^HalfPass, d: ^Drawer, scene: SceneDepth, width, height: int) -> bool {
    assert(scene.texture != k2.TEXTURE_NONE && scene.far > 0, "the half pass needs the scene's depth texture")
    half_w, half_h: int = (width + 1) / 2, (height + 1) / 2
    if !rk.TargetFit(&h.colour, half_w, half_h, .RGBA_8_Norm) || !rk.TargetFit(&h.depth, half_w, half_h, .RGBA_32_Float if scene.float else .RGBA_8_Norm) { return false }
    h.scene = scene
    k2.set_render_texture(h.depth.texture)
    k2.clear(DEPTH_CLEAR)
    k2.r3d_begin_scene(WHOLE_TARGET_CAMERA, k2.r3d_environment_default())
    k2.r3d_draw_buffer(d.mesh, halfMaterial(h, 0), h.instance, 1)
    k2.r3d_end_scene()
    k2.set_render_texture(h.colour.texture)
    k2.clear({0, 0, 0, 0})
    return true
}

// The half pass in the `.HALF_DEPTH` and `.HALF` stages of rendering's scene drawer (`rk.SceneHook.half`, raylib's `HookHalf` is the same idea):
// `view.depth` is the drawer's linear view depth, the half colour is a float target when the scene's is, and the hook runs the draw itself, in a
// scene of its own (the stages are outside the layer's scene, `.HALF` with the shadows of the frame in `view.environment`; a scene consumes them,
// which is why the downsample is a stage before them). In `.HALF_DEPTH`: `gk.HookHalfDepth(&half, &drawer, view)`. In `.HALF`:
//
//     if gk.HookHalfBegin(&half, view) {                              // the cleared half colour target is the render texture
//         k2.r3d_begin_scene(view.camera, view.environment)
//         gk.DrawerDraw(&drawer, system, atlas, scene = gk.HalfPassScene(&half, gk.SceneDepthFromHook(view, softness, thickness, light, sun)))
//         k2.r3d_end_scene()
//     }
//
// and in the `.TRANSPARENT` stage, before the systems at full size: `gk.HalfPassComposite(&half, &drawer)` when the stage ran.
HookHalfDepth :: proc(h: ^HalfPass, d: ^Drawer, view: rk.SceneHookView) {
    h.ready = false
    if view.stage != .HALF_DEPTH || view.depth == k2.TEXTURE_NONE { return }
    half_w, half_h: int = (view.width + 1) / 2, (view.height + 1) / 2
    colour: k2.Pixel_Format = .RGBA_16_Float if view.linear else .RGBA_8_Norm
    if !rk.TargetFit(&h.colour, half_w, half_h, colour) || !rk.TargetFit(&h.depth, half_w, half_h, .RGBA_32_Float) { return }
    h.scene = {texture = view.depth, far = view.frame.far, float = true, view_depth = true}
    k2.set_render_texture(h.depth.texture)
    k2.clear({0, 0, 0, 0})
    k2.r3d_begin_scene(WHOLE_TARGET_CAMERA, k2.r3d_environment_default())
    k2.r3d_draw_buffer(d.mesh, halfMaterial(h, 0), h.instance, 1)
    k2.r3d_end_scene()
    h.ready = true
}

// The `.HALF` stage: the cleared half colour target is the render texture. False when `HookHalfDepth` made nothing.
HookHalfBegin :: proc(h: ^HalfPass, view: rk.SceneHookView) -> bool {
    if view.stage != .HALF || !h.ready { return false }
    k2.set_render_texture(h.colour.texture)
    k2.clear({0, 0, 0, 0})
    return true
}

// What DrawerDraw takes in the half pass: the half depth, the scene's softness and thickness (none at softness 0: no puff is pushed to
// its near face when no fade hides the rest of it)
HalfPassScene :: proc(h: ^HalfPass, scene: SceneDepth) -> SceneDepth {
    return {texture = h.depth.texture.texture, far = h.scene.far, softness = scene.softness, thickness = scene.thickness if scene.softness > 0 else 0, float = h.scene.float, view_depth = h.scene.view_depth, half = true,
        linear_light = scene.linear_light, light = scene.light, sun = scene.sun, receive = scene.receive}
}

// Lays the half picture over the picture: call it inside the picture's scene, after its opaque draws (the quad is drawn at the nearest
// depth, so the scene's depth test passes it).
HalfPassComposite :: proc(h: ^HalfPass, d: ^Drawer) {
    material: k2.R3d_Material = halfMaterial(h, 1)
    material.blend = true
    material.blend_mode = .Premultiplied
    material.albedo = h.colour.texture.texture
    material.occlusion_map = h.depth.texture.texture
    k2.r3d_draw_buffer(d.mesh, material, h.instance, 1)
}

// the passes ignore the camera: the quad is put over the whole target in clip space
@(private)
WHOLE_TARGET_CAMERA :: k2.R3d_Camera{position = {0, 0, 1}, target = {0, 0, 0}, up = {0, 1, 0}, fov_y_degrees = 60, near = 0.1, far = 10}

@(private)
halfMaterial :: proc(h: ^HalfPass, pass: f32) -> k2.R3d_Material {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = h.shader
    material.unlit = true
    material.double_sided = true
    material.emissive_map = h.scene.texture
    material.user[0] = {h.scene.far, 2 if h.scene.view_depth else 1 if h.scene.float else 0, pass, 0}
    return material
}
