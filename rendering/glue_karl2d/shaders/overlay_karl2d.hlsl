// rendering/glue_karl2d: lines and points over a 3D scene for the layer's D3D11 backend, the twin of overlay_karl2d.glsl (the same instance
// texels, material and depth: change both; read the head of that file); rendering/shaders/overlay.hlsl goes in at the R_OVERLAY line.

//R_OVERLAY

struct V2P {
	float4 clip : SV_Position;
	float4 local : TEXCOORD0;
	float view_z : TEXCOORD2;
	float4 screen_ab : TEXCOORD3;
	nointerpolation float4 color : COLOR0;
	nointerpolation float mode : TEXCOORD4;
	nointerpolation float point_flag : TEXCOORD5;
};

V2P vs_main(VS_IN v) {
	float4 a = fetch_instance(v.instance, 0);
	float4 b = fetch_instance(v.instance, 1);
	float4 flags = fetch_instance(v.instance, 3);
	V2P o;
	o.clip = r_overlay_vertex(int(v.position.x + 0.5), a, b, flags.x, view_proj, view, material_user[0].x, viewport, o.local, o.view_z, o.screen_ab);
	o.color = fetch_instance(v.instance, 2);
	o.mode = flags.y;
	o.point_flag = b.w;
	return o;
}

struct PS_OUT {
	float4 color : SV_Target;
	float depth : SV_Depth;
};

PS_OUT ps_main(V2P i) {
	float scene_z = user_tex.Load(int3(int2(i.clip.xy), 0)).r;
	PS_OUT o;
	o.color = r_overlay_fragment(i.clip.xy, i.local, i.view_z, i.screen_ab, i.color, i.mode, i.point_flag > 0.5, scene_z);
	o.depth = 1.0;
	return o;
}
