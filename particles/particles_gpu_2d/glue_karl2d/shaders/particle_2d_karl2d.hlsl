// gpu_particles_2d for the 3D layer of the Karl2D fork on D3D11: particle_2d_karl2d.glsl with `particle_vertex_2d` written out in HLSL (keep
// it the same as shaders/particle_2d.glsl of the core and ParticleEvaluate / ParticleCorner).

struct V2P {
	float4 clip : SV_Position;
	float2 uv : TEXCOORD0;
	float4 colour : TEXCOORD1;
};

// GLSL's mod (the operands here are never negative, so fmod is the same)
bool particle_vertex_2d(float4 r0, float4 r1, float4 r2, float4 r3, float4 r4, float4 frame, float4 c0, float4 c1, float now, float2 corner, float snap,
		out float2 world, out float2 atlas_px, out float4 colour) {
	float age = now - r1.w;
	world = float2(0, 0);
	atlas_px = float2(0, 0);
	colour = float4(0, 0, 0, 0);
	if (age < 0 || age >= r2.x) {
		return false;
	}
	float life = age / r2.x;
	float2 a = r1.xy;
	float k = r1.z;
	float2 pos;
	if (k > 0) {
		float e = exp(-k * age);
		float2 terminal = a / k;
		pos = r0.xy + terminal * age + (r0.zw - terminal) * ((1 - e) / k);
	} else {
		pos = r0.xy + r0.zw * age + a * (0.5 * age * age);
	}
	colour = lerp(c0, c1, life);
	if (fmod(frame.w, 2.0) >= 1.0) {
		colour.a *= clamp(4.0 * life * (1.0 - life), 0.0, 1.0);
	}
	float2 scale = r3.xy * (1.0 + (r2.w - 1.0) * life);
	float rotation = r2.y + r2.z * age;

	float frames = max(frame.x, 1.0);
	float f = frame.z > 0 ? fmod(floor(age * frame.z), frames) : min(floor(life * frames), frames - 1.0);
	float columns = max(frame.y, 1.0);
	float row = floor(f / columns);
	float2 origin = r4.xy + float2(f - row * columns, row) * r4.zw;

	if (snap > 0) {
		pos = floor(pos / snap + 0.5) * snap;
	}
	float2 local = (corner * r4.zw - r3.zw) * abs(scale);
	float c = cos(rotation);
	float s = sin(rotation);
	world = pos + float2(local.x * c - local.y * s, local.x * s + local.y * c);
	float2 sample_at = float2(scale.x < 0 ? 1.0 - corner.x : corner.x, scale.y < 0 ? 1.0 - corner.y : corner.y);
	atlas_px = origin + sample_at * r4.zw;
	return true;
}

V2P vs_main(VS_IN v) {
	uint i = v.instance;
	float2 world;
	float2 atlas_px;
	float4 colour;
	V2P o;
	if (!particle_vertex_2d(fetch_instance(i, 0), fetch_instance(i, 1), fetch_instance(i, 2), fetch_instance(i, 3), fetch_instance(i, 4),
			fetch_instance(i, 5), fetch_instance(i, 6), fetch_instance(i, 7), material_user[0].w, v.position.xy, material_user[1].w, world, atlas_px, colour)) {
		o.clip = float4(2, 2, 2, 1);
		o.uv = float2(0, 0);
		o.colour = float4(0, 0, 0, 0);
		return o;
	}
	float2 screen = float2(dot(material_user[0].xy, world) + material_user[0].z, dot(material_user[1].xy, world) + material_user[1].z);
	float2 size = material_user[2].xy;
	o.uv = atlas_px / material_user[2].zw;
	o.colour = colour;
	o.clip = float4(screen.x / size.x * 2.0 - 1.0, 1.0 - screen.y / size.y * 2.0, 0.99, 1.0);
	return o;
}

float4 ps_main(V2P i) : SV_Target {
	float4 c = SAMPLE_MATERIAL(albedo_tex, i.uv) * i.colour;
	if (c.a < 1.0 / 255.0) {
		discard;
	}
	return c;
}
