// gpu_particles_2d: the vertex arithmetic of a 2D particle (GLSL 3.30 / ES 3.00), shared by the glues. `ParticleEvaluate` and
// `ParticleCorner` in gpu_particles_2d.odin are the same line by line, and the HLSL of glue_karl2d too: change all three together.
// r0..r5 are the six rows of a GpuParticle (rows 4 and 5 hold whole numbers packed below 2^24: exact in a float, unpacked here by
// divisions by powers of two, which are exact too); `corner` 0..1 with 0 at the frame's top left; `snap` > 0 rounds the position to that
// grid; `y_up` > 0.5: the world's y grows upwards (the origin is measured from the frame's bottom left). Answers false for a dead
// particle. Pixels. `atlas` is the sprite texture, `tables.xy` the pixel of curve 1's row in it (ParticleCurves.origin), `tables.zw` the pixel
// of the trim table (ParticleCurves.trim_origin); `corner` comes back moved into the frame's trim box (what is drawn).

vec3 particle_unpack_rgb(float v) {
	float b = floor(v / 65536.0);
	float g = floor((v - b * 65536.0) / 256.0);
	return vec3(v - b * 65536.0 - g * 256.0, g, b);
}

vec2 particle_unpack_pair(float v, float base) {
	float hi = floor(v / base);
	return vec2(v - hi * base, hi);
}

// The value of a curve row at a share of the life: two texels mixed by hand, as ParticleCurveSample does on the CPU (no filtering, no mips)
vec4 particle_curve(sampler2D atlas, vec2 origin, float id, float life) {
	float x = clamp(life, 0.0, 1.0) * 31.0;
	float i0 = floor(x);
	float f = x - i0;
	float i1 = min(i0 + 1.0, 31.0);
	int row = int(origin.y + id - 1.0);
	vec4 a = texelFetch(atlas, ivec2(int(origin.x + i0), row), 0);
	vec4 b = texelFetch(atlas, ivec2(int(origin.x + i1), row), 0);
	return mix(a, b, f);
}

bool particle_vertex_2d(vec4 r0, vec4 r1, vec4 r2, vec4 r3, vec4 r4, vec4 r5, float now, inout vec2 corner, float snap, float y_up,
		sampler2D atlas, vec4 tables, out vec2 world, out vec2 atlas_px, out vec4 colour) {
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
	vec3 alphas = particle_unpack_rgb(r5.z);
	vec4 c0 = vec4(particle_unpack_rgb(r5.x), alphas.x) / 255.0;
	vec4 c1 = vec4(particle_unpack_rgb(r5.y), alphas.y) / 255.0;
	// r5.w: colour curve + 16 * size curve + 256 * trim id
	float trim = floor(r5.w / 256.0);
	float ids = r5.w - 256.0 * trim;
	float size_curve = floor(ids / 16.0);
	float colour_curve = ids - 16.0 * size_curve;
	vec2 curve_origin = tables.xy;
	colour = mix(c0, c1, life);
	if (colour_curve > 0.5) {
		colour *= particle_curve(atlas, curve_origin, colour_curve, life);
	}
	if (mod(alphas.z, 2.0) >= 1.0) {
		colour.a *= clamp(4.0 * life * (1.0 - life), 0.0, 1.0);
	}
	float size_share = size_curve > 0.5 ? particle_curve(atlas, curve_origin, size_curve, life).r : life;
	vec2 scale = r3.xy * (1.0 + (r2.w - 1.0) * size_share);
	float rotation = r2.y + r2.z * age;

	vec2 strip = particle_unpack_pair(r4.w, 65536.0);
	vec2 frame_at = particle_unpack_pair(r4.y, 4096.0);
	vec2 frame_size = particle_unpack_pair(r4.z, 4096.0);
	float frames = max(strip.x, 1.0);
	float f = r4.x > 0.0 ? mod(floor(age * r4.x), frames) : min(floor(life * frames), frames - 1.0);
	float columns = max(strip.y, 1.0);
	float row = floor(f / columns);
	vec2 origin = frame_at + vec2(f - row * columns, row) * frame_size;
	vec2 sample_at = vec2(scale.x < 0.0 ? 1.0 - corner.x : corner.x, scale.y < 0.0 ? 1.0 - corner.y : corner.y);
	if (trim > 0.5) {
		// the box of the frame's drawn texels (x0, y0, x1, y1 of the frame, rows down): the quad covers only that, mirrored with the flips
		vec4 box = texelFetch(atlas, ivec2(int(tables.z + trim - 1.0 + f), int(tables.w)), 0);
		sample_at = mix(box.xy, box.zw, sample_at);
		corner = vec2(scale.x < 0.0 ? 1.0 - sample_at.x : sample_at.x, scale.y < 0.0 ? 1.0 - sample_at.y : sample_at.y);
	}

	if (snap > 0.0) {
		pos = floor(pos / snap + 0.5) * snap;
	}
	vec2 frame_corner = y_up > 0.5 ? vec2(corner.x, 1.0 - corner.y) : corner;
	vec2 local = (frame_corner * frame_size - r3.zw) * abs(scale);
	float c = cos(rotation);
	float s = sin(rotation);
	world = pos + vec2(local.x * c - local.y * s, local.x * s + local.y * c);
	atlas_px = origin + sample_at * frame_size;
	return true;
}
