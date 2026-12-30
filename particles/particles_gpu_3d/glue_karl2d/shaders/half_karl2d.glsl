// gpu_particles for the 3D layer of the Karl2D fork (GL and WebGL2): the two passes of the half resolution pass that cover a whole target
// (the core's particle_depth.glsl and particle_half.glsl are spliced in at the marker lines). The mesh is the drawer's quad, corners -1..1,
// put over the whole target at clip depth 1: the nearest of the reversed depth, so the layer's GEQUAL test passes it over any scene.
// material_user[0] = (far, 1 for a float depth texture, 2 for the view depth itself (0 the sky), the pass in z): pass 0 writes the nearest depth of each 2 x 2 block of the scene depth
// (emissive map) into the half depth target; pass 1 lays the half colour (albedo) over the picture, with the half depth (occlusion map)
// and the scene depth (emissive map) for the upsample.

//PARTICLE_DEPTH
//PARTICLE_HALF

#ifdef R3D_VERTEX

void main() {
	gl_Position = vec4(a_position.xy, 1.0, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

float half_depth(sampler2D t, ivec2 p) {
	vec4 texel = texelFetch(t, p, 0);
	if (material_user[0].y > 1.5) return texel.r > 0.0 ? texel.r : 1.0e9;
	return material_user[0].y > 0.5 ? texel.r * material_user[0].x : particle_depth_unpack(texel.rgb, material_user[0].x);
}

void main() {
	float far = material_user[0].x;
	if (material_user[0].z < 0.5) {
		ivec2 last = textureSize(emissive_tex, 0) - 1;
		ivec2 p = ivec2(gl_FragCoord.xy) * 2;
		float d = min(min(half_depth(emissive_tex, p), half_depth(emissive_tex, min(p + ivec2(1, 0), last))),
			min(half_depth(emissive_tex, min(p + ivec2(0, 1), last)), half_depth(emissive_tex, min(p + ivec2(1, 1), last))));
		frag_color = material_user[0].y > 1.5 ? vec4(d, 0.0, 0.0, 1.0) : material_user[0].y > 0.5 ? vec4(d / far, 0.0, 0.0, 1.0) : vec4(particle_depth_pack(d, far), 1.0);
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
	// most of the picture has no particle: no depth reads there
	if (c00 + c10 + c01 + c11 == vec4(0.0)) {
		discard;
	}
	float depth = half_depth(emissive_tex, ivec2(gl_FragCoord.xy));
	vec4 depths = vec4(half_depth(occlusion_tex, i00), half_depth(occlusion_tex, i10), half_depth(occlusion_tex, i01), half_depth(occlusion_tex, i11));
	frag_color = particle_half_upsample(depth, depths, c00, c10, c01, c11, f);
}

#endif
