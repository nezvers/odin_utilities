// gpu_particles_2d for the 3D layer of the Karl2D fork on D3D11 (instances of 6 texels: the ring as it is): particle_2d_karl2d.glsl with `particle_vertex_2d` written out in HLSL (keep
// it the same as shaders/particle_2d.glsl of the core and ParticleEvaluate / ParticleCorner).

struct V2P {
	float4 clip : SV_Position;
	float2 uv : TEXCOORD0;
	float4 colour : TEXCOORD1;
};

float3 particle_unpack_rgb(float v) {
	float b = floor(v / 65536.0);
	float g = floor((v - b * 65536.0) / 256.0);
	return float3(v - b * 65536.0 - g * 256.0, g, b);
}

float2 particle_unpack_pair(float v, float base) {
	float hi = floor(v / base);
	return float2(v - hi * base, hi);
}

// GLSL's mod (the operands here are never negative, so fmod is the same)
float4 particle_curve(Texture2D atlas, float2 origin, float id, float life) {
	float x = clamp(life, 0, 1) * 31;
	float i0 = floor(x);
	float f = x - i0;
	float i1 = min(i0 + 1, 31);
	int row = (int)(origin.y + id - 1);
	float4 a = atlas.Load(int3((int)(origin.x + i0), row, 0));
	float4 b = atlas.Load(int3((int)(origin.x + i1), row, 0));
	return lerp(a, b, f);
}

bool particle_vertex_2d(float4 r0, float4 r1, float4 r2, float4 r3, float4 r4, float4 r5, float now, inout float2 corner, float snap, float y_up,
		Texture2D atlas, float4 tables, out float2 world, out float2 atlas_px, out float4 colour) {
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
	float3 alphas = particle_unpack_rgb(r5.z);
	float4 c0 = float4(particle_unpack_rgb(r5.x), alphas.x) / 255.0;
	float4 c1 = float4(particle_unpack_rgb(r5.y), alphas.y) / 255.0;
	float trim = floor(r5.w / 256.0);
	float ids = r5.w - 256.0 * trim;
	float size_curve = floor(ids / 16.0);
	float colour_curve = ids - 16.0 * size_curve;
	float2 curve_origin = tables.xy;
	colour = lerp(c0, c1, life);
	if (colour_curve > 0.5) {
		colour *= particle_curve(atlas, curve_origin, colour_curve, life);
	}
	if (fmod(alphas.z, 2.0) >= 1.0) {
		colour.a *= clamp(4.0 * life * (1.0 - life), 0.0, 1.0);
	}
	float size_share = size_curve > 0.5 ? particle_curve(atlas, curve_origin, size_curve, life).r : life;
	float2 scale = r3.xy * (1.0 + (r2.w - 1.0) * size_share);
	float rotation = r2.y + r2.z * age;

	float2 strip = particle_unpack_pair(r4.w, 65536.0);
	float2 frame_at = particle_unpack_pair(r4.y, 4096.0);
	float2 frame_size = particle_unpack_pair(r4.z, 4096.0);
	float frames = max(strip.x, 1.0);
	float f = r4.x > 0 ? fmod(floor(age * r4.x), frames) : min(floor(life * frames), frames - 1.0);
	float columns = max(strip.y, 1.0);
	float row = floor(f / columns);
	float2 origin = frame_at + float2(f - row * columns, row) * frame_size;
	float2 sample_at = float2(scale.x < 0 ? 1.0 - corner.x : corner.x, scale.y < 0 ? 1.0 - corner.y : corner.y);
	if (trim > 0.5) {
		// the box of the frame's drawn texels (x0, y0, x1, y1 of the frame, rows down): the quad covers only that, mirrored with the flips
		float4 box = atlas.Load(int3((int)(tables.z + trim - 1 + f), (int)tables.w, 0));
		sample_at = lerp(box.xy, box.zw, sample_at);
		corner = float2(scale.x < 0 ? 1.0 - sample_at.x : sample_at.x, scale.y < 0 ? 1.0 - sample_at.y : sample_at.y);
	}

	if (snap > 0) {
		pos = floor(pos / snap + 0.5) * snap;
	}
	float2 frame_corner = y_up > 0.5 ? float2(corner.x, 1.0 - corner.y) : corner;
	float2 local = (frame_corner * frame_size - r3.zw) * abs(scale);
	float c = cos(rotation);
	float s = sin(rotation);
	world = pos + float2(local.x * c - local.y * s, local.x * s + local.y * c);
	atlas_px = origin + sample_at * frame_size;
	return true;
}

V2P vs_main(VS_IN v) {
	uint i = v.instance + (uint)material_user[3].w;
	float2 world;
	float2 atlas_px;
	float4 colour;
	V2P o;
	float2 quad = v.position.xy;
	// user[3].y and .z: the pixels of the curve rows and of the trim table, x + y * 4096 each
	float4 tables = float4(particle_unpack_pair(material_user[3].y, 4096.0), particle_unpack_pair(material_user[3].z, 4096.0));
	if (!particle_vertex_2d(fetch_instance(i, 0), fetch_instance(i, 1), fetch_instance(i, 2), fetch_instance(i, 3), fetch_instance(i, 4),
			fetch_instance(i, 5), material_user[0].w, quad, material_user[1].w, material_user[3].x, albedo_tex, tables,
			world, atlas_px, colour)) {
		o.clip = float4(2, 2, 2, 1);
		o.uv = float2(0, 0);
		o.colour = float4(0, 0, 0, 0);
		return o;
	}
	float2 screen = float2(dot(material_user[0].xy, world) + material_user[0].z, dot(material_user[1].xy, world) + material_user[1].z);
	float2 size = material_user[2].xy;
	o.uv = atlas_px / material_user[2].zw;
	o.colour = colour;
	screen.y = material_user[3].x > 0.5 ? size.y - screen.y : screen.y;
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
