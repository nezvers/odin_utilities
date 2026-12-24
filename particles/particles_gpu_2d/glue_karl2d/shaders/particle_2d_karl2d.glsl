// gpu_particles_2d for the 3D layer of the Karl2D fork (GL and WebGL2): the layer only carries the instances, the picture is in pixels of
// the 2D camera. The glue puts the core's `particle_vertex_2d` (PARTICLE_2D_GLSL) at the marker line. Mesh positions are the corners (0..1).
// Instance texels 0..4 = rows 0..4 of a GpuParticle, 5 = (frame count, columns, frame rate, flags), 6 and 7 = the tints (0..1).
// material_user[0] = (view row 0: x, y, translation, system time), [1] = (view row 1, snap), [2] = (target width, height, atlas width, height).

VARYING vec2 v_uv;
VARYING vec4 v_colour;

#ifdef R3D_VERTEX

//PARTICLE_VERTEX_2D

void main() {
	int i = gl_InstanceID;
	vec2 world;
	vec2 atlas_px;
	vec4 colour;
	if (!particle_vertex_2d(fetch_instance(i, 0), fetch_instance(i, 1), fetch_instance(i, 2), fetch_instance(i, 3), fetch_instance(i, 4),
			fetch_instance(i, 5), fetch_instance(i, 6), fetch_instance(i, 7), material_user[0].w, a_position.xy, material_user[1].w, world, atlas_px, colour)) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		v_uv = vec2(0.0);
		v_colour = vec4(0.0);
		return;
	}
	vec2 screen = vec2(dot(material_user[0].xy, world) + material_user[0].z, dot(material_user[1].xy, world) + material_user[1].z);
	vec2 size = material_user[2].xy;
	v_uv = atlas_px / material_user[2].zw;
	v_colour = colour;
	// in front of everything (reversed depth, tested greater or equal): the particles are drawn where they come in the 2D order
	gl_Position = vec4(screen.x / size.x * 2.0 - 1.0, 1.0 - screen.y / size.y * 2.0, 0.99, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

void main() {
	vec4 c = texture(albedo_tex, v_uv) * v_colour;
	if (c.a < 1.0 / 255.0) {
		discard;
	}
	frag_color = c;
}

#endif
