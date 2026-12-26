// box3d_physics: the arithmetic of the official samples' shape shaders (box3d/samples/shaders: common/pbr.glsl, shapes/cube.glsl,
// sphere.glsl, capsule.glsl, geom.glsl, post/tonemap.glsl), GLSL 3.30 / ES 3.00, shared by the glues: the raylib glue puts it in front of
// its mains, the Karl2D glue splices it into glue_karl2d/shaders/shapes_karl2d.glsl, and glue_karl2d/shaders/shapes_karl2d.hlsl repeats it
// in HLSL (change both). Every instance is six vec4 (`GpuInstance` in scene_gpu.odin). Lighting is the official sun plus the image based
// ambient (pbrEvaluateIbl, read from the atlas of scene_ibl.odin: the framework defines B3_IBL_TEXEL(ivec2) as a texel fetch of it), the
// sky is common/preetham.glsl; shadows and GTAO come later (TODO.md). AgX runs at the end of each fragment instead of a pass over an
// RGBA16F target: the same for opaque surfaces, transparent ones blend after the curve.

const float PBR_PI = 3.14159265358979323846;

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

vec3 pbrFresnelSchlick(float v_dot_h, vec3 f0) {
	float t = 1.0 - v_dot_h;
	float t2 = t * t;
	return f0 + (vec3(1.0) - f0) * (t2 * t2 * t);
}

vec3 brdf_evaluate(vec3 N, vec3 V, vec3 L, vec3 sun_radiance, vec3 base_color, float metallic, float roughness) {
	float n_dot_l = max(dot(N, L), 0.0);
	float n_dot_v = max(dot(N, V), 1e-4);
	vec3 H = normalize(V + L);
	float n_dot_h = max(dot(N, H), 0.0);
	float v_dot_h = max(dot(V, H), 0.0);
	float perc = max(roughness, 0.045);
	float alpha = perc * perc;
	vec3 f0 = mix(vec3(0.04), base_color, metallic);
	float D = pbrDistributionGGX(n_dot_h, alpha);
	float Vis = pbrVisibilitySmithCorrelated(n_dot_v, n_dot_l, alpha);
	vec3 F = pbrFresnelSchlick(v_dot_h, f0);
	vec3 specular = D * Vis * F;
	vec3 diffuse = (vec3(1.0) - F) * (1.0 - metallic) * base_color / PBR_PI;
	return (diffuse + specular) * sun_radiance * n_dot_l;
}

vec3 proceduralGrid(vec2 line_xz, vec2 axis_xz, vec3 base_color, float cell_size) {
	vec2 coord_minor = line_xz / cell_size;
	vec2 d_minor = max(fwidth(coord_minor), vec2(1.0e-6));
	vec2 g_minor = abs(fract(coord_minor - 0.5) - 0.5) / d_minor;
	float line_minor = 1.0 - clamp(min(g_minor.x, g_minor.y), 0.0, 1.0);
	vec2 coord_major = line_xz / (cell_size * 10.0);
	vec2 d_major = max(fwidth(coord_major), vec2(1.0e-6));
	vec2 g_major = abs(fract(coord_major - 0.5) - 0.5) / d_major;
	float line_major = 1.0 - clamp(min(g_major.x, g_major.y), 0.0, 1.0);
	vec3 minor_color = base_color * 0.70;
	vec3 major_color = base_color * 0.35;
	vec3 result = mix(base_color, minor_color, line_minor);
	result = mix(result, major_color, line_major);
	vec2 d_axis = max(fwidth(axis_xz), vec2(1.0e-6));
	float axis_x = (1.0 - clamp(abs(axis_xz.y) / d_axis.y, 0.0, 1.0)) * step(0.0, axis_xz.x);
	float axis_z = (1.0 - clamp(abs(axis_xz.x) / d_axis.x, 0.0, 1.0)) * step(0.0, axis_xz.y);
	result = mix(result, vec3(1.0, 0.0, 0.0), axis_x);
	result = mix(result, vec3(0.0, 0.0, 1.0), axis_z);
	return result;
}

vec3 agxDefaultContrastApprox(vec3 x) {
	vec3 x2 = x * x;
	vec3 x4 = x2 * x2;
	return 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232;
}

vec3 agx(vec3 v) {
	const mat3 inset = mat3(0.842479062253094, 0.0423282422610123, 0.0423756549057051, 0.0784335999999992, 0.878468636469772,
		0.0784336, 0.0792237451477643, 0.0791661274605434, 0.879142973793104);
	const float MIN_EV = -12.47393;
	const float MAX_EV = 4.026069;
	v = inset * v;
	v = max(v, vec3(1.0e-10));
	v = clamp(log2(v), MIN_EV, MAX_EV);
	v = (v - MIN_EV) / (MAX_EV - MIN_EV);
	return agxDefaultContrastApprox(v);
}

vec3 agxOutset(vec3 v) {
	const mat3 outset = mat3(1.19687900512017, -0.0528968517574562, -0.0529716355144438, -0.0980208811401368, 1.15190312990417,
		-0.0980434501171241, -0.0990297440797205, -0.0989611768448433, 1.15107367264116);
	return outset * v;
}

vec3 agxLook(vec3 v, float saturation) {
	const vec3 LUMA = vec3(0.2126, 0.7152, 0.0722);
	float luma = dot(v, LUMA);
	return luma + saturation * (v - luma);
}

// tonemap.glsl's main on one colour: `tone` = (exposure EV, saturation)
vec3 b3_tonemap(vec3 hdr, vec2 tone) {
	hdr *= exp2(tone.x);
	return clamp(agxOutset(agxLook(agx(hdr), tone.y)), 0.0, 1.0);
}

// The atlas of scene_ibl.odin (see there for the layout)
const int B3_IBL_WIDTH = 256;
const int B3_IBL_SIZE = 128;
const int B3_IBL_SH_ROW = 128;
const int B3_IBL_LUT_ROW = 129;
const int B3_IBL_LUT_SIZE = 32;
const float B3_IBL_MAX_LOD = 6.0;

vec2 b3_octa_encode(vec3 n) {
	vec2 p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z));
	if (n.z < 0.0) {
		p = (1.0 - abs(p.yx)) * vec2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
	}
	return p * 0.5 + 0.5;
}

// Bilinear read of an octahedral level, clamped at its border (GpuIblLevelSample)
vec3 b3_ibl_level(vec3 dir, int level) {
	int size = B3_IBL_SIZE >> level;
	int x0 = B3_IBL_WIDTH - 2 * size;
	vec2 p = clamp(b3_octa_encode(dir) * float(size) - 0.5, vec2(0.0), vec2(float(size - 1)));
	ivec2 i = ivec2(p);
	ivec2 j = min(i + 1, ivec2(size - 1));
	vec2 w = p - vec2(i);
	vec3 a = B3_IBL_TEXEL(ivec2(x0 + i.x, i.y)).rgb;
	vec3 b = B3_IBL_TEXEL(ivec2(x0 + j.x, i.y)).rgb;
	vec3 c = B3_IBL_TEXEL(ivec2(x0 + i.x, j.y)).rgb;
	vec3 d = B3_IBL_TEXEL(ivec2(x0 + j.x, j.y)).rgb;
	return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

// textureLod of the prefiltered cube: two levels mixed by hand
vec3 b3_ibl_specular(vec3 r, float lod) {
	float l0 = floor(lod);
	int i0 = int(l0);
	int i1 = min(i0 + 1, int(B3_IBL_MAX_LOD));
	return mix(b3_ibl_level(r, i0), b3_ibl_level(r, i1), lod - l0);
}

// pbrEvaluateShIrradiance: the nine coefficients of the atlas against the basis
vec3 b3_ibl_irradiance(vec3 N) {
	float basis[9] = float[9](0.282094791773878, -0.488602511902919 * N.y, 0.488602511902919 * N.z, -0.488602511902919 * N.x,
		1.092548430592079 * N.x * N.y, -1.092548430592079 * N.y * N.z, 0.315391565252520 * (3.0 * N.z * N.z - 1.0),
		-1.092548430592079 * N.x * N.z, 0.546274215296039 * (N.x * N.x - N.y * N.y));
	vec3 e = vec3(0.0);
	for (int i = 0; i < 9; i++) {
		e += B3_IBL_TEXEL(ivec2(i, B3_IBL_SH_ROW)).rgb * basis[i];
	}
	return e;
}

// The BRDF table at (n_dot_v, roughness), bilinear as the official LUT sampler
vec2 b3_ibl_brdf(float n_dot_v, float roughness) {
	vec2 p = clamp(vec2(n_dot_v, roughness) * float(B3_IBL_LUT_SIZE) - 0.5, vec2(0.0), vec2(float(B3_IBL_LUT_SIZE - 1)));
	ivec2 i = ivec2(p);
	ivec2 j = min(i + 1, ivec2(B3_IBL_LUT_SIZE - 1));
	vec2 w = p - vec2(i);
	vec2 a = B3_IBL_TEXEL(ivec2(i.x, B3_IBL_LUT_ROW + i.y)).rg;
	vec2 b = B3_IBL_TEXEL(ivec2(j.x, B3_IBL_LUT_ROW + i.y)).rg;
	vec2 c = B3_IBL_TEXEL(ivec2(i.x, B3_IBL_LUT_ROW + j.y)).rg;
	vec2 d = B3_IBL_TEXEL(ivec2(j.x, B3_IBL_LUT_ROW + j.y)).rg;
	return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

// pbrEvaluateIbl: SH diffuse plus the split sum specular, Fresnel-roughness on the diffuse share (Lagarde 2014)
vec3 b3_ibl(vec3 N, vec3 V, vec3 base_color, float metallic, float roughness) {
	float n_dot_v = clamp(dot(N, V), 1e-4, 1.0);
	vec3 R = reflect(-V, N);
	vec3 F0 = mix(vec3(0.04), base_color, metallic);
	vec3 F0m = max(vec3(1.0 - roughness), F0);
	vec3 F = F0 + (F0m - F0) * pow(max(0.0, 1.0 - n_dot_v), 5.0);
	vec3 kD = (vec3(1.0) - F) * (1.0 - metallic);
	vec3 irradiance = max(b3_ibl_irradiance(N), vec3(0.0));
	vec3 diffuse = kD * base_color * irradiance / PBR_PI;
	vec3 prefiltered = b3_ibl_specular(R, roughness * B3_IBL_MAX_LOD);
	vec2 brdf = b3_ibl_brdf(n_dot_v, roughness);
	return diffuse + prefiltered * (F0 * brdf.x + brdf.y);
}

// Sun shadows (scene_shadow.odin). The framework defines B3_SHADOW_TEXEL(ivec2), a texel fetch of the shadow map, and B3_SHADOW_FLIP_Y as
// 1 where row 0 of a render texture is the top of its clip space (D3D11) or 0 (GL). The values of the frame are a row of the atlas.
const int B3_SHADOW_ROW = 161;

// Light depth in [0, 1) in 24 bits of an RGBA8 texel: r and g keep whole steps of 1/255, so the store rounds nothing that counts
vec3 b3_shadow_pack(float d) {
	vec3 enc = fract(clamp(d, 0.0, 0.99999) * vec3(1.0, 255.0, 65025.0));
	return enc - enc.yzz * vec3(1.0 / 255.0, 1.0 / 255.0, 0.0);
}

float b3_shadow_unpack(vec3 c) {
	return dot(c, vec3(1.0, 1.0 / 255.0, 1.0 / 65025.0));
}

vec4 b3_shadow_value(int i) {
	return B3_IBL_TEXEL(ivec2(i, B3_SHADOW_ROW));
}

// The first texel of cascade `c` in the map: quadrants left to right, bottom to top in clip space (GpuShadowQuadrant)
ivec2 b3_shadow_origin(int c, int count, int size) {
	if (count == 1) {
		return ivec2(0);
	}
	int qy = c / 2;
#if B3_SHADOW_FLIP_Y
	qy = 1 - qy;
#endif
	return ivec2(c - 2 * (c / 2), qy) * size;
}

// One texel compared: 1 lit, 0 in shadow; outside the cascade lit (the white border of the official comparison sampler)
float b3_shadow_compare(ivec2 t, float ref, ivec2 origin, int size) {
	if (t.x < 0 || t.y < 0 || t.x >= size || t.y >= size) {
		return 1.0;
	}
#if B3_SHADOW_FLIP_Y
	t.y = size - 1 - t.y;
#endif
	return ref <= b3_shadow_unpack(B3_SHADOW_TEXEL(origin + t).rgb) ? 1.0 : 0.0;
}

// What one tap of a comparison sampler with linear filtering gives: the 2x2 compares around `uv` (cascade [0, 1]^2, y up) mixed bilinearly
float b3_shadow_tap(vec2 uv, float ref, ivec2 origin, int size) {
	vec2 p = uv * float(size) - 0.5;
	vec2 f = p - floor(p);
	ivec2 i = ivec2(floor(p));
	float a = b3_shadow_compare(i, ref, origin, size);
	float b = b3_shadow_compare(i + ivec2(1, 0), ref, origin, size);
	float c = b3_shadow_compare(i + ivec2(0, 1), ref, origin, size);
	float d = b3_shadow_compare(i + ivec2(1, 1), ref, origin, size);
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// sampleShadowPCF of common/shadow_pcf.glsl: the 7x7 kernel from 16 bilinear compare taps (The Witness, via MJP). A framework with a
// depth texture and a compare sampler of its own (the Karl2D layer) defines B3_SHADOW_TAP: one hardware compare per tap.
#ifndef B3_SHADOW_TAP
#define B3_SHADOW_TAP b3_shadow_tap
#endif
float b3_shadow_pcf(vec2 uv, float ref, float scale, ivec2 origin, int size) {
	float inv_size = 1.0 / float(size);
	vec2 tuv = uv * float(size);
	vec2 base = floor(tuv + 0.5);
	float s = tuv.x + 0.5 - base.x;
	float t = tuv.y + 0.5 - base.y;
	base = (base - 0.5) * inv_size;
	float step = inv_size * scale;
	float uw0 = 5.0 * s - 6.0;
	float uw1 = 11.0 * s - 28.0;
	float uw2 = -(11.0 * s + 17.0);
	float uw3 = -(5.0 * s + 1.0);
	float u0 = (4.0 * s - 5.0) / uw0 - 3.0;
	float u1 = (4.0 * s - 16.0) / uw1 - 1.0;
	float u2 = -(7.0 * s + 5.0) / uw2 + 1.0;
	float u3 = -s / uw3 + 3.0;
	float vw0 = 5.0 * t - 6.0;
	float vw1 = 11.0 * t - 28.0;
	float vw2 = -(11.0 * t + 17.0);
	float vw3 = -(5.0 * t + 1.0);
	float v0 = (4.0 * t - 5.0) / vw0 - 3.0;
	float v1 = (4.0 * t - 16.0) / vw1 - 1.0;
	float v2 = -(7.0 * t + 5.0) / vw2 + 1.0;
	float v3 = -t / vw3 + 3.0;
	vec4 uw = vec4(uw0, uw1, uw2, uw3);
	vec4 uo = vec4(u0, u1, u2, u3);
	vec4 vw = vec4(vw0, vw1, vw2, vw3);
	vec4 vo = vec4(v0, v1, v2, v3);
	float sum = 0.0;
	for (int y = 0; y < 4; y++) {
		for (int x = 0; x < 4; x++) {
			sum += uw[x] * vw[y] * B3_SHADOW_TAP(base + vec2(uo[x], vo[y]) * step, ref, origin, size);
		}
	}
	return sum / 2704.0;
}

// sampleCascade of shapes/cube.glsl: the lookup moved along the normal (so contact shadows stay welded), then the kernel; `pcf` false is
// the SIMPLE mode's single tap, whose 2x2 footprint reaches one texel: the offset clears that (half a texel left streaks on curved walls)
float b3_shadow_cascade(int c, vec3 world, vec3 N, float n_dot_l, bool pcf) {
	vec4 info = b3_shadow_value(15);
	int count = int(info.y + 0.5);
	int size = int(info.z + 0.5);
	vec4 texels = b3_shadow_value(13);
	float texel_world = texels[c];
	float depth_bias = b3_shadow_value(14)[c];
	float scale = pcf ? clamp(texels.x / texel_world, 0.25, 1.0) : 1.0;
	float sin_theta = sqrt(max(1.0 - n_dot_l * n_dot_l, 0.0));
	float radius = pcf ? 3.0 * scale : 1.0;
	float offset = (radius + 0.5) * 1.41421 * sin_theta * texel_world;
	vec4 p = vec4(world + N * offset, 1.0);
	vec3 l = vec3(dot(b3_shadow_value(3 * c), p), dot(b3_shadow_value(3 * c + 1), p), dot(b3_shadow_value(3 * c + 2), p));
	vec3 light_uv = vec3(l.xy * 0.5 + 0.5, l.z);
	if (light_uv.z < 0.0 || light_uv.z > 1.0) {
		return 1.0;
	}
	float reach = (radius + 1.0) / float(size);
	if (any(lessThan(light_uv.xy, vec2(-reach))) || any(greaterThan(light_uv.xy, vec2(1.0 + reach)))) {
		return 1.0;
	}
	ivec2 origin = b3_shadow_origin(c, count, size);
	float ref = light_uv.z - depth_bias;
	if (!pcf) {
		return b3_shadow_tap(light_uv.xy, ref, origin, size);
	}
	return b3_shadow_pcf(light_uv.xy, ref, scale, origin, size);
}

// Shadow casters (the shadow_caster_*.glsl of the official samples). The glue draws every opaque shape once per cascade with the light rows
// of GpuShadow.rows and (offset.xy, scale) of GpuShadowQuadrant, ignoring the camera: clip = (l.xy * scale + offset, z(l.z), 1), and
// writes b3_shadow_pack of the light depth l.z. B3_CASTER_REVERSE_Z: the framework's depth test keeps the greater depth (cleared to 0,
// z = 1 - 2 l.z on GL, 1 - l.z on D3D11), else the smaller (cleared to 1, z = 2 l.z - 1).
// The window depth of light depth `d` (what gl_FragDepth takes for the clip z of b3_caster_clip)
float b3_caster_window_depth(float d) {
#if B3_CASTER_REVERSE_Z
	return 1.0 - d;
#else
	return d;
#endif
}

// sampleShadowCascaded: the cascade of the view distance, the last 10 % of a cascade blended into the next. A framework with a shadow map
// of its own (the Karl2D layer's sun shadow) defines B3_SUN_SHADOW_HOOK: when it answers true its value is used.
float b3_shadow(vec3 world, vec3 eye, vec3 N, float n_dot_l) {
#ifdef B3_SUN_SHADOW_HOOK
	float framework_shadow;
	if (B3_SUN_SHADOW_HOOK(world, N, n_dot_l, framework_shadow)) {
		return framework_shadow;
	}
#endif
	int mode = int(b3_shadow_value(15).x + 0.5);
	if (mode == 0) {
		return 1.0;
	}
	if (mode == 1) {
		return b3_shadow_cascade(0, world, N, n_dot_l, false);
	}
	float view_z = dot(world - eye, b3_shadow_value(16).xyz);
	vec4 far_z = b3_shadow_value(12);
	int c = 3;
	for (int i = 0; i < 3; i++) {
		if (view_z < far_z[i]) {
			c = i;
			break;
		}
	}
	float shadow = b3_shadow_cascade(c, world, N, n_dot_l, true);
	if (c < 3) {
		float near_z = c == 0 ? 0.0 : far_z[c - 1];
		float blend_start = mix(far_z[c], near_z, 0.1);
		if (view_z > blend_start) {
			shadow = mix(shadow, b3_shadow_cascade(c + 1, world, N, n_dot_l, true), (view_z - blend_start) / (far_z[c] - blend_start));
		}
	}
	return shadow;
}

// The sun (`sun.rgb` = radiance) shadowed, and the image based ambient of the official shaders, tone mapped and premultiplied. A surface
// turned away from the sun gets no direct light, so it skips the shadow lookup.
vec4 b3_shade(vec3 N, vec3 V, vec3 L, vec4 sun, vec3 base, vec4 material, float alpha, vec2 tone, vec3 world, vec3 eye) {
	float n_dot_l = max(dot(N, L), 0.0);
	float shadow = n_dot_l > 0.0 ? b3_shadow(world, eye, N, n_dot_l) : 1.0;
	vec3 direct = brdf_evaluate(N, V, L, sun.rgb * shadow, base, material.x, material.y);
	vec3 ambient = b3_ibl(N, V, base, material.x, material.y);
	return vec4(b3_tonemap(direct + ambient, tone) * alpha, alpha);
}

// common/preetham.glsl (Preetham, Shirley, Smits 1999): linear sRGB radiance of the daylight sky, Y up
float preethamPerez(float cos_theta, float cos_gamma, float gamma, float A, float B, float C, float D, float E) {
	float term1 = 1.0 + A * exp(B / max(cos_theta, 0.01));
	float term2 = 1.0 + C * exp(D * gamma) + E * cos_gamma * cos_gamma;
	return term1 * term2;
}

vec3 preethamSky(vec3 view_dir, vec3 sun_dir, float turbidity) {
	float sun_y = clamp(sun_dir.y, 0.0, 1.0);
	vec3 view_clamped = normalize(vec3(view_dir.x, max(view_dir.y, 0.0) + 0.01, view_dir.z));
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
	vec3 XYZ = vec3(Y * x / yy, Y, Y * (1.0 - x - y) / yy);
	vec3 rgb = vec3(dot(XYZ, vec3(3.2404542, -1.5371385, -0.4985314)), dot(XYZ, vec3(-0.9692660, 1.8760108, 0.0415560)),
		dot(XYZ, vec3(0.0556434, -0.2040259, 1.0572252)));
	return max(rgb, vec3(0.0));
}

// sky.glsl: the backdrop, scaled (PREETHAM_LUMINANCE_SCALE) and faded below the horizon (`sky` = turbidity, fade), tone mapped
vec4 b3_sky(vec3 view_dir, vec3 sun_dir, vec2 sky, vec2 tone) {
	vec3 rgb = preethamSky(normalize(view_dir), sun_dir, sky.x) * 0.06 * sky.y;
	return vec4(b3_tonemap(rgb, tone), 1.0);
}

// sphere.glsl: the ray from the eye through the proxy box against the sphere. `coverage` is the analytic silhouette coverage (it needs
// derivatives: call in uniform control flow, before any discard); false: discard.
bool b3_sphere_hit(vec3 ro, vec3 rd, vec3 center, float radius, out float t, out float coverage) {
	vec3 oc = ro - center;
	float b = dot(oc, rd);
	float c2 = dot(oc, oc) - radius * radius;
	float h = b * b - c2;
	float d = sqrt(max(0.0, radius * radius - h)) - radius;
	float aa = max(fwidth(d), 1e-6);
	coverage = 1.0 - smoothstep(-aa, aa, d);
	t = (h >= 0.0) ? (-b - sqrt(h)) : -b;
	return coverage > 0.0 && t >= 0.0;
}

// capsule.glsl: the capsule along `axis` (unit) from center - half * axis to center + half * axis
bool b3_capsule_hit(vec3 ro, vec3 rd, vec3 center, vec3 axis, float half_length, float radius, out float t, out vec3 n_world,
		out float coverage) {
	vec3 pa = center - half_length * axis;
	vec3 pb = center + half_length * axis;
	vec3 ba = pb - pa;
	vec3 oa = ro - pa;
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
	float s_clamp = clamp(s_inf, 0.0, 1.0);
	vec3 p_cap = pa + s_clamp * ba;
	vec3 oc_cap = ro - p_cap;
	float bb_cap = dot(oc_cap, rd);
	float perp2 = max(0.0, dot(oc_cap, oc_cap) - bb_cap * bb_cap);
	float d_sil = sqrt(perp2) - radius;
	float aa = max(fwidth(d_sil), 1e-6);
	coverage = 1.0 - smoothstep(-aa, aa, d_sil);
	t = -1.0;
	n_world = vec3(0.0);
	if (h_c >= 0.0 && a_c > 1e-8) {
		float t_body = (-b_c - sqrt(h_c)) / a_c;
		float y = baoa + t_body * bard;
		if (t_body > 0.0 && y > 0.0 && y < baba) {
			vec3 hit = ro + t_body * rd;
			n_world = (hit - (pa + ba * (y / baba))) / radius;
			t = t_body;
		}
	}
	for (int cap = 0; cap < 2; cap++) {
		vec3 pc = cap == 0 ? pa : pb;
		float side = cap == 0 ? -1.0 : 1.0;
		vec3 oc = ro - pc;
		float b = dot(oc, rd);
		float c = dot(oc, oc) - radius * radius;
		float h = b * b - c;
		if (h >= 0.0) {
			float tc = -b - sqrt(h);
			if (tc > 0.0 && (t < 0.0 || tc < t)) {
				vec3 hit = ro + tc * rd;
				if (dot(hit - pc, axis) * side >= 0.0) {
					n_world = (hit - pc) / radius;
					t = tc;
				}
			}
		}
	}
	if (t < 0.0) {
		// a near miss inside the anti-aliasing band: shade the closest approach
		t = -bb_cap;
		n_world = normalize(ro + t * rd - p_cap);
	}
	return coverage > 0.0 && t >= 0.0;
}

// The pattern of sphere.glsl and capsule.glsl: halves 1 and 0.65 by the object's y, great circle rings 1.5 pixels wide where the object
// normal's x (spheres only, `rings_x` 1), y or z is zero, at 0.35 of the colour
vec3 b3_ring_surface(vec3 n_obj, vec3 base_color, float rings_x) {
	float hemi = (n_obj.y > 0.0) ? 1.0 : 0.65;
	const float LINE_PIXELS = 1.5;
	float ring_x = (1.0 - smoothstep(0.0, fwidth(n_obj.x) * LINE_PIXELS, abs(n_obj.x))) * rings_x;
	float ring_y = 1.0 - smoothstep(0.0, fwidth(n_obj.y) * LINE_PIXELS, abs(n_obj.y));
	float ring_z = 1.0 - smoothstep(0.0, fwidth(n_obj.z) * LINE_PIXELS, abs(n_obj.z));
	float line = max(ring_x, max(ring_y, ring_z));
	vec3 base = base_color * hemi;
	return mix(base, base * 0.35, line);
}

// The object normal of a world normal: R^T n, R's rows given
vec3 b3_to_object(vec3 n, vec3 row0, vec3 row1, vec3 row2) {
	return vec3(row0.x * n.x + row1.x * n.y + row2.x * n.z, row0.y * n.x + row1.y * n.y + row2.y * n.z, row0.z * n.x + row1.z * n.y + row2.z * n.z);
}

// cube.glsl's flat normal from the derivatives of the position; turned toward the eye, which works on every backend whatever the screen's
// y direction (the official shader flips dFdy by a per backend sign instead)
vec3 b3_flat_normal(vec3 world_pos, vec3 eye) {
	vec3 n = normalize(cross(dFdx(world_pos), dFdy(world_pos)));
	return dot(n, eye - world_pos) < 0.0 ? -n : n;
}

// geom.glsl's ground: the grid blended in by how much the surface faces up
vec3 b3_ground(vec3 world_pos, vec3 n, vec3 base_color, vec4 material, vec4 grid_offset) {
	if (material.z <= 0.5) {
		return base_color;
	}
	vec3 grid_color = proceduralGrid(world_pos.xz + grid_offset.xy, world_pos.xz + grid_offset.zw, base_color, material.w);
	return mix(base_color, grid_color, pow(clamp(n.y, 0.0, 1.0), 8.0));
}

// An impostor caster: the ray along the light through the proxy box fragment `proxy` against the sphere (capsule: `axis`, `half_length`
// > 0); false: discard. Answers the light depth of the hit. The ray starts behind the proxy toward the sun so it meets the near side.
bool b3_caster_hit(vec3 proxy, vec4 r2, vec3 center, vec3 axis, float half_length, float radius, bool capsule, out float depth) {
	vec3 rd = normalize(r2.xyz);
	vec3 ro = proxy - rd * 4.0 * (half_length + radius);
	float t;
	float coverage;
	bool hit;
	if (capsule) {
		vec3 n;
		hit = b3_capsule_hit(ro, rd, center, axis, half_length, radius, t, n, coverage) && t > 0.0;
	} else {
		hit = b3_sphere_hit(ro, rd, center, radius, t, coverage);
	}
	depth = dot(r2, vec4(ro + t * rd, 1.0));
	return hit;
}
