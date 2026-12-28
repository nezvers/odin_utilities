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

// the half resolution path: the visibility of the half view brought back to the full one (rendering/shaders `r_gtao_upsample`)
@(private = "file")
UPSAMPLE_FRAGMENT :: `
uniform sampler2D u_depth0;
uniform sampler2D u_depth1;
uniform sampler2D u_term;
#define R_GTAO_DEPTH(level, p) ((level) == 0 ? texelFetch(u_depth0, p, 0).r : texelFetch(u_depth1, p, 0).r)
#define R_GTAO_TERM(p) texelFetch(u_term, p, 0).r
#define R_GTAO_EDGES(p) 0.0
//R_GTAO
void main() {
	out_color = vec4(r_gtao_upsample(ivec2(gl_FragCoord.xy)));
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
    pass_size: [2]int,                               // what work, terms and final are made for: the view, or level 1 with `half_resolution`
    upsampled: Surface,                              // R32F, the size of the view: the half resolution visibility brought back (made at its first use)
    final: Surface,                                  // R32F: the last denoise pass, scaled by GTAO_OCCLUSION_SCALE (up to 1.5, as the official samples keep it)
    result: u32,                                     // the visibility of the last `AoRun`
    result_half: bool,                               // it was made at half resolution
    prefilter, main, main_half, denoise, upsample: Pass,
    baked: [rlight.GTAO_BAKED_PROGRAMS]BakedPass,    // main passes with the settings as constants (`aoBakedMain`)
    vertex_array: u32,
    caller_framebuffer: u32,
    caller_viewport: [4]i32,
}

// A main pass with the settings as constants: `state` 0 free, 1 made for `key`, -1 failed to compile for `key` (not tried again)
@(private = "file")
BakedPass :: struct {
    key:   rlight.GtaoBakedKey,
    pass:  Pass,
    state: int,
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
        passLoad(&ao.denoise, DENOISE_FRAGMENT, {"u_term", "u_work"}) &&
        passLoad(&ao.main_half, strings.concatenate({"#define R_GTAO_TOP_LEVEL 3\n", MAIN_FRAGMENT}, context.temp_allocator), {"u_depth0", "u_depth1", "u_depth2", "u_depth3", "u_depth4"}) &&
        passLoad(&ao.upsample, UPSAMPLE_FRAGMENT, {"u_depth0", "u_depth1", "u_term"})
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

// A linear view depth target: R32F with a depth renderbuffer (the AO prepass, the highlighted shapes of `Highlight`)
@(private)
depthTargetMake :: proc(s: ^Surface, depth_buffer: ^u32, width, height: int) -> bool {
    surfaceMake(s, width, height, GL_R32F, GL_RED)
    depth_buffer^ = rlgl.LoadTextureDepth(i32(width), i32(height), true)
    rlgl.FramebufferAttach(s.framebuffer, depth_buffer^, i32(rlgl.FramebufferAttachType.DEPTH), i32(rlgl.FramebufferAttachTextureType.RENDERBUFFER), 0)
    return rlgl.FramebufferComplete(s.framebuffer)
}

@(private)
depthTargetFree :: proc(s: ^Surface, depth_buffer: ^u32) {
    surfaceFree(s)
    // UnloadFramebuffer of the surface deleted its renderbuffer
    depth_buffer^ = 0
}

// Binds a depth target of `width` x `height`, cleared to GTAO_SKY_DEPTH and depth 1, depth test on, blending off; answers the caller's
// framebuffer and viewport for `depthTargetEnd`
@(private)
depthTargetBegin :: proc(s: Surface, width, height: int) -> (caller: u32, viewport: [4]i32) {
    rlgl.DrawRenderBatchActive()
    caller, viewport = currentTarget()
    rlgl.EnableFramebuffer(s.framebuffer)
    rlgl.Viewport(0, 0, i32(width), i32(height))
    glClearColor(rlight.GTAO_SKY_DEPTH, 0, 0, 0)
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT)
    rlgl.DisableColorBlend()
    rlgl.EnableDepthTest()
    return
}

@(private)
depthTargetEnd :: proc(caller: u32, viewport: [4]i32) {
    rlgl.DisableDepthTest()
    rlgl.EnableColorBlend()
    rlgl.EnableFramebuffer(caller)
    rlgl.Viewport(viewport[0], viewport[1], viewport[2], viewport[3])
}

@(private = "file")
targetsFree :: proc(ao: ^AmbientOcclusion) {
    depthTargetFree(&ao.depth, &ao.depth_buffer)
    for &s in ao.levels { surfaceFree(&s) }
    passTargetsFree(ao)
    surfaceFree(&ao.upsampled)
    ao.width, ao.height, ao.result = 0, 0, 0
}

@(private = "file")
passTargetsFree :: proc(ao: ^AmbientOcclusion) {
    surfaceFree(&ao.work)
    for &s in ao.terms { surfaceFree(&s) }
    surfaceFree(&ao.final)
    ao.pass_size = {}
}

// The targets of the main and denoise passes at the size they run at, made again only when it changed (a switch of `half_resolution`)
@(private = "file")
passTargetsFit :: proc(ao: ^AmbientOcclusion, width, height: int) -> bool {
    if ao.pass_size == {width, height} { return true }
    passTargetsFree(ao)
    surfaceMake(&ao.work, width, height, GL_RG8, GL_RG, GL_UNSIGNED_BYTE)
    for &s in ao.terms { surfaceMake(&s, width, height, GL_R8, GL_RED, GL_UNSIGNED_BYTE) }
    surfaceMake(&ao.final, width, height, GL_R32F, GL_RED)
    complete: bool = rlgl.FramebufferComplete(ao.work.framebuffer) && rlgl.FramebufferComplete(ao.terms[0].framebuffer) && rlgl.FramebufferComplete(ao.final.framebuffer)
    if !complete {
        passTargetsFree(ao)
        return false
    }
    ao.pass_size = {width, height}
    return true
}

// The targets for a view of `width` x `height`, made again only when the size changed. The framebuffer bound before (the caller's render
// texture) is bound again: making a framebuffer unbinds it, and so does freeing one (raylib's UnloadFramebuffer binds the screen when it is
// done), so the caller is read before the old targets go: read after, a size change drew the model on the screen.
AoFit :: proc(ao: ^AmbientOcclusion, width, height: int) -> bool {
    if width == ao.width && height == ao.height && ao.depth.framebuffer != 0 { return true }
    rlgl.DrawRenderBatchActive()
    caller, _ := currentTarget()
    defer rlgl.EnableFramebuffer(caller)
    targetsFree(ao)
    if width <= 0 || height <= 0 { return false }
    depth_ok: bool = depthTargetMake(&ao.depth, &ao.depth_buffer, width, height)
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        w, h := rlight.GtaoLevelSize(width, height, level)
        surfaceMake(&ao.levels[level], w, h, GL_R32F, GL_RED)
    }
    complete: bool = depth_ok && passTargetsFit(ao, width, height)
    if !complete {
        targetsFree(ao)
        return false
    }
    ao.width, ao.height = width, height
    return true
}

// Binds the prepass target (cleared to GTAO_SKY_DEPTH, depth 1, depth test on, blending off); the caller then draws its opaque surfaces
AoDepthBegin :: proc(ao: ^AmbientOcclusion) {
    ao.caller_framebuffer, ao.caller_viewport = depthTargetBegin(ao.depth, ao.width, ao.height)
}

@(private = "file")
callerRestore :: proc(ao: ^AmbientOcclusion) {
    rlgl.EnableColorBlend()
    rlgl.EnableFramebuffer(ao.caller_framebuffer)
    v: [4]i32 = ao.caller_viewport
    rlgl.Viewport(v[0], v[1], v[2], v[3])
}

AoDepthEnd :: proc(ao: ^AmbientOcclusion) {
    depthTargetEnd(ao.caller_framebuffer, ao.caller_viewport)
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

// The main pass with the settings of `rows` as constants: the one made for them, else made now in a free slot; nil when the slots are full
// or it did not compile (the caller draws with the pass that reads the rows)
@(private = "file")
aoBakedMain :: proc(ao: ^AmbientOcclusion, rows: rlight.GtaoUniforms, half: bool) -> ^Pass {
    key: rlight.GtaoBakedKey = rlight.GtaoBakedKeyOf(rows, half)
    for &b in ao.baked {
        if b.state != 0 && b.key == key { return &b.pass if b.state == 1 else nil }
    }
    for &b in ao.baked {
        if b.state != 0 { continue }
        buffer: [rshaders.AO_SETTINGS_HEAD_SIZE]u8
        head: string = rshaders.AmbientOcclusionSettingsHead(buffer[:], key.row2, key.row3, false)
        if head == "" { return nil }
        top: string = "#define R_GTAO_TOP_LEVEL 3\n" if half else ""
        b.key = key
        b.state = -1
        if passLoad(&b.pass, strings.concatenate({top, head, MAIN_FRAGMENT}, context.temp_allocator), {"u_depth0", "u_depth1", "u_depth2", "u_depth3", "u_depth4"}) {
            b.state = 1
            return &b.pass
        }
        return nil
    }
    return nil
}

// The depth levels, the main pass and the denoise passes of a view of `fov_y_degrees`; the visibility is then `ao.result`
AoRun :: proc(ao: ^AmbientOcclusion, settings: rlight.GtaoSettings, fov_y_degrees: f32) {
    if ao.width == 0 { return }
    rlgl.DrawRenderBatchActive()
    ao.caller_framebuffer, ao.caller_viewport = currentTarget()
    rlgl.DisableColorBlend()
    rlgl.DisableDepthTest()
    half: bool = settings.half_resolution
    pass_w, pass_h := rlight.GtaoPassSize(settings, ao.width, ao.height)
    fitted: bool = passTargetsFit(ao, pass_w, pass_h)
    if half && fitted && ao.upsampled.framebuffer == 0 {
        surfaceMake(&ao.upsampled, ao.width, ao.height, GL_R32F, GL_RED)
        fitted = rlgl.FramebufferComplete(ao.upsampled.framebuffer)
    }
    if !fitted {
        callerRestore(ao)
        return
    }
    // the prefilter and the upsample work on the levels of the view, the main and denoise passes on the view they run at
    u: rlight.GtaoUniforms = rlight.GtaoConstants(settings, fov_y_degrees, ao.width, ao.height)
    pass: rlight.GtaoUniforms = rlight.GtaoConstants(settings, fov_y_degrees, pass_w, pass_h)
    for level in 1 ..< rlight.GTAO_DEPTH_LEVELS {
        w, h := rlight.GtaoLevelSize(ao.width, ao.height, level)
        passBegin(ao, &ao.prefilter, ao.levels[level], w, h, &u)
        l: i32 = i32(level)
        rlgl.SetUniform(ao.prefilter.level, &l, i32(rl.ShaderUniformDataType.INT), 1)
        passTexture(&ao.prefilter, 0, ao.depth.texture if level == 1 else ao.levels[level - 1].texture)
        passDraw(ao, 1)
    }
    // the depth of the view the main pass runs at is level 0 of its reads: level 1 on the half view, whose deepest read is level 3 (4 of the view)
    main: ^Pass = aoBakedMain(ao, pass, half)
    if main == nil { main = &ao.main_half if half else &ao.main }
    passBegin(ao, main, ao.work, pass_w, pass_h, &pass)
    shift: int = 1 if half else 0
    for level in 0 ..< rlight.GTAO_DEPTH_LEVELS {
        from: int = min(level + shift, rlight.GTAO_DEPTH_LEVELS - 1)
        passTexture(main, level, ao.depth.texture if from == 0 else ao.levels[from].texture)
    }
    passDraw(ao, rlight.GTAO_DEPTH_LEVELS)
    passes: int = rlight.GtaoDenoisePasses(settings)
    source: u32 = ao.work.texture
    for i in 0 ..< passes {
        target: Surface = ao.final if i == passes - 1 else ao.terms[i % 2]
        passBegin(ao, &ao.denoise, target, pass_w, pass_h, &pass)
        final: i32 = 1 if i == passes - 1 else 0
        rlgl.SetUniform(ao.denoise.final, &final, i32(rl.ShaderUniformDataType.INT), 1)
        passTexture(&ao.denoise, 0, source)
        passTexture(&ao.denoise, 1, ao.work.texture)
        passDraw(ao, 2)
        source = target.texture
    }
    if half {
        passBegin(ao, &ao.upsample, ao.upsampled, ao.width, ao.height, &u)
        passTexture(&ao.upsample, 0, ao.depth.texture)
        passTexture(&ao.upsample, 1, ao.levels[1].texture)
        passTexture(&ao.upsample, 2, source)
        passDraw(ao, 3)
        source = ao.upsampled.texture
    }
    ao.result = source
    ao.result_half = half
    callerRestore(ao)
}

AoUnload :: proc(ao: ^AmbientOcclusion) {
    targetsFree(ao)
    for p in ([]^Pass{&ao.prefilter, &ao.main, &ao.main_half, &ao.denoise, &ao.upsample}) {
        if p.shader.id != 0 { rl.UnloadShader(p.shader) }
    }
    for &b in ao.baked {
        if b.state == 1 { rl.UnloadShader(b.pass.shader) }
    }
    if ao.vertex_array != 0 { rlgl.UnloadVertexArray(ao.vertex_array) }
    ao^ = {}
}
