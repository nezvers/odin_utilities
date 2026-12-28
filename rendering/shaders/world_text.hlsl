// rendering/shaders: labels in the world for HLSL, the twin of world_text.glsl (same arithmetic: change both; read the head of that file).
// Matrices act on column vectors (mul(m, v)), so the camera's up is row 1 of `view`.

static const float R_TEXT_ON_EDGE = 128.0 / 255.0;
static const float R_TEXT_PER_PIXEL = 32.0 / 255.0;
static const float R_TEXT_HALO_PIXELS = 2.0;
static const float4 R_TEXT_HALO = float4(0.2, 0.2, 0.2, 0.2);

float4 r_text_vertex(int corner, float4 anchor, float4 rect, float4 uv, float4x4 view_proj, float4x4 view, float4 viewport, out float2 uv_out) {
	float2 c = float2((corner == 1 || corner == 2 || corner == 4) ? 1.0 : 0.0, (corner == 2 || corner == 4 || corner == 5) ? 1.0 : 0.0);
	uv_out = lerp(uv.xy, uv.zw, c);
	float4 clip = mul(view_proj, float4(anchor.xyz, 1.0));
	if (clip.w <= 1e-4) {
		return float4(0.0, 0.0, -2.0, 1.0);
	}
	float3 up = view[1].xyz;
	float4 clip_up = mul(view_proj, float4(anchor.xyz + up * (0.01 * clip.w), 1.0));
	float flip = (clip_up.y / clip_up.w >= clip.y / clip.w) ? 1.0 : -1.0;
	float2 anchor_px = floor((clip.xy / clip.w * 0.5 + 0.5) * viewport.xy + 0.5);
	float2 pen = rect.xy + c * rect.zw;
	float2 position_px = anchor_px + float2(pen.x, -pen.y * flip);
	return float4((position_px * viewport.zw * 2.0 - 1.0) * clip.w, clip.z, clip.w);
}

float4 r_text_fragment(float2 tap, float4 color) {
	float d = tap.y - R_TEXT_ON_EDGE;
	float glyph = tap.x * color.a;
	float halo = (1.0 - smoothstep(0.0, R_TEXT_HALO_PIXELS * R_TEXT_PER_PIXEL, -d)) * R_TEXT_HALO.a;
	return float4(color.rgb * glyph + R_TEXT_HALO.rgb * halo * (1.0 - glyph), glyph + halo * (1.0 - glyph));
}
