// rendering/shaders: the outline of a highlighted object (a selection), the ring search of post/highlight_outline.glsl of the official Box3D
// samples. highlight.hlsl is the same twice: change both. The official renderer rasterizes a mask of the highlighted shapes with the depth
// test off (the full projection, so the ring follows only their outer contour, never what lies in front of them); here the drawer draws the
// highlighted shapes alone into a linear view depth target with its depth only shaders (no shader of its own per shape), and a pixel is in
// the mask where that depth is set.
//
// The drawer defines R_HIGHLIGHT_SELECTED(p): the linear view depth of the highlighted shapes at pixel p (ivec2), nothing as 0 or less or as
// R_HIGHLIGHT_SKY and more. A full screen pass calls r_highlight_outline and blends the answer premultiplied over the picture.

const float R_HIGHLIGHT_SKY = 1e8;

// In the mask: a highlighted shape covers the pixel
bool r_highlight_in(ivec2 p) {
	float s = R_HIGHLIGHT_SELECTED(p);
	return s > 0.0 && s < R_HIGHLIGHT_SKY;
}

// `color` (premultiplied) on a pixel outside the mask with a mask pixel within `thickness_px` (1 to 4) straight up, down, left or right
// of it, as the official samples ring a selection; else nothing
vec4 r_highlight_outline(ivec2 px, ivec2 size, float thickness_px, vec4 color) {
	if (r_highlight_in(px)) {
		return vec4(0.0);
	}
	int radius = clamp(int(thickness_px + 0.5), 1, 4);
	for (int r = 1; r <= 4; ++r) {
		if (r > radius) {
			break;
		}
		for (int i = 0; i < 4; ++i) {
			ivec2 offset = i == 0 ? ivec2(r, 0) : (i == 1 ? ivec2(-r, 0) : (i == 2 ? ivec2(0, r) : ivec2(0, -r)));
			ivec2 q = px + offset;
			if (q.x < 0 || q.y < 0 || q.x >= size.x || q.y >= size.y) {
				continue;
			}
			if (r_highlight_in(q)) {
				return color;
			}
		}
	}
	return vec4(0.0);
}
