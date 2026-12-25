// gpu_particles for the 3D layer of the Karl2D fork (GL and WebGL2): the depth shader of soft particles. Put on the materials of the opaque
// scene drawn into a render texture cleared white, it writes the depth along the view direction (clip w) packed in rgb (see the core's
// particle_depth.glsl, spliced in at the marker line). material_user[0].x is `far`, the range of the packing.

VARYING float v_depth;

//PARTICLE_DEPTH

#ifdef R3D_VERTEX

void main() {
	int i = gl_InstanceID;
	vec3 world = transform_point(fetch_instance(i, 0), fetch_instance(i, 1), fetch_instance(i, 2), a_position);
	gl_Position = view_proj * vec4(world, 1.0);
	v_depth = gl_Position.w;
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

void main() {
	if (material_user[0].y > 0.5) {
		frag_color = vec4(v_depth / material_user[0].x, 0.0, 0.0, 1.0);
	} else {
		frag_color = vec4(particle_depth_pack(v_depth, material_user[0].x), 1.0);
	}
}

#endif
