package render_karl2d

// The float scene target and the tone map pass of the official Box3D renderer through the 3D layer, the same steps as glue_raylib's
// tone_map.odin: the caller draws its scene with shaders that call `r_tonemap` with a negative saturation (linear light out,
// rendering/shaders) into `scene`, then, in the display target's r3d_begin_scene / r3d_end_scene, `ToneMapDraw` writes exposure, AgX and
// saturation over every pixel (one full screen triangle, shaders/tone_map_karl2d.*); what is drawn after it (outlines, overlays, labels) is in
// display colours. `scene` is RGBA16F: half the bytes of RGBA32F (on a Steam Deck the RGBA32F target cost 0.35 ms a frame, the half float
// one as little as raylib's), and WebGL 2 blends into it with EXT_color_buffer_float alone (a float32 target also needs EXT_float_blend). A
// browser without that extension fails `ToneMapFit`, and the caller tone maps per fragment.
//
//     tone: ToneMap
//     ToneMapLoad(&tone)
//     each frame:
//     if ToneMapFit(&tone, width, height) { k2.set_render_texture(tone.scene.texture); ...the scene in linear light... }
//     r3d_end_scene(); ToneMapResolve(&tone)
//     k2.set_render_texture(display); r3d_begin_scene(...); ToneMapDraw(&tone, {exposure_ev, saturation}); ...; r3d_end_scene()
//
// `ToneMapFit(..., samples)` over 1 makes the scene target multisampled (the official SCENE_SAMPLE_COUNT 4); `ToneMapResolve` writes its
// samples into the texture that `ToneMapDraw` reads. The layer turns a material's `alpha_to_coverage` into covered samples there (the
// spheres and capsules of box3d).

import "core:strings"
import k2 "../../karl2d"
import rshaders "../shaders"

@(private = "file")
TONE_GLSL :: #load("shaders/tone_map_karl2d.glsl", string)
@(private = "file")
TONE_HLSL :: #load("shaders/tone_map_karl2d.hlsl", string)
@(private = "file")
TONE_MARKER :: "//R_LIGHTING"

ToneMap :: struct {
    scene:    RenderTarget,                 // RGBA16F, the linear light of the scene, with the layer's depth buffer
    shader:   k2.R3d_Shader,
    triangle: k2.R3d_Mesh,
    instance: k2.R3d_Instance_Buffer,       // one instance that the shader does not read
}

// After the layer started (`r3d_init`). False when the shader did not compile.
ToneMapLoad :: proc(t: ^ToneMap) -> bool {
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

// The scene target for a view of `width` x `height` with `samples` per pixel, made again only when the size or the samples changed; a
// backend that refuses the multisampled target gets a single sampled one (`t.scene.samples` says which). False without the pass or the
// target: draw as before then.
ToneMapFit :: proc(t: ^ToneMap, width, height: int, samples: int = 1) -> bool {
    if t.shader == {} || width <= 0 || height <= 0 { return false }
    if samples > 1 && TargetFit(&t.scene, width, height, .RGBA_16_Float, samples) { return true }
    return TargetFit(&t.scene, width, height, .RGBA_16_Float)
}

// Writes the samples of a multisampled scene into its texture (nothing for one sample): after the scene's r3d_end_scene and before the
// display target is set and its scene begun. Not inside a scene: the GL backends end their resolve with the window's framebuffer bound,
// and the 3D draws after it (the tone map triangle, the outlines, the labels) went to the window, over its 2D drawing, instead of the target
ToneMapResolve :: proc(t: ^ToneMap) {
    TargetResolve(&t.scene)
}

// Writes the tone mapped scene over every pixel of the target that is drawn (of the size given to `ToneMapFit`), inside its
// r3d_begin_scene / r3d_end_scene and before anything else; `tone` is (exposure EV, saturation) as `r_tonemap` takes it. A multisampled
// scene (resolved by `ToneMapResolve` before) is drawn with alpha 1: its silhouettes are covered samples, the alpha the resolve averages
// is no picture coverage. `dither` adds `r_dither` (stored test pictures go without it: dithered PNGs are about four times larger)
ToneMapDraw :: proc(t: ^ToneMap, tone: [2]f32, dither: bool = true) {
    if t.shader == {} || t.scene.texture.render_target == k2.RENDER_TARGET_NONE { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = t.shader
    material.unlit = true
    material.double_sided = true
    material.nearest = true
    material.albedo = t.scene.texture.texture
    material.user[0] = {tone.x, tone.y, 1 if t.scene.samples > 1 else 0, 1 if dither else 0}
    k2.r3d_draw_buffer(t.triangle, material, t.instance, 1)
}
