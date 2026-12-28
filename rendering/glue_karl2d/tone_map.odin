package render_karl2d

// The float scene target and the tone map pass of the official Box3D renderer through the 3D layer, the same steps as glue_raylib's
// tone_map.odin: the caller draws its scene with shaders that call `r_tonemap` with a negative saturation (linear light out,
// rendering/shaders) into `scene`, then, in the display target's r3d_begin_scene / r3d_end_scene, `ToneMapDraw` writes exposure, AgX and
// saturation over every pixel (one full screen triangle, shaders/tone_map_karl2d.*); what is drawn after it (outlines, overlays, labels) is in
// display colours. The layer has no half float target, so `scene` is RGBA32F. Not in a browser: WebGL 2 blends into a float32 target only
// with EXT_float_blend, so `ToneMapFit` fails there and the caller tone maps per fragment.
//
//     tone: ToneMap
//     ToneMapLoad(&tone)
//     each frame:
//     if ToneMapFit(&tone, width, height) { k2.set_render_texture(tone.scene.texture); ...the scene in linear light... }
//     k2.set_render_texture(display); r3d_begin_scene(...); ToneMapDraw(&tone, {exposure_ev, saturation}); ...; r3d_end_scene()

import "core:strings"
import k2 "../../karl2d"
import rshaders "../shaders"

@(private = "file")
TONE_GLSL :: #load("shaders/tone_map_karl2d.glsl", string)
@(private = "file")
TONE_HLSL :: #load("shaders/tone_map_karl2d.hlsl", string)
@(private = "file")
TONE_MARKER :: "//R_LIGHTING"

// No float blending in WebGL 2 without an extension
TONE_MAP_AVAILABLE :: ODIN_ARCH != .wasm32 && ODIN_ARCH != .wasm64p32

ToneMap :: struct {
    scene:    RenderTarget,                 // RGBA32F, the linear light of the scene, with the layer's depth buffer
    shader:   k2.R3d_Shader,
    triangle: k2.R3d_Mesh,
    instance: k2.R3d_Instance_Buffer,       // one instance that the shader does not read
}

// After the layer started (`r3d_init`). False when the shader did not compile or there is no float blending.
ToneMapLoad :: proc(t: ^ToneMap) -> bool {
    when !TONE_MAP_AVAILABLE { return false }
    glsl: string = TONE_GLSL
    hlsl: string = TONE_HLSL
    glsl_at: int = strings.index(glsl, TONE_MARKER)
    hlsl_at: int = strings.index(hlsl, TONE_MARKER)
    assert(glsl_at >= 0 && hlsl_at >= 0)
    ok: bool
    t.shader, ok = k2.r3d_shader_create({
        glsl = strings.concatenate({glsl[:glsl_at], rshaders.LIGHTING_GLSL, glsl[glsl_at + len(TONE_MARKER):]}, context.temp_allocator),
        hlsl = strings.concatenate({hlsl[:hlsl_at], rshaders.LIGHTING_HLSL, hlsl[hlsl_at + len(TONE_MARKER):]}, context.temp_allocator),
        instance_texels = 1,
    })
    if !ok { return false }
    corners: [3]k2.R3d_Vertex = {{position = {1, 0, 0}}, {position = {0, 1, 0}}, {position = {0, 0, 1}}}
    t.triangle, ok = k2.r3d_mesh_create(corners[:], {0, 1, 2})
    if !ok { return false }
    t.instance, ok = k2.r3d_instance_buffer_create(1, 1)
    if !ok { return false }
    zero: [4]f32
    k2.r3d_instance_buffer_update(t.instance, 0, &zero, 1)
    return true
}

ToneMapUnload :: proc(t: ^ToneMap) {
    TargetUnload(&t.scene)
    if t.shader != {} { k2.r3d_shader_destroy(t.shader) }
    if t.triangle != {} { k2.r3d_mesh_destroy(t.triangle) }
    if t.instance != {} { k2.r3d_instance_buffer_destroy(t.instance) }
    t^ = {}
}

// The scene target for a view of `width` x `height`, made again only when the size changed. False without the pass or the target: draw as
// before then.
ToneMapFit :: proc(t: ^ToneMap, width, height: int) -> bool {
    if t.shader == {} || width <= 0 || height <= 0 { return false }
    return TargetFit(&t.scene, width, height, .RGBA_32_Float)
}

// Writes the tone mapped scene over every pixel of the target that is drawn (of the size given to `ToneMapFit`), inside its
// r3d_begin_scene / r3d_end_scene and before anything else; `tone` is (exposure EV, saturation) as `r_tonemap` takes it
ToneMapDraw :: proc(t: ^ToneMap, tone: [2]f32) {
    if t.shader == {} || t.scene.texture.render_target == k2.RENDER_TARGET_NONE { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = t.shader
    material.unlit = true
    material.double_sided = true
    material.nearest = true
    material.albedo = t.scene.texture.texture
    material.user[0] = {tone.x, tone.y, 0, 0}
    k2.r3d_draw_buffer(t.triangle, material, t.instance, 1)
}
