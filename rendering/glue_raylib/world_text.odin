#+build !js
package render_raylib

// Labels in the world (`projected.TextGlyph`, laid out by `projected.TextGlyphs` from a list with `ListText` on): one instanced draw of a six
// corner quad per glyph, rendering/shaders world_text.glsl, the atlas of `projected.TextAtlasBake` filtered, premultiplied blend, no depth test.
// Desktop GL, as the overlays.
//
//     text: WorldText
//     glyphs: [1 << 14]rp.TextGlyph                        // the caller's: the layout of a frame
//     WorldTextLoad(&text, font_bytes, glyphs[:])
//     ... into the scene's framebuffer, after the overlays:
//     count := rp.TextGlyphs(&list, &text.atlas, text.glyphs)
//     WorldTextDraw(&text, text.glyphs[:count], view_proj, view, width, height)

import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rp "../projected"
import rshaders "../shaders"

@(private = "file")
TEXT_VERTEX :: `#version 330
#define R_TEXT_VERTEX
layout(location = 0) in float corner;
layout(location = 1) in vec4 inst_anchor;
layout(location = 2) in vec4 inst_rect;
layout(location = 3) in vec4 inst_uv;
layout(location = 4) in vec4 inst_color;
uniform mat4 u_view_proj;
uniform mat4 u_view;
uniform vec4 u_viewport;
out vec2 v_uv;
flat out vec4 v_color;
`

@(private = "file")
TEXT_VERTEX_MAIN :: `
void main() {
	gl_Position = r_text_vertex(int(corner + 0.5), inst_anchor, inst_rect, inst_uv, u_view_proj, u_view, u_viewport, v_uv);
	v_color = inst_color;
}
`

@(private = "file")
TEXT_FRAGMENT :: `#version 330
#define R_TEXT_FRAGMENT
uniform sampler2D u_atlas;
in vec2 v_uv;
flat in vec4 v_color;
out vec4 finalColor;
`

@(private = "file")
TEXT_FRAGMENT_MAIN :: `
void main() {
	finalColor = r_text_fragment(texture(u_atlas, v_uv).rg, v_color);
}
`

WorldText :: struct {
    atlas:   rp.TextAtlas,
    glyphs:  []rp.TextGlyph,    // the caller's room for the layout of a frame (`rp.TextGlyphs`)
    texture: rl.Texture2D,
    shader:  rl.Shader,
    buffer:  InstanceBuffer,
    quad:    InstanceShape,
    view_proj, view, viewport, atlas_loc: i32,
}

// Bakes the atlas from `font_data` (a TrueType or OpenType file; read only during the call) at the official label size, uploads it, makes the
// program and a GPU buffer as long as `glyphs` (64 bytes a glyph; the caller's room for the layout). False when the font or the program failed.
WorldTextLoad :: proc(t: ^WorldText, font_data: []u8, glyphs: []rp.TextGlyph) -> bool {
    pixels: []u8 = make([]u8, rp.TEXT_ATLAS_SIZE * rp.TEXT_ATLAS_SIZE * 4, context.temp_allocator)
    if !rp.TextAtlasBake(&t.atlas, font_data, rp.TEXT_PIXEL_HEIGHT, pixels) { return false }
    image: rl.Image = {data = raw_data(pixels), width = rp.TEXT_ATLAS_SIZE, height = rp.TEXT_ATLAS_SIZE, mipmaps = 1, format = .UNCOMPRESSED_R8G8B8A8}
    t.texture = rl.LoadTextureFromImage(image)
    if t.texture.id == 0 { return false }
    // the body is sampled one texel to one pixel, the halo's distance wants filtering at the cell edges (the official sampler is linear too)
    rl.SetTextureFilter(t.texture, .BILINEAR)
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({TEXT_VERTEX, rshaders.WORLD_TEXT_GLSL, TEXT_VERTEX_MAIN}, context.temp_allocator), context.temp_allocator)
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({TEXT_FRAGMENT, rshaders.WORLD_TEXT_GLSL, TEXT_FRAGMENT_MAIN}, context.temp_allocator), context.temp_allocator)
    t.shader = rl.LoadShaderFromMemory(vertex, fragment)
    if !rl.IsShaderValid(t.shader) { return false }
    t.view_proj = rl.GetShaderLocation(t.shader, "u_view_proj")
    t.view = rl.GetShaderLocation(t.shader, "u_view")
    t.viewport = rl.GetShaderLocation(t.shader, "u_viewport")
    t.atlas_loc = rl.GetShaderLocation(t.shader, "u_atlas")
    if !InstanceBufferLoad(&t.buffer, len(glyphs), size_of(rp.TextGlyph), 4) { return false }
    corners: [6]f32 = {0, 1, 2, 3, 4, 5}
    if !InstanceShapeLoad(&t.quad, &t.buffer, corners[:], 1) { return false }
    t.glyphs = glyphs
    return true
}

WorldTextUnload :: proc(t: ^WorldText) {
    InstanceShapeUnload(&t.quad)
    InstanceBufferUnload(&t.buffer)
    if t.shader.id != 0 { rl.UnloadShader(t.shader) }
    if t.texture.id != 0 { rl.UnloadTexture(t.texture) }
    t^ = {}
}

// Draws `glyphs` into the framebuffer that is bound, of `width` x `height`, seen through `view_proj` (projection times view) and `view`; leaves
// the depth test off and the blend at raylib's default
WorldTextDraw :: proc(t: ^WorldText, glyphs: []rp.TextGlyph, view_proj, view: rl.Matrix, width, height: int) {
    if len(glyphs) == 0 || t.shader.id == 0 { return }
    rlgl.DrawRenderBatchActive()
    rlgl.DisableDepthTest()
    rlgl.DisableBackfaceCulling()
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.EnableShader(t.shader.id)
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(t.texture.id)
    unit: i32 = 0
    rlgl.SetUniform(t.atlas_loc, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    rlgl.SetUniformMatrix(t.view_proj, view_proj)
    rlgl.SetUniformMatrix(t.view, view)
    viewport: [4]f32 = {f32(width), f32(height), 1 / f32(max(width, 1)), 1 / f32(max(height, 1))}
    rlgl.SetUniform(t.viewport, &viewport, i32(rl.ShaderUniformDataType.VEC4), 1)
    for first: int = 0; first < len(glyphs); first += t.buffer.capacity {
        count: int = min(len(glyphs) - first, t.buffer.capacity)
        InstanceBufferUpdate(&t.buffer, &glyphs[first], 0, count)
        InstanceShapeDraw(&t.quad, 0, count)
    }
    rlgl.DisableShader()
    rlgl.DisableTexture()
    rl.EndBlendMode()
    rlgl.EnableBackfaceCulling()
}
