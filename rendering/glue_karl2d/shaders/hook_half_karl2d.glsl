// The two whole target passes of the half resolution pass of a hook (GL and WebGL2; half.glsl of rendering/shaders is spliced in at the marker
// line). The mesh is a quad, corners -1..1, put over the whole target at clip depth 1: the nearest of the reversed depth, so the layer's GEQUAL
// test passes it over any scene. The scene's depth is the linear view depth of rendering's drawer (0 the sky).
// material_user[0].z = the pass: 0 writes the nearest depth of each 2 x 2 block of the scene depth (emissive map) into the half depth target;
// 1 lays the half colour (albedo) over the picture, with the half depth (occlusion map) and the scene depth (emissive map) for the upsample.

//R_HALF

#ifdef R3D_VERTEX

void main() {
	gl_Position = vec4(a_position.xy, 1.0, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

float half_depth(sampler2D t, ivec2 p) {
	float d = texelFetch(t, p, 0).r;
	return d > 0.0 ? d : 1.0e9;
}

void main() {
	if (material_user[0].z < 0.5) {
		ivec2 last = textureSize(emissive_tex, 0) - 1;
		ivec2 p = ivec2(gl_FragCoord.xy) * 2;
		float d = min(min(half_depth(emissive_tex, p), half_depth(emissive_tex, min(p + ivec2(1, 0), last))),
			min(half_depth(emissive_tex, min(p + ivec2(0, 1), last)), half_depth(emissive_tex, min(p + ivec2(1, 1), last))));
		frag_color = vec4(d, 0.0, 0.0, 1.0);
		return;
	}
	ivec2 last = textureSize(albedo_tex, 0) - 1;
	vec2 h = gl_FragCoord.xy * 0.5 - 0.5;
	vec2 b = floor(h);
	vec2 f = h - b;
	ivec2 i = ivec2(b);
	ivec2 i00 = clamp(i, ivec2(0), last);
	ivec2 i10 = clamp(i + ivec2(1, 0), ivec2(0), last);
	ivec2 i01 = clamp(i + ivec2(0, 1), ivec2(0), last);
	ivec2 i11 = clamp(i + ivec2(1, 1), ivec2(0), last);
	vec4 c00 = texelFetch(albedo_tex, i00, 0);
	vec4 c10 = texelFetch(albedo_tex, i10, 0);
	vec4 c01 = texelFetch(albedo_tex, i01, 0);
	vec4 c11 = texelFetch(albedo_tex, i11, 0);
	// most of the picture has no draw: no depth reads there
	if (c00 + c10 + c01 + c11 == vec4(0.0)) {
		discard;
	}
	float depth = half_depth(emissive_tex, ivec2(gl_FragCoord.xy));
	vec4 depths = vec4(half_depth(occlusion_tex, i00), half_depth(occlusion_tex, i10), half_depth(occlusion_tex, i01), half_depth(occlusion_tex, i11));
	frag_color = r_half_upsample(depth, depths, c00, c10, c01, c11, f);
}

#endif
