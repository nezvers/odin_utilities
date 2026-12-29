// gpu_particles: the vertex arithmetic of a particle (GLSL 3.30 / ES 3.00), shared by the glues. `ParticleEvaluate` in gpu_particles.odin is
// the same line by line, and the HLSL of glue_karl2d too: change all three together.
// t0..t7 are the eight texels of a GpuParticle, `corner` is the quad corner (-1..1, y up). Answers false for a dead particle (the caller
// puts the vertex outside of the picture). `atlas` is the sprite texture, `curves.xy` the pixel of curve 1's row in it (ParticleCurves.origin),
// `curves.zw` the pixel of the trim table (ParticleCurves.trim_origin); `corner` comes back moved into the frame's trim box (what is drawn);
// `size` and `facing` are handed out for the soft fade of the glue.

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

bool particle_vertex(vec4 t0, vec4 t1, vec4 t2, vec4 t3, vec4 t4, vec4 t5, vec4 t6, vec4 t7, float now, inout vec2 corner,
		vec3 cam_right, vec3 cam_up, vec3 cam_pos, sampler2D atlas, vec4 curves,
		out vec3 world, out vec2 uv, out vec4 colour, out float additive, out float size, out float facing) {
	float age = now - t0.w;
	world = vec3(0.0);
	uv = vec2(0.0);
	colour = vec4(0.0);
	additive = 0.0;
	size = 0.0;
	facing = 0.0;
	if (age < 0.0 || age >= t1.w) {
		return false;
	}
	float life = age / t1.w;
	vec3 a = t2.xyz;
	float k = t2.w;
	vec3 pos;
	vec3 vel;
	if (k > 0.0) {
		float e = exp(-k * age);
		vec3 terminal = a / k;
		vel = (t1.xyz - terminal) * e + terminal;
		pos = t0.xyz + terminal * age + (t1.xyz - terminal) * ((1.0 - e) / k);
	} else {
		vel = t1.xyz + a * age;
		pos = t0.xyz + t1.xyz * age + a * (0.5 * age * age);
	}
	// flags: 16 * (colour curve + 16 * size curve) + 4 * facing + additive
	float curve_bits = floor(t7.w / 16.0);
	float rest = t7.w - 16.0 * curve_bits;
	facing = floor(rest / 4.0);
	additive = rest - 4.0 * facing;
	float size_curve = floor(curve_bits / 16.0);
	float colour_curve = curve_bits - 16.0 * size_curve;
	colour = mix(t3, t4, life);
	if (colour_curve > 0.5) {
		colour *= particle_curve(atlas, curves.xy, colour_curve, life);
	}
	float size_share = size_curve > 0.5 ? particle_curve(atlas, curves.xy, size_curve, life).r : life;
	size = mix(t5.x, t5.y, size_share);

	// the frame of the sprite
	float frames = max(t7.x, 1.0);
	float frame = t7.z > 0.0 ? mod(floor(age * t7.z), frames) : min(floor(life * frames), frames - 1.0);
	float trim = floor(t7.y / 256.0);
	float columns = max(t7.y - 256.0 * trim, 1.0);
	if (trim > 0.5) {
		// the box of the frame's drawn texels (x0, y0, x1, y1 of the frame, rows down): the quad covers only that
		vec4 box = texelFetch(atlas, ivec2(int(curves.z + trim - 1.0 + frame), int(curves.w)), 0);
		corner = mix(vec2(box.x * 2.0 - 1.0, 1.0 - box.w * 2.0), vec2(box.z * 2.0 - 1.0, 1.0 - box.y * 2.0), corner * 0.5 + 0.5);
	}
	float row = floor(frame / columns);
	vec2 origin = t6.xy + vec2(frame - row * columns, row) * t6.zw;
	uv = origin + (corner * vec2(0.5, -0.5) + 0.5) * t6.zw;

	if (facing > 1.5) {
		// GROUND: flat on the horizontal plane, turned around the up axis
		float r = t5.z + t5.w * age;
		vec3 right = vec3(cos(r), 0.0, -sin(r));
		vec3 forward = vec3(sin(r), 0.0, cos(r));
		world = pos + (right * corner.x + forward * corner.y) * (size * 0.5);
	} else if (facing > 0.5) {
		// VELOCITY: long along the motion as seen from the camera, rotation is the stretch in seconds
		float speed = length(vel);
		vec3 axis = speed > 1e-5 ? vel / speed : cam_up;
		vec3 side = cross(axis, pos - cam_pos);
		float side_length = length(side);
		side = side_length > 1e-6 ? side / side_length : cam_right;
		float long_side = size + speed * t5.z;
		world = pos + side * (corner.x * size * 0.5) + axis * (corner.y * long_side * 0.5);
	} else {
		// CAMERA: a billboard, rotated in the picture
		float r = t5.z + t5.w * age;
		float c = cos(r);
		float s = sin(r);
		vec2 turned = vec2(corner.x * c - corner.y * s, corner.x * s + corner.y * c);
		world = pos + (cam_right * turned.x + cam_up * turned.y) * (size * 0.5);
	}
	return true;
}
