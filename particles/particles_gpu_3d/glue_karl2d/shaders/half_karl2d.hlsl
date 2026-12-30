// gpu_particles for the 3D layer of the Karl2D fork on D3D11: the two whole target passes of the half resolution pass, the same as
// half_karl2d.glsl (material_user[0] = far, 1 for a float depth texture, 2 for the view depth itself (0 the sky), the pass in z).

//PARTICLE_DEPTH
//PARTICLE_HALF

struct V2P {
	float4 clip : SV_Position;
};

V2P vs_main(VS_IN v) {
	V2P o;
	o.clip = float4(v.position.xy, 1, 1);
	return o;
}

float half_depth(Texture2D t, int2 p) {
	float4 texel = t.Load(int3(p, 0));
	if (material_user[0].y > 1.5) return texel.r > 0.0 ? texel.r : 1.0e9;
	return material_user[0].y > 0.5 ? texel.r * material_user[0].x : particle_depth_unpack(texel.rgb, material_user[0].x);
}

float4 ps_main(V2P v) : SV_Target {
	float far = material_user[0].x;
	int2 pixel = int2(v.clip.xy);
	if (material_user[0].z < 0.5) {
		uint full_w, full_h;
		emissive_tex.GetDimensions(full_w, full_h);
		int2 full_last = int2(full_w, full_h) - 1;
		int2 p = pixel * 2;
		float d = min(min(half_depth(emissive_tex, p), half_depth(emissive_tex, min(p + int2(1, 0), full_last))),
			min(half_depth(emissive_tex, min(p + int2(0, 1), full_last)), half_depth(emissive_tex, min(p + int2(1, 1), full_last))));
		return material_user[0].y > 1.5 ? float4(d, 0, 0, 1) : material_user[0].y > 0.5 ? float4(d / far, 0, 0, 1) : float4(particle_depth_pack(d, far), 1);
	}
	uint half_w, half_h;
	albedo_tex.GetDimensions(half_w, half_h);
	int2 last = int2(half_w, half_h) - 1;
	float2 h = v.clip.xy * 0.5 - 0.5;
	float2 b = floor(h);
	float2 f = h - b;
	int2 i = int2(b);
	int2 i00 = clamp(i, 0, last);
	int2 i10 = clamp(i + int2(1, 0), 0, last);
	int2 i01 = clamp(i + int2(0, 1), 0, last);
	int2 i11 = clamp(i + int2(1, 1), 0, last);
	float4 c00 = albedo_tex.Load(int3(i00, 0));
	float4 c10 = albedo_tex.Load(int3(i10, 0));
	float4 c01 = albedo_tex.Load(int3(i01, 0));
	float4 c11 = albedo_tex.Load(int3(i11, 0));
	// most of the picture has no particle: no depth reads there
	if (all(c00 + c10 + c01 + c11 == 0)) {
		discard;
	}
	float depth = half_depth(emissive_tex, pixel);
	float4 depths = float4(half_depth(occlusion_tex, i00), half_depth(occlusion_tex, i10), half_depth(occlusion_tex, i01), half_depth(occlusion_tex, i11));
	return particle_half_upsample(depth, depths, c00, c10, c01, c11, f);
}
