// rendering/glue_karl2d: the passes of the ambient occlusion for the layer's D3D11 backend, the twin of ambient_occlusion_karl2d.glsl (the same
// textures and instance texels: change both); rendering/shaders/ambient_occlusion.hlsl goes in at the R_GTAO line.

struct V2P {
	float4 clip : SV_Position;
	nointerpolation float4 u0 : TEXCOORD0;
	nointerpolation float4 u1 : TEXCOORD1;
	nointerpolation float4 u2 : TEXCOORD2;
	nointerpolation float4 u3 : TEXCOORD3;
	nointerpolation float4 u4 : TEXCOORD4;
	nointerpolation float4 u5 : TEXCOORD5;
};

V2P vs_main(VS_IN v) {
	V2P o;
	o.u0 = fetch_instance(v.instance, 0);
	o.u1 = fetch_instance(v.instance, 1);
	o.u2 = fetch_instance(v.instance, 2);
	o.u3 = fetch_instance(v.instance, 3);
	o.u4 = fetch_instance(v.instance, 4);
	o.u5 = fetch_instance(v.instance, 5);
	o.clip = float4(-1.0 + 4.0 * v.position.y, -1.0 + 4.0 * v.position.z, 0.0, 1.0);
	return o;
}

static float4 g_rows[5];

float r_gtao_texel(Texture2D t, int2 p) {
	float d = t.Load(int3(p, 0)).r;
	return d > 0.0 ? d : 1.0e9;
}

float r_gtao_level(int level, int2 p) {
	if (level == 0) { return r_gtao_texel(albedo_tex, p); }
	if (level == 1) { return r_gtao_texel(normal_tex, p); }
	if (level == 2) { return r_gtao_texel(emissive_tex, p); }
	if (level == 3) { return r_gtao_texel(occlusion_tex, p); }
	return r_gtao_texel(metal_tex, p);
}

#define R_GTAO_U(i) g_rows[i]
#if defined(R_GTAO_PREFILTER)
#define R_GTAO_DEPTH(level, p) r_gtao_texel(albedo_tex, p)
#else
#define R_GTAO_DEPTH(level, p) r_gtao_level(level, p)
#endif
#if defined(R_GTAO_UPSAMPLE)
#define R_GTAO_TERM(p) emissive_tex.Load(int3(p, 0)).r
#else
#define R_GTAO_TERM(p) albedo_tex.Load(int3(p, 0)).r
#endif
#define R_GTAO_EDGES(p) normal_tex.Load(int3(p, 0)).g
//R_GTAO

float4 ps_main(V2P i) : SV_Target {
	g_rows[0] = i.u0;
	g_rows[1] = i.u1;
	g_rows[2] = i.u2;
	g_rows[3] = i.u3;
	g_rows[4] = i.u4;
	int2 p = int2(i.clip.xy);
#if defined(R_GTAO_PREFILTER)
	return float4(r_gtao_prefilter(p, int(i.u5.x + 0.5)).xxxx);
#elif defined(R_GTAO_MAIN)
	return float4(r_gtao_main(p), 0.0, 1.0);
#elif defined(R_GTAO_UPSAMPLE)
	return float4(r_gtao_upsample(p).xxxx);
#else
	return float4(r_gtao_denoise(p, i.u5.y > 0.5).xxxx);
#endif
}
