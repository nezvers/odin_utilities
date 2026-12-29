// gpu_particles_2d for the 3D layer of the Karl2D fork (GL and WebGL2): the layer only carries the instances, the picture is in pixels of
// the 2D camera. The glue puts the core's `particle_vertex_2d` (PARTICLE_2D_GLSL) at the marker line. Mesh positions are the corners (0..1).
// Instances of 6 texels (`instance_texels = 6`): the ring as it is, drawn with r3d_draw_packed.
// material_user[0] = (view row 0: x, y, translation, system time), [1] = (view row 1, snap), [2] = (target width, height, atlas width, height),
// [3].x = 1 for a camera with flip_y (screen y counted from the bottom, as Karl2D's 2D drawing does), [3].y the pixel of the first curve row
// in the atlas and [3].z the pixel of the trim table, each x + y * 4096 (read in the vertex shader), [3].w the first slot of the run of the ring this draw covers (gp.ParticleSystemDrawRanges).

VARYING vec2 v_uv;
VARYING vec4 v_colour;

#ifdef R3D_VERTEX

//PARTICLE_VERTEX_2D

void main() {
	int i = gl_InstanceID + int(material_user[3].w);
	vec2 world;
	vec2 atlas_px;
	vec4 colour;
	vec2 quad = a_position.xy;
	vec4 tables = vec4(particle_unpack_pair(material_user[3].y, 4096.0), particle_unpack_pair(material_user[3].z, 4096.0));
	if (!particle_vertex_2d(fetch_instance(i, 0), fetch_instance(i, 1), fetch_instance(i, 2), fetch_instance(i, 3), fetch_instance(i, 4),
			fetch_instance(i, 5), material_user[0].w, quad, material_user[1].w, material_user[3].x, albedo_tex, tables,
			world, atlas_px, colour)) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		v_uv = vec2(0.0);
		v_colour = vec4(0.0);
		return;
	}
	vec2 screen = vec2(dot(material_user[0].xy, world) + material_user[0].z, dot(material_user[1].xy, world) + material_user[1].z);
	vec2 size = material_user[2].xy;
	screen.y = material_user[3].x > 0.5 ? size.y - screen.y : screen.y;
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
