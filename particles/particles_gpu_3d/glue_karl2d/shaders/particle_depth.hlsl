// gpu_particles soft particles on D3D11: shaders/particle_depth.glsl of the core written out in HLSL (keep the three the same, with
// ParticleDepthPack, ParticleDepthUnpack, ParticleSceneDepth, ParticleLinear, ParticleLight, ParticleSoftFade, ParticleSoftReach and ParticleSoftPush). Spliced into particle_karl2d.hlsl and depth_karl2d.hlsl at their marker line.

float3 particle_depth_pack(float depth, float far) {
	float v = floor(clamp(depth / far, 0, 1) * 16777215.0);
	float r = floor(v / 65536.0);
	float g = floor((v - r * 65536.0) / 256.0);
	float b = v - r * 65536.0 - g * 256.0;
	return float3(r, g, b) / 255.0;
}

float particle_depth_unpack(float3 texel, float far) {
	float3 bytes = floor(texel * 255.0 + 0.5);
	return (bytes.r * 65536.0 + bytes.g * 256.0 + bytes.b) / 16777215.0 * far;
}

float particle_soft_fade(float scene_depth, float depth, float reach, float softness) {
	if (softness <= 0) {
		return 1;
	}
	float t = saturate((scene_depth - (depth - reach)) / (softness + 2.0 * reach));
	return t * t * (3.0 - 2.0 * t);
}

float particle_soft_reach(float size, float thickness, float2 corner) {
	return thickness * 0.5 * size * sqrt(max(1.0 - dot(corner, corner), 0.0));
}

float particle_soft_push(float w, float radius) {
	return max(w - radius, 0.5 * w) / max(w, 1e-6);
}

float particle_scene_depth(float4 texel, float form, float far) {
	if (form > 2.5) {
		return texel.r > 0 ? texel.r : 1.0e9;
	}
	if (form > 1.5) {
		return texel.r * far;
	}
	return particle_depth_unpack(texel.rgb, far);
}

float3 particle_linear(float3 c) {
	return lerp(c / 12.92, pow((c + 0.055) / 1.055, 2.4), step(0.04045, c));
}

float3 particle_light(float3 c, float mode, float3 light, float additive) {
	if (mode < 0.5) {
		return c;
	}
	float3 lin = particle_linear(c);
	return mode > 1.5 ? lin * lerp(light, float3(1, 1, 1), additive) : lin;
}
