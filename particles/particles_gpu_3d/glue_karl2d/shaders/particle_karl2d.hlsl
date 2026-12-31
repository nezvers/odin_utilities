// gpu_particles for the 3D layer of the Karl2D fork on D3D11: the same as particle_karl2d.glsl, with `particle_vertex` written out in HLSL
// (keep it the same as shaders/particle.glsl of the core and ParticleEvaluate). material_user[0].x is the system time, material_user[1]
// the soft particles (as in the GLSL), the scene depth the emissive map, material_user[3].xy the pixel of the first curve row in the atlas, .zw the pixel of the trim table.

//PARTICLE_DEPTH
//PARTICLE_HALF

struct V2P {
	float4 clip : SV_Position;
	float2 uv : TEXCOORD0;
	float4 colour : TEXCOORD1;
	nointerpolation float additive : TEXCOORD2;
	float depth : TEXCOORD3;
	nointerpolation float soft : TEXCOORD4;
	float2 corner : TEXCOORD5;
	nointerpolation float size : TEXCOORD6;
	float3 world : TEXCOORD7;
	float3 lightclip : TEXCOORD8;
};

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

bool particle_vertex(float4 t0, float4 t1, float4 t2, float4 t3, float4 t4, float4 t5, float4 t6, float4 t7, float now, inout float2 corner,
		float3 cam_right, float3 cam_up, float3 cam_pos, Texture2D atlas, float4 curves,
		out float3 world, out float2 uv, out float4 colour, out float additive, out float size, out float facing) {
	float age = now - t0.w;
	world = float3(0, 0, 0);
	uv = float2(0, 0);
	colour = float4(0, 0, 0, 0);
	additive = 0;
	size = 0;
	facing = 0;
	if (age < 0 || age >= t1.w) {
		return false;
	}
	float life = age / t1.w;
	float3 a = t2.xyz;
	float k = t2.w;
	float3 pos;
	float3 vel;
	if (k > 0) {
		float e = exp(-k * age);
		float3 terminal = a / k;
		vel = (t1.xyz - terminal) * e + terminal;
		pos = t0.xyz + terminal * age + (t1.xyz - terminal) * ((1 - e) / k);
	} else {
		vel = t1.xyz + a * age;
		pos = t0.xyz + t1.xyz * age + a * (0.5 * age * age);
	}
	float curve_bits = floor(t7.w / 16);
	float rest = t7.w - 16 * curve_bits;
	facing = floor(rest / 4);
	additive = rest - 4 * facing;
	float size_curve = floor(curve_bits / 16);
	float colour_curve = curve_bits - 16 * size_curve;
	colour = lerp(t3, t4, life);
	if (colour_curve > 0.5) {
		colour *= particle_curve(atlas, curves.xy, colour_curve, life);
	}
	float size_share = size_curve > 0.5 ? particle_curve(atlas, curves.xy, size_curve, life).r : life;
	size = lerp(t5.x, t5.y, size_share);

	float frames = max(t7.x, 1);
	// both operands are positive: fmod is GLSL's mod here
	float frame = t7.z > 0 ? fmod(floor(age * t7.z), frames) : min(floor(life * frames), frames - 1);
	float trim = floor(t7.y / 256.0);
	float columns = max(t7.y - 256.0 * trim, 1);
	if (trim > 0.5) {
		// the box of the frame's drawn texels (x0, y0, x1, y1 of the frame, rows down): the quad covers only that
		float4 box = atlas.Load(int3((int)(curves.z + trim - 1 + frame), (int)curves.w, 0));
		corner = lerp(float2(box.x * 2 - 1, 1 - box.w * 2), float2(box.z * 2 - 1, 1 - box.y * 2), corner * 0.5 + 0.5);
	}
	float row = floor(frame / columns);
	float2 origin = t6.xy + float2(frame - row * columns, row) * t6.zw;
	uv = origin + (corner * float2(0.5, -0.5) + 0.5) * t6.zw;

	if (facing > 1.5) {
		float r = t5.z + t5.w * age;
		float3 right = float3(cos(r), 0, -sin(r));
		float3 forward = float3(sin(r), 0, cos(r));
		world = pos + (right * corner.x + forward * corner.y) * (size * 0.5);
	} else if (facing > 0.5) {
		float speed = length(vel);
		float3 axis = speed > 1e-5 ? vel / speed : cam_up;
		float3 side = cross(axis, pos - cam_pos);
		float side_length = length(side);
		side = side_length > 1e-6 ? side / side_length : cam_right;
		float long_side = size + speed * t5.z;
		world = pos + side * (corner.x * size * 0.5) + axis * (corner.y * long_side * 0.5);
	} else {
		float r = t5.z + t5.w * age;
		float c = cos(r);
		float s = sin(r);
		float2 turned = float2(corner.x * c - corner.y * s, corner.x * s + corner.y * c);
		world = pos + (cam_right * turned.x + cam_up * turned.y) * (size * 0.5);
	}
	return true;
}

V2P vs_main(VS_IN v) {
	float3 right = view[0].xyz;
	float3 up = view[1].xyz;
	uint i = v.instance + (uint)material_user[2].y;
	if (material_user[2].x > 0.5) {
		i = (uint)occlusion_tex.Load(int3(v.instance % 1024, v.instance / 1024, 0)).r;
	}
	float3 world;
	float2 uv;
	float4 colour;
	float additive;
	float size;
	float facing;
	V2P o;
	float2 quad = v.position.xy;
	if (!particle_vertex(fetch_instance(i, 0), fetch_instance(i, 1), fetch_instance(i, 2), fetch_instance(i, 3), fetch_instance(i, 4), fetch_instance(i, 5),
			fetch_instance(i, 6), fetch_instance(i, 7), material_user[0].x, quad, right, up, camera_position.xyz, albedo_tex, material_user[3],
			world, uv, colour, additive, size, facing)) {
		o.clip = float4(2, 2, 2, 1);
		o.uv = float2(0, 0);
		o.colour = float4(0, 0, 0, 0);
		o.additive = 0;
		o.depth = 0;
		o.soft = 0;
		o.corner = float2(0, 0);
		o.size = 0;
		o.world = float3(0, 0, 0);
		o.lightclip = float3(0, 0, 1);
		return o;
	}
	o.world = world;
	o.clip = mul(view_proj, float4(world, 1));
	o.lightclip = float3(0, 0, 1);
	if (material_user[2].w > 4.5) {
		// the view of a local light goes into its tile of the atlas as the shapes' casters do: material_user[0].yzw = tile origin x and y,
		// atlas width; material_user[1].y = atlas height
		float4 tile = float4(material_user[0].yzw, material_user[1].y);
		o.clip.x *= tile.z / tile.w;
		o.lightclip = float3(o.clip.xy, o.clip.w);
		float tile_size = 1024.0;
		o.clip.xy = o.clip.xy * float2(tile_size / tile.z, tile_size / tile.w)
			+ o.clip.w * float2(tile_size / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - tile_size / tile.w - 2.0 * tile.y / tile.w);
	}
	o.uv = uv;
	o.colour = colour;
	o.additive = additive;
	o.depth = o.clip.w;
	o.soft = facing > 1.5 ? 0 : 1;
	o.size = size;
	o.corner = quad;
	if (material_user[1].z > 0.5 && o.soft > 0.5 && material_user[1].w > 0) {
		float push = particle_soft_push(o.depth, material_user[1].w * 0.5 * o.size);
		o.clip = mul(view_proj, float4(camera_position.xyz + (world - camera_position.xyz) * push, 1));
	}
	return o;
}

// premultiplied output (the material's blend mode): an additive particle adds its light and covers nothing (alpha 0)
float4 ps_main(V2P i) : SV_Target {
	float4 c = SAMPLE_MATERIAL(albedo_tex, i.uv) * i.colour;
	if (material_user[2].w > 3.5) {
		// a shadow cascade (the layer's camera is the light): only the solid blended part writes depth
		if (c.a * (1.0 - i.additive) < material_user[1].x) discard;
		if (material_user[2].w > 4.5) {
			// a light's view: only what falls in the tile counts, the colour is the distance from the light (r_light_pack)
			if (any(abs(i.lightclip.xy) > i.lightclip.z)) discard;
			float v = clamp(length(i.world - camera_position.xyz) / 1024.0, 0.0, 0.99999);
			float3 e = frac(v * float3(1.0, 255.0, 65025.0));
			e -= e.yzz * float3(1.0 / 255.0, 1.0 / 255.0, 0.0);
			return float4(e, 1.0);
		}
		return float4(0, 0, 0, 0);
	}
	if (material_user[1].z > 0.5) {
		float4 texel = emissive_tex.Load(int3(int2(i.clip.xy), 0));
		float scene = particle_scene_depth(texel, material_user[1].z, material_user[1].x);
		// the half pass has no depth buffer of the scene: what the fade does not hide is tested here
		if (material_user[2].z > 0.5 && (i.soft < 0.5 || material_user[1].y <= 0) && r_half_hidden(scene, i.depth)) {
			discard;
		}
		if (i.soft > 0.5) {
			c.a *= particle_soft_fade(scene, i.depth, particle_soft_reach(i.size, material_user[1].w, i.corner), material_user[1].y);
		}
	}
	if (c.a < 1.0 / 255.0) {
		discard;
	}
	float3 light = material_user[0].yzw;
	// mode 3: the layer's sun shadow takes the sun's part (the tint) of the light away, looked up at the quad's point with the sun as the normal
	if (material_user[2].w > 2.5) light -= tint.rgb * (1.0 - r3d_sun_shadow(i.world, sun_direction.xyz, 1.0, i.depth));
	float3 rgb = particle_light(c.rgb, material_user[2].w, light, i.additive);
	return float4(rgb * c.a, c.a * (1.0 - i.additive));
}
