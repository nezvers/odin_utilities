// gpu_particles_2d: the vertex arithmetic of a 2D particle (GLSL 3.30 / ES 3.00), shared by the glues. `ParticleEvaluate` and
// `ParticleCorner` in gpu_particles_2d.odin are the same line by line, and the HLSL of glue_karl2d too: change all three together.
// r0..r4 are rows 0..4 of a GpuParticle; `frame` = (frame count, columns, frame rate, flags); c0, c1 the tints (0..1); `corner` 0..1 with
// 0 at the frame's top left; `snap` > 0 rounds the position to that grid. Answers false for a dead particle. Pixels, y down.

bool particle_vertex_2d(vec4 r0, vec4 r1, vec4 r2, vec4 r3, vec4 r4, vec4 frame, vec4 c0, vec4 c1, float now, vec2 corner, float snap,
		out vec2 world, out vec2 atlas_px, out vec4 colour) {
	float age = now - r1.w;
	world = vec2(0.0);
	atlas_px = vec2(0.0);
	colour = vec4(0.0);
	if (age < 0.0 || age >= r2.x) {
		return false;
	}
	float life = age / r2.x;
	vec2 a = r1.xy;
	float k = r1.z;
	vec2 pos;
	if (k > 0.0) {
		float e = exp(-k * age);
		vec2 terminal = a / k;
		pos = r0.xy + terminal * age + (r0.zw - terminal) * ((1.0 - e) / k);
	} else {
		pos = r0.xy + r0.zw * age + a * (0.5 * age * age);
	}
	colour = mix(c0, c1, life);
	if (mod(frame.w, 2.0) >= 1.0) {
		colour.a *= clamp(4.0 * life * (1.0 - life), 0.0, 1.0);
	}
	vec2 scale = r3.xy * (1.0 + (r2.w - 1.0) * life);
	float rotation = r2.y + r2.z * age;

	float frames = max(frame.x, 1.0);
	float f = frame.z > 0.0 ? mod(floor(age * frame.z), frames) : min(floor(life * frames), frames - 1.0);
	float columns = max(frame.y, 1.0);
	float row = floor(f / columns);
	vec2 origin = r4.xy + vec2(f - row * columns, row) * r4.zw;

	if (snap > 0.0) {
		pos = floor(pos / snap + 0.5) * snap;
	}
	vec2 local = (corner * r4.zw - r3.zw) * abs(scale);
	float c = cos(rotation);
	float s = sin(rotation);
	world = pos + vec2(local.x * c - local.y * s, local.x * s + local.y * c);
	vec2 sample_at = vec2(scale.x < 0.0 ? 1.0 - corner.x : corner.x, scale.y < 0.0 ? 1.0 - corner.y : corner.y);
	atlas_px = origin + sample_at * r4.zw;
	return true;
}
