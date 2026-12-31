// The half resolution pass of a hook draw on D3D11: half.glsl written out in HLSL (keep the three the same, with `HalfHidden` and
// `HalfUpsample` of half.odin). A glue splices it into its shader at a marker line.

static const float R_HALF_SAME = 0.03;

bool r_half_hidden(float scene_depth, float depth) {
	return depth > scene_depth * (1.0 + R_HALF_SAME);
}

float4 r_half_upsample(float depth, float4 depths, float4 c00, float4 c10, float4 c01, float4 c11, float2 f) {
	float4 diff = abs(depths - depth);
	float most = max(max(diff.x, diff.y), max(diff.z, diff.w));
	if (most <= R_HALF_SAME * depth) {
		return lerp(lerp(c00, c10, f.x), lerp(c01, c11, f.x), f.y);
	}
	float least = min(min(diff.x, diff.y), min(diff.z, diff.w));
	float4 near = step(diff, least + R_HALF_SAME * depth);
	float4 w = float4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y) * near;
	return (c00 * w.x + c10 * w.y + c01 * w.z + c11 * w.w) / max(w.x + w.y + w.z + w.w, 1e-6);
}
