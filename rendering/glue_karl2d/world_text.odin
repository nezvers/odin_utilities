package render_karl2d

// Labels in the world (`projected.TextGlyph`, laid out by `projected.TextGlyphs` from a list with `ListText` on) through the 3D layer: one custom
// shader (shaders/world_text_karl2d.*, rendering/shaders world_text.glsl / .hlsl spliced in) on a six corner quad, instances of four texels drawn
// from a buffer written once a draw, the atlas of `projected.TextAtlasBake` as the material's albedo (linear), premultiplied blend, the nearest
// depth so the layer's test always passes. GL, WebGL 2 and D3D11.
//
//     text: WorldText
//     glyphs: [1 << 14]rp.TextGlyph                        // the caller's: the layout of a frame
//     WorldTextLoad(&text, font_bytes, glyphs[:])
//     count := rp.TextGlyphs(&list, &text.atlas, text.glyphs)
//     WorldTextUpload(&text, text.glyphs[:count])          // before r3d_begin_scene
//     ... inside the scene, after the overlays:
//     WorldTextDraw(&text, text.glyphs[:count])

import "core:strings"
import k2 "../../karl2d"
import rp "../projected"
import rshaders "../shaders"

@(private = "file")
TEXT_GLSL :: #load("shaders/world_text_karl2d.glsl", string)
@(private = "file")
TEXT_HLSL :: #load("shaders/world_text_karl2d.hlsl", string)
@(private = "file")
TEXT_MARKER :: "//R_TEXT"
@(private = "file")
TEXT_TEXELS :: size_of(rp.TextGlyph) / 16

WorldText :: struct {
    atlas:   rp.TextAtlas,
    glyphs:  []rp.TextGlyph,    // the caller's room for the layout of a frame (`rp.TextGlyphs`)
    texture: k2.Texture,
    shader:  k2.R3d_Shader,
    quad:    k2.R3d_Mesh,
    buffer:  k2.R3d_Instance_Buffer,
}

// After the layer started (`r3d_init`): bakes the atlas from `font_data` (a TrueType or OpenType file; read only during the call) at the official
// label size, uploads it, makes the shader, the quad and an instance buffer as long as `glyphs` (64 bytes a glyph; a draw of more draws the rest
// from memory). False when the font or the shader failed.
WorldTextLoad :: proc(t: ^WorldText, font_data: []u8, glyphs: []rp.TextGlyph) -> bool {
    pixels: []u8 = make([]u8, rp.TEXT_ATLAS_SIZE * rp.TEXT_ATLAS_SIZE * 4, context.temp_allocator)
    if !rp.TextAtlasBake(&t.atlas, font_data, rp.TEXT_PIXEL_HEIGHT, pixels) { return false }
    ok: bool
    t.texture, ok = k2.create_texture(rp.TEXT_ATLAS_SIZE, rp.TEXT_ATLAS_SIZE, .RGBA_8_Norm)
    if !ok { return false }
    k2.update_texture(t.texture, pixels, {0, 0, rp.TEXT_ATLAS_SIZE, rp.TEXT_ATLAS_SIZE})
    glsl: string = TEXT_GLSL
    hlsl: string = TEXT_HLSL
    glsl_at: int = strings.index(glsl, TEXT_MARKER)
    hlsl_at: int = strings.index(hlsl, TEXT_MARKER)
    assert(glsl_at >= 0 && hlsl_at >= 0)
    t.shader, ok = k2.r3d_shader_create({
        glsl = strings.concatenate({glsl[:glsl_at], rshaders.WORLD_TEXT_GLSL, glsl[glsl_at + len(TEXT_MARKER):]}, context.temp_allocator),
        hlsl = strings.concatenate({hlsl[:hlsl_at], rshaders.WORLD_TEXT_HLSL, hlsl[hlsl_at + len(TEXT_MARKER):]}, context.temp_allocator),
        instance_texels = TEXT_TEXELS,
    })
    if !ok { return false }
    // the corner index rides in position.x (world_text_karl2d decodes it)
    corners: [6]k2.R3d_Vertex
    for i in 0 ..< 6 { corners[i].position = {f32(i), 0, 0} }
    t.quad, ok = k2.r3d_mesh_create(corners[:], {0, 1, 2, 3, 4, 5})
    if !ok { return false }
    t.buffer, ok = k2.r3d_instance_buffer_create(len(glyphs), TEXT_TEXELS)
    t.glyphs = glyphs
    return ok
}

WorldTextUnload :: proc(t: ^WorldText) {
    if t.shader != {} { k2.r3d_shader_destroy(t.shader) }
    if t.quad != {} { k2.r3d_mesh_destroy(t.quad) }
    if t.buffer != {} { k2.r3d_instance_buffer_destroy(t.buffer) }
    if t.texture != {} { k2.destroy_texture(t.texture) }
    t^ = {}
}

// Writes `glyphs` into the buffer: call it before `r3d_begin_scene` (an update outside a scene lets the layer flush its batch first)
WorldTextUpload :: proc(t: ^WorldText, glyphs: []rp.TextGlyph) {
    if len(glyphs) > 0 && t.buffer != {} { k2.r3d_instance_buffer_update(t.buffer, 0, raw_data(glyphs), min(len(glyphs), len(t.glyphs))) }
}

// Draws `glyphs` (uploaded by `WorldTextUpload`) inside the scene, over what it drew
WorldTextDraw :: proc(t: ^WorldText, glyphs: []rp.TextGlyph) {
    if len(glyphs) == 0 || t.shader == {} { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = t.shader
    material.unlit = true
    material.double_sided = true
    material.blend = true
    material.blend_mode = .Premultiplied
    material.albedo = t.texture
    buffered: int = min(len(glyphs), len(t.glyphs))
    k2.r3d_draw_buffer(t.quad, material, t.buffer, buffered)
    if len(glyphs) > buffered {
        k2.r3d_draw_packed(t.quad, material, raw_data(glyphs[buffered:]), len(glyphs) - buffered, TEXT_TEXELS)
    }
}
