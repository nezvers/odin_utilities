// gpu_particles: soft particles (GLSL 3.30 / ES 3.00), shared by the glues. `ParticleDepthPack`, `ParticleDepthUnpack` and
// `ParticleSoftFade` in gpu_particles.odin are the same line by line, and the HLSL of glue_karl2d too: change all of them together.
//
// The opaque scene is drawn a second time into an RGBA8 render target with a depth shader that writes its depth along the view direction
// (clip w), divided by `far`, as 24 bits in rgb: a plain colour target reads the same on GL, WebGL and D3D11, where a depth buffer cannot
// be read everywhere (the Karl2D layer has none to hand out). Cleared white it is `far`, nothing in front.

vec3 particle_depth_pack(float depth, float far) {
	float v = floor(clamp(depth / far, 0.0, 1.0) * 16777215.0);
	float r = floor(v / 65536.0);
	float g = floor((v - r * 65536.0) / 256.0);
	float b = v - r * 65536.0 - g * 256.0;
	return vec3(r, g, b) / 255.0;
}

float particle_depth_unpack(vec3 texel, float far) {
	vec3 bytes = floor(texel * 255.0 + 0.5);
	return (bytes.r * 65536.0 + bytes.g * 256.0 + bytes.b) / 16777215.0 * far;
}

// How much of a fragment at view depth `depth` stays where the scene is at `scene_depth`: 0 at the surface, 1 from `softness` in front of it
float particle_soft_fade(float scene_depth, float depth, float softness) {
	if (softness <= 0.0) {
		return 1.0;
	}
	return smoothstep(0.0, softness, scene_depth - depth);
}
