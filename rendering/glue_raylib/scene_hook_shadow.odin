package render_raylib

// Receiving the sun's shadow in a hook's own fragment shader (`SceneHookView.ibl`, `.shadow`, `.shadow_count`): the text of the shapes' kernel
// with the samplers and defines it needs, and the binding of the two textures.
//
//     fragment := strings.concatenate({"#version 330\n", SCENE_HOOK_SHADOW_GLSL, my_text})   // my_text calls r_shadow(world, eye, normal, n_dot_l)
//     SceneHookShadowBind(view, ibl_location, shadow_location)                                // between EnableShader and the draw
//     ... draw ...
//     SceneHookShadowUnbind()
//
// `r_shadow` answers 1 (lit) without shadows. The text declares `u_ibl` and `u_shadow`, so a program that is also used outside the scene drawer
// keeps its own switch (the textures are not there).

import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rshaders "../shaders"

// The texture units the binding takes (the caller's own samplers keep 0 to 3)
SCENE_HOOK_SHADOW_UNIT_IBL :: 4
SCENE_HOOK_SHADOW_UNIT_MAP :: 5

SCENE_HOOK_SHADOW_GLSL :: `
uniform sampler2D u_ibl;
uniform sampler2DShadow u_shadow;
#define R_IBL_TEXEL(p) texelFetch(u_ibl, p, 0)
#define R_AO_TERM 1.0
#define R_SHADOW_TAP r_hardware_tap
float r_hardware_tap(vec2 uv, float ref, ivec2 origin, int size) {
	float edge = 0.5 / float(size);
	vec2 p = (clamp(uv, edge, 1.0 - edge) * float(size) + vec2(origin)) / vec2(textureSize(u_shadow, 0));
	return textureLod(u_shadow, vec3(p, ref), 0.0);
}
` + rshaders.LIGHTING_GLSL + rshaders.SHAPES_GLSL

// Binds the atlas and the shadow map of a hook view to their units and tells the sampler locations of the enabled shader; false without shadows
// (nothing bound: the shader should not call `r_shadow`)
SceneHookShadowBind :: proc(view: SceneHookView, ibl_location, shadow_location: i32) -> bool {
    if view.shadow_count <= 0 || view.ibl == 0 || view.shadow == 0 { return false }
    ibl_unit: i32 = SCENE_HOOK_SHADOW_UNIT_IBL
    map_unit: i32 = SCENE_HOOK_SHADOW_UNIT_MAP
    rlgl.SetUniform(ibl_location, &ibl_unit, i32(rl.ShaderUniformDataType.INT), 1)
    rlgl.SetUniform(shadow_location, &map_unit, i32(rl.ShaderUniformDataType.INT), 1)
    rlgl.ActiveTextureSlot(ibl_unit)
    rlgl.EnableTexture(view.ibl)
    rlgl.ActiveTextureSlot(map_unit)
    rlgl.EnableTexture(view.shadow)
    rlgl.ActiveTextureSlot(0)
    return true
}

// Releases the two units and leaves unit 0 active
SceneHookShadowUnbind :: proc() {
    rlgl.ActiveTextureSlot(SCENE_HOOK_SHADOW_UNIT_IBL)
    rlgl.DisableTexture()
    rlgl.ActiveTextureSlot(SCENE_HOOK_SHADOW_UNIT_MAP)
    rlgl.DisableTexture()
    rlgl.ActiveTextureSlot(0)
}
