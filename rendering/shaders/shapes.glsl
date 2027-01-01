// The shapes of rendering/scene: the arithmetic of the official Box3D samples' shape shaders (box3d/samples/shaders: common/pbr.glsl, shapes/cube.glsl,
// sphere.glsl, capsule.glsl, geom.glsl, post/tonemap.glsl), GLSL 3.30 / ES 3.00, shared by the drawers: a raylib drawer puts it in front of
// its mains, a Karl2D drawer splices it into rendering/glue_karl2d/shaders/shapes_karl2d.glsl, and shapes_karl2d.hlsl there repeats it
// in HLSL (change both). The lighting they share with every drawer (PBR, AgX, the Preetham sky, the shadow kernel) is rendering's
// (rendering/shaders/lighting.glsl), put in front of this text (`LIGHTING_GLSL + SHAPES_GLSL`). Every instance is six vec4 (`rscene.Instance`). Lighting is the official sun plus the image based
// ambient (pbrEvaluateIbl, rendering's `r_ibl`, read from the sky atlas of rendering/scene: the framework defines R_IBL_TEXEL(ivec2) as a texel fetch of it), the
// sky is common/preetham.glsl. A framework with ambient occlusion defines R_AO_TERM as the visibility of the fragment's pixel. AgX runs at the end of each fragment instead of a pass over an
// RGBA16F target: the same for opaque surfaces, transparent ones blend after the curve.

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

// Sun shadows (scene_shadow.odin). The framework defines R_SHADOW_TAP (rendering/shaders/lighting.glsl): one hardware compare in the
// cascade's quadrant, half a texel inside it. raylib reads its own depth texture, Karl2D the layer's sun shadow (its hook
// answers before any of this). The values of the frame are a row of the atlas.
const int R_SHADOW_ROW = 161;

vec4 r_shadow_value(int i) {
	return R_IBL_TEXEL(ivec2(i, R_SHADOW_ROW));
}

// sampleCascade of shapes/cube.glsl: the lookup moved along the normal (so contact shadows stay welded), then the kernel; `pcf` false is
// the SIMPLE mode's single tap, whose 2x2 footprint reaches one texel: the offset clears that (half a texel left streaks on curved walls)
float r_shadow_cascade(int c, vec3 world, vec3 N, float n_dot_l, bool pcf) {
	vec4 info = r_shadow_value(15);
	int count = int(info.y + 0.5);
	int size = int(info.z + 0.5);
	vec4 texels = r_shadow_value(13);
	float texel_world = texels[c];
	float depth_bias = r_shadow_value(14)[c];
	float scale = pcf ? clamp(texels.x / texel_world, 0.25, 1.0) : 1.0;
	float sin_theta = sqrt(max(1.0 - n_dot_l * n_dot_l, 0.0));
	float radius = pcf ? 3.0 * scale : 1.0;
	float offset = (radius + 0.5) * 1.41421 * sin_theta * texel_world;
	vec4 p = vec4(world + N * offset, 1.0);
	vec3 l = vec3(dot(r_shadow_value(3 * c), p), dot(r_shadow_value(3 * c + 1), p), dot(r_shadow_value(3 * c + 2), p));
	vec3 light_uv = vec3(l.xy * 0.5 + 0.5, l.z);
	if (light_uv.z < 0.0 || light_uv.z > 1.0) {
		return 1.0;
	}
	float reach = (radius + 1.0) / float(size);
	if (any(lessThan(light_uv.xy, vec2(-reach))) || any(greaterThan(light_uv.xy, vec2(1.0 + reach)))) {
		return 1.0;
	}
	ivec2 origin = r_shadow_origin(c, count, size);
	float ref = light_uv.z - depth_bias;
	if (!pcf) {
		return R_SHADOW_TAP(light_uv.xy, ref, origin, size);
	}
	return r_shadow_pcf(light_uv.xy, ref, scale, origin, size);
}

// sampleShadowCascaded: the cascade of the view distance, the last 10 % of a cascade blended into the next. A framework with a shadow map
// of its own (the Karl2D layer's sun shadow) defines R_SUN_SHADOW_HOOK: when it answers true its value is used.
float r_shadow(vec3 world, vec3 eye, vec3 N, float n_dot_l) {
#ifdef R_SUN_SHADOW_HOOK
	float framework_shadow;
	if (R_SUN_SHADOW_HOOK(world, N, n_dot_l, framework_shadow)) {
		return framework_shadow;
	}
#endif
	int mode = int(r_shadow_value(15).x + 0.5);
	if (mode == 0) {
		return 1.0;
	}
	if (mode == 1) {
		return r_shadow_cascade(0, world, N, n_dot_l, false);
	}
	float view_z = dot(world - eye, r_shadow_value(16).xyz);
	vec4 far_z = r_shadow_value(12);
	int c = 3;
	for (int i = 0; i < 3; i++) {
		if (view_z < far_z[i]) {
			c = i;
			break;
		}
	}
	float shadow = r_shadow_cascade(c, world, N, n_dot_l, true);
	if (c < 3) {
		float near_z = c == 0 ? 0.0 : far_z[c - 1];
		float blend_start = mix(far_z[c], near_z, 0.1);
		if (view_z > blend_start) {
			shadow = mix(shadow, r_shadow_cascade(c + 1, world, N, n_dot_l, true), (view_z - blend_start) / (far_z[c] - blend_start));
		}
	}
	return shadow;
}

// The frame's local lights (rendering/scene lights.odin): a row of the atlas, texel 0 the count, then three texels a light. glTF's
// KHR_lights_punctual: inverse square windowed to the range, a spot's cone smoothed by its angle scale and offset. No shadows.
const int R_LIGHTS_ROW = 162;
const int R_TILES_ROW = 163;
const int R_BINS_ROW = 226;   // R_TILES_ROW + 63, rendering/scene lights.odin BINS_ROW

#ifdef R_LIGHT_SHADOW_TAP
// The shadow of light `i` (rendering/scene light_shadow.odin): its view (a point light: the face of the largest axis of the way from the light), the
// pixel moved off the surface and toward the light by a part of its distance, looked up in the views' map with one hardware compare. `spot`: the
// light has a cone (one view); `to_light` points from the pixel to the light, `dist` is its length.
const int R_LIGHT_SHADOW_TEXEL0 = 193;
const int R_LIGHT_SHADOW_INDEX0 = 225;
const int R_LIGHT_SHADOW_SIZE = 1024;
const int R_LIGHT_SHADOW_COLUMNS = 4;
float r_light_shadow(int i, vec3 world, vec3 N, vec3 to_light, float dist, bool spot) {
	float first = R_IBL_TEXEL(ivec2(R_LIGHT_SHADOW_INDEX0 + i / 4, R_LIGHTS_ROW))[i - (i / 4) * 4];
	if (first < 0.5) { return 1.0; }
	int view = int(first - 0.5);
	if (!spot) {
		vec3 d = -to_light;
		vec3 a = abs(d);
		int face = a.x >= a.y && a.x >= a.z ? (d.x < 0.0 ? 1 : 0) : (a.y >= a.z ? (d.y < 0.0 ? 3 : 2) : (d.z < 0.0 ? 5 : 4));
		view += face;
	}
	vec3 p = world + N * (0.02 * dist) + to_light * (0.01);
	int t0 = R_LIGHT_SHADOW_TEXEL0 + 4 * view;
	vec4 p4 = vec4(p, 1.0);
	vec4 clip = vec4(dot(R_IBL_TEXEL(ivec2(t0, R_LIGHTS_ROW)), p4), dot(R_IBL_TEXEL(ivec2(t0 + 1, R_LIGHTS_ROW)), p4),
		dot(R_IBL_TEXEL(ivec2(t0 + 2, R_LIGHTS_ROW)), p4), dot(R_IBL_TEXEL(ivec2(t0 + 3, R_LIGHTS_ROW)), p4));
	if (clip.w <= 0.0) { return 1.0; }
	vec3 ndc = clip.xyz / clip.w;
	if (any(greaterThan(abs(ndc.xy), vec2(1.0)))) { return 1.0; }
	ivec2 origin = ivec2((view - (view / R_LIGHT_SHADOW_COLUMNS) * R_LIGHT_SHADOW_COLUMNS) * R_LIGHT_SHADOW_SIZE, (view / R_LIGHT_SHADOW_COLUMNS) * R_LIGHT_SHADOW_SIZE);
	// the distance from the light of the moved pixel, for a map that stores distances (Karl2D's) instead of depths
	float ref_dist = length(p - (world + to_light * dist));
	return R_LIGHT_SHADOW_TAP(ndc.xy * 0.5 + 0.5, ndc.z * 0.5 + 0.5, ref_dist, origin, R_LIGHT_SHADOW_SIZE);
}
#endif

// light `i` of the row at `world`; `shadowed`: the frame has light shadows to look up
vec3 r_local_light(int i, bool shadowed, vec3 world, vec3 N, vec3 V, vec3 base, float metallic, float roughness) {
	// the position and range first: beyond the range, or a surface turned away from the light, takes no more texels and no brdf (both add 0)
	vec4 a = R_IBL_TEXEL(ivec2(1 + 3 * i, R_LIGHTS_ROW));
	vec3 to_light = a.xyz - world;
	float d2 = max(dot(to_light, to_light), 1e-4);
	vec3 L = to_light * inversesqrt(d2);
	if (dot(N, L) <= 0.0) { return vec3(0.0); }
	float falloff = 1.0 / d2;
	if (a.w > 0.0) {
		float ratio = d2 / (a.w * a.w);
		float window = clamp(1.0 - ratio * ratio, 0.0, 1.0);
		if (window <= 0.0) { return vec3(0.0); }
		falloff *= window * window;
	}
	vec4 b = R_IBL_TEXEL(ivec2(2 + 3 * i, R_LIGHTS_ROW));
	vec4 c = R_IBL_TEXEL(ivec2(3 + 3 * i, R_LIGHTS_ROW));
	float cone = clamp(dot(c.xyz, -L) * b.w + c.w, 0.0, 1.0);
	falloff *= b.w > 0.0 ? cone * cone : 1.0;
	if (falloff > 0.0) {
#ifdef R_LIGHT_SHADOW_TAP
		if (shadowed) { falloff *= r_light_shadow(i, world, N, L, sqrt(d2), b.w > 0.0); }
#endif
		return brdf_evaluate(N, V, L, b.rgb * falloff, base, metallic, roughness);
	}
	return vec3(0.0);
}

// texel 0: the count, the tile size in pixels (0: no tiles), the tiles in a row, the target height when its rows count from the bottom.
// With tiles the pixel's tile holds three words of 22 bits, one for each light (rendering/scene lights.odin `LightTilesMake`)
// A vertex shader that takes this text defines R_NO_FRAGCOORD: gl_FragCoord does not exist there, even in a function nothing calls
#ifdef R_NO_FRAGCOORD
#define R_FRAG_XY vec2(0.0)
#else
#define R_FRAG_XY gl_FragCoord.xy
#endif
// The head texel of the lights row. A drawer may hand it over as a plain uniform instead (`R_LIGHT_HEAD` defined in front): the Mali compiler of the
// phone failed to link a program whose loop bound, tile and light shadows all hang on a texel fetched in the same function.
#ifndef R_LIGHT_HEAD
#define R_LIGHT_HEAD R_IBL_TEXEL(ivec2(0, R_LIGHTS_ROW))
#endif
vec3 r_local_lights(vec3 world, vec3 N, vec3 V, vec3 base, float metallic, float roughness) {
	vec4 head = R_LIGHT_HEAD;
	bool shadowed = head.x >= 128.0;
	int count = int(head.x - (shadowed ? 128.0 : 0.0) + 0.5);
	vec3 total = vec3(0.0);
	int tile = int(head.y + 0.5);
	vec3 words = vec3(0.0);
	if (tile != 0) {
		// head.w is the target height when its rows count from the bottom, else 0: abs(0 - y) is y. A branch that assigns y made the program of the phone's Mali
		// compiler fail to link (empty log), found by taking the program apart
		float y = abs(head.w - R_FRAG_XY.y);
		ivec2 t = ivec2(int(R_FRAG_XY.x), int(y)) / tile;
		words = R_IBL_TEXEL(ivec2(t.x, R_TILES_ROW + t.y)).xyz;
		// the depth bin of the pixel: only the lights that also reach its depth (bin = log2(depth) * scale + offset, texels 32 and 33 of the bins row)
		vec4 pe = R_IBL_TEXEL(ivec2(32, R_BINS_ROW));
		vec4 pl = R_IBL_TEXEL(ivec2(33, R_BINS_ROW));
		int bin = clamp(int(floor(log2(max(dot(world - pe.xyz, pl.xyz), 1e-4)) * pe.w + pl.w)), 0, 31);
		ivec3 bw = ivec3(R_IBL_TEXEL(ivec2(bin, R_BINS_ROW)).xyz + 0.5);
		ivec3 tw = ivec3(words + 0.5) & bw;
		words = vec3(tw);
	}
	int w = 0;
	int bits = int(words.x + 0.5);
	// one loop with one call of r_local_light: the Mali compiler of the phone inlines every call site, and two of them (a plain loop and a tile loop)
	// on top of the sun's brdf and the cascaded shadow kernels made the program fail to link
	for (int k = 0; k < 64; k++) {
		int i = k;
		if (tile == 0) {
			if (k >= count) { break; }
		} else {
			while (bits == 0 && w < 2) {
				w++;
				bits = int(words[w] + 0.5);
			}
			if (bits == 0) { break; }
			// only the set bits: the lowest one is a power of two, whose float exponent is its index
			int lowest = bits & -bits;
			i = w * 22 + (floatBitsToInt(float(lowest)) >> 23) - 127;
			bits ^= lowest;
		}
		total += r_local_light(i, shadowed, world, N, V, base, metallic, roughness);
	}
	return total;
}

#ifndef R_AO_TERM
#define R_AO_TERM 1.0
#endif

// The sun (`sun.rgb` = radiance) shadowed, and the image based ambient of the official shaders (`sun.a` 0), or with the IBL switched off
// the flat ambient `base * sun.a` (pbrEvaluateAmbient), tone mapped and premultiplied. A surface
// turned away from the sun gets no direct light, so it skips the shadow lookup. Ambient occlusion darkens only the ambient part, as XeGTAO.
vec4 r_shade(vec3 N, vec3 V, vec3 L, vec4 sun, vec3 base, vec4 material, float alpha, vec2 tone, vec3 world, vec3 eye) {
	float n_dot_l = max(dot(N, L), 0.0);
	float shadow = n_dot_l > 0.0 ? r_shadow(world, eye, N, n_dot_l) : 1.0;
	vec3 direct = brdf_evaluate(N, V, L, sun.rgb * shadow, base, material.x, material.y) + r_local_lights(world, N, V, base, material.x, material.y);
	vec3 ambient = base * sun.a;
	if (sun.a <= 0.0) { ambient = r_ibl(N, V, base, material.x, material.y); }
	ambient *= R_AO_TERM;
	return vec4(r_tonemap(direct + ambient, tone) * alpha, alpha);
}

// sky.glsl: the backdrop, scaled (PREETHAM_LUMINANCE_SCALE) and faded below the horizon (`sky` = turbidity, fade), tone mapped
vec4 r_sky(vec3 view_dir, vec3 sun_dir, vec2 sky, vec2 tone) {
	vec3 rgb = preethamSky(normalize(view_dir), sun_dir, sky.x) * 0.06 * sky.y;
	return vec4(r_tonemap(rgb, tone), 1.0);
}

// sphere.glsl: the ray from the eye through the proxy box against the sphere. `coverage` is the analytic silhouette coverage (it needs
// derivatives: call in uniform control flow, before any discard); false: discard.
bool r_sphere_hit(vec3 ro, vec3 rd, vec3 center, float radius, out float t, out float coverage) {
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
bool r_capsule_hit(vec3 ro, vec3 rd, vec3 center, vec3 axis, float half_length, float radius, out float t, out vec3 n_world,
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
vec3 r_ring_surface(vec3 n_obj, vec3 base_color, float rings_x) {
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
vec3 r_to_object(vec3 n, vec3 row0, vec3 row1, vec3 row2) {
	return vec3(row0.x * n.x + row1.x * n.y + row2.x * n.z, row0.y * n.x + row1.y * n.y + row2.y * n.z, row0.z * n.x + row1.z * n.y + row2.z * n.z);
}

// cube.glsl's flat normal from the derivatives of the position; turned toward the eye, which works on every backend whatever the screen's
// y direction (the official shader flips dFdy by a per backend sign instead)
vec3 r_flat_normal(vec3 world_pos, vec3 eye) {
	vec3 n = normalize(cross(dFdx(world_pos), dFdy(world_pos)));
	return dot(n, eye - world_pos) < 0.0 ? -n : n;
}

// geom.glsl's ground: the grid blended in by how much the surface faces up
vec3 r_ground(vec3 world_pos, vec3 n, vec3 base_color, vec4 material, vec4 grid_offset) {
	if (material.z <= 0.5) {
		return base_color;
	}
	vec3 grid_color = proceduralGrid(world_pos.xz + grid_offset.xy, world_pos.xz + grid_offset.zw, base_color, material.w);
	return mix(base_color, grid_color, pow(clamp(n.y, 0.0, 1.0), 8.0));
}

// The same for a perspective light view at `eye` (rows 2 and 3 of its world to clip matrix): the ray from the light through the proxy fragment;
// answers the window depth of the hit
bool r_caster_hit_persp(vec3 proxy, vec3 eye, vec4 row2, vec4 row3, vec3 center, vec3 axis, float half_length, float radius, bool capsule, out float depth) {
	vec3 rd = normalize(proxy - eye);
	float t;
	float coverage;
	bool hit;
	if (capsule) {
		vec3 n;
		hit = r_capsule_hit(eye, rd, center, axis, half_length, radius, t, n, coverage) && t > 0.0;
	} else {
		hit = r_sphere_hit(eye, rd, center, radius, t, coverage);
	}
	vec4 h = vec4(eye + t * rd, 1.0);
	depth = (dot(row2, h) / dot(row3, h)) * 0.5 + 0.5;
	return hit;
}

// An impostor caster: the ray along the light through the proxy box fragment `proxy` against the sphere (capsule: `axis`, `half_length`
// > 0); false: discard. Answers the light depth of the hit. The ray starts behind the proxy toward the sun so it meets the near side.
bool r_caster_hit(vec3 proxy, vec4 r2, vec3 center, vec3 axis, float half_length, float radius, bool capsule, out float depth) {
	vec3 rd = normalize(r2.xyz);
	vec3 ro = proxy - rd * 4.0 * (half_length + radius);
	float t;
	float coverage;
	bool hit;
	if (capsule) {
		vec3 n;
		hit = r_capsule_hit(ro, rd, center, axis, half_length, radius, t, n, coverage) && t > 0.0;
	} else {
		hit = r_sphere_hit(ro, rd, center, radius, t, coverage);
	}
	depth = dot(r2, vec4(ro + t * rd, 1.0));
	return hit;
}
