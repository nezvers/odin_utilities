// gpu_particles: soft particles (GLSL 3.30 / ES 3.00), shared by the glues. `ParticleDepthPack`, `ParticleDepthUnpack` and
// `ParticleSceneDepth`, `ParticleLinear`, `ParticleLight`, `ParticleSoftFade`, `ParticleSoftReach`, `ParticleSoftPush` in gpu_particles.odin are the same line by line, and the HLSL of glue_karl2d too: change all of them together.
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

// How much of a fragment at view depth `depth` stays where the scene is at `scene_depth`. The sprite stands for a puff that reaches `reach`
// in front of and behind its quad along this pixel's ray (`particle_soft_reach`), so the soft edge starts at the puff's near face and is
// `softness + 2 * reach` long: 0 when the scene is at the near face, 1 when it is `softness` behind the far face. A reach of 0 is the flat
// card (0 at the quad, 1 from `softness` in front of it); a softness of 0 is off.
float particle_soft_fade(float scene_depth, float depth, float reach, float softness) {
	if (softness <= 0.0) {
		return 1.0;
	}
	float t = clamp((scene_depth - (depth - reach)) / (softness + 2.0 * reach), 0.0, 1.0);
	return t * t * (3.0 - 2.0 * t);
}

// Half the depth of the puff along the ray through quad corner position `corner` (-1..1): a ball of `thickness` times the sprite's half
// size, so its chord shrinks to 0 at the quad's inscribed circle
float particle_soft_reach(float size, float thickness, vec2 corner) {
	return thickness * 0.5 * size * sqrt(max(1.0 - dot(corner, corner), 0.0));
}

// The factor a vertex at view depth `w` is moved toward the eye by (along its own ray, so the picture of the quad stays the same) to put the
// quad at the near face of a puff of radius `radius`: the depth test then cuts where the fade is 0, not through the middle of the puff
// (at most half way to the eye, for a camera inside a puff)
float particle_soft_push(float w, float radius) {
	return max(w - radius, 0.5 * w) / max(w, 1e-6);
}

// The scene's depth at a fragment from a texel of the depth texture, by its form: 1 packed in 24 bits of rgb as a share of `far`, 2 r as a
// share of `far` (a float texture), 3 r is the view depth itself (the linear depth of rendering's scene drawers, `SceneHookView.depth`),
// where 0 or less is the sky (the Karl2D drawer's prepass clears to 0, raylib's to the sky depth 1e9, which passes as it is)
float particle_scene_depth(vec4 texel, float form, float far) {
	if (form > 2.5) {
		return texel.r > 0.0 ? texel.r : 1.0e9;
	}
	if (form > 1.5) {
		return texel.r * far;
	}
	return particle_depth_unpack(texel.rgb, far);
}

// A display colour (sRGB) as linear light, for a float target that is tone mapped after the draw (rendering's scene drawers)
vec3 particle_linear(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

// The colour a fragment writes before its alpha: `mode` 0 the display colour as it is, 1 as linear light, 2 linear and lit by `light`
// (render_scene.FrameDiffuseLight: the sun and the sky on a puff), the particle's additive share left as emitted light
vec3 particle_light(vec3 c, float mode, vec3 light, float additive) {
	if (mode < 0.5) {
		return c;
	}
	vec3 lin = particle_linear(c);
	return mode > 1.5 ? lin * mix(light, vec3(1.0), additive) : lin;
}
