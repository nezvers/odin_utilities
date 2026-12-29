// gpu_particles half resolution pass on D3D11: shaders/particle_half.glsl of the core written out in HLSL (keep the three the same, with
// ParticleHalfHidden and ParticleHalfUpsample). Spliced into particle_karl2d.hlsl and half_karl2d.hlsl at their marker line.

static const float PARTICLE_HALF_SAME = 0.03;

bool particle_half_hidden(float scene_depth, float depth) {
	return depth > scene_depth * (1.0 + PARTICLE_HALF_SAME);
}

float4 particle_half_upsample(float depth, float4 depths, float4 c00, float4 c10, float4 c01, float4 c11, float2 f) {
	float4 diff = abs(depths - depth);
	float most = max(max(diff.x, diff.y), max(diff.z, diff.w));
	if (most <= PARTICLE_HALF_SAME * depth) {
		return lerp(lerp(c00, c10, f.x), lerp(c01, c11, f.x), f.y);
	}
	float least = min(min(diff.x, diff.y), min(diff.z, diff.w));
	float4 near = step(diff, least + PARTICLE_HALF_SAME * depth);
	float4 w = float4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y) * near;
	return (c00 * w.x + c10 * w.y + c01 * w.z + c11 * w.w) / max(w.x + w.y + w.z + w.w, 1e-6);
}
