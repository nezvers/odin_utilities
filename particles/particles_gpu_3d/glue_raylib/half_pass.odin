package gpu_particles_raylib

// The half resolution pass (shaders/particle_half.glsl says how it works): big blended sprites drawn into a target of half the width and
// height, a quarter of the fill, and laid over the picture with a depth aware upsample. Per frame, after the scene's depth texture:
//
//     gr.HalfPassBegin(&half, depth_texture, width, height, far)   // the nearest depth of each 2 x 2 block, then the cleared half target
//     rl.BeginMode3D(camera)
//     gr.DrawerDraw(&drawer, system, atlas, gr.HalfPassScene(&half, scene))
//     rl.EndMode3D()
//     gr.HalfPassEnd()
//     ... the picture: BeginTextureMode, the scene in BeginMode3D, EndMode3D ...
//     gr.HalfPassComposite(&half, depth_texture)                    // inside the picture's texture mode, outside BeginMode3D

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "core:strings"
import gp ".."
import rr "../../../rendering/glue_raylib"

// the nearest depth of each 2 x 2 block of the scene's packed depth, packed again
HALF_DOWNSAMPLE_HEAD :: `#version 330
uniform sampler2D fullDepth;
uniform float far;
out vec4 finalColor;
`

HALF_DOWNSAMPLE_MAIN :: `
float half_depth(ivec2 p, ivec2 last) {
    return particle_depth_unpack(texelFetch(fullDepth, min(p, last), 0).rgb, far);
}
void main() {
    ivec2 last = textureSize(fullDepth, 0) - 1;
    ivec2 p = ivec2(gl_FragCoord.xy) * 2;
    float d = min(min(half_depth(p, last), half_depth(p + ivec2(1, 0), last)), min(half_depth(p + ivec2(0, 1), last), half_depth(p + ivec2(1, 1), last)));
    finalColor = vec4(particle_depth_pack(d, far), 1.0);
}
`

// the half picture over the full one, premultiplied: the four half pixels around a full pixel, mixed or the nearest in depth
HALF_COMPOSITE_HEAD :: `#version 330
uniform sampler2D halfColour;
uniform sampler2D halfDepth;
uniform sampler2D fullDepth;
uniform float far;
out vec4 finalColor;
`

HALF_COMPOSITE_MAIN :: `
void main() {
    ivec2 last = textureSize(halfColour, 0) - 1;
    vec2 h = gl_FragCoord.xy * 0.5 - 0.5;
    vec2 b = floor(h);
    vec2 f = h - b;
    ivec2 i = ivec2(b);
    ivec2 i00 = clamp(i, ivec2(0), last);
    ivec2 i10 = clamp(i + ivec2(1, 0), ivec2(0), last);
    ivec2 i01 = clamp(i + ivec2(0, 1), ivec2(0), last);
    ivec2 i11 = clamp(i + ivec2(1, 1), ivec2(0), last);
    vec4 c00 = texelFetch(halfColour, i00, 0);
    vec4 c10 = texelFetch(halfColour, i10, 0);
    vec4 c01 = texelFetch(halfColour, i01, 0);
    vec4 c11 = texelFetch(halfColour, i11, 0);
    // most of the picture has no particle: no depth reads there
    if (c00 + c10 + c01 + c11 == vec4(0.0)) discard;
    float depth = particle_depth_unpack(texelFetch(fullDepth, ivec2(gl_FragCoord.xy), 0).rgb, far);
    vec4 depths = vec4(particle_depth_unpack(texelFetch(halfDepth, i00, 0).rgb, far), particle_depth_unpack(texelFetch(halfDepth, i10, 0).rgb, far),
        particle_depth_unpack(texelFetch(halfDepth, i01, 0).rgb, far), particle_depth_unpack(texelFetch(halfDepth, i11, 0).rgb, far));
    finalColor = particle_half_upsample(depth, depths, c00, c10, c01, c11, f);
}
`

HalfPass :: struct {
    colour, depth:        rr.RenderTarget, // half the picture's size (rounded up): the particles, the nearest depth of each block
    downsample:           rl.Shader,
    downsample_full:      i32,
    downsample_far:       i32,
    composite:            rl.Shader,
    composite_colour:     i32,
    composite_half_depth: i32,
    composite_full_depth: i32,
    composite_far:        i32,
    far:                  f32,
}

// Compiles the two shaders of the pass. False when one did not compile.
HalfPassLoad :: proc(h: ^HalfPass) -> bool {
    h^ = {}
    downsample: cstring = strings.clone_to_cstring(strings.concatenate({HALF_DOWNSAMPLE_HEAD, gp.PARTICLE_DEPTH_GLSL, HALF_DOWNSAMPLE_MAIN}, context.temp_allocator), context.temp_allocator)
    composite: cstring = strings.clone_to_cstring(strings.concatenate({HALF_COMPOSITE_HEAD, gp.PARTICLE_DEPTH_GLSL, gp.PARTICLE_HALF_GLSL, HALF_COMPOSITE_MAIN}, context.temp_allocator), context.temp_allocator)
    // raylib's default vertex shader: the passes draw a rectangle over the target and read by gl_FragCoord
    h.downsample = rl.LoadShaderFromMemory(nil, downsample)
    h.composite = rl.LoadShaderFromMemory(nil, composite)
    if h.downsample.id == 0 || h.downsample.id == rlgl.GetShaderIdDefault() || h.composite.id == 0 || h.composite.id == rlgl.GetShaderIdDefault() {
        HalfPassUnload(h)
        return false
    }
    h.downsample_full = rl.GetShaderLocation(h.downsample, "fullDepth")
    h.downsample_far = rl.GetShaderLocation(h.downsample, "far")
    h.composite_colour = rl.GetShaderLocation(h.composite, "halfColour")
    h.composite_half_depth = rl.GetShaderLocation(h.composite, "halfDepth")
    h.composite_full_depth = rl.GetShaderLocation(h.composite, "fullDepth")
    h.composite_far = rl.GetShaderLocation(h.composite, "far")
    return true
}

HalfPassUnload :: proc(h: ^HalfPass) {
    for shader in ([2]rl.Shader{h.downsample, h.composite}) {
        if shader.id != 0 && shader.id != rlgl.GetShaderIdDefault() { rl.UnloadShader(shader) }
    }
    rr.TargetUnload(&h.colour)
    rr.TargetUnload(&h.depth)
    h^ = {}
}

// Fits the half targets to a `width` x `height` picture, writes the nearest depth of each 2 x 2 block of `scene_depth` (the glue's packed
// depth texture of the picture, range `far`) and starts drawing into the half colour target, cleared to 0. False when a target was not made
// (nothing was started).
HalfPassBegin :: proc(h: ^HalfPass, scene_depth: rl.Texture2D, width, height: int, far: f32) -> bool {
    half_w, half_h: int = (width + 1) / 2, (height + 1) / 2
    if !rr.TargetFit(&h.colour, half_w, half_h) || !rr.TargetFit(&h.depth, half_w, half_h) { return false }
    h.far = far
    rl.BeginTextureMode(h.depth.texture)
    rl.ClearBackground(DEPTH_CLEAR)
    rl.BeginShaderMode(h.downsample)
    far_value: f32 = far
    rl.SetShaderValue(h.downsample, h.downsample_far, &far_value, .FLOAT)
    rl.SetShaderValueTexture(h.downsample, h.downsample_full, scene_depth)
    rl.DrawRectangle(0, 0, i32(half_w), i32(half_h), rl.WHITE)
    rl.EndShaderMode()
    rl.EndTextureMode()

    rl.BeginTextureMode(h.colour.texture)
    rl.ClearBackground({0, 0, 0, 0})
    return true
}

// What DrawerDraw takes in the half pass: the half depth, `scene`'s softness and thickness (none at softness 0: no puff is pushed to its
// near face when no fade hides the rest of it)
HalfPassScene :: proc(h: ^HalfPass, scene: SceneDepth) -> SceneDepth {
    return {texture = h.depth.texture.texture, far = h.far, softness = scene.softness, thickness = scene.thickness if scene.softness > 0 else 0, half = true}
}

HalfPassEnd :: proc() {
    rl.EndTextureMode()
}

// Lays the half picture over the current target: call it inside the picture's BeginTextureMode, outside BeginMode3D, with the same
// depth texture HalfPassBegin took.
HalfPassComposite :: proc(h: ^HalfPass, scene_depth: rl.Texture2D) {
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rl.BeginShaderMode(h.composite)
    far_value: f32 = h.far
    rl.SetShaderValue(h.composite, h.composite_far, &far_value, .FLOAT)
    rl.SetShaderValueTexture(h.composite, h.composite_colour, h.colour.texture.texture)
    rl.SetShaderValueTexture(h.composite, h.composite_half_depth, h.depth.texture.texture)
    rl.SetShaderValueTexture(h.composite, h.composite_full_depth, scene_depth)
    rl.DrawRectangle(0, 0, i32(scene_depth.width), i32(scene_depth.height), rl.WHITE)
    rl.EndShaderMode()
    rl.EndBlendMode()
}

// The half pass inside the hook of rendering's scene drawer (`rr.SceneHookView`), in its TRANSPARENT stage: the nearest depth of each 2 x 2
// block comes from the drawer's linear view depth (`view.depth`, R32F, the sky 1e9 or 0), the half colour target is a float one, and the
// composite is one pass over the scene's float target before the full size systems:
//
//     if gr.HookHalfBegin(&half, view) {                                         // the half depth, then the cleared half colour target
//         gr.DrawerDraw(&drawer, system, atlas, gr.HookHalfScene(&half, gr.SceneDepthFromHook(view, softness, thickness, light, sun)))
//         gr.HookHalfEnd(&half, view)                                            // the scene's target again
//         gr.HookHalfComposite(&half, view)
//     }
//
// False from `HookHalfBegin` (no depth in the frame, a target not made, the web): draw at full size. The matrices stay the scene's.

HOOK_DOWNSAMPLE_FRAGMENT :: `#version 330
uniform sampler2D fullDepth;
out vec4 finalColor;
// the nearest surface of the block: 1e9 is the sky of raylib's drawer, 0 or less the sky of any other
float block_depth(ivec2 p, ivec2 last) {
    float d = texelFetch(fullDepth, min(p, last), 0).r;
    return d > 0.0 ? d : 1.0e9;
}
void main() {
    ivec2 last = textureSize(fullDepth, 0) - 1;
    ivec2 p = ivec2(gl_FragCoord.xy) * 2;
    float d = min(min(block_depth(p, last), block_depth(p + ivec2(1, 0), last)), min(block_depth(p + ivec2(0, 1), last), block_depth(p + ivec2(1, 1), last)));
    finalColor = vec4(d, 0.0, 0.0, 1.0);
}
`

HOOK_COMPOSITE_HEAD :: `#version 330
uniform sampler2D halfColour;
uniform sampler2D halfDepth;
uniform sampler2D fullDepth;
out vec4 finalColor;
`

HOOK_COMPOSITE_MAIN :: `
float block_depth(float d) {
    return d > 0.0 ? d : 1.0e9;
}
void main() {
    ivec2 last = textureSize(halfColour, 0) - 1;
    vec2 h = gl_FragCoord.xy * 0.5 - 0.5;
    vec2 b = floor(h);
    vec2 f = h - b;
    ivec2 i = ivec2(b);
    ivec2 i00 = clamp(i, ivec2(0), last);
    ivec2 i10 = clamp(i + ivec2(1, 0), ivec2(0), last);
    ivec2 i01 = clamp(i + ivec2(0, 1), ivec2(0), last);
    ivec2 i11 = clamp(i + ivec2(1, 1), ivec2(0), last);
    vec4 c00 = texelFetch(halfColour, i00, 0);
    vec4 c10 = texelFetch(halfColour, i10, 0);
    vec4 c01 = texelFetch(halfColour, i01, 0);
    vec4 c11 = texelFetch(halfColour, i11, 0);
    if (c00 + c10 + c01 + c11 == vec4(0.0)) discard;
    float depth = block_depth(texelFetch(fullDepth, ivec2(gl_FragCoord.xy), 0).r);
    vec4 depths = vec4(texelFetch(halfDepth, i00, 0).r, texelFetch(halfDepth, i10, 0).r, texelFetch(halfDepth, i01, 0).r, texelFetch(halfDepth, i11, 0).r);
    finalColor = particle_half_upsample(depth, depths, c00, c10, c01, c11, f);
}
`

HookHalf :: struct {
    colour, depth:  rr.Surface,   // half the picture's size (rounded up): the particles (RGBA16F), the nearest depth of each block (R32F)
    width, height:  int,          // of the half targets; 0 before the first use
    downsample:     rl.Shader,
    downsample_full: i32,
    composite:      rl.Shader,
    composite_colour, composite_half_depth, composite_full_depth: i32,
    ready:          bool,
}

// Compiles the two passes. False when one did not compile (the web has none: its drawer makes no depth).
HookHalfLoad :: proc(h: ^HookHalf) -> bool {
    h^ = {}
    composite: cstring = strings.clone_to_cstring(strings.concatenate({HOOK_COMPOSITE_HEAD, gp.PARTICLE_HALF_GLSL, HOOK_COMPOSITE_MAIN}, context.temp_allocator), context.temp_allocator)
    ok_down, ok_comp: bool
    h.downsample, ok_down = rr.HookPassLoad(HOOK_DOWNSAMPLE_FRAGMENT)
    h.composite, ok_comp = rr.HookPassLoad(composite)
    if !ok_down || !ok_comp {
        HookHalfUnload(h)
        return false
    }
    h.downsample_full = rl.GetShaderLocation(h.downsample, "fullDepth")
    h.composite_colour = rl.GetShaderLocation(h.composite, "halfColour")
    h.composite_half_depth = rl.GetShaderLocation(h.composite, "halfDepth")
    h.composite_full_depth = rl.GetShaderLocation(h.composite, "fullDepth")
    h.ready = true
    return true
}

HookHalfUnload :: proc(h: ^HookHalf) {
    for shader in ([2]rl.Shader{h.downsample, h.composite}) {
        if shader.id != 0 && shader.id != rlgl.GetShaderIdDefault() { rl.UnloadShader(shader) }
    }
    rr.HookSurfaceFree(&h.colour)
    rr.HookSurfaceFree(&h.depth)
    h^ = {}
}

// Fits the half targets to the frame, writes the nearest depth of each 2 x 2 block of `view.depth` and binds the half colour target
// cleared to 0. False when nothing was started.
HookHalfBegin :: proc(h: ^HookHalf, view: rr.SceneHookView) -> bool {
    if !h.ready || view.depth == 0 || view.stage != .TRANSPARENT { return false }
    half_w, half_h: int = (view.width + 1) / 2, (view.height + 1) / 2
    if half_w != h.width || half_h != h.height {
        rr.HookSurfaceFree(&h.colour)
        rr.HookSurfaceFree(&h.depth)
        h.width, h.height = 0, 0
        if !rr.HookSurfaceMake(&h.colour, half_w, half_h, .COLOUR) || !rr.HookSurfaceMake(&h.depth, half_w, half_h, .DEPTH) {
            rr.HookSurfaceFree(&h.colour)
            rr.HookSurfaceFree(&h.depth)
            return false
        }
        h.width, h.height = half_w, half_h
    }
    rr.HookSurfaceBegin(h.depth, half_w, half_h)
    rlgl.EnableShader(h.downsample.id)
    unit: i32 = 0
    rlgl.SetUniform(h.downsample_full, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(view.depth)
    rr.HookTriangleDraw()
    rlgl.DisableTexture()
    rlgl.DisableShader()
    rr.HookSurfaceBegin(h.colour, half_w, half_h)
    rlgl.EnableColorBlend()
    return true
}

// What DrawerDraw takes in the half pass: `scene` (from `SceneDepthFromHook`) with the half depth in place of the full one
HookHalfScene :: proc(h: ^HookHalf, scene: SceneDepth) -> SceneDepth {
    shade: SceneDepth = scene
    shade.texture = {id = h.depth.texture, width = i32(h.width), height = i32(h.height), mipmaps = 1, format = .UNCOMPRESSED_R32}
    shade.half = true
    shade.thickness = scene.thickness if scene.softness > 0 else 0
    return shade
}

// Back to the scene's target
HookHalfEnd :: proc(h: ^HookHalf, view: rr.SceneHookView) {
    rr.HookSurfaceEnd(view)
}

// Lays the half picture over the scene's target, premultiplied (the blend of the TRANSPARENT stage, which stays on)
HookHalfComposite :: proc(h: ^HookHalf, view: rr.SceneHookView) {
    // the particle draws ended their blend mode (raylib's alpha again): the half picture is premultiplied
    rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
    rlgl.DisableDepthTest()
    rlgl.EnableShader(h.composite.id)
    textures: [3]u32 = {h.colour.texture, h.depth.texture, view.depth}
    locations: [3]i32 = {h.composite_colour, h.composite_half_depth, h.composite_full_depth}
    for slot in 0 ..< 3 {
        unit: i32 = i32(slot)
        rlgl.SetUniform(locations[slot], &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
        rlgl.ActiveTextureSlot(unit)
        rlgl.EnableTexture(textures[slot])
    }
    rr.HookTriangleDraw()
    for slot := 2; slot >= 0; slot -= 1 {
        rlgl.ActiveTextureSlot(i32(slot))
        rlgl.DisableTexture()
    }
    rlgl.DisableShader()
    rlgl.EnableDepthTest()
}
