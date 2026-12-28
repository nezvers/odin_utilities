// rendering/glue_karl2d: the outline of a highlighted object for the layer's D3D11 backend, the twin of highlight_karl2d.glsl (the same
// textures and material: change both; read the head of that file); rendering/shaders/highlight.hlsl goes in at the R_HIGHLIGHT line.

#define R_HIGHLIGHT_SELECTED(p) albedo_tex.Load(int3(p, 0)).r

//R_HIGHLIGHT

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
	uint width;
	uint height;
	albedo_tex.GetDimensions(width, height);
	PS_OUT o;
	o.color = r_highlight_outline(int2(i.clip.xy), int2(width, height), material_user[1].x, material_user[0]);
	o.depth = 1.0;
	return o;
}
