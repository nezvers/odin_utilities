package render_karl2d

// Lines and points over a 3D scene (`projected.Overlay`, made by a projected list with overlay storage) through the 3D layer: one custom shader
// (shaders/overlay_karl2d.*, rendering/shaders overlay.glsl / .hlsl spliced in) on a six corner quad, instances of four texels drawn from a buffer
// written once a draw, premultiplied blend, hidden, dimmed or dashed where the linear view depth of the scene (the prepass of `AmbientOcclusion`,
// `ao.depth.texture.texture`, of the same size as the target) is nearer. GL, WebGL 2 and D3D11.
//
//     overlays: Overlays
//     OverlaysLoad(&overlays, 1 << 16)
//     ... inside the scene's r3d_begin_scene / r3d_end_scene, after the scene:
//     OverlaysDraw(&overlays, list.overlays[:list.overlay_count], fov_y_degrees, ao.depth.texture.texture)

import "core:math"
import "core:strings"
import k2 "../../karl2d"
import rp "../projected"
import rshaders "../shaders"

@(private = "file")
OVERLAY_GLSL :: #load("shaders/overlay_karl2d.glsl", string)
@(private = "file")
OVERLAY_HLSL :: #load("shaders/overlay_karl2d.hlsl", string)
@(private = "file")
OVERLAY_MARKER :: "//R_OVERLAY"
@(private = "file")
OVERLAY_TEXELS :: size_of(rp.Overlay) / 16

Overlays :: struct {
    shader: k2.R3d_Shader,
    quad:   k2.R3d_Mesh,
    buffer: k2.R3d_Instance_Buffer,
    capacity: int,
    borrowed: bool,         // the shader and the quad are another set's (`OverlaysLoadSharing`)
}

// After the layer started (`r3d_init`): the shader, the quad and a buffer of `capacity` overlays (64 bytes each; a draw of more draws the rest
// from memory). False when the shader did not compile.
OverlaysLoad :: proc(o: ^Overlays, capacity: int) -> bool {
    glsl: string = OVERLAY_GLSL
    hlsl: string = OVERLAY_HLSL
    glsl_at: int = strings.index(glsl, OVERLAY_MARKER)
    hlsl_at: int = strings.index(hlsl, OVERLAY_MARKER)
    assert(glsl_at >= 0 && hlsl_at >= 0)
    ok: bool
    o.shader, ok = k2.r3d_shader_create({
        glsl = strings.concatenate({glsl[:glsl_at], rshaders.OVERLAY_GLSL, glsl[glsl_at + len(OVERLAY_MARKER):]}, context.temp_allocator),
        hlsl = strings.concatenate({hlsl[:hlsl_at], rshaders.OVERLAY_HLSL, hlsl[hlsl_at + len(OVERLAY_MARKER):]}, context.temp_allocator),
        instance_texels = OVERLAY_TEXELS,
    })
    if !ok { return false }
    // the corner index rides in position.x (overlay.glsl decodes it)
    corners: [6]k2.R3d_Vertex
    for i in 0 ..< 6 { corners[i].position = {f32(i), 0, 0} }
    o.quad, ok = k2.r3d_mesh_create(corners[:], {0, 1, 2, 3, 4, 5})
    if !ok { return false }
    o.buffer, ok = k2.r3d_instance_buffer_create(capacity, OVERLAY_TEXELS)
    o.capacity = capacity
    return ok
}

// A second set over the shader and quad of `program` (loaded) with a buffer of its own, for overlays drawn at another point of the frame: the
// buffer is written before the scene, so one buffer cannot hold two sets. Unload it before `program`.
OverlaysLoadSharing :: proc(o: ^Overlays, program: ^Overlays, capacity: int) -> bool {
    if program.shader == {} { return false }
    ok: bool
    o.buffer, ok = k2.r3d_instance_buffer_create(capacity, OVERLAY_TEXELS)
    if !ok { return false }
    o.shader, o.quad, o.capacity, o.borrowed = program.shader, program.quad, capacity, true
    return true
}

OverlaysUnload :: proc(o: ^Overlays) {
    if o.shader != {} && !o.borrowed { k2.r3d_shader_destroy(o.shader) }
    if o.quad != {} && !o.borrowed { k2.r3d_mesh_destroy(o.quad) }
    if o.buffer != {} { k2.r3d_instance_buffer_destroy(o.buffer) }
    o^ = {}
}

// Writes `items` into the buffer: call it before `r3d_begin_scene` (an update outside a scene lets the layer flush its batch first)
OverlaysUpload :: proc(o: ^Overlays, items: []rp.Overlay) {
    if len(items) > 0 && o.buffer != {} { k2.r3d_instance_buffer_update(o.buffer, 0, raw_data(items), min(len(items), o.capacity)) }
}

// Draws `items` (uploaded by `OverlaysUpload`) inside the scene, over what it drew, with `depth` the linear view depth of the scene at the size of
// the target (0 is the sky); `fov_y_degrees` the camera's
OverlaysDraw :: proc(o: ^Overlays, items: []rp.Overlay, fov_y_degrees: f32, depth: k2.Texture) {
    if len(items) == 0 || o.shader == {} { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = o.shader
    material.unlit = true
    material.double_sided = true
    material.blend = true
    material.blend_mode = .Premultiplied
    material.user_texture = depth
    material.user[0] = {1 / math.tan(fov_y_degrees * math.RAD_PER_DEG * 0.5), 0, 0, 0}
    buffered: int = min(len(items), o.capacity)
    k2.r3d_draw_buffer(o.quad, material, o.buffer, buffered)
    if len(items) > buffered {
        k2.r3d_draw_packed(o.quad, material, raw_data(items[buffered:]), len(items) - buffered, OVERLAY_TEXELS)
    }
}
