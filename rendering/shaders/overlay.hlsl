// rendering/shaders: lines and points drawn over a 3D scene, the D3D11 twin of overlay.glsl (same arithmetic: change both; read the head of
// that file). The window y of D3D grows downwards, so the screen positions of A and B are taken in that sense, as SV_Position gives them.

static const float R_OVERLAY_AA_PAD = 1.5;
static const float R_OVERLAY_NEAR = 1e-3;

float4 r_overlay_vertex(int corner, float4 a, float4 b, float unit, float4x4 view_proj, float4x4 view, float proj11, float4 viewport,
		out float4 local_w, out float view_z, out float4 screen_ab) {
	bool is_b = corner == 1 || corner == 2 || corner == 4;
	float side = (corner == 2 || corner == 4 || corner == 5) ? 1.0 : -1.0;
	bool is_point = b.w > 0.5;
	float3 pa = a.xyz;
	float3 pb = is_point ? a.xyz : b.xyz;
	float za = -mul(view, float4(pa, 1.0)).z;
	float zb = -mul(view, float4(pb, 1.0)).z;
	float2 local_px = float2(0.0, 0.0);
	float half_px = 0.5;
	local_w = float4(0.0, 0.0, 0.5, 1.0);
	view_z = za;
	screen_ab = float4(0.0, 0.0, 0.0, 0.0);
	if (za < R_OVERLAY_NEAR && zb < R_OVERLAY_NEAR) {
		return float4(2.0, 2.0, 2.0, 1.0);
	}
	if (za < R_OVERLAY_NEAR) {
		pa = lerp(pa, pb, (R_OVERLAY_NEAR - za) / (zb - za));
		za = R_OVERLAY_NEAR;
	} else if (zb < R_OVERLAY_NEAR) {
		pb = lerp(pb, pa, (R_OVERLAY_NEAR - zb) / (za - zb));
		zb = R_OVERLAY_NEAR;
	}
	float4 clip_a = mul(view_proj, float4(pa, 1.0));
	float4 clip_b = mul(view_proj, float4(pb, 1.0));
	bool end_b = is_b && !is_point;
	float4 clip_end = end_b ? clip_b : clip_a;
	view_z = end_b ? zb : za;
	float2 na = clip_a.xy / clip_a.w;
	float2 nb = clip_b.xy / clip_b.w;
	float2 sa = float2(na.x * 0.5 + 0.5, 0.5 - na.y * 0.5) * viewport.xy;
	float2 sb = float2(nb.x * 0.5 + 0.5, 0.5 - nb.y * 0.5) * viewport.xy;
	screen_ab = float4(sa, sb);
	half_px = unit < 0.5 ? a.w * 0.5 : a.w * 0.5 * viewport.y * proj11 / (2.0 * view_z);
	half_px = max(half_px, 0.5);
	float quad_half = half_px + R_OVERLAY_AA_PAD;
	float2 offset_px;
	if (is_point) {
		offset_px = float2(is_b ? 1.0 : -1.0, side) * quad_half;
		local_px = offset_px;
	} else {
		float2 along = sb - sa;
		float length_px = length(along);
		float2 direction = length_px > 1e-6 ? along / length_px : float2(1.0, 0.0);
		offset_px = float2(-direction.y, direction.x) * (side * quad_half);
		local_px = float2(0.0, side * quad_half);
	}
	// the offset was taken in window pixels (y down): back to clip space, where y is up
	float4 clip = clip_end;
	clip.xy += float2(offset_px.x, -offset_px.y) * (2.0 * viewport.zw) * clip_end.w;
	// times w, divided in the fragment: the distances go linearly across the screen (no noperspective in GLSL ES 3.00); interpolated with
	// the perspective they slid up to two pixels off the axis of a line whose ends lie at very different depths
	local_w = float4(local_px * clip.w, half_px * clip.w, clip.w);
	return clip;
}

float4 r_overlay_fragment(float2 frag, float4 local_w, float view_z, float4 screen_ab, float4 color, float mode, bool is_point, float scene_z) {
	float2 local_px = local_w.xy / local_w.w;
	float half_px = local_w.z / local_w.w;
	float disc = length(local_px);
	float aa_disc = fwidth(disc);
	float aa_line = fwidth(local_px.y);
	float d = is_point ? disc : abs(local_px.y);
	float aa = is_point ? aa_disc : aa_line;
	float coverage = 1.0 - smoothstep(half_px - aa, half_px + aa, d);
	float2 line_vector = screen_ab.zw - screen_ab.xy;
	float2 line_direction = line_vector / max(length(line_vector), 1e-6);
	float along_px = dot(frag - screen_ab.xy, line_direction);
	float dash_aa = fwidth(along_px);
	float bias = 0.001 + 2.0 * fwidth(view_z);
	float scene = scene_z > 0.0 ? scene_z : 1e9;
	bool occluded = view_z > scene + bias;
	float4 c = color;
	if (occluded) {
		if (mode < 0.5) {
			c = float4(0.0, 0.0, 0.0, 0.0);
		} else if (mode < 1.5 || is_point) {
			c *= 0.25;
		} else {
			float phase = along_px - 16.0 * floor(along_px / 16.0);
			float dash = abs(phase - 4.0) - 4.0;
			c *= 1.0 - smoothstep(-dash_aa, dash_aa, dash);
		}
	}
	return c * coverage;
}
