// gpu_particles: the half resolution pass (GLSL 3.30 / ES 3.00), shared by the glues. `ParticleHalfHidden` and `ParticleHalfUpsample` in
// gpu_particles.odin and glue_karl2d/shaders/particle_half.hlsl are the same line by line: change all of them together.
//
// Big blended sprites cost their area in fill, so they may be drawn into a target of half the width and height (a quarter of the pixels)
// and laid over the picture afterwards. The half target is cleared to 0 and blended premultiplied as the picture is, so its alpha is the
// share that covers what is behind (1 - transmittance) and the composite is one more premultiplied blend. There is no depth buffer of the
// scene at half size: the particle shader compares with the nearest depth of each 2 x 2 block of the scene (a particle behind an edge is
// hidden in the whole block), and the composite mixes the four half pixels around a pixel bilinearly, at an edge only those of the
// surface nearest to the pixel's depth (nearest depth upsampling: the smoke behind a crate does not bleed onto the crate).

// depths within this share of a pixel's depth are the same surface (a block of a slanted ground spans about 1.5 % at a grazing view)
const float PARTICLE_HALF_SAME = 0.03;

// A fragment at view depth `depth` behind the scene at `scene_depth` (the nearest of its block), for the particles the soft fade does not
// hide (decals, softness 0): a share of the depth as the bias, so a decal on a slanted ground is not cut by its own block
bool particle_half_hidden(float scene_depth, float depth) {
	return depth > scene_depth * (1.0 + PARTICLE_HALF_SAME);
}

// The half picture at a full pixel of view depth `depth`: `depths` and the colours are the four half pixels around it (x0 y0, x1 y0, x0 y1,
// x1 y1), `f` the bilinear weights between them
vec4 particle_half_upsample(float depth, vec4 depths, vec4 c00, vec4 c10, vec4 c01, vec4 c11, vec2 f) {
	vec4 diff = abs(depths - vec4(depth));
	float most = max(max(diff.x, diff.y), max(diff.z, diff.w));
	if (most <= PARTICLE_HALF_SAME * depth) {
		return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
	}
	// an edge: the bilinear mix of the half pixels of the nearest surface only (one half pixel alone showed thin sparks as 2 x 2 blocks
	// along the ground's far edge)
	float least = min(min(diff.x, diff.y), min(diff.z, diff.w));
	vec4 near = step(diff, vec4(least + PARTICLE_HALF_SAME * depth));
	vec4 w = vec4((1.0 - f.x) * (1.0 - f.y), f.x * (1.0 - f.y), (1.0 - f.x) * f.y, f.x * f.y) * near;
	return (c00 * w.x + c10 * w.y + c01 * w.z + c11 * w.w) / max(w.x + w.y + w.z + w.w, 1e-6);
}
