#+build !js
package render_raylib

// The outline of a highlighted object (a selection, post/highlight_outline.glsl of the official Box3D samples): the caller draws the
// highlighted shapes alone with its depth only shaders into `selected` (a linear view depth target like the AO prepass), then
// `HighlightDraw` rings their outer contour over everything (the mask is their full projection, as the official samples draw it with the
// depth test off), in a full screen pass blended premultiplied over the framebuffer that is bound. Desktop GL only, as the ambient occlusion.
//
//     highlight: Highlight
//     HighlightLoad(&highlight)
//     each frame with something highlighted:
//     HighlightFit(&highlight, width, height); HighlightDepthBegin(&highlight); ...draw the shapes...; HighlightDepthEnd(&highlight)
//     ... into the scene's framebuffer, after the scene:
//     HighlightDraw(&highlight, HIGHLIGHT_SELECT_COLOR, HIGHLIGHT_SELECT_THICKNESS)

import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rshaders "../shaders"

// The official samples' selection: warm orange yellow, 2 pixels, opaque (so premultiplied as it is)
HIGHLIGHT_SELECT_COLOR :: [4]f32{1.0, 0.78, 0.20, 1.0}
HIGHLIGHT_SELECT_THICKNESS :: 2

@(private = "file")
HIGHLIGHT_VERTEX :: `#version 330
void main() {
	vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
	gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
`

@(private = "file")
HIGHLIGHT_HEAD :: `#version 330
uniform sampler2D u_selected;
uniform vec4 u_color;
uniform float u_thickness;
out vec4 finalColor;
#define R_HIGHLIGHT_SELECTED(p) texelFetch(u_selected, p, 0).r
`

@(private = "file")
HIGHLIGHT_MAIN :: `
void main() {
	finalColor = r_highlight_outline(ivec2(gl_FragCoord.xy), textureSize(u_selected, 0), u_thickness, u_color);
}
`

Highlight :: struct {
    width, height: int,
    selected: Surface,                  // the linear view depth of the highlighted shapes
    depth_buffer: u32,
    shader: rl.Shader,
    vertex_array: u32,
    selected_loc, color_loc, thickness_loc: i32,
    caller_framebuffer: u32,
    caller_viewport: [4]i32,
}

// After InitWindow. False when the program did not compile.
HighlightLoad :: proc(h: ^Highlight) -> bool {
    fragment: string = strings.concatenate({HIGHLIGHT_HEAD, rshaders.HIGHLIGHT_GLSL, HIGHLIGHT_MAIN}, context.temp_allocator)
    h.shader = rl.LoadShaderFromMemory(HIGHLIGHT_VERTEX, strings.clone_to_cstring(fragment, context.temp_allocator))
    if !rl.IsShaderValid(h.shader) { return false }
    h.selected_loc = rl.GetShaderLocation(h.shader, "u_selected")
    h.color_loc = rl.GetShaderLocation(h.shader, "u_color")
    h.thickness_loc = rl.GetShaderLocation(h.shader, "u_thickness")
    h.vertex_array = rlgl.LoadVertexArray()
    return h.vertex_array != 0
}

HighlightUnload :: proc(h: ^Highlight) {
    depthTargetFree(&h.selected, &h.depth_buffer)
    if h.shader.id != 0 { rl.UnloadShader(h.shader) }
    if h.vertex_array != 0 { rlgl.UnloadVertexArray(h.vertex_array) }
    h^ = {}
}

// The target for a view of `width` x `height` (the size of the scene and its depth), made again only when the size changed; the caller's
// framebuffer stays bound
HighlightFit :: proc(h: ^Highlight, width, height: int) -> bool {
    if width == h.width && height == h.height && h.selected.framebuffer != 0 { return true }
    rlgl.DrawRenderBatchActive()
    caller, _ := currentTarget()
    defer rlgl.EnableFramebuffer(caller)
    depthTargetFree(&h.selected, &h.depth_buffer)
    h.width, h.height = 0, 0
    if width <= 0 || height <= 0 { return false }
    if !depthTargetMake(&h.selected, &h.depth_buffer, width, height) {
        depthTargetFree(&h.selected, &h.depth_buffer)
        return false
    }
    h.width, h.height = width, height
    return true
}

// Binds the target of the highlighted shapes (cleared to the sky, depth test on, blending off); draw them with a shader that writes the
// positive linear view depth, as for the AO prepass
HighlightDepthBegin :: proc(h: ^Highlight) {
    h.caller_framebuffer, h.caller_viewport = depthTargetBegin(h.selected, h.width, h.height)
}

HighlightDepthEnd :: proc(h: ^Highlight) {
    depthTargetEnd(h.caller_framebuffer, h.caller_viewport)
}

// Rings the highlighted shapes in `color` (premultiplied), `thickness_px` 1 to 4 wide, over the framebuffer that is bound (of the size given
// to `HighlightFit`); leaves the depth test off and the blend at raylib's default
HighlightDraw :: proc(h: ^Highlight, color: [4]f32, thickness_px: f32) {
    if h.shader.id == 0 || h.selected.texture == 0 { return }
    rlgl.DrawRenderBatchActive()
    rlgl.DisableDepthTest()
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.EnableShader(h.shader.id)
    unit: i32 = 0
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(h.selected.texture)
    rlgl.SetUniform(h.selected_loc, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    c: [4]f32 = color
    rlgl.SetUniform(h.color_loc, &c, i32(rl.ShaderUniformDataType.VEC4), 1)
    t: f32 = thickness_px
    rlgl.SetUniform(h.thickness_loc, &t, i32(rl.ShaderUniformDataType.FLOAT), 1)
    _ = rlgl.EnableVertexArray(h.vertex_array)
    rlgl.DrawVertexArray(0, 3)
    rlgl.DisableVertexArray()
    rlgl.DisableTexture()
    rlgl.DisableShader()
    rl.EndBlendMode()
}
