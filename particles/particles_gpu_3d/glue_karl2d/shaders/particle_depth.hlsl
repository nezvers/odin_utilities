// gpu_particles soft particles on D3D11: shaders/particle_depth.glsl of the core written out in HLSL (keep the three the same, with
// ParticleDepthPack, ParticleDepthUnpack and ParticleSoftFade). Spliced into particle_karl2d.hlsl and depth_karl2d.hlsl at their marker line.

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

float particle_soft_fade(float scene_depth, float depth, float softness) {
	if (softness <= 0) {
		return 1;
	}
	return smoothstep(0, softness, scene_depth - depth);
}
