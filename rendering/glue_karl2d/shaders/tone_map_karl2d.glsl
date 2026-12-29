// rendering/glue_karl2d: the tone map pass (`ToneMapDraw`), a custom shader of the 3D layer (GL and WebGL 2; the backend puts the version
// header, R3D_VERTEX or R3D_FRAGMENT and the layer's r3d_common.glsl in front). rendering/shaders/lighting.glsl goes in at the R_LIGHTING
// line. One full screen triangle (the corner weights in a_position), the linear light of the scene in albedo_tex (read at the pixel: both
// targets are the same size and orientation), material_user[0].xy the tone (exposure EV, saturation). Opaque; the alpha of the scene goes
// through (the shapes write under 1 at their silhouettes and the target is blended where it is shown: their anti-aliasing), or is 1 with
// material_user[0].z 1 (a multisampled scene: the silhouettes are covered samples); material_user[0].w 1 dithers (r_dither). It says it is
// at the near end (1 under the layer's reverse Z) so the layer's depth test passes. tone_map_karl2d.hlsl is the D3D11 twin.

#ifdef R3D_FRAGMENT

//R_LIGHTING

layout(location = 0) out vec4 frag_color;

void main() {
	vec4 hdr = texelFetch(albedo_tex, ivec2(gl_FragCoord.xy), 0);
	vec3 c = r_tonemap(max(hdr.rgb, vec3(0.0)), material_user[0].xy);
	if (material_user[0].w > 0.5) c = r_dither(c, ivec2(gl_FragCoord.xy));
	frag_color = vec4(c, max(hdr.a, material_user[0].z));
	gl_FragDepth = 1.0;
}

#endif

#ifdef R3D_VERTEX

void main() {
	gl_Position = vec4(-1.0 + 4.0 * a_position.y, -1.0 + 4.0 * a_position.z, 0.0, 1.0);
}

#endif
