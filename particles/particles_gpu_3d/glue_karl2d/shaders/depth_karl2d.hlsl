// gpu_particles for the 3D layer of the Karl2D fork on D3D11: the depth shader of soft particles, the same as depth_karl2d.glsl.
// material_user[0].x is `far`, the range of the packing.

//PARTICLE_DEPTH

struct V2P {
	float4 clip : SV_Position;
	float depth : TEXCOORD0;
};

V2P vs_main(VS_IN v) {
	float3 world = transform_point(fetch_instance(v.instance, 0), fetch_instance(v.instance, 1), fetch_instance(v.instance, 2), v.position);
	V2P o;
	o.clip = mul(view_proj, float4(world, 1));
	o.depth = o.clip.w;
	return o;
}

float4 ps_main(V2P i) : SV_Target {
	if (material_user[0].y > 0.5) {
		return float4(i.depth / material_user[0].x, 0, 0, 1);
	}
	return float4(particle_depth_pack(i.depth, material_user[0].x), 1);
}
