#+build !js
package render_raylib

// Ground truth ambient occlusion (rendering/lighting ambient_occlusion.odin, the shader text of rendering/shaders) on raylib: the targets and the
// full screen passes. The caller draws its opaque surfaces between `AoDepthBegin` and `AoDepthEnd` with a shader that writes the positive linear
// view depth to its colour output (the target is R32F with a depth buffer, cleared to GTAO_SKY_DEPTH; blending is off), then `AoRun` makes the
// visibility, which its shading reads with a texel fetch at gl_FragCoord from `ao.result` (R32F, the size of the view). Each pass is a triangle
// over its target drawn from gl_VertexID with an empty vertex array. GL calls rlgl lacks come from the system GL library, as in shadow_gl.odin.

import "core:strings"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rlight "../lighting"
import rshaders "../shaders"

when ODIN_OS == .Windows {
    foreign import gl_ao "system:opengl32.lib"
} else when ODIN_OS == .Darwin {
    foreign import gl_ao "system:OpenGL.framework"
} else {
    foreign import gl_ao "system:GL"
}

AO_AVAILABLE :: true

@(private = "file")
GL_R32F :: 0x822E
@(private = "file")
GL_RGBA32F :: 0x8814
@(private = "file")
GL_RED :: 0x1903
@(private = "file")
GL_R8 :: 0x8229
@(private = "file")
GL_RG8 :: 0x822B
@(private = "file")
GL_RG :: 0x8227
@(private = "file")
GL_UNSIGNED_BYTE :: 0x1401
@(private = "file")
GL_NEAREST :: 0x2600
@(private = "file")
GL_COLOR_BUFFER_BIT :: 0x00004000
@(private = "file")
GL_DEPTH_BUFFER_BIT :: 0x00000100

@(default_calling_convention = "system", private = "file")
foreign gl_ao {
    glClearColor :: proc(r, g, b, a: f32) ---
    glClear :: proc(mask: u32) ---
}

@(private = "file")
PASS_VERTEX :: `#version 330
void main() {
	vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));
	gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
`

@(private = "file")
PASS_HEAD :: `#version 330
uniform vec4 u_gtao[5];
#define R_GTAO_U(i) u_gtao[i]
out vec4 out_color;
`

// a level from the level before it, which is the only one bound
@(private = "file")
PREFILTER_FRAGMENT :: `
uniform sampler2D u_src;
uniform int u_level;
#define R_GTAO_DEPTH(level, p) texelFetch(u_src, p, 0).r
#define R_GTAO_TERM(p) 0.0
#define R_GTAO_EDGES(p) 0.0
//R_GTAO
void main() {
	out_color = vec4(r_gtao_prefilter(ivec2(gl_FragCoord.xy), u_level));
}
`

@(private = "file")
MAIN_FRAGMENT :: `
uniform sampler2D u_depth0;
uniform sampler2D u_depth1;
uniform sampler2D u_depth2;
uniform sampler2D u_depth3;
uniform sampler2D u_depth4;
float depth_level(int level, ivec2 p) {
	if (level == 0) { return texelFetch(u_depth0, p, 0).r; }
	if (level == 1) { return texelFetch(u_depth1, p, 0).r; }
	if (level == 2) { return texelFetch(u_depth2, p, 0).r; }
	if (level == 3) { return texelFetch(u_depth3, p, 0).r; }
	return texelFetch(u_depth4, p, 0).r;
}
#define R_GTAO_DEPTH(level, p) depth_level(level, p)
#define R_GTAO_TERM(p) 0.0
#define R_GTAO_EDGES(p) 0.0
//R_GTAO
void main() {
	out_color = vec4(r_gtao_main(ivec2(gl_FragCoord.xy)), 0.0, 1.0);
}
`

// the term of the pass before (the main pass output for the first) and the edges of the main pass
@(private = "file")
DENOISE_FRAGMENT :: `
uniform sampler2D u_term;
uniform sampler2D u_work;
uniform int u_final;
#define R_GTAO_DEPTH(level, p) 0.0
#define R_GTAO_TERM(p) texelFetch(u_term, p, 0).r
#define R_GTAO_EDGES(p) texelFetch(u_work, p, 0).g
//R_GTAO
void main() {
	out_color = vec4(r_gtao_denoise(ivec2(gl_FragCoord.xy), u_final != 0));
}
`

@(private = "file")
Pass :: struct {
    shader: rl.Shader,
    gtao: i32,
    samplers: [5]i32,
    level, final: i32,
}

// A float texture and the framebuffer that draws into it
@(private = "file")
Surface :: struct {
    framebuffer: u32,
    texture: u32,
}

AmbientOcclusion :: struct {
    width, height: int,
    depth: Surface,                                  // level 0, the prepass, with a depth renderbuffer
    depth_buffer: u32,
    levels: [rlight.GTAO_DEPTH_LEVELS]Surface,       // 1 .. 4 (0 unused)
    work: Surface,                                   // RG8: the noisy term, the packed edges (0..1 and 4 x 2 bits: 8 bits hold them, as XeGTAO stores them)
    terms: [2]Surface,                               // R8: the denoise passes before the last, back and forth
    final: Surface,                                  // R32F: the last denoise pass, scaled by GTAO_OCCLUSION_SCALE (up to 1.5, as the official samples keep it)
    result: u32,                                     // the visibility of the last `AoRun`
    prefilter, main, denoise: Pass,
    vertex_array: u32,
    caller_framebuffer: u32,
    caller_viewport: [4]i32,
}

@(private = "file")
passLoad :: proc(p: ^Pass, fragment: string, samplers: []cstring) -> bool {
    at: int = strings.index(fragment, "//R_GTAO")
    assert(at >= 0)
    text: string = strings.concatenate({PASS_HEAD, fragment[:at], rshaders.AMBIENT_OCCLUSION_GLSL, fragment[at + len("//R_GTAO"):]}, context.temp_allocator)
    p.shader = rl.LoadShaderFromMemory(PASS_VERTEX, strings.clone_to_cstring(text, context.temp_allocator))
    if !rl.IsShaderValid(p.shader) { return false }
    p.gtao = rl.GetShaderLocation(p.shader, "u_gtao")
    for name, i in samplers { p.samplers[i] = rl.GetShaderLocation(p.shader, name) }
    p.level = rl.GetShaderLocation(p.shader, "u_level")
    p.final = rl.GetShaderLocation(p.shader, "u_final")
    return true
}

// After InitWindow. False when a pass did not compile.
AoLoad :: proc(ao: ^AmbientOcclusion) -> bool {
    ok: bool = passLoad(&ao.prefilter, PREFILTER_FRAGMENT, {"u_src"}) &&
        passLoad(&ao.main, MAIN_FRAGMENT, {"u_depth0", "u_depth1", "u_depth2", "u_depth3", "u_depth4"}) &&
        passLoad(&ao.denoise, DENOISE_FRAGMENT, {"u_term", "u_work"})
    if !ok { return false }
    ao.vertex_array = rlgl.LoadVertexArray()
    return ao.vertex_array != 0
}

@(private = "file")
surfaceMake :: proc(s: ^Surface, width, height: int, internal_format: i32, format: u32, type: u32 = GL_FLOAT) -> bool {
    glGenTextures(1, &s.texture)
    glBindTexture(GL_TEXTURE_2D, s.texture)
    glTexImage2D(GL_TEXTURE_2D, 0, internal_format, i32(width), i32(height), 0, format, type, nil)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
    glBindTexture(GL_TEXTURE_2D, 0)
    s.framebuffer = rlgl.LoadFramebuffer()
    rlgl.FramebufferAttach(s.framebuffer, s.texture, i32(rlgl.FramebufferAttachType.COLOR_CHANNEL0), i32(rlgl.FramebufferAttachTextureType.TEXTURE2D), 0)
    return true
}

@(private = "file")
surfaceFree :: proc(s: ^Surface) {
    if s.framebuffer != 0 { rlgl.UnloadFramebuffer(s.framebuffer) }
    if s.texture != 0 { glDeleteTextures(1, &s.texture) }
    s^ = {}
}

@(private = "file")
targetsFree :: proc(ao: ^AmbientOcclusion) {
    surfaceFree(&ao.depth)
    // UnloadFramebuffer of the depth surface deleted its renderbuffer
    ao.depth_buffer = 0
    for &s in ao.levels { surfaceFree(&s) }
    surfaceFree(&ao.work)
    for &s in ao.terms { surfaceFree(&s) }
    surfaceFree(&ao.final)
    ao.width, ao.height, ao.result = 0, 0, 0
}

// The targets for a view of `width` x `height`, made again only when the size changed
AoFit :: proc(ao: ^AmbientOcclusion, width, height: int) -> bool {
    if width == ao.width && height == ao.height && ao.depth.framebuffer != 0 { return true }
    targetsFree(ao)
    if width <= 0 || height <= 0 { return false }
    rlgl.DrawRenderBatchActive()
    surfaceMake(&ao.depth, width, height, GL_R32F, GL_RED)
    ao.depth_buffer = rlgl.LoadTextureDepth(i32(width), i32(height), true)
    rlgl.FramebufferAttach(ao.depth.framebuffer, ao.depth_buffer, i32(rlgl.FramebufferAttachType.DEPTH), i32(rlgl.FramebufferAttachTextureType.RENDERBUFFER), 0)
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        w, h := rlight.GtaoLevelSize(width, height, level)
        surfaceMake(&ao.levels[level], w, h, GL_R32F, GL_RED)
    }
    surfaceMake(&ao.work, width, height, GL_RG8, GL_RG, GL_UNSIGNED_BYTE)
    for &s in ao.terms { surfaceMake(&s, width, height, GL_R8, GL_RED, GL_UNSIGNED_BYTE) }
    surfaceMake(&ao.final, width, height, GL_R32F, GL_RED)
    complete: bool = rlgl.FramebufferComplete(ao.depth.framebuffer) && rlgl.FramebufferComplete(ao.work.framebuffer) && rlgl.FramebufferComplete(ao.terms[0].framebuffer) && rlgl.FramebufferComplete(ao.final.framebuffer)
    rlgl.DisableFramebuffer()
    if !complete {
        targetsFree(ao)
        return false
    }
    ao.width, ao.height = width, height
    return true
}

// Binds the prepass target (cleared to GTAO_SKY_DEPTH, depth 1, depth test on, blending off); the caller then draws its opaque surfaces
AoDepthBegin :: proc(ao: ^AmbientOcclusion) {
    rlgl.DrawRenderBatchActive()
    ao.caller_framebuffer, ao.caller_viewport = currentTarget()
    rlgl.EnableFramebuffer(ao.depth.framebuffer)
    rlgl.Viewport(0, 0, i32(ao.width), i32(ao.height))
    glClearColor(rlight.GTAO_SKY_DEPTH, 0, 0, 0)
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT)
    rlgl.DisableColorBlend()
    rlgl.EnableDepthTest()
}

@(private = "file")
callerRestore :: proc(ao: ^AmbientOcclusion) {
    rlgl.EnableColorBlend()
    rlgl.EnableFramebuffer(ao.caller_framebuffer)
    v: [4]i32 = ao.caller_viewport
    rlgl.Viewport(v[0], v[1], v[2], v[3])
}

AoDepthEnd :: proc(ao: ^AmbientOcclusion) {
    rlgl.DisableDepthTest()
    callerRestore(ao)
}

@(private = "file")
passBegin :: proc(ao: ^AmbientOcclusion, p: ^Pass, target: Surface, width, height: int, u: ^rlight.GtaoUniforms) {
    rlgl.EnableFramebuffer(target.framebuffer)
    rlgl.Viewport(0, 0, i32(width), i32(height))
    rlgl.EnableShader(p.shader.id)
    rlgl.SetUniform(p.gtao, u, i32(rl.ShaderUniformDataType.VEC4), rlight.GTAO_UNIFORM_ROWS)
}

@(private = "file")
passTexture :: proc(p: ^Pass, slot: int, texture: u32) {
    rlgl.ActiveTextureSlot(i32(slot))
    rlgl.EnableTexture(texture)
    unit: i32 = i32(slot)
    rlgl.SetUniform(p.samplers[slot], &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
}

@(private = "file")
passDraw :: proc(ao: ^AmbientOcclusion, textures: int) {
    _ = rlgl.EnableVertexArray(ao.vertex_array)
    rlgl.DrawVertexArray(0, 3)
    rlgl.DisableVertexArray()
    for slot := textures - 1; slot >= 0; slot -= 1 {
        rlgl.ActiveTextureSlot(i32(slot))
        rlgl.DisableTexture()
    }
    rlgl.DisableShader()
}

// The depth levels, the main pass and the denoise passes of a view of `fov_y_degrees`; the visibility is then `ao.result`
AoRun :: proc(ao: ^AmbientOcclusion, settings: rlight.GtaoSettings, fov_y_degrees: f32) {
    if ao.width == 0 { return }
    rlgl.DrawRenderBatchActive()
    ao.caller_framebuffer, ao.caller_viewport = currentTarget()
    rlgl.DisableColorBlend()
    rlgl.DisableDepthTest()
    u: rlight.GtaoUniforms = rlight.GtaoConstants(settings, fov_y_degrees, ao.width, ao.height)
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        w, h := rlight.GtaoLevelSize(ao.width, ao.height, level)
        passBegin(ao, &ao.prefilter, ao.levels[level], w, h, &u)
        l: i32 = i32(level)
        rlgl.SetUniform(ao.prefilter.level, &l, i32(rl.ShaderUniformDataType.INT), 1)
        passTexture(&ao.prefilter, 0, ao.depth.texture if level == 1 else ao.levels[level - 1].texture)
        passDraw(ao, 1)
    }
    passBegin(ao, &ao.main, ao.work, ao.width, ao.height, &u)
    passTexture(&ao.main, 0, ao.depth.texture)
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS { passTexture(&ao.main, level, ao.levels[level].texture) }
    passDraw(ao, rlight.GTAO_DEPTH_LEVELS)
    passes: int = rlight.GtaoDenoisePasses(settings)
    source: u32 = ao.work.texture
    for i in 0 ..< passes {
        target: Surface = ao.final if i == passes - 1 else ao.terms[i % 2]
        passBegin(ao, &ao.denoise, target, ao.width, ao.height, &u)
        final: i32 = 1 if i == passes - 1 else 0
        rlgl.SetUniform(ao.denoise.final, &final, i32(rl.ShaderUniformDataType.INT), 1)
        passTexture(&ao.denoise, 0, source)
        passTexture(&ao.denoise, 1, ao.work.texture)
        passDraw(ao, 2)
        source = target.texture
    }
    ao.result = source
    callerRestore(ao)
}

AoUnload :: proc(ao: ^AmbientOcclusion) {
    targetsFree(ao)
    for p in ([]^Pass{&ao.prefilter, &ao.main, &ao.denoise}) {
        if p.shader.id != 0 { rl.UnloadShader(p.shader) }
    }
    if ao.vertex_array != 0 { rlgl.UnloadVertexArray(ao.vertex_array) }
    ao^ = {}
}
