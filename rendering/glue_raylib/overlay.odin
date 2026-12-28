#+build !js
package render_raylib

// Lines and points over a 3D scene (`projected.Overlay`, made by a projected list with overlay storage): one instanced draw of a six corner quad,
// rendering/shaders overlay.glsl, premultiplied blend without a depth test, hidden, dimmed or dashed where the linear view depth of the scene
// (the prepass of `AmbientOcclusion`, `ao.depth.texture`, of the same size as the target) is nearer. Desktop GL only, as the ambient occlusion.
//
//     overlays: Overlays
//     OverlaysLoad(&overlays, 1 << 16)
//     ... into the scene's framebuffer, after the scene:
//     OverlaysDraw(&overlays, list.overlays[:list.overlay_count], view_proj, view, fov_y_degrees, width, height, ao.depth.texture)

import "core:math"
import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rp "../projected"
import rshaders "../shaders"

@(private = "file")
OVERLAY_VERTEX :: `#version 330
#define R_OVERLAY_VERTEX
layout(location = 0) in float corner;
layout(location = 1) in vec4 inst_a;
layout(location = 2) in vec4 inst_b;
layout(location = 3) in vec4 inst_color;
layout(location = 4) in vec4 inst_flags;
uniform mat4 u_view_proj;
uniform mat4 u_view;
uniform float u_proj11;
uniform vec4 u_viewport;
out vec4 v_local;
out float v_view_z;
out vec4 v_screen_ab;
flat out vec4 v_color;
flat out float v_mode;
flat out float v_point;
`

@(private = "file")
OVERLAY_VERTEX_MAIN :: `
void main() {
	gl_Position = r_overlay_vertex(int(corner + 0.5), inst_a, inst_b, inst_flags.x, u_view_proj, u_view, u_proj11, u_viewport, v_local, v_view_z, v_screen_ab);
	v_color = inst_color;
	v_mode = inst_flags.y;
	v_point = inst_b.w;
}
`

@(private = "file")
OVERLAY_FRAGMENT :: `#version 330
#define R_OVERLAY_FRAGMENT
uniform sampler2D u_depth;
in vec4 v_local;
in float v_view_z;
in vec4 v_screen_ab;
flat in vec4 v_color;
flat in float v_mode;
flat in float v_point;
out vec4 finalColor;
`

@(private = "file")
OVERLAY_FRAGMENT_MAIN :: `
void main() {
	float scene_z = texelFetch(u_depth, ivec2(gl_FragCoord.xy), 0).r;
	finalColor = r_overlay_fragment(gl_FragCoord.xy, v_local, v_view_z, v_screen_ab, v_color, v_mode, v_point > 0.5, scene_z);
}
`

Overlays :: struct {
    shader:   rl.Shader,
    buffer:   InstanceBuffer,
    quad:     InstanceShape,
    view_proj, view, proj11, viewport, depth: i32,
}

// The program and a buffer of `capacity` overlays (64 bytes each); a draw of more draws them in runs. False when the program did not compile.
OverlaysLoad :: proc(o: ^Overlays, capacity: int) -> bool {
    vertex: cstring = strings.clone_to_cstring(strings.concatenate({OVERLAY_VERTEX, rshaders.OVERLAY_GLSL, OVERLAY_VERTEX_MAIN}, context.temp_allocator), context.temp_allocator)
    fragment: cstring = strings.clone_to_cstring(strings.concatenate({OVERLAY_FRAGMENT, rshaders.OVERLAY_GLSL, OVERLAY_FRAGMENT_MAIN}, context.temp_allocator), context.temp_allocator)
    o.shader = rl.LoadShaderFromMemory(vertex, fragment)
    if !rl.IsShaderValid(o.shader) { return false }
    o.view_proj = rl.GetShaderLocation(o.shader, "u_view_proj")
    o.view = rl.GetShaderLocation(o.shader, "u_view")
    o.proj11 = rl.GetShaderLocation(o.shader, "u_proj11")
    o.viewport = rl.GetShaderLocation(o.shader, "u_viewport")
    o.depth = rl.GetShaderLocation(o.shader, "u_depth")
    if !InstanceBufferLoad(&o.buffer, capacity, size_of(rp.Overlay), 4) { return false }
    corners: [6]f32 = {0, 1, 2, 3, 4, 5}
    return InstanceShapeLoad(&o.quad, &o.buffer, corners[:], 1)
}

OverlaysUnload :: proc(o: ^Overlays) {
    InstanceShapeUnload(&o.quad)
    InstanceBufferUnload(&o.buffer)
    if o.shader.id != 0 { rl.UnloadShader(o.shader) }
    o^ = {}
}

// Draws `items` into the framebuffer that is bound, of `width` x `height`, seen through `view_proj` (projection times view) and `view`, with
// `depth` the linear view depth of the scene at the same size (0 or less is the sky); leaves the depth test off and the blend at raylib's default
OverlaysDraw :: proc(o: ^Overlays, items: []rp.Overlay, view_proj, view: rl.Matrix, fov_y_degrees: f32, width, height: int, depth: u32) {
    if len(items) == 0 || o.shader.id == 0 { return }
    rlgl.DrawRenderBatchActive()
    rlgl.DisableDepthTest()
    rlgl.DisableBackfaceCulling()
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.EnableShader(o.shader.id)
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(depth)
    unit: i32 = 0
    rlgl.SetUniform(o.depth, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    rlgl.SetUniformMatrix(o.view_proj, view_proj)
    rlgl.SetUniformMatrix(o.view, view)
    proj11: f32 = overlayProj11(fov_y_degrees)
    rlgl.SetUniform(o.proj11, &proj11, i32(rl.ShaderUniformDataType.FLOAT), 1)
    viewport: [4]f32 = {f32(width), f32(height), 1 / f32(max(width, 1)), 1 / f32(max(height, 1))}
    rlgl.SetUniform(o.viewport, &viewport, i32(rl.ShaderUniformDataType.VEC4), 1)
    for first: int = 0; first < len(items); first += o.buffer.capacity {
        count: int = min(len(items) - first, o.buffer.capacity)
        InstanceBufferUpdate(&o.buffer, &items[first], 0, count)
        InstanceShapeDraw(&o.quad, 0, count)
    }
    rlgl.DisableShader()
    rlgl.DisableTexture()
    rl.EndBlendMode()
    rlgl.EnableBackfaceCulling()
}

// 1 / tan(fov / 2): the [1][1] of a perspective projection (the shader turns world units into pixels with it)
@(private = "file")
overlayProj11 :: proc(fov_y_degrees: f32) -> f32 {
    return 1 / math.tan(fov_y_degrees * math.RAD_PER_DEG * 0.5)
}
