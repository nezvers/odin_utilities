#+build !js
package render_raylib

// The float scene target and the tone map pass of the official Box3D renderer (gfx/renderer.c: the scene into an RGBA16F target, the
// transparent shapes blended there in linear light, then post/tonemap.glsl once into the display target). The caller draws its scene with
// a shader that calls `r_tonemap` with a negative saturation (linear light out, rendering/shaders), between `ToneMapBegin` and `ToneMapEnd`,
// then `ToneMapDraw` writes exposure, AgX and saturation into the framebuffer that is bound; what is drawn after it (outlines, overlays,
// labels) is in display colours, as the official samples draw it. Desktop GL only (the web stub fails the load and the caller tone maps
// per fragment).
//
//     tone: ToneMap
//     ToneMapLoad(&tone)
//     each frame, with the display target bound:
//     ToneMapFit(&tone, width, height); ToneMapBegin(&tone); ...the scene in linear light...; ToneMapEnd(&tone)
//     ToneMapDraw(&tone, {exposure_ev, saturation})

import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rshaders "../shaders"

@(private = "file")
TONE_GL_RGBA16F :: 0x881A

@(private = "file")
TONE_VERTEX :: `#version 330
void main() {
	vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
	gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
`

@(private = "file")
TONE_HEAD :: `#version 330
uniform sampler2D u_scene;
uniform vec2 u_tone;
out vec4 finalColor;
`

// the texel at the pixel: both targets are the same size, so a flipped GL target just stays flipped. The alpha goes through: the shapes write
// under 1 at their silhouettes and whoever shows the target blends it, which is their only anti-aliasing (no MSAA here)
@(private = "file")
TONE_MAIN :: `
void main() {
	vec4 hdr = texelFetch(u_scene, ivec2(gl_FragCoord.xy), 0);
	finalColor = vec4(r_tonemap(max(hdr.rgb, vec3(0.0)), u_tone), hdr.a);
}
`

ToneMap :: struct {
    width, height: int,
    scene: Surface,                 // RGBA16F, the linear light of the scene
    depth_buffer: u32,
    shader: rl.Shader,
    vertex_array: u32,
    scene_loc, tone_loc: i32,
    caller_framebuffer: u32,
    caller_viewport: [4]i32,
}

// After InitWindow. False when the program did not compile.
ToneMapLoad :: proc(t: ^ToneMap) -> bool {
    fragment: string = strings.concatenate({TONE_HEAD, rshaders.LIGHTING_GLSL, TONE_MAIN}, context.temp_allocator)
    t.shader = rl.LoadShaderFromMemory(TONE_VERTEX, strings.clone_to_cstring(fragment, context.temp_allocator))
    if !rl.IsShaderValid(t.shader) { return false }
    t.scene_loc = rl.GetShaderLocation(t.shader, "u_scene")
    t.tone_loc = rl.GetShaderLocation(t.shader, "u_tone")
    t.vertex_array = rlgl.LoadVertexArray()
    return t.vertex_array != 0
}

ToneMapUnload :: proc(t: ^ToneMap) {
    toneTargetFree(t)
    if t.shader.id != 0 { rl.UnloadShader(t.shader) }
    if t.vertex_array != 0 { rlgl.UnloadVertexArray(t.vertex_array) }
    t^ = {}
}

@(private = "file")
toneTargetFree :: proc(t: ^ToneMap) {
    // UnloadFramebuffer of the surface deletes its depth renderbuffer too
    surfaceFree(&t.scene)
    t.depth_buffer = 0
    t.width, t.height = 0, 0
}

// The scene target for a view of `width` x `height`, made again only when the size changed; the caller's framebuffer stays bound. False when
// the driver cannot draw into a half float target: draw as before then.
ToneMapFit :: proc(t: ^ToneMap, width, height: int) -> bool {
    if width == t.width && height == t.height && t.scene.framebuffer != 0 { return true }
    rlgl.DrawRenderBatchActive()
    caller, _ := currentTarget()
    defer rlgl.EnableFramebuffer(caller)
    toneTargetFree(t)
    if width <= 0 || height <= 0 { return false }
    surfaceMake(&t.scene, width, height, TONE_GL_RGBA16F, GL_RGBA)
    t.depth_buffer = rlgl.LoadTextureDepth(i32(width), i32(height), true)
    rlgl.FramebufferAttach(t.scene.framebuffer, t.depth_buffer, i32(rlgl.FramebufferAttachType.DEPTH), i32(rlgl.FramebufferAttachTextureType.RENDERBUFFER), 0)
    if !rlgl.FramebufferComplete(t.scene.framebuffer) {
        toneTargetFree(t)
        return false
    }
    t.width, t.height = width, height
    return true
}

// Binds the scene target, cleared to black and depth 1 (the caller's sky covers the background)
ToneMapBegin :: proc(t: ^ToneMap) {
    rlgl.DrawRenderBatchActive()
    t.caller_framebuffer, t.caller_viewport = currentTarget()
    rlgl.EnableFramebuffer(t.scene.framebuffer)
    rlgl.Viewport(0, 0, i32(t.width), i32(t.height))
    rlgl.ClearColor(0, 0, 0, 255)
    rlgl.ClearScreenBuffers()
}

ToneMapEnd :: proc(t: ^ToneMap) {
    rlgl.DrawRenderBatchActive()
    rlgl.EnableFramebuffer(t.caller_framebuffer)
    v: [4]i32 = t.caller_viewport
    rlgl.Viewport(v[0], v[1], v[2], v[3])
}

// Writes the tone mapped scene into the framebuffer that is bound (of the size given to `ToneMapFit`), every pixel, no blend; `tone` is
// (exposure EV, saturation) as `r_tonemap` takes it. Leaves the depth test off and the blend at raylib's default.
ToneMapDraw :: proc(t: ^ToneMap, tone: [2]f32) {
    if t.shader.id == 0 || t.scene.texture == 0 { return }
    rlgl.DrawRenderBatchActive()
    rlgl.DisableDepthTest()
    rlgl.DisableColorBlend()
    rlgl.EnableShader(t.shader.id)
    unit: i32 = 0
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(t.scene.texture)
    rlgl.SetUniform(t.scene_loc, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    tn: [2]f32 = tone
    rlgl.SetUniform(t.tone_loc, &tn, i32(rl.ShaderUniformDataType.VEC2), 1)
    _ = rlgl.EnableVertexArray(t.vertex_array)
    rlgl.DrawVertexArray(0, 3)
    rlgl.DisableVertexArray()
    rlgl.DisableTexture()
    rlgl.DisableShader()
    rlgl.EnableColorBlend()
}

