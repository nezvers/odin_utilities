// rendering/shaders: the outline of a highlighted object, the D3D11 twin of highlight.glsl (same arithmetic: change both; read the head of
// that file). The drawer defines R_HIGHLIGHT_SELECTED(p) for an int2 pixel.

static const float R_HIGHLIGHT_SKY = 1e8;

bool r_highlight_in(int2 p) {
	float s = R_HIGHLIGHT_SELECTED(p);
	return s > 0.0 && s < R_HIGHLIGHT_SKY;
}

float4 r_highlight_outline(int2 px, int2 size, float thickness_px, float4 color) {
	if (r_highlight_in(px)) {
		return float4(0.0, 0.0, 0.0, 0.0);
	}
	int radius = clamp(int(thickness_px + 0.5), 1, 4);
	[loop]
	for (int r = 1; r <= 4; ++r) {
		if (r > radius) {
			break;
		}
		[loop]
		for (int i = 0; i < 4; ++i) {
			int2 offset = i == 0 ? int2(r, 0) : (i == 1 ? int2(-r, 0) : (i == 2 ? int2(0, r) : int2(0, -r)));
			int2 q = px + offset;
			if (q.x < 0 || q.y < 0 || q.x >= size.x || q.y >= size.y) {
				continue;
			}
			if (r_highlight_in(q)) {
				return color;
			}
		}
	}
	return float4(0.0, 0.0, 0.0, 0.0);
}
