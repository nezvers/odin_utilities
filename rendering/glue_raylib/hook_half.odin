package render_raylib

// The half resolution pass of a hook (`SceneHookView`), for any draw that blends big fills in the TRANSPARENT stage: particles, splats. The
// arithmetic of the depth test and the composite is shaders/half.glsl.

import rl "vendor:raylib"
import rlgl "vendor:raylib/rlgl"
import "core:strings"
import rshaders "../shaders"

// The half pass inside the hook of rendering's scene drawer (`SceneHookView`), in its TRANSPARENT stage: the nearest depth of each 2 x 2
// block comes from the drawer's linear view depth (`view.depth`, R32F, the sky 1e9 or 0), the half colour target is a float one, and the
// composite is one pass over the scene's float target before the full size systems:
//
//     if rr.HookHalfBegin(&half, view) {                                         // the half depth, then the cleared half colour target
//         gr.DrawerDraw(&drawer, system, atlas, gr.HookHalfScene(&half, gr.SceneDepthFromHook(view, softness, thickness, light, sun)))
//         rr.HookHalfEnd(&half, view)                                            // the scene's target again
//         rr.HookHalfComposite(&half, view)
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
    finalColor = r_half_upsample(depth, depths, c00, c10, c01, c11, f);
}
`

HookHalf :: struct {
    colour, depth:  Surface,   // half the picture's size (rounded up): the particles (RGBA16F), the nearest depth of each block (R32F)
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
    composite: cstring = strings.clone_to_cstring(strings.concatenate({HOOK_COMPOSITE_HEAD, rshaders.HALF_GLSL, HOOK_COMPOSITE_MAIN}, context.temp_allocator), context.temp_allocator)
    ok_down, ok_comp: bool
    h.downsample, ok_down = HookPassLoad(HOOK_DOWNSAMPLE_FRAGMENT)
    h.composite, ok_comp = HookPassLoad(composite)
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
    HookSurfaceFree(&h.colour)
    HookSurfaceFree(&h.depth)
    h^ = {}
}

// Fits the half targets to the frame, writes the nearest depth of each 2 x 2 block of `view.depth` and binds the half colour target
// cleared to 0. False when nothing was started.
HookHalfBegin :: proc(h: ^HookHalf, view: SceneHookView) -> bool {
    if !h.ready || view.depth == 0 || view.stage != .TRANSPARENT { return false }
    half_w, half_h: int = (view.width + 1) / 2, (view.height + 1) / 2
    if half_w != h.width || half_h != h.height {
        HookSurfaceFree(&h.colour)
        HookSurfaceFree(&h.depth)
        h.width, h.height = 0, 0
        if !HookSurfaceMake(&h.colour, half_w, half_h, .COLOUR) || !HookSurfaceMake(&h.depth, half_w, half_h, .DEPTH) {
            HookSurfaceFree(&h.colour)
            HookSurfaceFree(&h.depth)
            return false
        }
        h.width, h.height = half_w, half_h
    }
    HookSurfaceBegin(h.depth, half_w, half_h)
    rlgl.EnableShader(h.downsample.id)
    unit: i32 = 0
    rlgl.SetUniform(h.downsample_full, &unit, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
    rlgl.ActiveTextureSlot(0)
    rlgl.EnableTexture(view.depth)
    HookTriangleDraw()
    rlgl.DisableTexture()
    rlgl.DisableShader()
    HookSurfaceBegin(h.colour, half_w, half_h)
    rlgl.EnableColorBlend()
    return true
}

// Back to the scene's target
HookHalfEnd :: proc(h: ^HookHalf, view: SceneHookView) {
    HookSurfaceEnd(view)
}

// Lays the half picture over the scene's target, premultiplied (the blend of the TRANSPARENT stage, which stays on)
HookHalfComposite :: proc(h: ^HookHalf, view: SceneHookView) {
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
    HookTriangleDraw()
    for slot := 2; slot >= 0; slot -= 1 {
        rlgl.ActiveTextureSlot(i32(slot))
        rlgl.DisableTexture()
    }
    rlgl.DisableShader()
    rlgl.EnableDepthTest()
}
