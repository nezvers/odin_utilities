// rendering/glue_karl2d: the prepass of the ambient occlusion of a model, the D3D11 twin of model_depth.glsl (same arithmetic: change both). The backend
// compiles the layer's r3d_common_d3d11.hlsl followed by this file.

struct V2P {
	float4 clip : SV_Position;
	float2 uv : TEXCOORD0;
	float4 tint : COLOR0;
	float view_depth : TEXCOORD1;
};

V2P vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float3 world = transform_point(r0, r1, r2, v.position);
	V2P o;
	o.clip = mul(view_proj, float4(world, 1.0));
	o.uv = v.uv;
	o.tint = fetch_instance(v.instance, 3);
	o.view_depth = -mul(view, float4(world, 1.0)).z;
	return o;
}

float4 ps_main(V2P i) : SV_Target {
	float4 base = tint * i.tint;
	if (flags.x > 0.5) {
		base *= SAMPLE_MATERIAL(albedo_tex, i.uv);
	}
	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}
	return i.view_depth.xxxx;
}
