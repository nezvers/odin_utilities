// rendering/glue_karl2d: labels in the world for the layer's D3D11 backend, the twin of world_text_karl2d.glsl (the same instance texels,
// material and depth: change both; read the head of that file); rendering/shaders/world_text.hlsl goes in at the R_TEXT line.

//R_TEXT

struct V2P {
	float4 clip : SV_Position;
	float2 uv : TEXCOORD0;
	nointerpolation float4 color : COLOR0;
};

V2P vs_main(VS_IN v) {
	float4 anchor = fetch_instance(v.instance, 0);
	float4 rect = fetch_instance(v.instance, 1);
	float4 uv = fetch_instance(v.instance, 2);
	V2P o;
	o.clip = r_text_vertex(int(v.position.x + 0.5), anchor, rect, uv, view_proj, view, viewport, o.uv);
	o.color = fetch_instance(v.instance, 3);
	return o;
}

struct PS_OUT {
	float4 color : SV_Target;
	float depth : SV_Depth;
};

PS_OUT ps_main(V2P i) {
	PS_OUT o;
	o.color = r_text_fragment(albedo_tex.Sample(linear_smp, i.uv).rg, i.color);
	o.depth = 1.0;
	return o;
}
