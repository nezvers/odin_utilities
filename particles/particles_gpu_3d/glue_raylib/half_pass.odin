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
import rsh "../../../rendering/shaders"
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
    finalColor = r_half_upsample(depth, depths, c00, c10, c01, c11, f);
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
    composite: cstring = strings.clone_to_cstring(strings.concatenate({HALF_COMPOSITE_HEAD, gp.PARTICLE_DEPTH_GLSL, rsh.HALF_GLSL, HALF_COMPOSITE_MAIN}, context.temp_allocator), context.temp_allocator)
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

// What DrawerDraw takes in the half pass: `scene` (from `SceneDepthFromHook`) with the half depth in place of the full one
HookHalfScene :: proc(h: ^rr.HookHalf, scene: SceneDepth) -> SceneDepth {
    shade: SceneDepth = scene
    shade.texture = {id = h.depth.texture, width = i32(h.width), height = i32(h.height), mipmaps = 1, format = .UNCOMPRESSED_R32}
    shade.half = true
    shade.thickness = scene.thickness if scene.softness > 0 else 0
    return shade
}
