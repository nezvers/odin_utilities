// Impostor cards of `spatial/impostor` for the 3D layer of the Karl2D fork (HLSL, D3D11), a custom shader (`R3d_Shader_Source`): the same math as card.glsl, see there. The backend compiles r3d_common_d3d11.hlsl followed by this file.

// Cast modes (the hook's SHADOW and DEPTH stages of rendering's scene drawer): material_user[3].w = 1 draws for a shadow cascade (the layer's camera is the light, so the viewer's position rides in material_user[0].zw and material_user[2].w), 2 writes the linear view depth for the occlusion prepass; both cut out at half visibility instead of the dither.

struct CARD_OUT {
	float4 clip : SV_Position;
	float2 uv : TEXCOORD0;
	nointerpolation float4 card_a : TEXCOORD1;
	nointerpolation float4 card_b : TEXCOORD2;
	nointerpolation float4 card_w : TEXCOORD3;
	nointerpolation float4 card_t : TEXCOORD4;
	float3 world : TEXCOORD5;
	float3 lightclip : TEXCOORD6;
};

// Impostor cards: the views a card reads and how visible it is, found once per instance from the viewer in the plant's frame. Instance texel 6 is
// (turn, hand over distance, dither phase, 0); material_user[0].xy is the grid of the atlas.
float3 card_eye() {
	return ((material_user[3].w > 0.5 && material_user[3].w < 1.5) || material_user[3].w > 2.5) ? float3(material_user[0].z, material_user[0].w, material_user[2].w) : camera_position.xyz;
}

void card_setup(float4 r0, float4 r1, float4 r2, float4 params, inout CARD_OUT o) {
	float3 right = float3(r0.x, r1.x, r2.x);
	float3 up = float3(r0.y, r1.y, r2.y);
	float3 centre = float3(r0.w, r1.w, r2.w);
	float2 grid = material_user[0].xy;
	float turn = params.x;
	float visibility = 1.0;

	if (params.y > 0.0) {
		float reach = length(float2(length(right), length(up)));
		float mesh_start = params.y / 1.08;
		float card_start = max(0.0, (mesh_start - reach) / 1.08);
		float card_end = card_start * 1.08;
		float dist = length(card_eye() - centre);
		visibility = card_end <= card_start ? (dist >= card_start ? 1.0 : 0.0) : saturate((dist - card_start) / (card_end - card_start));
	}

	float3 d = normalize(card_eye() - centre);
	float c = cos(turn);
	float s = sin(turn);
	float3 local_d = float3(c * d.x - s * d.z, d.y, s * d.x + c * d.z);
	float sum = abs(local_d.x) + max(local_d.y, 0.0) + abs(local_d.z);
	float2 p = sum < 1e-9 ? float2(0.0, 0.0) : float2(local_d.x, local_d.z) / sum;
	float2 place = float2(p.x + p.y, p.x - p.y);
	float2 at = (place * 0.5 + 0.5) * (grid - 1.0);
	float2 base = floor(at);
	float2 f = at - base;
	float2 a, b, k;
	float3 w;

	if (f.x + f.y <= 1.0) {
		a = base; b = base + float2(1.0, 0.0); k = base + float2(0.0, 1.0);
		w = float3(1.0 - f.x - f.y, f.x, f.y);
	} else {
		a = base + float2(1.0, 0.0); b = base + float2(0.0, 1.0); k = base + float2(1.0, 1.0);
		w = float3(1.0 - f.y, 1.0 - f.x, f.x + f.y - 1.0);
	}

	float2 top = grid - 1.0;
	o.card_a = float4(clamp(a, 0.0, top), clamp(b, 0.0, top));
	o.card_b = float4(clamp(k, 0.0, top), visibility, params.z);
	o.card_w = float4(w, turn);
	// the view from straight above has no upright: the card's uv turns about the picture's middle before that view reads it (impostor TopTurn)
	float3 rn = normalize(right);
	float3 un = normalize(up);
	float3 rl = float3(c * rn.x - s * rn.z, rn.y, s * rn.x + c * rn.z);
	float3 ul = float3(c * un.x - s * un.z, un.y, s * un.x + c * un.z);
	float aspect = length(up) / max(length(right), 1e-6);
	o.card_t = float4(rl.z, -ul.z * aspect, -rl.x / aspect, ul.x);
}

CARD_OUT vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float3 world = transform_point(r0, r1, r2, v.position);

	CARD_OUT o;
	o.clip = mul(view_proj, float4(world, 1));
	o.lightclip = float3(0, 0, 1);
	if (material_user[3].w > 2.5) {
		// mode 3: a local light's view moves into its tile of the atlas as the shapes' casters do (material_user[1] = tile x, y, atlas width, height)
		float4 tile = material_user[1];
		o.clip.x *= tile.z / tile.w;
		o.lightclip = float3(o.clip.xy, o.clip.w);
		o.clip.xy = o.clip.xy * float2(1024.0 / tile.z, 1024.0 / tile.w)
			+ o.clip.w * float2(1024.0 / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - 1024.0 / tile.w - 2.0 * tile.y / tile.w);
	}
	o.uv = v.uv;
	o.world = world;
	o.card_a = float4(0, 0, 0, 0);
	o.card_b = float4(0, 0, 0, 0);
	o.card_w = float4(0, 0, 0, 0);
	o.card_t = float4(0, 0, 0, 0);
	card_setup(r0, r1, r2, fetch_instance(v.instance, 6), o);
	return o;
}

float3 card_oct_decode(float2 e) {
	float3 n = float3(e.x, e.y, 1.0 - abs(e.x) - abs(e.y));

	if (n.z < 0.0) {
		n.xy = float2((1.0 - abs(e.y)) * (e.x < 0.0 ? -1.0 : 1.0), (1.0 - abs(e.x)) * (e.y < 0.0 ? -1.0 : 1.0));
	}

	return normalize(n);
}

// An impostor card: the three views of CARD_OUT.card_* blended in linear light, the coverage of one of them by interleaved gradient noise, lit by the sun and an ambient.
float4 ps_main(CARD_OUT i) : SV_Target {
	static const int bayer[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
	int2 pixel = int2(i.clip.xy);
	int phase = int(i.card_b.w + 0.5);
	int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

	float cast_mode = material_user[3].w;

	if (cast_mode > 0.5) {
		if (i.card_b.z < 0.5) discard;
	} else if (i.card_b.z <= (float(bayer[index]) + 0.5) / 16.0) {
		discard;
	}

	float2 grid = material_user[0].xy;
	float2 cells[3] = { i.card_a.xy, i.card_a.zw, i.card_b.xy };
	float w[3] = { i.card_w.x, i.card_w.y, i.card_w.z };
	float t = frac(52.9829189 * frac(dot(floor(i.clip.xy), float2(0.06711056, 0.00583715))));
	int pick = t < w[0] ? 0 : (t < w[0] + w[1] ? 1 : 2);
	float3 lin = float3(0.0, 0.0, 0.0);
	float3 n = float3(0.0, 0.0, 0.0);
	float alpha = 0.0;

	[unroll] for (int k = 0; k < 3; k++) {
		float2 card_uv = i.uv;

		// the middle cell of an odd grid is the view from straight above
		if (grid.x > 2.5 && grid.y > 2.5 && all(cells[k] * 2.0 == grid - 1.0)) {
			float2 d = i.uv - 0.5;
			card_uv = saturate(0.5 + float2(i.card_t.x * d.x + i.card_t.y * d.y, i.card_t.z * d.x + i.card_t.w * d.y));
		}

		float2 st = (cells[k] + card_uv) / grid;
		float4 c = albedo_tex.Sample(linear_smp, st);

		if (k == pick) alpha = c.a;
		if (w[k] <= 0.0) continue;

		float4 sf = normal_tex.Sample(linear_smp, st);
		lin += w[k] * pow(c.rgb, 2.2);
		n += w[k] * card_oct_decode(sf.rg * 2.0 - 1.0);
	}

	if (alpha < 0.5) discard;

	if (cast_mode > 2.5) {
		// a light's view: only what falls in the tile counts, the colour is the distance from the light (r_light_pack)
		if (any(abs(i.lightclip.xy) > i.lightclip.z)) discard;
		float packed_v = clamp(length(i.world - camera_position.xyz) / 1024.0, 0.0, 0.99999);
		float3 e = frac(packed_v * float3(1.0, 255.0, 65025.0));
		e -= e.yzz * float3(1.0 / 255.0, 1.0 / 255.0, 0.0);
		return float4(e, 1.0);
	}
	if (cast_mode > 0.5) {
		return float4(cast_mode > 1.5 ? -mul(view, float4(i.world, 1.0)).z : 0.0, 0.0, 0.0, 1.0);
	}

	n = normalize(n);
	float turn = i.card_w.w;
	float cs = cos(turn);
	float sn = sin(turn);
	float3 world_n = float3(cs * n.x + sn * n.z, n.y, -sn * n.x + cs * n.z);
	float3 to_sun = dot(material_user[3].xyz, material_user[3].xyz) > 0.0 ? normalize(material_user[3].xyz) : sun_direction.xyz;
	float ndl = max(dot(world_n, to_sun), 0.0);
	// the layer's sun shadow (1 when the layer has none), looked up at the card's point; the viewer's depth picks the cascade
	float shadow = material_user[2].w > 0.5 ? r3d_sun_shadow(i.world, world_n, ndl, -mul(view, float4(i.world, 1.0)).z) : 1.0;
	float3 lit = lin * (material_user[2].xyz + material_user[1].xyz * ndl * shadow);
	return float4(material_user[1].w > 0.5 ? lit : pow(lit, 1.0 / 2.2), 1.0);
}
