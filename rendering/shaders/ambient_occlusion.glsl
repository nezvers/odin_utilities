// rendering: ground truth ambient occlusion (XeGTAO) as full screen fragment passes, the arithmetic of the official Box3D samples
// (shaders/common/xe_gtao_common.glsl, post/gtao_prefilter_depth.glsl, gtao_main_pass.glsl, gtao_denoise.glsl), which are compute shaders.
// GLSL 3.30 / ES 3.00; the HLSL copy is ambient_occlusion.hlsl (change both). The order of the passes and the constants: rendering/lighting
// ambient_occlusion.odin. Each pass computes one pixel of its target; the drawer defines the reads:
//
//   R_GTAO_U(i)            vec4 row i of `GtaoUniforms`
//   R_GTAO_DEPTH(level, p) the linear view depth of depth level `level` (0 = the prepass) at texel p (in range)
//   R_GTAO_WORK(p)         the main pass output at texel p (in range): x the noisy term (or the term of the denoise pass before), y the packed edges
//
// The denoise passes read the term of the pass before and the edges of the main pass: a drawer that keeps them in two targets defines
// R_GTAO_TERM(p) and R_GTAO_EDGES(p) instead of R_GTAO_WORK.

#ifndef R_GTAO_TERM
#define R_GTAO_TERM(p) R_GTAO_WORK(p).x
#define R_GTAO_EDGES(p) R_GTAO_WORK(p).y
#endif

const float R_GTAO_PI = 3.1415926535897932384626433832795;
const float R_GTAO_PI_HALF = 1.5707963267948966192313216916398;
const float R_GTAO_OCCLUSION_SCALE = 1.5;
const float R_GTAO_LEVELS = 5.0;
// the deepest level the main pass reads: 3 on the half view, whose level 0 is depth level 1
// the settings rows (2, and 3 without the slice count): constants of the program when the drawer put `AmbientOcclusionSettingsHead` in front
// (R_GTAO_SETTINGS, R_GTAO_S2, R_GTAO_S3), else read like the other rows
#ifdef R_GTAO_SETTINGS
#define R_GTAO_SET2 R_GTAO_S2
#define R_GTAO_SET3 R_GTAO_S3
#else
#define R_GTAO_SET2 R_GTAO_U(2)
#define R_GTAO_SET3 R_GTAO_U(3)
#endif
#ifndef R_GTAO_TOP_LEVEL
#define R_GTAO_TOP_LEVEL 4
#endif
// how fast the upsample lets a half texel go as its depth parts from the pixel's: exp(-(relative difference)^2 * this), 1 / 0.03^2
const float R_GTAO_UPSAMPLE_SHARPNESS = 1111.0;

ivec2 r_gtao_viewport() {
	return ivec2(R_GTAO_U(4).zw + 0.5);
}

ivec2 r_gtao_level_size(int level) {
	return max(r_gtao_viewport() >> level, ivec2(1));
}

float r_gtao_depth_at(int level, ivec2 p) {
	return R_GTAO_DEPTH(level, clamp(p, ivec2(0), r_gtao_level_size(level) - 1));
}

float r_gtao_fast_sqrt(float x) {
	return intBitsToFloat(0x1fbd1df5 + (floatBitsToInt(x) >> 1));
}

float r_gtao_fast_acos(float in_x) {
	float x = abs(in_x);
	float res = -0.156583 * x + R_GTAO_PI_HALF;
	res *= r_gtao_fast_sqrt(1.0 - x);
	return (in_x >= 0.0) ? res : (R_GTAO_PI - res);
}

vec3 r_gtao_view_position(vec2 screen_pos, float view_depth) {
	vec3 ret;
	ret.xy = (R_GTAO_U(0).zw * screen_pos + R_GTAO_U(1).xy) * view_depth;
	ret.z = -view_depth;
	return ret;
}

vec4 r_gtao_edges(float center_z, float left_z, float right_z, float top_z, float bottom_z) {
	vec4 edges = vec4(left_z, right_z, top_z, bottom_z) - center_z;
	float slope_lr = (edges.y - edges.x) * 0.5;
	float slope_tb = (edges.w - edges.z) * 0.5;
	vec4 adjusted = edges + vec4(slope_lr, -slope_lr, slope_tb, -slope_tb);
	edges = min(abs(edges), abs(adjusted));
	return clamp(1.25 - edges / (center_z * 0.011), 0.0, 1.0);
}

float r_gtao_pack_edges(vec4 edges) {
	edges = floor(clamp(edges, 0.0, 1.0) * 2.9 + 0.5);
	return dot(edges, vec4(64.0 / 255.0, 16.0 / 255.0, 4.0 / 255.0, 1.0 / 255.0));
}

vec4 r_gtao_unpack_edges(float packed_value) {
	int p = int(packed_value * 255.5);
	return clamp(vec4(float((p >> 6) & 3), float((p >> 4) & 3), float((p >> 2) & 3), float(p & 3)) / 3.0, 0.0, 1.0);
}

// XeGTAO_CalculateNormal, turned toward the eye at the end: the samples' cross products assume pixel row 0 on top, and a target whose row 0
// is the bottom mirrors the image, which flips them (the rest of the arithmetic does not mind the mirror)
vec3 r_gtao_normal(vec4 edges, vec3 center, vec3 left, vec3 right, vec3 top, vec3 bottom) {
	vec4 accepted = clamp(vec4(edges.x * edges.z, edges.z * edges.y, edges.y * edges.w, edges.w * edges.x) + 0.01, 0.0, 1.0);
	left = normalize(left - center);
	right = normalize(right - center);
	top = normalize(top - center);
	bottom = normalize(bottom - center);
	vec3 n = normalize(accepted.x * cross(top, left) + accepted.y * cross(right, top) + accepted.z * cross(bottom, right) + accepted.w * cross(left, bottom));
	return dot(n, center) > 0.0 ? -n : n;
}

int r_gtao_hilbert(int pos_x, int pos_y) {
	int index = 0;
	for (int level = 32; level > 0; level /= 2) {
		int region_x = (pos_x & level) > 0 ? 1 : 0;
		int region_y = (pos_y & level) > 0 ? 1 : 0;
		index += level * level * ((3 * region_x) ^ region_y);
		if (region_y == 0) {
			if (region_x == 1) {
				pos_x = 63 - pos_x;
				pos_y = 63 - pos_y;
			}
			int temp = pos_x;
			pos_x = pos_y;
			pos_y = temp;
		}
	}
	return index;
}

vec2 r_gtao_noise(ivec2 p) {
	int index = r_gtao_hilbert(p.x & 63, p.y & 63);
	return fract(0.5 + float(index) * vec2(0.75487766624669276005, 0.5698402909980532659114));
}

// XeGTAO_DepthMIPFilter: the four depths weighted toward the nearest (a thin feature does not pull the level away)
float r_gtao_depth_filter(float d0, float d1, float d2, float d3) {
	float max_depth = max(max(d0, d1), max(d2, d3));
	float effect_radius = 0.75 * R_GTAO_SET2.x * R_GTAO_SET2.z;
	float falloff_range = R_GTAO_SET2.y * effect_radius;
	float falloff_from = effect_radius * (1.0 - R_GTAO_SET2.y);
	float falloff_mul = -1.0 / falloff_range;
	float falloff_add = falloff_from / falloff_range + 1.0;
	float w0 = clamp((max_depth - d0) * falloff_mul + falloff_add, 0.0, 1.0);
	float w1 = clamp((max_depth - d1) * falloff_mul + falloff_add, 0.0, 1.0);
	float w2 = clamp((max_depth - d2) * falloff_mul + falloff_add, 0.0, 1.0);
	float w3 = clamp((max_depth - d3) * falloff_mul + falloff_add, 0.0, 1.0);
	return (w0 * d0 + w1 * d1 + w2 * d2 + w3 * d3) / (w0 + w1 + w2 + w3);
}

// Depth level `level` (1 ..) at texel p from the 2 x 2 texels of the level before
float r_gtao_prefilter(ivec2 p, int level) {
	ivec2 s = p * 2;
	return r_gtao_depth_filter(r_gtao_depth_at(level - 1, s), r_gtao_depth_at(level - 1, s + ivec2(1, 0)), r_gtao_depth_at(level - 1, s + ivec2(0, 1)),
		r_gtao_depth_at(level - 1, s + ivec2(1, 1)));
}

// A depth level read as the samples' point sampler with nearest mips does: the level of the rounded lod, the texel under the position
float r_gtao_depth_lod(vec2 screen_pos, float lod) {
	int level = clamp(int(floor(lod + 0.5)), 0, R_GTAO_TOP_LEVEL);
	ivec2 size = r_gtao_level_size(level);
	return r_gtao_depth_at(level, ivec2(floor(screen_pos * vec2(size))));
}

// The main pass at pixel p: x the noisy visibility term (divided by R_GTAO_OCCLUSION_SCALE), y the packed edges
vec2 r_gtao_main(ivec2 p) {
	vec2 pixel_size = R_GTAO_U(0).xy;
	vec2 screen_pos = (vec2(p) + 0.5) * pixel_size;
	float center_z = r_gtao_depth_at(0, p);
	float left_z = r_gtao_depth_at(0, p + ivec2(-1, 0));
	float right_z = r_gtao_depth_at(0, p + ivec2(1, 0));
	float top_z = r_gtao_depth_at(0, p + ivec2(0, -1));
	float bottom_z = r_gtao_depth_at(0, p + ivec2(0, 1));
	vec4 edges = r_gtao_edges(center_z, left_z, right_z, top_z, bottom_z);
	vec3 normal = r_gtao_normal(edges, r_gtao_view_position(screen_pos, center_z),
		r_gtao_view_position(screen_pos + vec2(-1.0, 0.0) * pixel_size, left_z), r_gtao_view_position(screen_pos + vec2(1.0, 0.0) * pixel_size, right_z),
		r_gtao_view_position(screen_pos + vec2(0.0, -1.0) * pixel_size, top_z), r_gtao_view_position(screen_pos + vec2(0.0, 1.0) * pixel_size, bottom_z));
	vec2 noise = r_gtao_noise(p);

	float view_z = center_z * 0.99999;
	vec3 center = r_gtao_view_position(screen_pos, view_z);
	vec3 view_vec = normalize(-center);
	float slice_count = R_GTAO_U(3).w;
	float steps_per_slice = R_GTAO_U(4).x;
	float effect_radius = R_GTAO_SET2.x * R_GTAO_SET2.z;
	float falloff_range = R_GTAO_SET2.y * effect_radius;
	float falloff_from = effect_radius * (1.0 - R_GTAO_SET2.y);
	float falloff_mul = -1.0 / falloff_range;
	float falloff_add = falloff_from / falloff_range + 1.0;
	float sample_power = R_GTAO_SET3.x;
	float thin = R_GTAO_SET3.y;

	float pixel_view_size = view_z * R_GTAO_U(1).z;
	float screen_radius = effect_radius / pixel_view_size;
	float visibility = clamp((10.0 - screen_radius) / 100.0, 0.0, 1.0) * 0.5;
	float min_s = 1.3 / screen_radius;

	for (float slice = 0.0; slice < slice_count; slice += 1.0) {
		float phi = (slice + noise.x) / slice_count * R_GTAO_PI;
		float cos_phi = cos(phi);
		float sin_phi = sin(phi);
		vec2 omega = vec2(cos_phi, -sin_phi) * screen_radius;
		vec3 direction = vec3(cos_phi, sin_phi, 0.0);
		vec3 ortho_direction = direction - dot(direction, view_vec) * view_vec;
		vec3 axis = normalize(cross(ortho_direction, view_vec));
		vec3 projected_normal = normal - axis * dot(normal, axis);
		float sign_norm = sign(dot(ortho_direction, projected_normal));
		float projected_length = length(projected_normal);
		float cos_norm = clamp(dot(projected_normal, view_vec) / projected_length, 0.0, 1.0);
		float n = sign_norm * r_gtao_fast_acos(cos_norm);
		float low_cos0 = cos(n + R_GTAO_PI_HALF);
		float low_cos1 = cos(n - R_GTAO_PI_HALF);
		float horizon_cos0 = low_cos0;
		float horizon_cos1 = low_cos1;
		for (float step_index = 0.0; step_index < steps_per_slice; step_index += 1.0) {
			float step_noise = fract(noise.y + (slice + step_index * steps_per_slice) * 0.6180339887498948482);
			float s = (step_index + step_noise) / steps_per_slice;
			s = pow(max(0.0, s), sample_power) + min_s;
			vec2 offset = s * omega;
			float lod = clamp(log2(length(offset)) - R_GTAO_SET3.z, 0.0, R_GTAO_LEVELS);
			offset = floor(offset + 0.5) * pixel_size;
			vec2 pos0 = screen_pos + offset;
			vec2 pos1 = screen_pos - offset;
			vec3 delta0 = r_gtao_view_position(pos0, r_gtao_depth_lod(pos0, lod)) - center;
			vec3 delta1 = r_gtao_view_position(pos1, r_gtao_depth_lod(pos1, lod)) - center;
			vec3 horizon0 = delta0 / length(delta0);
			vec3 horizon1 = delta1 / length(delta1);
			float weight0 = clamp(length(vec3(delta0.xy, delta0.z * (1.0 + thin))) * falloff_mul + falloff_add, 0.0, 1.0);
			float weight1 = clamp(length(vec3(delta1.xy, delta1.z * (1.0 + thin))) * falloff_mul + falloff_add, 0.0, 1.0);
			horizon_cos0 = max(horizon_cos0, mix(low_cos0, dot(horizon0, view_vec), weight0));
			horizon_cos1 = max(horizon_cos1, mix(low_cos1, dot(horizon1, view_vec), weight1));
		}
		projected_length = mix(projected_length, 1.0, 0.05);
		float h0 = -r_gtao_fast_acos(horizon_cos1);
		float h1 = r_gtao_fast_acos(horizon_cos0);
		float arc0 = (cos_norm + 2.0 * h0 * sin(n) - cos(2.0 * h0 - n)) * 0.25;
		float arc1 = (cos_norm + 2.0 * h1 * sin(n) - cos(2.0 * h1 - n)) * 0.25;
		visibility += projected_length * (arc0 + arc1);
	}
	visibility /= slice_count;
	visibility = max(0.03, pow(max(0.0, visibility), R_GTAO_SET2.w));
	return vec2(clamp(visibility / R_GTAO_OCCLUSION_SCALE, 0.0, 1.0), r_gtao_pack_edges(edges));
}

float r_gtao_term_at(ivec2 p) {
	return R_GTAO_TERM(clamp(p, ivec2(0), r_gtao_viewport() - 1));
}

float r_gtao_edges_at(ivec2 p) {
	return R_GTAO_EDGES(clamp(p, ivec2(0), r_gtao_viewport() - 1));
}

// A denoise pass at pixel p: the term blurred along the edges; `final_apply` (the last pass) blurs more and scales by R_GTAO_OCCLUSION_SCALE,
// giving the visibility the shading multiplies its ambient light by
float r_gtao_denoise(ivec2 p, bool final_apply) {
	float blur = final_apply ? R_GTAO_U(4).y : R_GTAO_U(4).y / 5.0;
	float diag_weight = 0.85 * 0.5;
	vec4 edges_c = r_gtao_unpack_edges(r_gtao_edges_at(p));
	vec4 edges_l = r_gtao_unpack_edges(r_gtao_edges_at(p + ivec2(-1, 0)));
	vec4 edges_r = r_gtao_unpack_edges(r_gtao_edges_at(p + ivec2(1, 0)));
	vec4 edges_t = r_gtao_unpack_edges(r_gtao_edges_at(p + ivec2(0, -1)));
	vec4 edges_b = r_gtao_unpack_edges(r_gtao_edges_at(p + ivec2(0, 1)));
	edges_c *= vec4(edges_l.y, edges_r.x, edges_t.w, edges_b.z);
	float leak_threshold = 2.5;
	float leak_strength = 0.5;
	float edginess = (clamp(4.0 - leak_threshold - dot(edges_c, vec4(1.0)), 0.0, 1.0) / (4.0 - leak_threshold)) * leak_strength;
	edges_c = clamp(edges_c + edginess, 0.0, 1.0);
	float weight_tl = diag_weight * (edges_c.x * edges_l.z + edges_c.z * edges_t.x);
	float weight_tr = diag_weight * (edges_c.z * edges_t.y + edges_c.y * edges_r.z);
	float weight_bl = diag_weight * (edges_c.w * edges_b.x + edges_c.x * edges_l.w);
	float weight_br = diag_weight * (edges_c.y * edges_r.w + edges_c.w * edges_b.y);
	float sum_weight = blur;
	float sum = r_gtao_term_at(p) * sum_weight;
	sum += edges_c.x * r_gtao_term_at(p + ivec2(-1, 0));
	sum += edges_c.y * r_gtao_term_at(p + ivec2(1, 0));
	sum += edges_c.z * r_gtao_term_at(p + ivec2(0, -1));
	sum += edges_c.w * r_gtao_term_at(p + ivec2(0, 1));
	sum += weight_tl * r_gtao_term_at(p + ivec2(-1, -1));
	sum += weight_tr * r_gtao_term_at(p + ivec2(1, -1));
	sum += weight_bl * r_gtao_term_at(p + ivec2(-1, 1));
	sum += weight_br * r_gtao_term_at(p + ivec2(1, 1));
	sum_weight += dot(edges_c, vec4(1.0)) + weight_tl + weight_tr + weight_bl + weight_br;
	return sum / sum_weight * (final_apply ? R_GTAO_OCCLUSION_SCALE : 1.0);
}

// The half resolution path: the visibility of the last denoise pass, made on a view half the size (depth level 1 is its depth), brought to
// pixel p of the full view. The four nearest half texels are weighted bilinearly and by how close their depth is to the pixel's own, so a
// near edge does not lend its occlusion to the far side; the small floor keeps a pixel whose four neighbours all lie elsewhere defined.
float r_gtao_upsample(ivec2 p) {
	ivec2 half_size = r_gtao_level_size(1);
	float z = r_gtao_depth_at(0, p);
	vec2 h = (vec2(p) + 0.5) * 0.5 - 0.5;
	ivec2 base = ivec2(floor(h));
	vec2 f = h - vec2(base);
	float sum = 0.0;
	float weight_sum = 0.0;
	for (int i = 0; i < 4; i++) {
		ivec2 o = ivec2(i & 1, i >> 1);
		ivec2 q = clamp(base + o, ivec2(0), half_size - 1);
		float relative = abs(r_gtao_depth_at(1, q) - z) / max(z, 1.0e-4);
		float bilinear = (o.x == 1 ? f.x : 1.0 - f.x) * (o.y == 1 ? f.y : 1.0 - f.y);
		float weight = (bilinear + 1.0e-3) * (exp(-relative * relative * R_GTAO_UPSAMPLE_SHARPNESS) + 1.0e-4);
		sum += weight * R_GTAO_TERM(q);
		weight_sum += weight;
	}
	return sum / weight_sum;
}
