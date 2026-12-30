// rendering/shaders: the lighting arithmetic every GPU drawer of the repository shares, GLSL 3.30 / ES 3.00 (lighting.hlsl is the same in HLSL:
// change both). Put in front of a drawer's own code (`LIGHTING_GLSL` of shaders.odin). From the official Box3D samples' shaders
// (box3d/samples/shaders: common/pbr.glsl, post/tonemap.glsl, common/preetham.glsl, common/shadow_pcf.glsl).
//
// Shadows: the drawer defines R_SHADOW_TAP(uv, ref, origin, size) before this text: one tap of its depth texture with a linear comparison
// sampler (a 2x2 percentage closer filter, 1 lit, 0 in shadow) at `uv` of a cascade ([0, 1]^2, y up), `size` texels a side; `origin` is
// whatever the drawer needs to find the cascade (the first texel of its quadrant on raylib, the cascade index in x on Karl2D). Without it
// the kernel is left out.

// The Cook-Torrance sun term of common/pbr.glsl: GGX distribution, height correlated Smith visibility, Schlick Fresnel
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

// The specular part of brdf_evaluate alone, times n.l, for a sun of radiance 1: the highlight of the model shaders of the glues, whose
// diffuse light is their own (rendering/lighting SunSpecular is the same on the CPU for the software renderer)
vec3 r_sun_specular(vec3 N, vec3 V, vec3 L, vec3 f0, float roughness) {
	float n_dot_l = max(dot(N, L), 0.0);
	if (n_dot_l <= 0.0) {
		return vec3(0.0);
	}
	float n_dot_v = max(dot(N, V), 1e-4);
	vec3 H = normalize(V + L);
	float alpha = max(roughness, 0.045) * max(roughness, 0.045);
	return pbrDistributionGGX(max(dot(N, H), 0.0), alpha) * pbrVisibilitySmithCorrelated(n_dot_v, n_dot_l, alpha) * pbrFresnelSchlick(max(dot(V, H), 0.0), f0) * n_dot_l;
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
#ifdef R_DIFFUSE_LAMBERT
	vec3 diffuse = (vec3(1.0) - F) * (1.0 - metallic) * base_color / PBR_PI;
#else
	// Burley, renormalized (Frostbite, Lagarde 2014): the diffuse Fresnel of light and view scatter replaces (1 - F)
	float energy_bias = 0.5 * perc;
	float energy_factor = mix(1.0, 1.0 / 1.51, perc);
	float fd90 = energy_bias + 2.0 * v_dot_h * v_dot_h * perc;
	float light_scatter = 1.0 + (fd90 - 1.0) * pow(1.0 - n_dot_l, 5.0);
	float view_scatter = 1.0 + (fd90 - 1.0) * pow(1.0 - n_dot_v, 5.0);
	vec3 diffuse = (light_scatter * view_scatter * energy_factor) * (1.0 - metallic) * base_color / PBR_PI;
#endif
	return (diffuse + specular) * sun_radiance * n_dot_l;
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

// AgX of post/tonemap.glsl on one colour: `tone` = (exposure EV, saturation). A negative saturation returns the linear light unchanged:
// the scene is then drawn into a float target and tone mapped once by a full screen pass (after the transparent shapes, as the official renderer)
// Uchimura 2017 (GT Sport), the constants of the talk: P max brightness, a contrast, m start of the linear part, l its length,
// c black tightness, b pedestal; linear light in, linear display light out
vec3 gtCurve(vec3 x) {
	const float P = 1.0;
	const float a = 1.0;
	const float m = 0.22;
	const float l = 0.4;
	const float c = 1.33;
	const float b = 0.0;
	float l0 = ((P - m) * l) / a;
	float S0 = m + l0;
	float S1 = m + a * l0;
	float CP = -(a * P) / (P - S1) / P;
	vec3 w0 = vec3(1.0) - smoothstep(vec3(0.0), vec3(m), x);
	vec3 w2 = step(vec3(m + l0), x);
	vec3 w1 = vec3(1.0) - w0 - w2;
	vec3 T = m * pow(x / m, vec3(c)) + b;
	vec3 S = P - (P - S1) * exp(CP * (x - S0));
	vec3 L = m + a * (x - m);
	return T * w0 + L * w1 + S * w2;
}

vec3 srgbEncode(vec3 c) {
	return mix(12.92 * c, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(vec3(0.0031308), c));
}

vec3 r_tonemap(vec3 hdr, vec2 tone) {
	if (tone.y < 0.0) return hdr;
	hdr *= exp2(tone.x);
#ifdef R_TONE_AGX
	return clamp(agxOutset(agxLook(agx(hdr), tone.y)), 0.0, 1.0);
#else
	return clamp(agxLook(srgbEncode(clamp(gtCurve(max(hdr, vec3(0.0))), 0.0, 1.0)), tone.y), 0.0, 1.0);
#endif
}

// A 4x4 Bayer offset of under one 8 bit step, added to the display value before the target rounds it: slow gradients (a dim sky, a
// grey wall at low exposure) broke into bands up to 80 pixels wide. The Fox Engine dithers its sky the same way. pixel = the
// fragment's pixel; the matrix is the bit interleave of (x ^ y) and y, reversed.
vec3 r_dither(vec3 display, ivec2 pixel) {
	int a = (pixel.x ^ pixel.y) & 3;
	int b = pixel.y & 3;
	int v = ((a & 1) << 3) | ((b & 1) << 2) | (a & 2) | (b >> 1);
	return clamp(display + ((float(v) + 0.5) / 16.0 - 0.5) / 255.0, 0.0, 1.0);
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

#ifdef R_SHADOW_TAP
// The first texel of cascade `c` in the map: quadrants left to right, bottom to top (GL's viewports and texture rows)
ivec2 r_shadow_origin(int c, int count, int size) {
	if (count == 1) {
		return ivec2(0);
	}
	return ivec2(c - 2 * (c / 2), c / 2) * size;
}

// Where the 16 taps of the kernel go (base + (uo[x], vo[y]) * step) and their weights (uw[x] * vw[y], the sum divided by 2704). Apart from
// r_shadow_pcf so a drawer with a texture per cascade can run the taps on one sampler, chosen once per cascade: a branch per tap cost more.
struct RShadowKernel {
	vec2 base;
	float step;
	vec4 uw, uo, vw, vo;
};

RShadowKernel r_shadow_kernel(vec2 uv, float scale, int size) {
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
	return RShadowKernel(base, step, vec4(uw0, uw1, uw2, uw3), vec4(u0, u1, u2, u3), vec4(vw0, vw1, vw2, vw3), vec4(v0, v1, v2, v3));
}

// sampleShadowPCF of common/shadow_pcf.glsl: the 7x7 kernel from 16 bilinear compare taps (The Witness, via MJP)
float r_shadow_pcf(vec2 uv, float ref, float scale, ivec2 origin, int size) {
	RShadowKernel k = r_shadow_kernel(uv, scale, size);
	float sum = 0.0;
	for (int y = 0; y < 4; y++) {
		for (int x = 0; x < 4; x++) {
			sum += k.uw[x] * k.vw[y] * R_SHADOW_TAP(k.base + vec2(k.uo[x], k.vo[y]) * k.step, ref, origin, size);
		}
	}
	return sum / 2704.0;
}
#endif

#ifdef R_IBL_TEXEL
// Image based light (pbrEvaluateIbl) from the atlas of rendering/lighting `EnvironmentBake` (the layout is described there): the drawer
// defines R_IBL_TEXEL(ivec2) as a texel fetch of it, which turns this part on
const int R_IBL_WIDTH = 256;
const int R_IBL_SIZE = 128;
const int R_IBL_SH_ROW = 128;
const int R_IBL_LUT_ROW = 129;
const int R_IBL_LUT_SIZE = 32;
const float R_IBL_MAX_LOD = 6.0;

vec2 r_octa_encode(vec3 n) {
	vec2 p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z));
	if (n.z < 0.0) {
		p = (1.0 - abs(p.yx)) * vec2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
	}
	return p * 0.5 + 0.5;
}

// Bilinear read of an octahedral level, clamped at its border (EnvironmentLevelSample)
vec3 r_ibl_level(vec3 dir, int level) {
	int size = R_IBL_SIZE >> level;
	int x0 = R_IBL_WIDTH - 2 * size;
	vec2 p = clamp(r_octa_encode(dir) * float(size) - 0.5, vec2(0.0), vec2(float(size - 1)));
	ivec2 i = ivec2(p);
	ivec2 j = min(i + 1, ivec2(size - 1));
	vec2 w = p - vec2(i);
	vec3 a = R_IBL_TEXEL(ivec2(x0 + i.x, i.y)).rgb;
	vec3 b = R_IBL_TEXEL(ivec2(x0 + j.x, i.y)).rgb;
	vec3 c = R_IBL_TEXEL(ivec2(x0 + i.x, j.y)).rgb;
	vec3 d = R_IBL_TEXEL(ivec2(x0 + j.x, j.y)).rgb;
	return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

// textureLod of the prefiltered cube: two levels mixed by hand
vec3 r_ibl_specular(vec3 r, float lod) {
	float l0 = floor(lod);
	int i0 = int(l0);
	int i1 = min(i0 + 1, int(R_IBL_MAX_LOD));
	return mix(r_ibl_level(r, i0), r_ibl_level(r, i1), lod - l0);
}

// pbrEvaluateShIrradiance: the nine coefficients of the atlas against the basis
vec3 r_ibl_irradiance(vec3 N) {
	float basis[9] = float[9](0.282094791773878, -0.488602511902919 * N.y, 0.488602511902919 * N.z, -0.488602511902919 * N.x,
		1.092548430592079 * N.x * N.y, -1.092548430592079 * N.y * N.z, 0.315391565252520 * (3.0 * N.z * N.z - 1.0),
		-1.092548430592079 * N.x * N.z, 0.546274215296039 * (N.x * N.x - N.y * N.y));
	vec3 e = vec3(0.0);
	for (int i = 0; i < 9; i++) {
		e += R_IBL_TEXEL(ivec2(i, R_IBL_SH_ROW)).rgb * basis[i];
	}
	return e;
}

// The BRDF table at (n_dot_v, roughness), bilinear as the official LUT sampler: rg the scale and bias of F0, b the Burley diffuse factor
vec3 r_ibl_brdf(float n_dot_v, float roughness) {
	vec2 p = clamp(vec2(n_dot_v, roughness) * float(R_IBL_LUT_SIZE) - 0.5, vec2(0.0), vec2(float(R_IBL_LUT_SIZE - 1)));
	ivec2 i = ivec2(p);
	ivec2 j = min(i + 1, ivec2(R_IBL_LUT_SIZE - 1));
	vec2 w = p - vec2(i);
	vec3 a = R_IBL_TEXEL(ivec2(i.x, R_IBL_LUT_ROW + i.y)).rgb;
	vec3 b = R_IBL_TEXEL(ivec2(j.x, R_IBL_LUT_ROW + i.y)).rgb;
	vec3 c = R_IBL_TEXEL(ivec2(i.x, R_IBL_LUT_ROW + j.y)).rgb;
	vec3 d = R_IBL_TEXEL(ivec2(j.x, R_IBL_LUT_ROW + j.y)).rgb;
	return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

// pbrEvaluateIbl: SH diffuse plus the split sum specular, Fresnel-roughness on the diffuse share (Lagarde 2014)
vec3 r_ibl(vec3 N, vec3 V, vec3 base_color, float metallic, float roughness) {
	float n_dot_v = clamp(dot(N, V), 1e-4, 1.0);
	vec3 R = reflect(-V, N);
	vec3 F0 = mix(vec3(0.04), base_color, metallic);
	vec3 F0m = max(vec3(1.0 - roughness), F0);
	vec3 F = F0 + (F0m - F0) * pow(max(0.0, 1.0 - n_dot_v), 5.0);
	vec3 kD = (vec3(1.0) - F) * (1.0 - metallic);
	vec3 irradiance = max(r_ibl_irradiance(N), vec3(0.0));
	vec3 brdf = r_ibl_brdf(n_dot_v, roughness);
#if defined(R_DIFFUSE_LAMBERT) || defined(R_IBL_LAMBERT)
	brdf.z = 1.0;
#endif
	// the Burley factor of the table makes the sky's diffuse the same model as the sun's (Frostbite's DFG term); a shader whose own sun
	// term is Lambert (the model shaders of the rendering glues) defines R_IBL_LAMBERT before this text
	vec3 diffuse = kD * base_color * irradiance * (brdf.z / PBR_PI);
	vec3 prefiltered = r_ibl_specular(R, roughness * R_IBL_MAX_LOD);
	return diffuse + prefiltered * (F0 * brdf.x + brdf.y);
}
#endif
