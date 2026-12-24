// gpu_particles: the vertex arithmetic of a particle (GLSL 3.30 / ES 3.00), shared by the glues. `ParticleEvaluate` in gpu_particles.odin is
// the same line by line, and the HLSL of glue_karl2d too: change all three together.
// t0..t7 are the eight texels of a GpuParticle, `corner` is the quad corner (-1..1, y up). Answers false for a dead particle (the caller
// puts the vertex outside of the picture).

bool particle_vertex(vec4 t0, vec4 t1, vec4 t2, vec4 t3, vec4 t4, vec4 t5, vec4 t6, vec4 t7, float now, vec2 corner,
		vec3 cam_right, vec3 cam_up, vec3 cam_pos, out vec3 world, out vec2 uv, out vec4 colour, out float additive) {
	float age = now - t0.w;
	world = vec3(0.0);
	uv = vec2(0.0);
	colour = vec4(0.0);
	additive = 0.0;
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
	colour = mix(t3, t4, life);
	float size = mix(t5.x, t5.y, life);
	float facing = floor(t7.w / 4.0);
	additive = t7.w - 4.0 * facing;

	// the frame of the sprite
	float frames = max(t7.x, 1.0);
	float frame = t7.z > 0.0 ? mod(floor(age * t7.z), frames) : min(floor(life * frames), frames - 1.0);
	float columns = max(t7.y, 1.0);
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
