// The GPU scene of box3d_odin for the 3D layer of the Karl2D fork (HLSL, D3D11): the same arithmetic as shaders/shapes.glsl and the mains of
// shapes_karl2d.glsl, see there (change all three together): the shape arithmetic, the image based light (the albedo map is the atlas of
// scene_ibl.odin, read with Load), the Preetham sky, the sun shadows and their casters (`B3_CASTER`). D3D11's clip range is 0..1, so an
// impostor writes ndc z as its depth, the sky 0.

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

#define B3_IBL_TEXEL(p) albedo_tex.Load(int3(p, 0))
static const int B3_IBL_WIDTH = 256;
static const int B3_IBL_SIZE = 128;
static const int B3_IBL_SH_ROW = 128;
static const int B3_IBL_LUT_ROW = 129;
static const int B3_IBL_LUT_SIZE = 32;
static const float B3_IBL_MAX_LOD = 6.0;

float2 b3_octa_encode(float3 n) {
	float2 p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z));
	if (n.z < 0.0) {
		p = (1.0 - abs(p.yx)) * float2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
	}
	return p * 0.5 + 0.5;
}

float3 b3_ibl_level(float3 dir, int level) {
	int size = B3_IBL_SIZE >> level;
	int x0 = B3_IBL_WIDTH - 2 * size;
	float2 p = clamp(b3_octa_encode(dir) * float(size) - 0.5, 0.0, float(size - 1));
	int2 i = int2(p);
	int2 j = min(i + 1, size - 1);
	float2 w = p - float2(i);
	float3 a = B3_IBL_TEXEL(int2(x0 + i.x, i.y)).rgb;
	float3 b = B3_IBL_TEXEL(int2(x0 + j.x, i.y)).rgb;
	float3 c = B3_IBL_TEXEL(int2(x0 + i.x, j.y)).rgb;
	float3 d = B3_IBL_TEXEL(int2(x0 + j.x, j.y)).rgb;
	return lerp(lerp(a, b, w.x), lerp(c, d, w.x), w.y);
}

float3 b3_ibl_specular(float3 r, float lod) {
	float l0 = floor(lod);
	int i0 = int(l0);
	int i1 = min(i0 + 1, int(B3_IBL_MAX_LOD));
	return lerp(b3_ibl_level(r, i0), b3_ibl_level(r, i1), lod - l0);
}

float3 b3_ibl_irradiance(float3 N) {
	float basis[9] = { 0.282094791773878, -0.488602511902919 * N.y, 0.488602511902919 * N.z, -0.488602511902919 * N.x,
		1.092548430592079 * N.x * N.y, -1.092548430592079 * N.y * N.z, 0.315391565252520 * (3.0 * N.z * N.z - 1.0),
		-1.092548430592079 * N.x * N.z, 0.546274215296039 * (N.x * N.x - N.y * N.y) };
	float3 e = float3(0.0, 0.0, 0.0);
	[unroll] for (int i = 0; i < 9; i++) {
		e += B3_IBL_TEXEL(int2(i, B3_IBL_SH_ROW)).rgb * basis[i];
	}
	return e;
}

float2 b3_ibl_brdf(float n_dot_v, float roughness) {
	float2 p = clamp(float2(n_dot_v, roughness) * float(B3_IBL_LUT_SIZE) - 0.5, 0.0, float(B3_IBL_LUT_SIZE - 1));
	int2 i = int2(p);
	int2 j = min(i + 1, B3_IBL_LUT_SIZE - 1);
	float2 w = p - float2(i);
	float2 a = B3_IBL_TEXEL(int2(i.x, B3_IBL_LUT_ROW + i.y)).rg;
	float2 b = B3_IBL_TEXEL(int2(j.x, B3_IBL_LUT_ROW + i.y)).rg;
	float2 c = B3_IBL_TEXEL(int2(i.x, B3_IBL_LUT_ROW + j.y)).rg;
	float2 d = B3_IBL_TEXEL(int2(j.x, B3_IBL_LUT_ROW + j.y)).rg;
	return lerp(lerp(a, b, w.x), lerp(c, d, w.x), w.y);
}

float3 b3_ibl(float3 N, float3 V, float3 base_color, float metallic, float roughness) {
	float n_dot_v = clamp(dot(N, V), 1e-4, 1.0);
	float3 R = reflect(-V, N);
	float3 F0 = lerp(float3(0.04, 0.04, 0.04), base_color, metallic);
	float3 F0m = max(1.0 - roughness, F0);
	float3 F = F0 + (F0m - F0) * pow(max(0.0, 1.0 - n_dot_v), 5.0);
	float3 kD = (1.0 - F) * (1.0 - metallic);
	float3 irradiance = max(b3_ibl_irradiance(N), 0.0);
	float3 diffuse = kD * base_color * irradiance / PBR_PI;
	float3 prefiltered = b3_ibl_specular(R, roughness * B3_IBL_MAX_LOD);
	float2 brdf = b3_ibl_brdf(n_dot_v, roughness);
	return diffuse + prefiltered * (F0 * brdf.x + brdf.y);
}

// Sun shadows, as shaders/shapes.glsl: the shadow map is the emissive map, row 0 its top in clip space
#define B3_SHADOW_TEXEL(p) emissive_tex.Load(int3(p, 0))
static const int B3_SHADOW_ROW = 161;

float3 b3_shadow_pack(float d) {
	float3 enc = frac(clamp(d, 0.0, 0.99999) * float3(1.0, 255.0, 65025.0));
	return enc - enc.yzz * float3(1.0 / 255.0, 1.0 / 255.0, 0.0);
}

float b3_shadow_unpack(float3 c) {
	return dot(c, float3(1.0, 1.0 / 255.0, 1.0 / 65025.0));
}

float4 b3_shadow_value(int i) {
	return B3_IBL_TEXEL(int2(i, B3_SHADOW_ROW));
}

int2 b3_shadow_origin(int c, int count, int size) {
	if (count == 1) {
		return int2(0, 0);
	}
	return int2(c % 2, 1 - c / 2) * size;
}

float b3_shadow_compare(int2 t, float ref, int2 origin, int size) {
	if (t.x < 0 || t.y < 0 || t.x >= size || t.y >= size) {
		return 1.0;
	}
	t.y = size - 1 - t.y;
	return ref <= b3_shadow_unpack(B3_SHADOW_TEXEL(origin + t).rgb) ? 1.0 : 0.0;
}

float b3_shadow_tap(float2 uv, float ref, int2 origin, int size) {
	float2 p = uv * float(size) - 0.5;
	float2 f = p - floor(p);
	int2 i = int2(floor(p));
	float a = b3_shadow_compare(i, ref, origin, size);
	float b = b3_shadow_compare(i + int2(1, 0), ref, origin, size);
	float c = b3_shadow_compare(i + int2(0, 1), ref, origin, size);
	float d = b3_shadow_compare(i + int2(1, 1), ref, origin, size);
	return lerp(lerp(a, b, f.x), lerp(c, d, f.x), f.y);
}

float b3_shadow_pcf(float2 uv, float ref, float scale, int2 origin, int size) {
	float inv_size = 1.0 / float(size);
	float2 tuv = uv * float(size);
	float2 base = floor(tuv + 0.5);
	float s = tuv.x + 0.5 - base.x;
	float t = tuv.y + 0.5 - base.y;
	base = (base - 0.5) * inv_size;
	float step = inv_size * scale;
	float4 uw = float4(5.0 * s - 6.0, 11.0 * s - 28.0, -(11.0 * s + 17.0), -(5.0 * s + 1.0));
	float4 uo = float4((4.0 * s - 5.0) / uw.x - 3.0, (4.0 * s - 16.0) / uw.y - 1.0, -(7.0 * s + 5.0) / uw.z + 1.0, -s / uw.w + 3.0);
	float4 vw = float4(5.0 * t - 6.0, 11.0 * t - 28.0, -(11.0 * t + 17.0), -(5.0 * t + 1.0));
	float4 vo = float4((4.0 * t - 5.0) / vw.x - 3.0, (4.0 * t - 16.0) / vw.y - 1.0, -(7.0 * t + 5.0) / vw.z + 1.0, -t / vw.w + 3.0);
	float sum = 0.0;
	[unroll] for (int y = 0; y < 4; y++) {
		[unroll] for (int x = 0; x < 4; x++) {
			sum += uw[x] * vw[y] * b3_shadow_tap(base + float2(uo[x], vo[y]) * step, ref, origin, size);
		}
	}
	return sum / 2704.0;
}

float b3_shadow_cascade(int c, float3 world, float3 N, float n_dot_l, bool pcf) {
	float4 info = b3_shadow_value(15);
	int count = int(info.y + 0.5);
	int size = int(info.z + 0.5);
	float4 texels = b3_shadow_value(13);
	float texel_world = texels[c];
	float depth_bias = b3_shadow_value(14)[c];
	float scale = pcf ? clamp(texels.x / texel_world, 0.25, 1.0) : 1.0;
	float sin_theta = sqrt(max(1.0 - n_dot_l * n_dot_l, 0.0));
	float radius = pcf ? 3.0 * scale : 1.0;
	float offset = (radius + 0.5) * 1.41421 * sin_theta * texel_world;
	float4 p = float4(world + N * offset, 1.0);
	float3 l = float3(dot(b3_shadow_value(3 * c), p), dot(b3_shadow_value(3 * c + 1), p), dot(b3_shadow_value(3 * c + 2), p));
	float3 light_uv = float3(l.xy * 0.5 + 0.5, l.z);
	if (light_uv.z < 0.0 || light_uv.z > 1.0) {
		return 1.0;
	}
	float reach = (radius + 1.0) / float(size);
	if (any(light_uv.xy < -reach) || any(light_uv.xy > 1.0 + reach)) {
		return 1.0;
	}
	int2 origin = b3_shadow_origin(c, count, size);
	float ref = light_uv.z - depth_bias;
	if (!pcf) {
		return b3_shadow_tap(light_uv.xy, ref, origin, size);
	}
	return b3_shadow_pcf(light_uv.xy, ref, scale, origin, size);
}

// the layer's own sun shadow (the SIMPLE mode through `r3d_shadow_begin`, one hardware compare) while it is on, else the map of scene_shadow.odin
float b3_shadow(float3 world, float3 eye, float3 N, float n_dot_l) {
	if (sun_shadow_info.x > 0.5) {
		return r3d_sun_shadow(world, N, n_dot_l, -mul(view, float4(world, 1.0)).z);
	}
	int mode = int(b3_shadow_value(15).x + 0.5);
	if (mode == 0) {
		return 1.0;
	}
	if (mode == 1) {
		return b3_shadow_cascade(0, world, N, n_dot_l, false);
	}
	float view_z = dot(world - eye, b3_shadow_value(16).xyz);
	float4 far_z = b3_shadow_value(12);
	int c = 3;
	[unroll] for (int i = 2; i >= 0; i--) {
		if (view_z < far_z[i]) {
			c = i;
		}
	}
	float shadow = b3_shadow_cascade(c, world, N, n_dot_l, true);
	if (c < 3) {
		float near_z = c == 0 ? 0.0 : far_z[c - 1];
		float blend_start = lerp(far_z[c], near_z, 0.1);
		if (view_z > blend_start) {
			shadow = lerp(shadow, b3_shadow_cascade(c + 1, world, N, n_dot_l, true), (view_z - blend_start) / (far_z[c] - blend_start));
		}
	}
	return shadow;
}

// D3D11 keeps the greater depth (cleared to 0): a caster's clip z is 1 - l.z, so is its window depth
float b3_caster_window_depth(float d) {
	return 1.0 - d;
}

float4 b3_shade(float3 N, float3 V, float3 L, float4 sun, float3 base, float4 material, float alpha, float2 tone, float3 world, float3 eye) {
	float n_dot_l = max(dot(N, L), 0.0);
	float shadow = n_dot_l > 0.0 ? b3_shadow(world, eye, N, n_dot_l) : 1.0;
	float3 direct = brdf_evaluate(N, V, L, sun.rgb * shadow, base, material.x, material.y);
	float3 ambient = b3_ibl(N, V, base, material.x, material.y);
	return float4(b3_tonemap(direct + ambient, tone) * alpha, alpha);
}

float preethamPerez(float cos_theta, float cos_gamma, float gamma, float A, float B, float C, float D, float E) {
	float term1 = 1.0 + A * exp(B / max(cos_theta, 0.01));
	float term2 = 1.0 + C * exp(D * gamma) + E * cos_gamma * cos_gamma;
	return term1 * term2;
}

float3 preethamSky(float3 view_dir, float3 sun_dir, float turbidity) {
	float sun_y = saturate(sun_dir.y);
	float3 view_clamped = normalize(float3(view_dir.x, max(view_dir.y, 0.0) + 0.01, view_dir.z));
	float cos_theta = max(view_clamped.y, 0.0);
	float cos_gamma = clamp(dot(sun_dir, view_clamped), -1.0, 1.0);
	float gamma = acos(cos_gamma);
	float sun_theta = acos(sun_y);
	float T = max(turbidity, 1.0);
	float T2 = T * T;
	float A_Y = 0.1787 * T - 1.4630;
	float B_Y = -0.3554 * T + 0.4275;
	float C_Y = -0.0227 * T + 5.3251;
	float D_Y = 0.1206 * T - 2.5771;
	float E_Y = -0.0670 * T + 0.3703;
	float A_x = -0.0193 * T - 0.2592;
	float B_x = -0.0665 * T + 0.0008;
	float C_x = -0.0004 * T + 0.2125;
	float D_x = -0.0641 * T - 0.8989;
	float E_x = -0.0033 * T + 0.0452;
	float A_y = -0.0167 * T - 0.2608;
	float B_y = -0.0950 * T + 0.0092;
	float C_y = -0.0079 * T + 0.2102;
	float D_y = -0.0441 * T - 1.6537;
	float E_y = -0.0109 * T + 0.0529;
	float ts = sun_theta;
	float ts2 = ts * ts;
	float ts3 = ts2 * ts;
	float x_z = (0.00166 * ts3 - 0.00375 * ts2 + 0.00209 * ts) * T2 + (-0.02903 * ts3 + 0.06377 * ts2 - 0.03202 * ts + 0.00394) * T +
		(0.11693 * ts3 - 0.21196 * ts2 + 0.06052 * ts + 0.25886);
	float y_z = (0.00275 * ts3 - 0.00610 * ts2 + 0.00317 * ts) * T2 + (-0.04214 * ts3 + 0.08970 * ts2 - 0.04153 * ts + 0.00516) * T +
		(0.15346 * ts3 - 0.26756 * ts2 + 0.06670 * ts + 0.26688);
	float chi = (4.0 / 9.0 - T / 120.0) * (PBR_PI - 2.0 * sun_theta);
	float Y_z = (4.0453 * T - 4.9710) * tan(chi) - 0.2155 * T + 2.4192;
	float cos_zen_gamma = sun_y;
	float pY_v = preethamPerez(cos_theta, cos_gamma, gamma, A_Y, B_Y, C_Y, D_Y, E_Y);
	float px_v = preethamPerez(cos_theta, cos_gamma, gamma, A_x, B_x, C_x, D_x, E_x);
	float py_v = preethamPerez(cos_theta, cos_gamma, gamma, A_y, B_y, C_y, D_y, E_y);
	float pY_z = preethamPerez(1.0, cos_zen_gamma, sun_theta, A_Y, B_Y, C_Y, D_Y, E_Y);
	float px_z = preethamPerez(1.0, cos_zen_gamma, sun_theta, A_x, B_x, C_x, D_x, E_x);
	float py_z = preethamPerez(1.0, cos_zen_gamma, sun_theta, A_y, B_y, C_y, D_y, E_y);
	float Y = max(Y_z * pY_v / max(pY_z, 1.0e-5), 0.0);
	float x = x_z * px_v / max(px_z, 1.0e-5);
	float y = y_z * py_v / max(py_z, 1.0e-5);
	float yy = max(y, 1.0e-5);
	float3 XYZ = float3(Y * x / yy, Y, Y * (1.0 - x - y) / yy);
	float3 rgb = float3(dot(XYZ, float3(3.2404542, -1.5371385, -0.4985314)), dot(XYZ, float3(-0.9692660, 1.8760108, 0.0415560)),
		dot(XYZ, float3(0.0556434, -0.2040259, 1.0572252)));
	return max(rgb, 0.0);
}

float4 b3_sky(float3 view_dir, float3 sun_dir, float2 sky, float2 tone) {
	float3 rgb = preethamSky(normalize(view_dir), sun_dir, sky.x) * 0.06 * sky.y;
	return float4(b3_tonemap(rgb, tone), 1.0);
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

bool b3_caster_hit(float3 proxy, float4 r2, float3 center, float3 axis, float half_length, float radius, bool capsule, out float depth) {
	float3 rd = normalize(r2.xyz);
	float3 ro = proxy - rd * 4.0 * (half_length + radius);
	float t;
	float coverage;
	bool hit;
	if (capsule) {
		float3 n;
		hit = b3_capsule_hit(ro, rd, center, axis, half_length, radius, t, n, coverage) && t > 0.0;
	} else {
		hit = b3_sphere_hit(ro, rd, center, radius, t, coverage);
	}
	depth = dot(r2, float4(ro + t * rd, 1.0));
	return hit;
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
#if defined(B3_CASTER)
	float4 w = float4(world, 1.0);
	float3 l = float3(dot(material_user[0], w), dot(material_user[1], w), dot(material_user[2], w));
	o.clip = float4(l.xy * material_user[3].z + material_user[3].xy, 1.0 - l.z, 1.0);
#else
	o.clip = mul(view_proj, float4(world, 1.0));
#endif
	o.world = world;
	o.center = float3(r0.w, r1.w, r2.w);
	o.params = params;
	o.row0 = r0.xyz;
	o.row1 = r1.xyz;
	o.row2 = r2.xyz;
	o.color = fetch_instance(v.instance, 3);
	o.material = fetch_instance(v.instance, 5);
	return o;
#endif
}

#if defined(KIND_SPHERE) || defined(KIND_CAPSULE) || defined(KIND_SKY)
#define B3_SHAPE_PIXEL
#endif
#if defined(B3_SHAPE_PIXEL)
struct SHAPE_PIXEL {
	float4 color : SV_Target;
	float depth : SV_Depth;
};
#endif

#if defined(B3_LAYER_CASTER)
// the caster of the layer's sun shadow pass: the light's view_proj, only the depth counts; spheres and capsules traced along the sun
#if defined(KIND_CUBE) || defined(KIND_TRIANGLE)
float4 ps_main(SHAPE_OUT i) : SV_Target {
	return float4(0.0, 0.0, 0.0, 0.0);
}
#else
SHAPE_PIXEL ps_main(SHAPE_OUT i) {
	float3 rd = -sun_direction.xyz;
#if defined(KIND_CAPSULE)
	float extent = i.params.x + i.params.y;
#else
	float extent = i.params.x;
#endif
	float3 ro = i.world - rd * (4.0 * extent);
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	float3 n;
	bool hit = b3_capsule_hit(ro, rd, i.center, float3(i.row0.x, i.row1.x, i.row2.x), i.params.x, i.params.y, t, n, coverage);
#else
	bool hit = b3_sphere_hit(ro, rd, i.center, i.params.x, t, coverage);
#endif
	if (!hit || coverage < 0.5) {
		discard;
	}
	float4 clip = mul(view_proj, float4(ro + t * rd, 1.0));
	SHAPE_PIXEL o;
	o.depth = clip.z / clip.w;
	o.color = float4(0.0, 0.0, 0.0, 0.0);
	return o;
}
#endif
#elif defined(B3_CASTER)
// the shadow caster (shaders/shapes.glsl); the layer has no viewport, so a shape larger than its cascade is cut here
void b3_caster_clip(float3 world) {
	float4 w = float4(world, 1.0);
	if (abs(dot(material_user[0], w)) > 1.0 || abs(dot(material_user[1], w)) > 1.0) {
		discard;
	}
}
#if defined(KIND_CUBE) || defined(KIND_TRIANGLE)
float4 ps_main(SHAPE_OUT i) : SV_Target {
	b3_caster_clip(i.world);
	return float4(b3_shadow_pack(b3_caster_window_depth(i.clip.z)), 1.0);
}
#else
SHAPE_PIXEL ps_main(SHAPE_OUT i) {
	b3_caster_clip(i.world);
	float d;
#if defined(KIND_CAPSULE)
	bool hit = b3_caster_hit(i.world, material_user[2], i.center, float3(i.row0.x, i.row1.x, i.row2.x), i.params.x, i.params.y, true, d);
#else
	bool hit = b3_caster_hit(i.world, material_user[2], i.center, float3(0.0, 0.0, 0.0), 0.0, i.params.x, false, d);
#endif
	if (!hit) {
		discard;
	}
	SHAPE_PIXEL o;
	o.depth = b3_caster_window_depth(d);
	o.color = float4(b3_shadow_pack(d), 1.0);
	return o;
}
#endif
#elif defined(KIND_SKY)
// on the far plane of the reverse-Z depth (0): the test (greater or equal) passes only where no opaque shape is
SHAPE_PIXEL ps_main(SHAPE_OUT i) {
	SHAPE_PIXEL o;
	o.color = b3_sky(i.world, material_user[3].xyz, float2(material_user[0].w, material_user[1].w), float2(material_user[2].w, material_user[3].w));
	o.depth = 0.0;
	return o;
}
#elif defined(KIND_SPHERE) || defined(KIND_CAPSULE)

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
	float3 world = eye + t * rd;
	float4 clip = mul(view_proj, float4(world, 1.0));
	SHAPE_PIXEL o;
	o.depth = clip.z / clip.w;
	o.color = b3_shade(n, -rd, material_user[0].xyz, material_user[1], surface, i.material, i.color.a * coverage, material_user[2].xy, world, eye);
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
	return b3_shade(n, normalize(eye - i.world), material_user[0].xyz, material_user[1], base, i.material, i.color.a, material_user[2].xy, i.world, eye);
}
#endif
