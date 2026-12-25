// The GPU scene of box3d_odin for the 3D layer of the Karl2D fork (HLSL, D3D11): the same arithmetic as shaders/shapes.glsl and the mains of
// shapes_karl2d.glsl, see there (change all three together). D3D11's clip range is 0..1, so an impostor writes ndc z as its depth.

static const float PBR_PI = 3.14159265358979323846;

float pbrDistributionGGX(float n_dot_h, float alpha) {
	float a2 = alpha * alpha;
	float d = (n_dot_h * n_dot_h) * (a2 - 1.0) + 1.0;
	return a2 / (PBR_PI * d * d);
}

float pbrVisibilitySmithCorrelated(float n_dot_v, float n_dot_l, float alpha) {
	float a2 = alpha * alpha;
	float vv = n_dot_l * sqrt(n_dot_v * n_dot_v * (1.0 - a2) + a2);
	float vl = n_dot_v * sqrt(n_dot_l * n_dot_l * (1.0 - a2) + a2);
	return 0.5 / (vv + vl + 1e-5);
}

float3 pbrFresnelSchlick(float v_dot_h, float3 f0) {
	float t = 1.0 - v_dot_h;
	float t2 = t * t;
	return f0 + (1.0 - f0) * (t2 * t2 * t);
}

float3 brdf_evaluate(float3 N, float3 V, float3 L, float3 sun_radiance, float3 base_color, float metallic, float roughness) {
	float n_dot_l = max(dot(N, L), 0.0);
	float n_dot_v = max(dot(N, V), 1e-4);
	float3 H = normalize(V + L);
	float n_dot_h = max(dot(N, H), 0.0);
	float v_dot_h = max(dot(V, H), 0.0);
	float perc = max(roughness, 0.045);
	float alpha = perc * perc;
	float3 f0 = lerp(float3(0.04, 0.04, 0.04), base_color, metallic);
	float D = pbrDistributionGGX(n_dot_h, alpha);
	float Vis = pbrVisibilitySmithCorrelated(n_dot_v, n_dot_l, alpha);
	float3 F = pbrFresnelSchlick(v_dot_h, f0);
	float3 spec = D * Vis * F;
	float3 diffuse = (1.0 - F) * (1.0 - metallic) * base_color / PBR_PI;
	return (diffuse + spec) * sun_radiance * n_dot_l;
}

float3 proceduralGrid(float2 line_xz, float2 axis_xz, float3 base_color, float cell_size) {
	float2 coord_minor = line_xz / cell_size;
	float2 d_minor = max(fwidth(coord_minor), 1.0e-6);
	float2 g_minor = abs(frac(coord_minor - 0.5) - 0.5) / d_minor;
	float line_minor = 1.0 - saturate(min(g_minor.x, g_minor.y));
	float2 coord_major = line_xz / (cell_size * 10.0);
	float2 d_major = max(fwidth(coord_major), 1.0e-6);
	float2 g_major = abs(frac(coord_major - 0.5) - 0.5) / d_major;
	float line_major = 1.0 - saturate(min(g_major.x, g_major.y));
	float3 result = lerp(base_color, base_color * 0.70, line_minor);
	result = lerp(result, base_color * 0.35, line_major);
	float2 d_axis = max(fwidth(axis_xz), 1.0e-6);
	float axis_x = (1.0 - saturate(abs(axis_xz.y) / d_axis.y)) * step(0.0, axis_xz.x);
	float axis_z = (1.0 - saturate(abs(axis_xz.x) / d_axis.x)) * step(0.0, axis_xz.y);
	result = lerp(result, float3(1.0, 0.0, 0.0), axis_x);
	result = lerp(result, float3(0.0, 0.0, 1.0), axis_z);
	return result;
}

float3 agxDefaultContrastApprox(float3 x) {
	float3 x2 = x * x;
	float3 x4 = x2 * x2;
	return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
}

// GLSL's mat3(...) lists columns: a row vector times the matrix with those as rows is the same product
float3 agx(float3 v) {
	const float3x3 inset = float3x3(0.842479062253094, 0.0423282422610123, 0.0423756549057051, 0.0784335999999992, 0.878468636469772,
		0.0784336, 0.0792237451477643, 0.0791661274605434, 0.879142973793104);
	const float MIN_EV = -12.47393;
	const float MAX_EV = 4.026069;
	v = mul(v, inset);
	v = max(v, 1.0e-10);
	v = clamp(log2(v), MIN_EV, MAX_EV);
	v = (v - MIN_EV) / (MAX_EV - MIN_EV);
	return agxDefaultContrastApprox(v);
}

float3 agxOutset(float3 v) {
	const float3x3 outset = float3x3(1.19687900512017, -0.0528968517574562, -0.0529716355144438, -0.0980208811401368, 1.15190312990417,
		-0.0980434501171241, -0.0990297440797205, -0.0989611768448433, 1.15107367264116);
	return mul(v, outset);
}

float3 agxLook(float3 v, float saturation) {
	float luma = dot(v, float3(0.2126, 0.7152, 0.0722));
	return luma + saturation * (v - luma);
}

float3 b3_tonemap(float3 hdr, float2 tone) {
	hdr *= exp2(tone.x);
	return saturate(agxOutset(agxLook(agx(hdr), tone.y)));
}

float4 b3_shade(float3 N, float3 V, float3 L, float4 sun, float3 base, float4 material, float alpha, float2 tone) {
	float3 direct = brdf_evaluate(N, V, L, sun.rgb, base, material.x, material.y);
	float3 ambient = base * sun.a;
	return float4(b3_tonemap(direct + ambient, tone) * alpha, alpha);
}

bool b3_sphere_hit(float3 ro, float3 rd, float3 center, float radius, out float t, out float coverage) {
	float3 oc = ro - center;
	float b = dot(oc, rd);
	float c2 = dot(oc, oc) - radius * radius;
	float h = b * b - c2;
	float d = sqrt(max(0.0, radius * radius - h)) - radius;
	float aa = max(fwidth(d), 1e-6);
	coverage = 1.0 - smoothstep(-aa, aa, d);
	t = (h >= 0.0) ? (-b - sqrt(max(h, 0.0))) : -b;
	return coverage > 0.0 && t >= 0.0;
}

bool b3_capsule_hit(float3 ro, float3 rd, float3 center, float3 axis, float half_length, float radius, out float t, out float3 n_world,
		out float coverage) {
	float3 pa = center - half_length * axis;
	float3 pb = center + half_length * axis;
	float3 ba = pb - pa;
	float3 oa = ro - pa;
	float baba = dot(ba, ba);
	float bard = dot(ba, rd);
	float baoa = dot(ba, oa);
	float rdoa = dot(rd, oa);
	float oaoa = dot(oa, oa);
	float a_c = baba - bard * bard;
	float b_c = baba * rdoa - baoa * bard;
	float c_c = baba * oaoa - baoa * baoa - radius * radius * baba;
	float h_c = b_c * b_c - a_c * c_c;
	float s_inf = (baoa - (b_c / max(a_c, 1e-8)) * bard) / max(baba, 1e-8);
	float3 p_cap = pa + saturate(s_inf) * ba;
	float3 oc_cap = ro - p_cap;
	float bb_cap = dot(oc_cap, rd);
	float perp2 = max(0.0, dot(oc_cap, oc_cap) - bb_cap * bb_cap);
	float d_sil = sqrt(perp2) - radius;
	float aa = max(fwidth(d_sil), 1e-6);
	coverage = 1.0 - smoothstep(-aa, aa, d_sil);
	t = -1.0;
	n_world = float3(0.0, 0.0, 0.0);
	if (h_c >= 0.0 && a_c > 1e-8) {
		float t_body = (-b_c - sqrt(h_c)) / a_c;
		float y = baoa + t_body * bard;
		if (t_body > 0.0 && y > 0.0 && y < baba) {
			float3 hit = ro + t_body * rd;
			n_world = (hit - (pa + ba * (y / baba))) / radius;
			t = t_body;
		}
	}
	[unroll] for (int cap = 0; cap < 2; cap++) {
		float3 pc = cap == 0 ? pa : pb;
		float side = cap == 0 ? -1.0 : 1.0;
		float3 oc = ro - pc;
		float b = dot(oc, rd);
		float c = dot(oc, oc) - radius * radius;
		float h = b * b - c;
		if (h >= 0.0) {
			float tc = -b - sqrt(h);
			if (tc > 0.0 && (t < 0.0 || tc < t)) {
				float3 hit = ro + tc * rd;
				if (dot(hit - pc, axis) * side >= 0.0) {
					n_world = (hit - pc) / radius;
					t = tc;
				}
			}
		}
	}
	if (t < 0.0) {
		t = -bb_cap;
		n_world = normalize(ro + t * rd - p_cap);
	}
	return coverage > 0.0 && t >= 0.0;
}

float3 b3_ring_surface(float3 n_obj, float3 base_color, float rings_x) {
	float hemi = (n_obj.y > 0.0) ? 1.0 : 0.65;
	const float LINE_PIXELS = 1.5;
	float ring_x = (1.0 - smoothstep(0.0, fwidth(n_obj.x) * LINE_PIXELS, abs(n_obj.x))) * rings_x;
	float ring_y = 1.0 - smoothstep(0.0, fwidth(n_obj.y) * LINE_PIXELS, abs(n_obj.y));
	float ring_z = 1.0 - smoothstep(0.0, fwidth(n_obj.z) * LINE_PIXELS, abs(n_obj.z));
	float lines = max(ring_x, max(ring_y, ring_z));
	float3 base = base_color * hemi;
	return lerp(base, base * 0.35, lines);
}

float3 b3_to_object(float3 n, float3 row0, float3 row1, float3 row2) {
	return float3(row0.x * n.x + row1.x * n.y + row2.x * n.z, row0.y * n.x + row1.y * n.y + row2.y * n.z, row0.z * n.x + row1.z * n.y + row2.z * n.z);
}

float3 b3_flat_normal(float3 world_pos, float3 eye) {
	float3 n = normalize(cross(ddx(world_pos), ddy(world_pos)));
	return dot(n, eye - world_pos) < 0.0 ? -n : n;
}

float3 b3_ground(float3 world_pos, float3 n, float3 base_color, float4 material, float4 grid_offset) {
	if (material.z <= 0.5) {
		return base_color;
	}
	float3 grid_color = proceduralGrid(world_pos.xz + grid_offset.xy, world_pos.xz + grid_offset.zw, base_color, material.w);
	return lerp(base_color, grid_color, pow(saturate(n.y), 8.0));
}

struct SHAPE_OUT {
	float4 clip : SV_Position;
	float3 world : TEXCOORD0;
	nointerpolation float3 center : TEXCOORD1;
	nointerpolation float4 params : TEXCOORD2;
	nointerpolation float3 row0 : TEXCOORD3;
	nointerpolation float3 row1 : TEXCOORD4;
	nointerpolation float3 row2 : TEXCOORD5;
	nointerpolation float4 color : TEXCOORD6;
	nointerpolation float4 material : TEXCOORD7;
};

SHAPE_OUT vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float4 params = fetch_instance(v.instance, 4);
	float3 world;
#if defined(KIND_TRIANGLE)
	world = r0.xyz * v.position.x + r1.xyz * v.position.y + r2.xyz * v.position.z;
#elif defined(KIND_CUBE)
	float4 p = float4(v.position, 1.0);
	world = float3(dot(r0, p), dot(r1, p), dot(r2, p));
#else
	float3 center = float3(r0.w, r1.w, r2.w);
#if defined(KIND_CAPSULE)
	float3 obj = float3(v.position.x * 2.0 * (params.x + params.y), v.position.y * 2.0 * params.y, v.position.z * 2.0 * params.y);
#else
	float3 obj = v.position * 2.0 * params.x;
#endif
	world = center + float3(dot(r0.xyz, obj), dot(r1.xyz, obj), dot(r2.xyz, obj));
#endif
	SHAPE_OUT o;
	o.clip = mul(view_proj, float4(world, 1.0));
	o.world = world;
	o.center = float3(r0.w, r1.w, r2.w);
	o.params = params;
	o.row0 = r0.xyz;
	o.row1 = r1.xyz;
	o.row2 = r2.xyz;
	o.color = fetch_instance(v.instance, 3);
	o.material = fetch_instance(v.instance, 5);
	return o;
}

#if defined(KIND_SPHERE) || defined(KIND_CAPSULE)
struct SHAPE_PIXEL {
	float4 color : SV_Target;
	float depth : SV_Depth;
};

SHAPE_PIXEL ps_main(SHAPE_OUT i) {
	float3 eye = camera_position.xyz;
	float3 rd = normalize(i.world - eye);
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	float3 n;
	float3 axis = float3(i.row0.x, i.row1.x, i.row2.x);
	bool hit = b3_capsule_hit(eye, rd, i.center, axis, i.params.x, i.params.y, t, n, coverage);
	float3 surface = b3_ring_surface(b3_to_object(n, i.row0, i.row1, i.row2), i.color.rgb, 0.0);
#else
	bool hit = b3_sphere_hit(eye, rd, i.center, i.params.x, t, coverage);
	float3 n = normalize(eye + t * rd - i.center);
	float3 surface = b3_ring_surface(b3_to_object(n, i.row0, i.row1, i.row2), i.color.rgb, 1.0);
#endif
	if (!hit) {
		discard;
	}
	float4 clip = mul(view_proj, float4(eye + t * rd, 1.0));
	SHAPE_PIXEL o;
	o.depth = clip.z / clip.w;
	o.color = b3_shade(n, -rd, material_user[0].xyz, material_user[1], surface, i.material, i.color.a * coverage, material_user[2].xy);
	return o;
}
#else
float4 ps_main(SHAPE_OUT i) : SV_Target {
	float3 eye = camera_position.xyz;
#if defined(KIND_TRIANGLE)
	float3 n = normalize(i.params.xyz);
	if (dot(n, eye - i.world) < 0.0) {
		n = -n;
	}
	float3 base = b3_ground(i.world, n, i.color.rgb, i.material, material_user[3]);
#else
	float3 n = b3_flat_normal(i.world, eye);
	float3 base = i.color.rgb;
#endif
	return b3_shade(n, normalize(eye - i.world), material_user[0].xyz, material_user[1], base, i.material, i.color.a, material_user[2].xy);
}
#endif
