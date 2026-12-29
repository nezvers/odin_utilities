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
//
// With `samples` over 1 in `ToneMapFit` the scene is drawn into a multisampled framebuffer (colour and depth renderbuffers, the official
// SCENE_SAMPLE_COUNT 4) that `ToneMapEnd` resolves into `scene` with a blit; `AlphaToCoverage` around a draw turns the alpha a shader writes
// into covered samples. rlgl has neither call, so the GL 3.0 entry points come from raylib's loader (`rlgl.GetProcAddress`).

import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rshaders "../shaders"

@(private = "file")
TONE_GL_RGBA16F :: 0x881A
@(private = "file")
GL_FRAMEBUFFER :: 0x8D40
@(private = "file")
GL_READ_FRAMEBUFFER :: 0x8CA8
@(private = "file")
GL_DRAW_FRAMEBUFFER :: 0x8CA9
@(private = "file")
GL_RENDERBUFFER :: 0x8D41
@(private = "file")
GL_COLOR_ATTACHMENT0 :: 0x8CE0
@(private = "file")
GL_DEPTH_ATTACHMENT :: 0x8D00
@(private = "file")
GL_DEPTH_COMPONENT24 :: 0x81A6
@(private = "file")
GL_MAX_SAMPLES :: 0x8D57
@(private = "file")
GL_SAMPLE_ALPHA_TO_COVERAGE :: 0x809E
@(private = "file")
GL_COLOR_BUFFER_BIT :: 0x00004000
@(private = "file")
GL_NEAREST :: 0x2600

when ODIN_OS == .Windows {
    foreign import gl_tone "system:opengl32.lib"
} else when ODIN_OS == .Darwin {
    foreign import gl_tone "system:OpenGL.framework"
} else {
    foreign import gl_tone "system:GL"
}

@(default_calling_convention = "system", private = "file")
foreign gl_tone {
    glEnable :: proc(cap: u32) ---
    glDisable :: proc(cap: u32) ---
}

// the GL 3.0 calls of the multisampled target, loaded at the first `ToneMapFit` that asks for samples
@(private = "file")
ToneGl :: struct {
    loaded:                    bool,
    GenRenderbuffers:          proc "system" (n: i32, ids: [^]u32),
    DeleteRenderbuffers:       proc "system" (n: i32, ids: [^]u32),
    BindRenderbuffer:          proc "system" (target: u32, id: u32),
    RenderbufferStorageMultisample: proc "system" (target: u32, samples: i32, internal_format: u32, width, height: i32),
    FramebufferRenderbuffer:   proc "system" (target, attachment, renderbuffer_target: u32, renderbuffer: u32),
    BindFramebuffer:           proc "system" (target: u32, framebuffer: u32),
    BlitFramebuffer:           proc "system" (x0, y0, x1, y1, dx0, dy0, dx1, dy1: i32, mask: u32, filter: u32),
}

@(private = "file")
tone_gl: ToneGl

@(private = "file")
toneGlLoad :: proc() -> bool {
    if tone_gl.loaded { return true }
    g: ToneGl
    g.GenRenderbuffers = auto_cast rlgl.GetProcAddress("glGenRenderbuffers")
    g.DeleteRenderbuffers = auto_cast rlgl.GetProcAddress("glDeleteRenderbuffers")
    g.BindRenderbuffer = auto_cast rlgl.GetProcAddress("glBindRenderbuffer")
    g.RenderbufferStorageMultisample = auto_cast rlgl.GetProcAddress("glRenderbufferStorageMultisample")
    g.FramebufferRenderbuffer = auto_cast rlgl.GetProcAddress("glFramebufferRenderbuffer")
    g.BindFramebuffer = auto_cast rlgl.GetProcAddress("glBindFramebuffer")
    g.BlitFramebuffer = auto_cast rlgl.GetProcAddress("glBlitFramebuffer")
    if g.GenRenderbuffers == nil || g.DeleteRenderbuffers == nil || g.BindRenderbuffer == nil || g.RenderbufferStorageMultisample == nil ||
        g.FramebufferRenderbuffer == nil || g.BindFramebuffer == nil || g.BlitFramebuffer == nil { return false }
    g.loaded = true
    tone_gl = g
    return true
}

// Turns the alpha a fragment writes into the share of covered samples of a multisampled target (spheres and capsules write their silhouette
// coverage there); call after `rlgl.DrawRenderBatchActive` so it applies to the caller's own draws only
AlphaToCoverage :: proc(on: bool) {
    if on { glEnable(GL_SAMPLE_ALPHA_TO_COVERAGE) } else { glDisable(GL_SAMPLE_ALPHA_TO_COVERAGE) }
}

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
uniform float u_opaque;
uniform float u_dither;
out vec4 finalColor;
`

// the texel at the pixel: both targets are the same size, so a flipped GL target just stays flipped. Single sampled, the alpha goes through:
// the shapes write under 1 at their silhouettes and whoever shows the target blends it, which is their anti-aliasing. Multisampled
// (`u_opaque` 1) the silhouettes are covered samples and the alpha the resolve averages is no picture coverage: the scene is opaque
@(private = "file")
TONE_MAIN :: `
void main() {
	vec4 hdr = texelFetch(u_scene, ivec2(gl_FragCoord.xy), 0);
	vec3 c = r_tonemap(max(hdr.rgb, vec3(0.0)), u_tone);
	if (u_dither > 0.5) c = r_dither(c, ivec2(gl_FragCoord.xy));
	finalColor = vec4(c, max(hdr.a, u_opaque));
}
`

ToneMap :: struct {
    width, height: int,
    scene: Surface,                 // RGBA16F, the linear light of the scene (the resolve target when multisampled)
    depth_buffer: u32,
    samples: int,                   // 1, or the samples of `msaa_framebuffer`
    msaa_framebuffer: u32,          // what the scene is drawn into when `samples` > 1: colour and depth renderbuffers
    msaa_color, msaa_depth: u32,
    shader: rl.Shader,
    vertex_array: u32,
    scene_loc, tone_loc, opaque_loc, dither_loc: i32,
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
    t.opaque_loc = rl.GetShaderLocation(t.shader, "u_opaque")
    t.dither_loc = rl.GetShaderLocation(t.shader, "u_dither")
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
    if t.msaa_framebuffer != 0 { rlgl.UnloadFramebuffer(t.msaa_framebuffer) }
    if t.msaa_color != 0 { tone_gl.DeleteRenderbuffers(1, &t.msaa_color) }
    if t.msaa_depth != 0 { tone_gl.DeleteRenderbuffers(1, &t.msaa_depth) }
    t.msaa_framebuffer, t.msaa_color, t.msaa_depth = 0, 0, 0
    t.width, t.height, t.samples = 0, 0, 0
}

// The scene target for a view of `width` x `height` with `samples` per pixel (1, 2, 4 or 8; the driver's limit lowers it), made again only
// when the size or the samples changed; the caller's framebuffer stays bound. False when the driver cannot draw into a half float target, or
// a multisampled one: draw as before then (`samples` 1 for the second).
ToneMapFit :: proc(t: ^ToneMap, width, height: int, samples: int = 1) -> bool {
    assert(samples == 1 || samples == 2 || samples == 4 || samples == 8)
    want: int = samples
    if want > 1 {
        if !toneGlLoad() { return false }
        limit: i32
        glGetIntegerv(GL_MAX_SAMPLES, &limit)
        want = min(want, int(limit))
        if want < 2 { return false }
    }
    if width == t.width && height == t.height && want == t.samples && t.scene.framebuffer != 0 { return true }
    rlgl.DrawRenderBatchActive()
    caller, _ := currentTarget()
    defer rlgl.EnableFramebuffer(caller)
    toneTargetFree(t)
    if width <= 0 || height <= 0 { return false }
    surfaceMake(&t.scene, width, height, TONE_GL_RGBA16F, GL_RGBA)
    if want > 1 {
        // the scene is drawn into the renderbuffers; `scene` only receives the resolve, so it needs no depth
        g: ^ToneGl = &tone_gl
        g.GenRenderbuffers(1, &t.msaa_color)
        g.BindRenderbuffer(GL_RENDERBUFFER, t.msaa_color)
        g.RenderbufferStorageMultisample(GL_RENDERBUFFER, i32(want), TONE_GL_RGBA16F, i32(width), i32(height))
        g.GenRenderbuffers(1, &t.msaa_depth)
        g.BindRenderbuffer(GL_RENDERBUFFER, t.msaa_depth)
        g.RenderbufferStorageMultisample(GL_RENDERBUFFER, i32(want), GL_DEPTH_COMPONENT24, i32(width), i32(height))
        g.BindRenderbuffer(GL_RENDERBUFFER, 0)
        t.msaa_framebuffer = rlgl.LoadFramebuffer()
        g.BindFramebuffer(GL_FRAMEBUFFER, t.msaa_framebuffer)
        g.FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_RENDERBUFFER, t.msaa_color)
        g.FramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, t.msaa_depth)
        if !rlgl.FramebufferComplete(t.msaa_framebuffer) || !rlgl.FramebufferComplete(t.scene.framebuffer) {
            toneTargetFree(t)
            return false
        }
    } else {
        t.depth_buffer = rlgl.LoadTextureDepth(i32(width), i32(height), true)
        rlgl.FramebufferAttach(t.scene.framebuffer, t.depth_buffer, i32(rlgl.FramebufferAttachType.DEPTH), i32(rlgl.FramebufferAttachTextureType.RENDERBUFFER), 0)
        if !rlgl.FramebufferComplete(t.scene.framebuffer) {
            toneTargetFree(t)
            return false
        }
    }
    t.width, t.height, t.samples = width, height, max(want, 1)
    return true
}

// Binds the scene target, cleared to black and depth 1 (the caller's sky covers the background)
ToneMapBegin :: proc(t: ^ToneMap) {
    rlgl.DrawRenderBatchActive()
    t.caller_framebuffer, t.caller_viewport = currentTarget()
    rlgl.EnableFramebuffer(t.msaa_framebuffer if t.samples > 1 else t.scene.framebuffer)
    rlgl.Viewport(0, 0, i32(t.width), i32(t.height))
    rlgl.ClearColor(0, 0, 0, 255)
    rlgl.ClearScreenBuffers()
}

ToneMapEnd :: proc(t: ^ToneMap) {
    rlgl.DrawRenderBatchActive()
    if t.samples > 1 {
        // the resolve: the samples of each pixel averaged into `scene`
        tone_gl.BindFramebuffer(GL_READ_FRAMEBUFFER, t.msaa_framebuffer)
        tone_gl.BindFramebuffer(GL_DRAW_FRAMEBUFFER, t.scene.framebuffer)
        w, h: i32 = i32(t.width), i32(t.height)
        tone_gl.BlitFramebuffer(0, 0, w, h, 0, 0, w, h, GL_COLOR_BUFFER_BIT, GL_NEAREST)
    }
    rlgl.EnableFramebuffer(t.caller_framebuffer)
    v: [4]i32 = t.caller_viewport
    rlgl.Viewport(v[0], v[1], v[2], v[3])
}

// Writes the tone mapped scene into the framebuffer that is bound (of the size given to `ToneMapFit`), every pixel, no blend; `tone` is
// (exposure EV, saturation) as `r_tonemap` takes it; `dither` adds `r_dither` (stored test pictures go without it: dithered PNGs are
// about four times larger). Leaves the depth test off and the blend at raylib's default.
ToneMapDraw :: proc(t: ^ToneMap, tone: [2]f32, dither: bool = true) {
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
    opaque: f32 = 1 if t.samples > 1 else 0
    rlgl.SetUniform(t.opaque_loc, &opaque, i32(rl.ShaderUniformDataType.FLOAT), 1)
    dith: f32 = 1 if dither else 0
    rlgl.SetUniform(t.dither_loc, &dith, i32(rl.ShaderUniformDataType.FLOAT), 1)
    _ = rlgl.EnableVertexArray(t.vertex_array)
    rlgl.DrawVertexArray(0, 3)
    rlgl.DisableVertexArray()
    rlgl.DisableTexture()
    rlgl.DisableShader()
    rlgl.EnableColorBlend()
}

