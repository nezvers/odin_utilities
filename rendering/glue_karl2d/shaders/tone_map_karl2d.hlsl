// rendering/glue_karl2d: the tone map pass for the layer's D3D11 backend, the twin of tone_map_karl2d.glsl (the same textures and material:
// change both; read the head of that file); rendering/shaders/lighting.hlsl goes in at the R_LIGHTING line.

//R_LIGHTING

struct V2P {
	float4 clip : SV_Position;
};

V2P vs_main(VS_IN v) {
	V2P o;
	o.clip = float4(-1.0 + 4.0 * v.position.y, -1.0 + 4.0 * v.position.z, 0.0, 1.0);
	return o;
}

struct PS_OUT {
	float4 color : SV_Target;
	float depth : SV_Depth;
};

PS_OUT ps_main(V2P i) {
	float4 hdr = albedo_tex.Load(int3(int2(i.clip.xy), 0));
	PS_OUT o;
	float3 c = r_tonemap(max(hdr.rgb, float3(0.0, 0.0, 0.0)), material_user[0].xy);
	if (material_user[0].w > 0.5) c = r_dither(c, int2(i.clip.xy));
	o.color = float4(c, max(hdr.a, material_user[0].z));
	o.depth = 1.0;
	return o;
}
