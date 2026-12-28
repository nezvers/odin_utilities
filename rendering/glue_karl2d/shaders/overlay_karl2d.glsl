// rendering/glue_karl2d: lines and points over a 3D scene (`OverlaysDraw`), a custom shader of the 3D layer (GL and WebGL 2; the backend puts the
// version header, R3D_VERTEX or R3D_FRAGMENT and the layer's r3d_common.glsl in front). rendering/shaders/overlay.glsl goes in at the R_OVERLAY
// line. An instance is four texels (`projected.Overlay`), the mesh's corner index is a_position.x, material_user[0].x is 1 / tan(fov / 2) and
// user_tex the linear view depth of the scene. The layer has no switch for its depth test: a blended material writes no depth, and every fragment
// says it is at the near end (1 under the layer's reverse Z), so the test always passes and the shader decides what the scene hides, as the
// official samples draw with depth ALWAYS. overlay_karl2d.hlsl is the D3D11 twin.

#ifdef R3D_VERTEX
#define R_OVERLAY_VERTEX
#else
#define R_OVERLAY_FRAGMENT
#endif

//R_OVERLAY

VARYING vec4 v_local;
VARYING float v_view_z;
VARYING vec4 v_screen_ab;
FLAT_VARYING vec4 v_color;
FLAT_VARYING float v_mode;
FLAT_VARYING float v_point;

#ifdef R3D_VERTEX

void main() {
	vec4 a = fetch_instance(gl_InstanceID, 0);
	vec4 b = fetch_instance(gl_InstanceID, 1);
	vec4 flags = fetch_instance(gl_InstanceID, 3);
	gl_Position = r_overlay_vertex(int(a_position.x + 0.5), a, b, flags.x, view_proj, view, material_user[0].x, viewport, v_local, v_view_z, v_screen_ab);
	v_color = fetch_instance(gl_InstanceID, 2);
	v_mode = flags.y;
	v_point = b.w;
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

void main() {
	float scene_z = texelFetch(user_tex, ivec2(gl_FragCoord.xy), 0).r;
	frag_color = r_overlay_fragment(gl_FragCoord.xy, v_local, v_view_z, v_screen_ab, v_color, v_mode, v_point > 0.5, scene_z);
	gl_FragDepth = 1.0;
}

#endif
