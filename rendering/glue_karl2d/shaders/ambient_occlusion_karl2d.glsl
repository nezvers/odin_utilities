// rendering/glue_karl2d: the passes of the ambient occlusion (rendering/shaders/ambient_occlusion.glsl, spliced at the R_GTAO line) as a custom
// shader of the Karl2D layer (GL, WebGL2); ambient_occlusion_karl2d.hlsl is the D3D11 twin. The glue puts R_GTAO_PREFILTER, R_GTAO_MAIN or
// R_GTAO_DENOISE in front. One instance of six texels draws a triangle over the target (the vertices are the weights (1, 0, 0), (0, 1, 0),
// (0, 0, 1)): texels 0 to 4 are the rows of `GtaoUniforms`, texel 5 x the depth level a prefilter pass makes, y 1 for the last denoise pass.
// Textures (the layer's material maps, all nearest): the prefilter reads the level before in albedo; the main pass the levels 0 to 4 in
// albedo, normal, emissive, occlusion and metal; a denoise pass the term in albedo (red) and the main pass output in normal (green: edges);
// the upsample (half resolution) depth levels 0 and 1 in albedo and normal and the half term in emissive.
// The prepass target is cleared to 0 (the layer clears to a colour of bytes), which a read turns into the sky depth.

FLAT_VARYING vec4 v_u0;
FLAT_VARYING vec4 v_u1;
FLAT_VARYING vec4 v_u2;
FLAT_VARYING vec4 v_u3;
FLAT_VARYING vec4 v_u4;
FLAT_VARYING vec4 v_u5;

#ifdef R3D_VERTEX

void main() {
	v_u0 = fetch_instance(gl_InstanceID, 0);
	v_u1 = fetch_instance(gl_InstanceID, 1);
	v_u2 = fetch_instance(gl_InstanceID, 2);
	v_u3 = fetch_instance(gl_InstanceID, 3);
	v_u4 = fetch_instance(gl_InstanceID, 4);
	v_u5 = fetch_instance(gl_InstanceID, 5);
	gl_Position = vec4(-1.0 + 4.0 * a_position.y, -1.0 + 4.0 * a_position.z, 0.0, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

vec4 r_gtao_row(int i) {
	if (i == 0) { return v_u0; }
	if (i == 1) { return v_u1; }
	if (i == 2) { return v_u2; }
	if (i == 3) { return v_u3; }
	return v_u4;
}

float r_gtao_texel(sampler2D t, ivec2 p) {
	float d = texelFetch(t, p, 0).r;
	return d > 0.0 ? d : 1.0e9;
}

float r_gtao_level(int level, ivec2 p) {
	if (level == 0) { return r_gtao_texel(albedo_tex, p); }
	if (level == 1) { return r_gtao_texel(normal_tex, p); }
	if (level == 2) { return r_gtao_texel(emissive_tex, p); }
	if (level == 3) { return r_gtao_texel(occlusion_tex, p); }
	return r_gtao_texel(metal_tex, p);
}

#define R_GTAO_U(i) r_gtao_row(i)
#if defined(R_GTAO_PREFILTER)
#define R_GTAO_DEPTH(level, p) r_gtao_texel(albedo_tex, p)
#else
#define R_GTAO_DEPTH(level, p) r_gtao_level(level, p)
#endif
#if defined(R_GTAO_UPSAMPLE)
#define R_GTAO_TERM(p) texelFetch(emissive_tex, p, 0).r
#else
#define R_GTAO_TERM(p) texelFetch(albedo_tex, p, 0).r
#endif
#define R_GTAO_EDGES(p) texelFetch(normal_tex, p, 0).g
//R_GTAO

void main() {
	ivec2 p = ivec2(gl_FragCoord.xy);
#if defined(R_GTAO_PREFILTER)
	frag_color = vec4(r_gtao_prefilter(p, int(v_u5.x + 0.5)));
#elif defined(R_GTAO_MAIN)
	frag_color = vec4(r_gtao_main(p), 0.0, 1.0);
#elif defined(R_GTAO_UPSAMPLE)
	frag_color = vec4(r_gtao_upsample(p));
#else
	frag_color = vec4(r_gtao_denoise(p, v_u5.y > 0.5));
#endif
}

#endif
