// rendering: ground truth ambient occlusion (XeGTAO) as full screen pixel shader passes, the HLSL twin of ambient_occlusion.glsl (the same
// arithmetic: change both; the reads the drawer defines are the same macros, R_GTAO_U, R_GTAO_DEPTH, R_GTAO_TERM, R_GTAO_EDGES).

static const float R_GTAO_PI = 3.1415926535897932384626433832795;
static const float R_GTAO_PI_HALF = 1.5707963267948966192313216916398;
static const float R_GTAO_OCCLUSION_SCALE = 1.5;
static const float R_GTAO_LEVELS = 5.0;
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
static const float R_GTAO_UPSAMPLE_SHARPNESS = 1111.0;

int2 r_gtao_viewport() {
	return int2(R_GTAO_U(4).zw + 0.5);
}

int2 r_gtao_level_size(int level) {
	return max(r_gtao_viewport() >> level, int2(1, 1));
}

float r_gtao_depth_at(int level, int2 p) {
	return R_GTAO_DEPTH(level, clamp(p, int2(0, 0), r_gtao_level_size(level) - 1));
}

float r_gtao_fast_sqrt(float x) {
	return asfloat(0x1fbd1df5 + (asint(x) >> 1));
}

float r_gtao_fast_acos(float in_x) {
	float x = abs(in_x);
	float res = -0.156583 * x + R_GTAO_PI_HALF;
	res *= r_gtao_fast_sqrt(1.0 - x);
	return (in_x >= 0.0) ? res : (R_GTAO_PI - res);
}

float3 r_gtao_view_position(float2 screen_pos, float view_depth) {
	float3 ret;
	ret.xy = (R_GTAO_U(0).zw * screen_pos + R_GTAO_U(1).xy) * view_depth;
	ret.z = -view_depth;
	return ret;
}

float4 r_gtao_edges(float center_z, float left_z, float right_z, float top_z, float bottom_z) {
	float4 edges = float4(left_z, right_z, top_z, bottom_z) - center_z;
	float slope_lr = (edges.y - edges.x) * 0.5;
	float slope_tb = (edges.w - edges.z) * 0.5;
	float4 adjusted = edges + float4(slope_lr, -slope_lr, slope_tb, -slope_tb);
	edges = min(abs(edges), abs(adjusted));
	return saturate(1.25 - edges / (center_z * 0.011));
}

float r_gtao_pack_edges(float4 edges) {
	edges = floor(saturate(edges) * 2.9 + 0.5);
	return dot(edges, float4(64.0 / 255.0, 16.0 / 255.0, 4.0 / 255.0, 1.0 / 255.0));
}

float4 r_gtao_unpack_edges(float packed_value) {
	int p = int(packed_value * 255.5);
	return saturate(float4(float((p >> 6) & 3), float((p >> 4) & 3), float((p >> 2) & 3), float(p & 3)) / 3.0);
}

float3 r_gtao_normal(float4 edges, float3 center, float3 left, float3 right, float3 top, float3 bottom) {
	float4 accepted = saturate(float4(edges.x * edges.z, edges.z * edges.y, edges.y * edges.w, edges.w * edges.x) + 0.01);
	left = normalize(left - center);
	right = normalize(right - center);
	top = normalize(top - center);
	bottom = normalize(bottom - center);
	float3 n = normalize(accepted.x * cross(top, left) + accepted.y * cross(right, top) + accepted.z * cross(bottom, right) + accepted.w * cross(left, bottom));
	return dot(n, center) > 0.0 ? -n : n;
}

int r_gtao_hilbert(int pos_x, int pos_y) {
	int index = 0;
	[unroll] for (int level = 32; level > 0; level /= 2) {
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

float2 r_gtao_noise(int2 p) {
	int index = r_gtao_hilbert(p.x & 63, p.y & 63);
	return frac(0.5 + float(index) * float2(0.75487766624669276005, 0.5698402909980532659114));
}

float r_gtao_depth_filter(float d0, float d1, float d2, float d3) {
	float max_depth = max(max(d0, d1), max(d2, d3));
	float effect_radius = 0.75 * R_GTAO_SET2.x * R_GTAO_SET2.z;
	float falloff_range = R_GTAO_SET2.y * effect_radius;
	float falloff_from = effect_radius * (1.0 - R_GTAO_SET2.y);
	float falloff_mul = -1.0 / falloff_range;
	float falloff_add = falloff_from / falloff_range + 1.0;
	float w0 = saturate((max_depth - d0) * falloff_mul + falloff_add);
	float w1 = saturate((max_depth - d1) * falloff_mul + falloff_add);
	float w2 = saturate((max_depth - d2) * falloff_mul + falloff_add);
	float w3 = saturate((max_depth - d3) * falloff_mul + falloff_add);
	return (w0 * d0 + w1 * d1 + w2 * d2 + w3 * d3) / (w0 + w1 + w2 + w3);
}

float r_gtao_prefilter(int2 p, int level) {
	int2 s = p * 2;
	return r_gtao_depth_filter(r_gtao_depth_at(level - 1, s), r_gtao_depth_at(level - 1, s + int2(1, 0)), r_gtao_depth_at(level - 1, s + int2(0, 1)),
		r_gtao_depth_at(level - 1, s + int2(1, 1)));
}

float r_gtao_depth_lod(float2 screen_pos, float lod) {
	int level = clamp(int(floor(lod + 0.5)), 0, R_GTAO_TOP_LEVEL);
	int2 size = r_gtao_level_size(level);
	return r_gtao_depth_at(level, int2(floor(screen_pos * float2(size))));
}

float2 r_gtao_main(int2 p) {
	float2 pixel_size = R_GTAO_U(0).xy;
	float2 screen_pos = (float2(p) + 0.5) * pixel_size;
	float center_z = r_gtao_depth_at(0, p);
	float left_z = r_gtao_depth_at(0, p + int2(-1, 0));
	float right_z = r_gtao_depth_at(0, p + int2(1, 0));
	float top_z = r_gtao_depth_at(0, p + int2(0, -1));
	float bottom_z = r_gtao_depth_at(0, p + int2(0, 1));
	float4 edges = r_gtao_edges(center_z, left_z, right_z, top_z, bottom_z);
	float3 normal = r_gtao_normal(edges, r_gtao_view_position(screen_pos, center_z),
		r_gtao_view_position(screen_pos + float2(-1.0, 0.0) * pixel_size, left_z), r_gtao_view_position(screen_pos + float2(1.0, 0.0) * pixel_size, right_z),
		r_gtao_view_position(screen_pos + float2(0.0, -1.0) * pixel_size, top_z), r_gtao_view_position(screen_pos + float2(0.0, 1.0) * pixel_size, bottom_z));
	float2 noise = r_gtao_noise(p);

	float view_z = center_z * 0.99999;
	float3 center = r_gtao_view_position(screen_pos, view_z);
	float3 view_vec = normalize(-center);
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
	float visibility = saturate((10.0 - screen_radius) / 100.0) * 0.5;
	float min_s = 1.3 / screen_radius;

	[loop] for (float slice = 0.0; slice < slice_count; slice += 1.0) {
		float phi = (slice + noise.x) / slice_count * R_GTAO_PI;
		float cos_phi = cos(phi);
		float sin_phi = sin(phi);
		float2 omega = float2(cos_phi, -sin_phi) * screen_radius;
		float3 direction = float3(cos_phi, sin_phi, 0.0);
		float3 ortho_direction = direction - dot(direction, view_vec) * view_vec;
		float3 axis = normalize(cross(ortho_direction, view_vec));
		float3 projected_normal = normal - axis * dot(normal, axis);
		float sign_norm = sign(dot(ortho_direction, projected_normal));
		float projected_length = length(projected_normal);
		float cos_norm = saturate(dot(projected_normal, view_vec) / projected_length);
		float n = sign_norm * r_gtao_fast_acos(cos_norm);
		float low_cos0 = cos(n + R_GTAO_PI_HALF);
		float low_cos1 = cos(n - R_GTAO_PI_HALF);
		float horizon_cos0 = low_cos0;
		float horizon_cos1 = low_cos1;
		[loop] for (float step_index = 0.0; step_index < steps_per_slice; step_index += 1.0) {
			float step_noise = frac(noise.y + (slice + step_index * steps_per_slice) * 0.6180339887498948482);
			float s = (step_index + step_noise) / steps_per_slice;
			s = pow(max(0.0, s), sample_power) + min_s;
			float2 offset = s * omega;
			float lod = clamp(log2(length(offset)) - R_GTAO_SET3.z, 0.0, R_GTAO_LEVELS);
			offset = floor(offset + 0.5) * pixel_size;
			float2 pos0 = screen_pos + offset;
			float2 pos1 = screen_pos - offset;
			float3 delta0 = r_gtao_view_position(pos0, r_gtao_depth_lod(pos0, lod)) - center;
			float3 delta1 = r_gtao_view_position(pos1, r_gtao_depth_lod(pos1, lod)) - center;
			float3 horizon0 = delta0 / length(delta0);
			float3 horizon1 = delta1 / length(delta1);
			float weight0 = saturate(length(float3(delta0.xy, delta0.z * (1.0 + thin))) * falloff_mul + falloff_add);
			float weight1 = saturate(length(float3(delta1.xy, delta1.z * (1.0 + thin))) * falloff_mul + falloff_add);
			horizon_cos0 = max(horizon_cos0, lerp(low_cos0, dot(horizon0, view_vec), weight0));
			horizon_cos1 = max(horizon_cos1, lerp(low_cos1, dot(horizon1, view_vec), weight1));
		}
		projected_length = lerp(projected_length, 1.0, 0.05);
		float h0 = -r_gtao_fast_acos(horizon_cos1);
		float h1 = r_gtao_fast_acos(horizon_cos0);
		float arc0 = (cos_norm + 2.0 * h0 * sin(n) - cos(2.0 * h0 - n)) * 0.25;
		float arc1 = (cos_norm + 2.0 * h1 * sin(n) - cos(2.0 * h1 - n)) * 0.25;
		visibility += projected_length * (arc0 + arc1);
	}
	visibility /= slice_count;
	visibility = max(0.03, pow(max(0.0, visibility), R_GTAO_SET2.w));
	return float2(saturate(visibility / R_GTAO_OCCLUSION_SCALE), r_gtao_pack_edges(edges));
}

float r_gtao_term_at(int2 p) {
	return R_GTAO_TERM(clamp(p, int2(0, 0), r_gtao_viewport() - 1));
}

float r_gtao_edges_at(int2 p) {
	return R_GTAO_EDGES(clamp(p, int2(0, 0), r_gtao_viewport() - 1));
}

float r_gtao_denoise(int2 p, bool final_apply) {
	float blur = final_apply ? R_GTAO_U(4).y : R_GTAO_U(4).y / 5.0;
	float diag_weight = 0.85 * 0.5;
	float4 edges_c = r_gtao_unpack_edges(r_gtao_edges_at(p));
	float4 edges_l = r_gtao_unpack_edges(r_gtao_edges_at(p + int2(-1, 0)));
	float4 edges_r = r_gtao_unpack_edges(r_gtao_edges_at(p + int2(1, 0)));
	float4 edges_t = r_gtao_unpack_edges(r_gtao_edges_at(p + int2(0, -1)));
	float4 edges_b = r_gtao_unpack_edges(r_gtao_edges_at(p + int2(0, 1)));
	edges_c *= float4(edges_l.y, edges_r.x, edges_t.w, edges_b.z);
	float leak_threshold = 2.5;
	float leak_strength = 0.5;
	float edginess = (saturate(4.0 - leak_threshold - dot(edges_c, float4(1.0, 1.0, 1.0, 1.0))) / (4.0 - leak_threshold)) * leak_strength;
	edges_c = saturate(edges_c + edginess);
	float weight_tl = diag_weight * (edges_c.x * edges_l.z + edges_c.z * edges_t.x);
	float weight_tr = diag_weight * (edges_c.z * edges_t.y + edges_c.y * edges_r.z);
	float weight_bl = diag_weight * (edges_c.w * edges_b.x + edges_c.x * edges_l.w);
	float weight_br = diag_weight * (edges_c.y * edges_r.w + edges_c.w * edges_b.y);
	float sum_weight = blur;
	float sum = r_gtao_term_at(p) * sum_weight;
	sum += edges_c.x * r_gtao_term_at(p + int2(-1, 0));
	sum += edges_c.y * r_gtao_term_at(p + int2(1, 0));
	sum += edges_c.z * r_gtao_term_at(p + int2(0, -1));
	sum += edges_c.w * r_gtao_term_at(p + int2(0, 1));
	sum += weight_tl * r_gtao_term_at(p + int2(-1, -1));
	sum += weight_tr * r_gtao_term_at(p + int2(1, -1));
	sum += weight_bl * r_gtao_term_at(p + int2(-1, 1));
	sum += weight_br * r_gtao_term_at(p + int2(1, 1));
	sum_weight += dot(edges_c, float4(1.0, 1.0, 1.0, 1.0)) + weight_tl + weight_tr + weight_bl + weight_br;
	return sum / sum_weight * (final_apply ? R_GTAO_OCCLUSION_SCALE : 1.0);
}

// The half resolution path: the visibility of the last denoise pass, made on a view half the size (depth level 1 is its depth), brought to
// pixel p of the full view. The four nearest half texels are weighted bilinearly and by how close their depth is to the pixel's own, so a
// near edge does not lend its occlusion to the far side; the small floor keeps a pixel whose four neighbours all lie elsewhere defined.
float r_gtao_upsample(int2 p) {
	int2 half_size = r_gtao_level_size(1);
	float z = r_gtao_depth_at(0, p);
	float2 h = (float2(p) + 0.5) * 0.5 - 0.5;
	int2 base = int2(floor(h));
	float2 f = h - float2(base);
	float sum = 0.0;
	float weight_sum = 0.0;
	for (int i = 0; i < 4; i++) {
		int2 o = int2(i & 1, i >> 1);
		int2 q = clamp(base + o, int2(0, 0), half_size - 1);
		float relative = abs(r_gtao_depth_at(1, q) - z) / max(z, 1.0e-4);
		float bilinear = (o.x == 1 ? f.x : 1.0 - f.x) * (o.y == 1 ? f.y : 1.0 - f.y);
		float weight = (bilinear + 1.0e-3) * (exp(-relative * relative * R_GTAO_UPSAMPLE_SHARPNESS) + 1.0e-4);
		sum += weight * R_GTAO_TERM(q);
		weight_sum += weight;
	}
	return sum / weight_sum;
}
