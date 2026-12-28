// rendering/glue_karl2d: labels in the world (`WorldTextDraw`), a custom shader of the 3D layer (GL and WebGL 2; the backend puts the version
// header, R3D_VERTEX or R3D_FRAGMENT and the layer's r3d_common.glsl in front). rendering/shaders/world_text.glsl goes in at the R_TEXT line. An
// instance is four texels (`projected.TextGlyph`), the mesh's corner index is a_position.x, albedo_tex the atlas. Every fragment says it is at
// the near end (1 under the layer's reverse Z), so the layer's depth test always passes, as the official samples draw with depth ALWAYS.
// world_text_karl2d.hlsl is the D3D11 twin.

#ifdef R3D_VERTEX
#define R_TEXT_VERTEX
#else
#define R_TEXT_FRAGMENT
#endif

//R_TEXT

VARYING vec2 v_uv;
FLAT_VARYING vec4 v_color;

#ifdef R3D_VERTEX

void main() {
	vec4 anchor = fetch_instance(gl_InstanceID, 0);
	vec4 rect = fetch_instance(gl_InstanceID, 1);
	vec4 uv = fetch_instance(gl_InstanceID, 2);
	gl_Position = r_text_vertex(int(a_position.x + 0.5), anchor, rect, uv, view_proj, view, viewport, v_uv);
	v_color = fetch_instance(gl_InstanceID, 3);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

void main() {
	frag_color = r_text_fragment(texture(albedo_tex, v_uv).rg, v_color);
	gl_FragDepth = 1.0;
}

#endif
