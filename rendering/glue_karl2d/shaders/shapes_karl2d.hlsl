// The GPU scene of rendering/scene for the 3D layer of the Karl2D fork (HLSL, D3D11): the same arithmetic as rendering/shaders/shapes.glsl and the mains of
// shapes_karl2d.glsl, see there (change all three together): the shape arithmetic, the image based light (the albedo map is the sky atlas of
// rendering/scene, read with Load), the Preetham sky, the sun shadows through the layer's map and their casters (`R_LAYER_CASTER`). D3D11's clip range is 0..1, so an
// impostor writes ndc z as its depth, the sky 0. The shared lighting (PBR, AgX, the Preetham sky, the shadow kernel) is rendering's
// rendering/shaders/lighting.hlsl, spliced in at the marker below.

#define R_SHADOW_TAP r_shadow_tap
// `KIND_MODEL` (see shapes_karl2d.glsl): the sky atlas is the ramp texture, the albedo slot holds the part's texture
#if defined(KIND_MODEL)
#define R_IBL_TEXEL(p) ramp_tex.Load(int3(p, 0))
#else
#define R_IBL_TEXEL(p) albedo_tex.Load(int3(p, 0))
#endif
float r_shadow_tap(float2 uv, float ref, int c, int size);
// the pixel of the fragment, set by every ps_main: the ambient occlusion (the occlusion map, material_user[2].z 1) is read there
static float2 r_pixel;
//R_LIGHTING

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

// Sun shadows through the layer's map (`r3d_shadow_begin`: SIMPLE one map, CASCADED one per quadrant), the arithmetic of rendering/shaders/shapes.glsl
// with one hardware compare per tap of the kernel instead of four fetches of a packed map. A tap stays half a texel inside its quadrant.
float r_shadow_tap(float2 uv, float ref, int c, int size) {
	float edge = 0.5 / float(size);
	float2 quadrant = float2(float(uint(c) % 2u), float(uint(c) / 2u));
	return shadow_map.SampleCmpLevelZero(shadow_smp, (clamp(uv, edge, 1.0 - edge) + quadrant) * sun_shadow_info.z, ref);
}

// `pcf` false is SIMPLE's single tap with its offset of one texel
float r_shadow_cascade(int c, float3 world, float3 N, float n_dot_l, bool pcf) {
	int size = int(sun_shadow_info.z / sun_shadow_info.y + 0.5);
	float texel_world = sun_shadow_texels[c];
	float scale = pcf ? clamp(sun_shadow_texels.x / texel_world, 0.25, 1.0) : 1.0;
	float sin_theta = sqrt(max(1.0 - n_dot_l * n_dot_l, 0.0));
	float radius = pcf ? 3.0 * scale : 1.0;
	float4 clip = mul(sun_shadow_matrices[c], float4(world + N * ((radius + 0.5) * 1.41421 * sin_theta * texel_world), 1.0));
	float3 ndc = clip.xyz / clip.w;
	float2 uv = float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5);
	float depth = (ndc.z - sun_shadow_params.x) / (sun_shadow_params.y - sun_shadow_params.x);
	if (depth < 0.0 || depth > 1.0) {
		return 1.0;
	}
	float reach = (radius + 1.0) / float(size);
	if (any(uv < -reach) || any(uv > 1.0 + reach)) {
		return 1.0;
	}
	if (!pcf) {
		return r_shadow_tap(uv, depth + sun_shadow_biases[c], c, size);
	}
	return r_shadow_pcf(uv, depth + sun_shadow_biases[c], scale, c, size);
}

// SIMPLE: box3d's single tap on the layer's one map (raylib's arithmetic); CASCADED: the cascade of the view distance with the official 16 tap kernel, the last 10 % of
// a cascade blended into the next
float r_shadow(float3 world, float3 eye, float3 N, float n_dot_l) {
	int count = int(sun_shadow_info.x + 0.5);
	if (count == 0) {
		return 1.0;
	}
	float view_z = -mul(view, float4(world, 1.0)).z;
	if (count == 1) {
		return r_shadow_cascade(0, world, N, n_dot_l, false);
	}
	int c = r3d_sun_shadow_cascade(view_z);
	float shadow = r_shadow_cascade(c, world, N, n_dot_l, true);
	if (c < count - 1) {
		float far_z = sun_shadow_splits[c];
		float near_z = c == 0 ? 0.0 : sun_shadow_splits[max(c - 1, 0)];
		float blend_start = lerp(far_z, near_z, 0.1);
		if (view_z > blend_start) {
			shadow = lerp(shadow, r_shadow_cascade(min(c + 1, 3), world, N, n_dot_l, true), (view_z - blend_start) / (far_z - blend_start));
		}
	}
	return shadow;
}

// The frame's local lights (rendering/scene lights.odin): a row of the atlas, texel 0 the count, then three texels a light. glTF's
// KHR_lights_punctual: inverse square windowed to the range, a spot's cone smoothed by its angle scale and offset. No shadows.
static const int R_LIGHTS_ROW = 162;
static const int R_TILES_ROW = 163;
static const int R_BINS_ROW = 226;   // R_TILES_ROW + 63, rendering/scene lights.odin BINS_ROW

// a distance from a light in the colour of an 8 bit target, as r_light_pack of shapes_karl2d.glsl
static const float R_LIGHT_DIST_MAX = 1024.0;
float4 r_light_pack(float d) {
	float v = clamp(d / R_LIGHT_DIST_MAX, 0.0, 0.99999);
	float3 e = frac(v * float3(1.0, 255.0, 65025.0));
	e -= e.yzz * float3(1.0 / 255.0, 1.0 / 255.0, 0.0);
	return float4(e, 1.0);
}
// the atlas of the light views, as in shapes_karl2d.glsl: the emissive map of a shape, the occlusion map of a model's part (material_user[2].w 1)
#if defined(KIND_MODEL)
#define R_LIGHT_ATLAS_LOAD(p) occlusion_tex.Load(p)
#else
#define R_LIGHT_ATLAS_LOAD(p) emissive_tex.Load(p)
#endif
// The shadow of light `i`, as r_light_shadow of shapes.glsl and r_light_tap of shapes_karl2d.glsl (change all three): the distances of the
// views are in the emissive map, side by side, row 0 on top, 0 where nothing was drawn.
static const int R_LIGHT_SHADOW_TEXEL0 = 193;
static const int R_LIGHT_SHADOW_INDEX0 = 225;
static const int R_LIGHT_SHADOW_SIZE = 1024;
static const int R_LIGHT_SHADOW_COLUMNS = 4;
float r_light_lit(int2 at, int2 origin, float dist, float bias) {
	float3 e = R_LIGHT_ATLAS_LOAD(int3(origin + clamp(at, int2(0, 0), int2(R_LIGHT_SHADOW_SIZE - 1, R_LIGHT_SHADOW_SIZE - 1)), 0)).rgb;
	float stored = dot(e, float3(1.0, 1.0 / 255.0, 1.0 / 65025.0)) * R_LIGHT_DIST_MAX;
	return (stored <= 0.0 || dist <= stored + bias) ? 1.0 : 0.0;
}
float r_light_shadow(int i, float3 world, float3 N, float3 to_light, float dist, bool spot) {
#if defined(KIND_MODEL)
	if (material_user[2].w < 0.5) { return 1.0; }
#endif
	float first = R_IBL_TEXEL(int2(R_LIGHT_SHADOW_INDEX0 + i / 4, R_LIGHTS_ROW))[i - (i / 4) * 4];
	if (first < 0.5) { return 1.0; }
	int view = int(first - 0.5);
	if (!spot) {
		float3 d = -to_light;
		float3 a = abs(d);
		view += a.x >= a.y && a.x >= a.z ? (d.x < 0.0 ? 1 : 0) : (a.y >= a.z ? (d.y < 0.0 ? 3 : 2) : (d.z < 0.0 ? 5 : 4));
	}
	float3 p = world + N * (0.02 * dist) + to_light * 0.01;
	int t0 = R_LIGHT_SHADOW_TEXEL0 + 4 * view;
	float4 p4 = float4(p, 1.0);
	float4 clip = float4(dot(R_IBL_TEXEL(int2(t0, R_LIGHTS_ROW)), p4), dot(R_IBL_TEXEL(int2(t0 + 1, R_LIGHTS_ROW)), p4),
		dot(R_IBL_TEXEL(int2(t0 + 2, R_LIGHTS_ROW)), p4), dot(R_IBL_TEXEL(int2(t0 + 3, R_LIGHTS_ROW)), p4));
	if (clip.w <= 0.0) { return 1.0; }
	float3 ndc = clip.xyz / clip.w;
	if (any(abs(ndc.xy) > 1.0)) { return 1.0; }
	int2 origin = int2((view - (view / R_LIGHT_SHADOW_COLUMNS) * R_LIGHT_SHADOW_COLUMNS) * R_LIGHT_SHADOW_SIZE, (view / R_LIGHT_SHADOW_COLUMNS) * R_LIGHT_SHADOW_SIZE);
	float ref_dist = length(p - (world + to_light * dist));
	float2 uv = ndc.xy * 0.5 + 0.5;
	float2 q = float2(uv.x, 1.0 - uv.y) * float(R_LIGHT_SHADOW_SIZE) - 0.5;
	int2 at = int2(floor(q));
	float2 f = q - floor(q);
	float bias = 0.01 + 0.004 * ref_dist;
	float u = lerp(r_light_lit(at, origin, ref_dist, bias), r_light_lit(at + int2(1, 0), origin, ref_dist, bias), f.x);
	float v = lerp(r_light_lit(at + int2(0, 1), origin, ref_dist, bias), r_light_lit(at + int2(1, 1), origin, ref_dist, bias), f.x);
	return lerp(u, v, f.y);
}

float3 r_local_light(int i, bool shadowed, float3 world, float3 N, float3 V, float3 base, float metallic, float roughness) {
	float4 a = R_IBL_TEXEL(int2(1 + 3 * i, R_LIGHTS_ROW));
	float3 to_light = a.xyz - world;
	float d2 = max(dot(to_light, to_light), 1e-4);
	float3 L = to_light * rsqrt(d2);
	if (dot(N, L) <= 0.0) { return float3(0.0, 0.0, 0.0); }
	float falloff = 1.0 / d2;
	if (a.w > 0.0) {
		float ratio = d2 / (a.w * a.w);
		float window = saturate(1.0 - ratio * ratio);
		if (window <= 0.0) { return float3(0.0, 0.0, 0.0); }
		falloff *= window * window;
	}
	float4 b = R_IBL_TEXEL(int2(2 + 3 * i, R_LIGHTS_ROW));
	float4 c = R_IBL_TEXEL(int2(3 + 3 * i, R_LIGHTS_ROW));
	float cone = saturate(dot(c.xyz, -L) * b.w + c.w);
	falloff *= b.w > 0.0 ? cone * cone : 1.0;
	if (falloff > 0.0) {
		if (shadowed) { falloff *= r_light_shadow(i, world, N, L, sqrt(d2), b.w > 0.0); }
		return brdf_evaluate(N, V, L, b.rgb * falloff, base, metallic, roughness);
	}
	return float3(0.0, 0.0, 0.0);
}

// the same as shapes.glsl: texel 0 holds the count, the tile size, the tiles in a row, the height of a bottom up target; `r_pixel` is the pixel
float3 r_local_lights(float3 world, float3 N, float3 V, float3 base, float metallic, float roughness) {
	float4 head = R_IBL_TEXEL(int2(0, R_LIGHTS_ROW));
	bool shadowed = head.x >= 128.0;
	int count = int(head.x - (shadowed ? 128.0 : 0.0) + 0.5);
	float3 total = float3(0.0, 0.0, 0.0);
	int tile = int(head.y + 0.5);
	if (tile == 0) {
		[loop] for (int i = 0; i < count; i++) { total += r_local_light(i, shadowed, world, N, V, base, metallic, roughness); }
		return total;
	}
	float y = head.w > 0.0 ? head.w - r_pixel.y : r_pixel.y;
	int2 t = int2(int(r_pixel.x), int(y)) / tile;
	float3 words = R_IBL_TEXEL(int2(t.x, R_TILES_ROW + t.y)).xyz;
	// the depth bin of the pixel, as shapes.glsl: only the lights that also reach its depth
	float4 pe = R_IBL_TEXEL(int2(32, R_BINS_ROW));
	float4 pl = R_IBL_TEXEL(int2(33, R_BINS_ROW));
	int bin = clamp(int(floor(log2(max(dot(world - pe.xyz, pl.xyz), 1e-4)) * pe.w + pl.w)), 0, 31);
	int3 bw = int3(R_IBL_TEXEL(int2(bin, R_BINS_ROW)).xyz + 0.5);
	words = float3(int3(words + 0.5) & bw);
	[loop] for (int w = 0; w < 3; w++) {
		int bits = int(words[w] + 0.5);
		[loop] while (bits != 0) {
			int lowest = bits & -bits;
			total += r_local_light(w * 22 + int(firstbitlow(bits)), shadowed, world, N, V, base, metallic, roughness);
			bits ^= lowest;
		}
	}
	return total;
}

float4 r_shade(float3 N, float3 V, float3 L, float4 sun, float3 base, float4 material, float alpha, float2 tone, float3 world, float3 eye) {
	float n_dot_l = max(dot(N, L), 0.0);
	float shadow = n_dot_l > 0.0 ? r_shadow(world, eye, N, n_dot_l) : 1.0;
	float3 direct = brdf_evaluate(N, V, L, sun.rgb * shadow, base, material.x, material.y) + r_local_lights(world, N, V, base, material.x, material.y);
	// `sun.a` > 0: the IBL is switched off, the flat ambient of pbrEvaluateAmbient
	float3 ambient = base * sun.a;
	if (sun.a <= 0.0) { ambient = r_ibl(N, V, base, material.x, material.y); }
	if (material_user[2].z > 0.5) { ambient *= occlusion_tex.Load(int3(int2(r_pixel), 0)).r; }
	return float4(r_tonemap(direct + ambient, tone) * alpha, alpha);
}

float4 r_sky(float3 view_dir, float3 sun_dir, float2 sky, float2 tone) {
	float3 rgb = preethamSky(normalize(view_dir), sun_dir, sky.x) * 0.06 * sky.y;
	return float4(r_tonemap(rgb, tone), 1.0);
}

bool r_sphere_hit(float3 ro, float3 rd, float3 center, float radius, out float t, out float coverage) {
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

bool r_capsule_hit(float3 ro, float3 rd, float3 center, float3 axis, float half_length, float radius, out float t, out float3 n_world,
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

float3 r_ring_surface(float3 n_obj, float3 base_color, float rings_x) {
	float hemi = (n_obj.y > 0.0) ? 1.0 : 0.65;
	const float LINE_PIXELS = 1.5;
	float ring_x = (1.0 - smoothstep(0.0, fwidth(n_obj.x) * LINE_PIXELS, abs(n_obj.x))) * rings_x;
	float ring_y = 1.0 - smoothstep(0.0, fwidth(n_obj.y) * LINE_PIXELS, abs(n_obj.y));
	float ring_z = 1.0 - smoothstep(0.0, fwidth(n_obj.z) * LINE_PIXELS, abs(n_obj.z));
	float lines = max(ring_x, max(ring_y, ring_z));
	float3 base = base_color * hemi;
	return lerp(base, base * 0.35, lines);
}

float3 r_to_object(float3 n, float3 row0, float3 row1, float3 row2) {
	return float3(row0.x * n.x + row1.x * n.y + row2.x * n.z, row0.y * n.x + row1.y * n.y + row2.y * n.z, row0.z * n.x + row1.z * n.y + row2.z * n.z);
}

float3 r_flat_normal(float3 world_pos, float3 eye) {
	float3 n = normalize(cross(ddx(world_pos), ddy(world_pos)));
	return dot(n, eye - world_pos) < 0.0 ? -n : n;
}

float3 r_ground(float3 world_pos, float3 n, float3 base_color, float4 material, float4 grid_offset) {
	if (material.z <= 0.5) {
		return base_color;
	}
	float3 grid_color = proceduralGrid(world_pos.xz + grid_offset.xy, world_pos.xz + grid_offset.zw, base_color, material.w);
	return lerp(base_color, grid_color, pow(saturate(n.y), 8.0));
}

#if defined(KIND_MODEL)
struct MODEL_OUT {
	float4 clip : SV_Position;
	float3 world : TEXCOORD0;
	float3 normal : TEXCOORD1;
	float2 uv : TEXCOORD2;
#if defined(R_LIGHT_VIEW)
	float3 lightclip : TEXCOORD3;
#endif
};

MODEL_OUT vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	MODEL_OUT o;
	o.world = transform_point(r0, r1, r2, v.position);
	o.normal = transform_direction(r0, r1, r2, v.normal);
	o.uv = v.uv;
	o.clip = mul(view_proj, float4(o.world, 1.0));
#if defined(R_LIGHT_VIEW)
	float4 tile = material_user[0];
	o.clip.x *= tile.z / tile.w;
	o.lightclip = float3(o.clip.xy, o.clip.w);
	float tile_size = 1024.0;
	o.clip.xy = o.clip.xy * float2(tile_size / tile.z, tile_size / tile.w)
		+ o.clip.w * float2(tile_size / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - tile_size / tile.w - 2.0 * tile.y / tile.w);
#endif
	return o;
}

float4 ps_main(MODEL_OUT i) : SV_Target {
#if defined(R_LIGHT_VIEW)
	if (any(abs(i.lightclip.xy) > i.lightclip.z)) { discard; }
#endif
	r_pixel = i.clip.xy;
	float3 eye = camera_position.xyz;
	float4 base = tint;
	if (flags.x > 0.5) {
		float4 texel = SAMPLE_MATERIAL(albedo_tex, i.uv);
		base *= float4(pow(texel.rgb, float3(2.2, 2.2, 2.2)), texel.a);
	}
	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}
#if defined(R_LIGHT_VIEW)
	return r_light_pack(length(i.world - eye));
#elif defined(R_DEPTH_ONLY)
	return (-mul(view, float4(i.world, 1.0)).z).xxxx;
#else
	float3 V = normalize(eye - i.world);
	float3 n = normalize(i.normal);
	if (dot(n, V) < 0.0) {
		n = -n;
	}
	float3 surface_n = n;
	if (normal_params.x > 0.5) {
		float3 dp1 = ddx(i.world);
		float3 dp2 = ddy(i.world);
		float2 duv1 = ddx(i.uv);
		float2 duv2 = ddy(i.uv);
		float det = duv1.x * duv2.y - duv2.x * duv1.y;
		float safe = abs(det) > 1e-20 ? det : 1.0;
		float3 tangent = (dp1 * duv2.y - dp2 * duv1.y) / safe;
		float3 bitangent_ref = -(dp2 * duv1.x - dp1 * duv2.x) / safe;
		if (abs(det) > 1e-20 && dot(tangent, tangent) > 1e-20) {
			float3 t = normalize(tangent - n * dot(n, tangent));
			float3 b = cross(n, t);
			if (dot(b, bitangent_ref) < 0.0) {
				b = -b;
			}
			float3 local = SAMPLE_MATERIAL(normal_tex, i.uv).rgb * 2.0 - 1.0;
			float3 bent = t * (local.x * normal_params.y) + b * (local.y * normal_params.y) + n * local.z;
			if (dot(bent, bent) > 1e-12) {
				n = normalize(bent);
			}
		}
	}
	float metallic = surface_params.z;
	float roughness = surface_params.w;
	if (surface_params.y > 1.5) {
		float3 mr = SAMPLE_MATERIAL(metal_tex, i.uv).rgb;
		roughness *= mr.g;
		metallic *= mr.b;
	}
	metallic = saturate(metallic);
	roughness = saturate(roughness);
	float occlusion = 1.0;
	if (surface_params.x > 0.0) {
		occlusion -= surface_params.x * (1.0 - SAMPLE_MATERIAL(occlusion_tex, i.uv).r);
	}
	float3 emissive = emissive_params.rgb;
	if (emissive_params.a > 0.5) {
		emissive *= pow(SAMPLE_MATERIAL(emissive_tex, i.uv).rgb, float3(2.2, 2.2, 2.2));
	}
	float3 sun_dir = material_user[0].xyz;
	float4 sun = material_user[1];
	float n_dot_l = max(dot(surface_n, sun_dir), 0.0);
	float shadow = n_dot_l > 0.0 ? r_shadow(i.world, eye, surface_n, n_dot_l) : 1.0;
	float3 direct = brdf_evaluate(n, V, sun_dir, sun.rgb * shadow, base.rgb, metallic, roughness) + r_local_lights(i.world, n, V, base.rgb, metallic, roughness);
	float3 ambient = base.rgb * sun.a;
	if (sun.a <= 0.0) { ambient = r_ibl(n, V, base.rgb, metallic, roughness); }
	if (material_user[2].z > 0.5) { ambient *= user_tex.Load(int3(int2(r_pixel), 0)).r; }
	ambient *= occlusion;
	float alpha = pipeline_params.y > 0.5 ? base.a : 1.0;
	return float4(r_tonemap(direct + ambient + emissive, material_user[2].xy) * alpha, alpha);
#endif
}
#else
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
#if defined(R_LIGHT_VIEW)
	float3 lightclip : TEXCOORD8;
#endif
};

SHAPE_OUT vs_main(VS_IN v) {
#if defined(KIND_SKY)
	SHAPE_OUT s = (SHAPE_OUT)0;
	s.world = material_user[0].xyz * v.position.x + material_user[1].xyz * v.position.y + material_user[2].xyz * v.position.z;
	s.clip = mul(view_proj, float4(s.world, 0.0));
	s.clip.z = 0.0;
	return s;
#else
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
#if defined(R_TILE_CLEAR)
	// as shapes_karl2d.glsl: a triangle that covers the tile, the clear of its depth and colour
	o.clip = float4((v.position.y * 4.0 - 1.0) * material_user[0].w / material_user[0].z, v.position.z * 4.0 - 1.0, 0.0, 1.0);
#endif
#if defined(R_LIGHT_VIEW)
	// as shapes_karl2d.glsl: the view of a light goes into its tile of the atlas, material_user[0] = tile origin, atlas size
	float4 tile = material_user[0];
	o.clip.x *= tile.z / tile.w;
	o.lightclip = float3(o.clip.xy, o.clip.w);
	float tile_size = 1024.0;
	o.clip.xy = o.clip.xy * float2(tile_size / tile.z, tile_size / tile.w)
		+ o.clip.w * float2(tile_size / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - tile_size / tile.w - 2.0 * tile.y / tile.w);
#endif
	return o;
#endif
}

#if defined(KIND_SPHERE) || defined(KIND_CAPSULE) || defined(KIND_SKY)
#define R_SHAPE_PIXEL
#endif
#if defined(R_SHAPE_PIXEL)
struct SHAPE_PIXEL {
	float4 color : SV_Target;
	float depth : SV_Depth;
};
#endif

#if defined(R_LAYER_CASTER)
// the caster of the layer's sun shadow pass: the light's view_proj, only the depth counts; spheres and capsules traced along the sun
#if defined(KIND_CUBE) || defined(KIND_TRIANGLE)
float4 ps_main(SHAPE_OUT i) : SV_Target {
#if defined(R_LIGHT_VIEW)
	if (any(abs(i.lightclip.xy) > i.lightclip.z)) { discard; }
#if defined(R_TILE_CLEAR)
	return float4(0.0, 0.0, 0.0, 0.0);
#endif
	return r_light_pack(length(i.world - camera_position.xyz));
#else
	return float4(0.0, 0.0, 0.0, 0.0);
#endif
}
#else
SHAPE_PIXEL ps_main(SHAPE_OUT i) {
#if defined(R_LIGHT_VIEW)
	if (any(abs(i.lightclip.xy) > i.lightclip.z)) { discard; }
	// the view of a local light: the camera is the light, the colour is the distance of the surface from it
	float3 ro = camera_position.xyz;
	float3 rd = normalize(i.world - ro);
#else
	float3 rd = -sun_direction.xyz;
#if defined(KIND_CAPSULE)
	float extent = i.params.x + i.params.y;
#else
	float extent = i.params.x;
#endif
	float3 ro = i.world - rd * (4.0 * extent);
#endif
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	float3 n;
	bool hit = r_capsule_hit(ro, rd, i.center, float3(i.row0.x, i.row1.x, i.row2.x), i.params.x, i.params.y, t, n, coverage);
#else
	bool hit = r_sphere_hit(ro, rd, i.center, i.params.x, t, coverage);
#endif
	if (!hit || coverage < 0.5) {
		discard;
	}
	float4 clip = mul(view_proj, float4(ro + t * rd, 1.0));
	SHAPE_PIXEL o;
	o.depth = clip.z / clip.w;
#if defined(R_LIGHT_VIEW)
	o.color = r_light_pack(t);
#else
	o.color = float4(0.0, 0.0, 0.0, 0.0);
#endif
	return o;
}
#endif
#elif defined(KIND_SKY)
// on the far plane of the reverse-Z depth (0): the test (greater or equal) passes only where no opaque shape is
SHAPE_PIXEL ps_main(SHAPE_OUT i) {
	SHAPE_PIXEL o;
	o.color = r_sky(i.world, material_user[3].xyz, float2(material_user[0].w, material_user[1].w), float2(material_user[2].w, material_user[3].w));
	o.depth = 0.0;
	return o;
}
#elif defined(KIND_SPHERE) || defined(KIND_CAPSULE)

SHAPE_PIXEL ps_main(SHAPE_OUT i) {
	r_pixel = i.clip.xy;
	float3 eye = camera_position.xyz;
	float3 rd = normalize(i.world - eye);
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	float3 n;
	float3 axis = float3(i.row0.x, i.row1.x, i.row2.x);
	bool hit = r_capsule_hit(eye, rd, i.center, axis, i.params.x, i.params.y, t, n, coverage);
	float3 surface = r_ring_surface(r_to_object(n, i.row0, i.row1, i.row2), i.color.rgb, 0.0);
#else
	bool hit = r_sphere_hit(eye, rd, i.center, i.params.x, t, coverage);
	float3 n = normalize(eye + t * rd - i.center);
	float3 surface = r_ring_surface(r_to_object(n, i.row0, i.row1, i.row2), i.color.rgb, 1.0);
#endif
	if (!hit) {
		discard;
	}
	float3 world = eye + t * rd;
	float4 clip = mul(view_proj, float4(world, 1.0));
	SHAPE_PIXEL o;
	o.depth = clip.z / clip.w;
#if defined(R_DEPTH_ONLY)
	o.color = (-mul(view, float4(world, 1.0)).z).xxxx;
#else
	// alpha-to-coverage, as shapes_karl2d.glsl
	bool a2c = material_user[2].w > 0.5;
	o.color = r_shade(n, -rd, material_user[0].xyz, material_user[1], surface, i.material, i.color.a * (a2c ? 1.0 : coverage), material_user[2].xy, world, eye);
	if (a2c) { o.color.a *= coverage; }
#endif
	return o;
}
#else
float4 ps_main(SHAPE_OUT i) : SV_Target {
	r_pixel = i.clip.xy;
	float3 eye = camera_position.xyz;
#if defined(R_DEPTH_ONLY)
	return (-mul(view, float4(i.world, 1.0)).z).xxxx;
#endif
#if defined(KIND_TRIANGLE)
	float3 n = normalize(i.params.xyz);
	if (dot(n, eye - i.world) < 0.0) {
		n = -n;
	}
	float3 base = r_ground(i.world, n, i.color.rgb, i.material, material_user[3]);
#else
	float3 n = r_flat_normal(i.world, eye);
	float3 base = i.color.rgb;
#endif
	return r_shade(n, normalize(eye - i.world), material_user[0].xyz, material_user[1], base, i.material, i.color.a, material_user[2].xy, i.world, eye);
}
#endif
#endif
