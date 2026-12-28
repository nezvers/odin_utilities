// rendering/shaders: lines and points drawn over a 3D scene (debug overlays), the arithmetic of overlays/line.glsl and overlays/point.glsl of the
// official Box3D samples. overlay.hlsl is the same twice: change both. A glue wraps it: its vertex shader reads one instance (`a`: the world
// point A and the thickness or size, `b`: the world point B and 1 for a point, `color` premultiplied, `flags`: x the unit, 0 pixels or 1 world
// units, y the occlusion, 0 hide, 1 dim, 2 dashed) and a corner 0..5 of the quad, its fragment shader fetches the linear view depth of the scene
// at its pixel (the prepass of the ambient occlusion; 0 or less is the sky) and blends the answer premultiplied, without a depth test.
//
// Corners: 0 A-, 1 B-, 2 B+, 3 A-, 4 B+, 5 A+ (two triangles); a point takes them as the corners of a square around it. The quad is wider than
// the line by R_OVERLAY_AA_PAD pixels, so the smooth edge has room inside it. A line with an end behind the eye is cut at R_OVERLAY_NEAR first
// (the official samples skip that: their lines rarely reach behind the camera, ours do). The drawer defines R_OVERLAY_VERTEX or R_OVERLAY_FRAGMENT
// before this text: fwidth does not compile in a vertex stage, even in a function that is not called.

const float R_OVERLAY_AA_PAD = 1.5;
const float R_OVERLAY_NEAR = 1e-3;

#ifdef R_OVERLAY_VERTEX

// The clip position of a corner, and what the fragment needs: `local_w` (xy the local position in pixels, for a line y the signed distance from
// its axis, for a point the offset from its centre; z the half width in pixels; all three times w, which is in w), the positive view depth and
// the screen positions of A and B in pixels
vec4 r_overlay_vertex(int corner, vec4 a, vec4 b, float unit, mat4 view_proj, mat4 view, float proj11, vec4 viewport,
		out vec4 local_w, out float view_z, out vec4 screen_ab) {
	bool is_b = corner == 1 || corner == 2 || corner == 4;
	float side = (corner == 2 || corner == 4 || corner == 5) ? 1.0 : -1.0;
	bool is_point = b.w > 0.5;
	vec3 pa = a.xyz;
	vec3 pb = is_point ? a.xyz : b.xyz;
	float za = -(view * vec4(pa, 1.0)).z;
	float zb = -(view * vec4(pb, 1.0)).z;
	vec2 local_px = vec2(0.0);
	float half_px = 0.5;
	local_w = vec4(0.0, 0.0, 0.5, 1.0);
	view_z = za;
	screen_ab = vec4(0.0);
	if (za < R_OVERLAY_NEAR && zb < R_OVERLAY_NEAR) {
		return vec4(2.0, 2.0, 2.0, 1.0);
	}
	if (za < R_OVERLAY_NEAR) {
		pa = mix(pa, pb, (R_OVERLAY_NEAR - za) / (zb - za));
		za = R_OVERLAY_NEAR;
	} else if (zb < R_OVERLAY_NEAR) {
		pb = mix(pb, pa, (R_OVERLAY_NEAR - zb) / (za - zb));
		zb = R_OVERLAY_NEAR;
	}
	vec4 clip_a = view_proj * vec4(pa, 1.0);
	vec4 clip_b = view_proj * vec4(pb, 1.0);
	bool end_b = is_b && !is_point;
	vec4 clip_end = end_b ? clip_b : clip_a;
	view_z = end_b ? zb : za;
	vec2 sa = (clip_a.xy / clip_a.w * 0.5 + 0.5) * viewport.xy;
	vec2 sb = (clip_b.xy / clip_b.w * 0.5 + 0.5) * viewport.xy;
	screen_ab = vec4(sa, sb);
	// world units: pixels per unit at this end's depth, so a long line tapers with the distance
	half_px = unit < 0.5 ? a.w * 0.5 : a.w * 0.5 * viewport.y * proj11 / (2.0 * view_z);
	half_px = max(half_px, 0.5);
	float quad_half = half_px + R_OVERLAY_AA_PAD;
	vec2 offset_px;
	if (is_point) {
		offset_px = vec2(is_b ? 1.0 : -1.0, side) * quad_half;
		local_px = offset_px;
	} else {
		vec2 along = sb - sa;
		float length_px = length(along);
		vec2 direction = length_px > 1e-6 ? along / length_px : vec2(1.0, 0.0);
		offset_px = vec2(-direction.y, direction.x) * (side * quad_half);
		local_px = vec2(0.0, side * quad_half);
	}
	vec4 clip = clip_end;
	clip.xy += offset_px * (2.0 * viewport.zw) * clip_end.w;
	// times w, divided in the fragment: the distances go linearly across the screen (no noperspective in GLSL ES 3.00); interpolated with
	// the perspective they slid up to two pixels off the axis of a line whose ends lie at very different depths
	local_w = vec4(local_px * clip.w, half_px * clip.w, clip.w);
	return clip;
}

#endif

#ifdef R_OVERLAY_FRAGMENT

// The premultiplied colour of a fragment at `frag` (window pixels, as the vertex shader's screen positions): the coverage of the line or the
// disc, then hidden, dimmed to a quarter or dashed (8 pixels on, 8 off; a point dims) where the scene at that pixel is nearer than the overlay
vec4 r_overlay_fragment(vec2 frag, vec4 local_w, float view_z, vec4 screen_ab, vec4 color, float mode, bool is_point, float scene_z) {
	vec2 local_px = local_w.xy / local_w.w;
	float half_px = local_w.z / local_w.w;
	// every derivative before a branch: they are undefined in control flow that differs between the pixels of a quad
	float disc = length(local_px);
	float aa_disc = fwidth(disc);
	float aa_line = fwidth(local_px.y);
	float d = is_point ? disc : abs(local_px.y);
	float aa = is_point ? aa_disc : aa_line;
	float coverage = 1.0 - smoothstep(half_px - aa, half_px + aa, d);
	vec2 line_vector = screen_ab.zw - screen_ab.xy;
	vec2 line_direction = line_vector / max(length(line_vector), 1e-6);
	float along_px = dot(frag - screen_ab.xy, line_direction);
	float dash_aa = fwidth(along_px);
	// slope scaled, as a shadow bias: a line lying on a surface seen at a grazing angle stays whole
	float bias = 0.001 + 2.0 * fwidth(view_z);
	float scene = scene_z > 0.0 ? scene_z : 1e9;
	bool occluded = view_z > scene + bias;
	vec4 c = color;
	if (occluded) {
		if (mode < 0.5) {
			c = vec4(0.0);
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

#endif
