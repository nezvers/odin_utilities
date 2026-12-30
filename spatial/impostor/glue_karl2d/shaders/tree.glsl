// The near mesh of an impostor card for the 3D layer of the Karl2D fork (GLSL, GL and WebGL2), a custom shader (`R3d_Shader_Source`): it fades out by a dither between limit / 1.08 and limit as the card of its plant fades in, and is lit like the card (sun and an ambient floor) so the two meet without a jump.
// Inputs: the material's tint, albedo texture, vertex color flag, cutout and double sided flags (the built-in `flags` and `pipeline_params`), material_user[1] = (sun light, 1: write linear light), [2] = (ambient light, 0), [3] = (toward the sun, zero: the environment's sun_direction), instance texel 6 = (height of the card's centre above the instance origin, hand over distance, dither phase, 0).

VARYING vec3 v_world_pos;
VARYING vec3 v_normal;
VARYING vec2 v_uv;
VARYING vec4 v_color;
FLAT_VARYING vec2 v_fade;

#ifdef R3D_VERTEX

void main() {
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec4 params = fetch_instance(gl_InstanceID, 6);
	vec3 world = transform_point(r0, r1, r2, a_position);
	v_world_pos = world;
	v_normal = normalize(transform_direction(r0, r1, r2, a_normal));
	v_uv = a_uv;
	v_color = a_color;

	// the mesh is whole to limit / 1.08 and gone at limit, the distance is the card's, from its centre
	float visibility = 1.0;

	if (params.y > 0.0) {
		vec3 centre = vec3(r0.w, r1.w + params.x, r2.w);
		float dist = length(camera_position.xyz - centre);
		visibility = clamp((params.y - dist) / (params.y - params.y / 1.08), 0.0, 1.0);
	}

	v_fade = vec2(visibility, params.z);
	gl_Position = view_proj * vec4(world, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

const int BAYER[16] = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);

void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy);
	int phase = int(v_fade.y + 0.5);
	int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

	if (v_fade.x <= (float(BAYER[index]) + 0.5) / 16.0) discard;

	vec4 base = tint;

	if (flags.x > 0.5) base *= texture(albedo_tex, v_uv);
	if (flags.y > 0.5) base *= v_color;
	if (flags.z > 0.0 && base.a < flags.z) discard;

	vec3 n = normalize(v_normal);

	// turned to the viewer by position, not by winding
	if (pipeline_params.x > 0.5 && dot(n, camera_position.xyz - v_world_pos) < 0.0) n = -n;

	vec3 to_sun = dot(material_user[3].xyz, material_user[3].xyz) > 0.0 ? normalize(material_user[3].xyz) : sun_direction.xyz;
	vec3 lit = pow(base.rgb, vec3(2.2)) * (material_user[2].xyz + material_user[1].xyz * max(dot(n, to_sun), 0.0));
	frag_color = vec4(material_user[1].w > 0.5 ? lit : pow(lit, vec3(1.0 / 2.2)), 1.0);
}

#endif
