// rendering/glue_karl2d: the outline of a highlighted object (`HighlightDraw`), a custom shader of the 3D layer (GL and WebGL 2; the backend
// puts the version header, R3D_VERTEX or R3D_FRAGMENT and the layer's r3d_common.glsl in front). rendering/shaders/highlight.glsl goes in at the
// R_HIGHLIGHT line. One full screen triangle (the corner weights in a_position), the linear view depth of the highlighted shapes in albedo_tex,
// material_user[0] the premultiplied colour and material_user[1].x the thickness in pixels. As the overlays, it says
// it is at the near end (1 under the layer's reverse Z) so the layer's depth test passes. highlight_karl2d.hlsl is the D3D11 twin.

#ifdef R3D_FRAGMENT

#define R_HIGHLIGHT_SELECTED(p) texelFetch(albedo_tex, p, 0).r

//R_HIGHLIGHT

layout(location = 0) out vec4 frag_color;

void main() {
	frag_color = r_highlight_outline(ivec2(gl_FragCoord.xy), textureSize(albedo_tex, 0), material_user[1].x, material_user[0]);
	gl_FragDepth = 1.0;
}

#endif

#ifdef R3D_VERTEX

void main() {
	gl_Position = vec4(-1.0 + 4.0 * a_position.y, -1.0 + 4.0 * a_position.z, 0.0, 1.0);
}

#endif
