// rendering/shaders: labels in the world, the arithmetic of overlays/world_text.glsl of the official Box3D samples. world_text.hlsl is the same
// twice: change both. A glue wraps it: its vertex shader reads one glyph (`projected.TextGlyph`: `anchor` the label's world point, `rect` the pen
// offset and size in pixels with y down, `uv` the atlas window, `color` straight alpha) and a corner 0..5 of a quad, its fragment shader samples
// the atlas of `projected.TextAtlasBake` (red coverage, green distance; filtered) and blends the answer premultiplied, without a depth test:
// labels are meant to be read, so they draw over whatever the scene put in front of them.
//
// Corners as point.glsl: 0 (-,-), 1 (+,-), 2 (+,+), 3 (-,-), 4 (+,+), 5 (-,+). The anchor is projected and snapped to a whole pixel, so every glyph
// of a label shares one pixel phase and covers its atlas cell one texel to one pixel. The pen runs y down, the screen's y goes up unless the target
// is stored flipped (a GL render texture may be): the sign comes from projecting a point a little above the anchor along the camera's up.
// The drawer defines R_TEXT_VERTEX or R_TEXT_FRAGMENT before this text.

// The bake of projected/world_text.odin: TEXT_SDF_ON_EDGE / 255 on the outline, TEXT_SDF_ON_EDGE / TEXT_SDF_PADDING / 255 per pixel, halo of
// TEXT_HALO_PIXELS; the halo colour and its strength at the glyph edge are the official samples'
const float R_TEXT_ON_EDGE = 128.0 / 255.0;
const float R_TEXT_PER_PIXEL = 32.0 / 255.0;
const float R_TEXT_HALO_PIXELS = 2.0;
const vec4 R_TEXT_HALO = vec4(0.2, 0.2, 0.2, 0.2);

#ifdef R_TEXT_VERTEX

// The clip position of a corner and its atlas coordinate; `viewport` is the target's size in pixels (xy) and its inverse (zw)
vec4 r_text_vertex(int corner, vec4 anchor, vec4 rect, vec4 uv, mat4 view_proj, mat4 view, vec4 viewport, out vec2 uv_out) {
	vec2 c = vec2((corner == 1 || corner == 2 || corner == 4) ? 1.0 : 0.0, (corner == 2 || corner == 4 || corner == 5) ? 1.0 : 0.0);
	uv_out = mix(uv.xy, uv.zw, c);
	vec4 clip = view_proj * vec4(anchor.xyz, 1.0);
	if (clip.w <= 1e-4) {
		return vec4(0.0, 0.0, -2.0, 1.0);           // behind the eye: outside every clip volume
	}
	vec3 up = vec3(view[0][1], view[1][1], view[2][1]);
	vec4 clip_up = view_proj * vec4(anchor.xyz + up * (0.01 * clip.w), 1.0);
	float flip = (clip_up.y / clip_up.w >= clip.y / clip.w) ? 1.0 : -1.0;
	vec2 anchor_px = floor((clip.xy / clip.w * 0.5 + 0.5) * viewport.xy + 0.5);
	vec2 pen = rect.xy + c * rect.zw;
	vec2 position_px = anchor_px + vec2(pen.x, -pen.y * flip);
	// back through the divide the rasterizer is about to do, so the snapped pixel survives and depth and clipping stay as projected
	return vec4((position_px * viewport.zw * 2.0 - 1.0) * clip.w, clip.z, clip.w);
}

#endif

#ifdef R_TEXT_FRAGMENT

// `tap` the atlas at the fragment (red coverage, green distance), `color` the glyph's (straight alpha); the answer is premultiplied
vec4 r_text_fragment(vec2 tap, vec4 color) {
	float d = tap.y - R_TEXT_ON_EDGE;
	// the body is the bake's own coverage, one texel to one pixel; the halo fades outward from the edge, so it leaves the counter of an o mostly clear
	float glyph = tap.x * color.a;
	float halo = (1.0 - smoothstep(0.0, R_TEXT_HALO_PIXELS * R_TEXT_PER_PIXEL, -d)) * R_TEXT_HALO.a;
	return vec4(color.rgb * glyph + R_TEXT_HALO.rgb * halo * (1.0 - glyph), glyph + halo * (1.0 - glyph));
}

#endif
