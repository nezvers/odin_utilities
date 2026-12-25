// box3d_physics: the arithmetic of the official samples' shape shaders (box3d/samples/shaders: common/pbr.glsl, shapes/cube.glsl,
// sphere.glsl, capsule.glsl, geom.glsl, post/tonemap.glsl), GLSL 3.30 / ES 3.00, shared by the glues: the raylib glue puts it in front of
// its mains, the Karl2D glue splices it into glue_karl2d/shaders/shapes_karl2d.glsl, and glue_karl2d/shaders/shapes_karl2d.hlsl repeats it
// in HLSL (change both). Every instance is six vec4 (`GpuInstance` in scene_gpu.odin). Lighting is the official sun plus its flat ambient
// (`ibl_params.y = 0`); shadows, IBL and GTAO come later (TODO.md). AgX runs at the end of each shape's fragment instead of a pass over an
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

// The sun and the flat ambient of the official shaders (`sun` = radiance rgb, ambient strength in a), tone mapped and premultiplied
vec4 b3_shade(vec3 N, vec3 V, vec3 L, vec4 sun, vec3 base, vec4 material, float alpha, vec2 tone) {
	vec3 direct = brdf_evaluate(N, V, L, sun.rgb, base, material.x, material.y);
	vec3 ambient = base * sun.a;
	return vec4(b3_tonemap(direct + ambient, tone) * alpha, alpha);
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
