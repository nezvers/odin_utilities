// The near mesh of an impostor card for the 3D layer of the Karl2D fork (GLSL, GL and WebGL2), a custom shader (`R3d_Shader_Source`): it fades out by a dither between limit / 1.08 and limit as the card of its plant fades in, and is lit like the card (sun and an ambient floor) so the two meet without a jump.
// Inputs: the material's tint, albedo texture, vertex color flag, cutout and double sided flags (the built-in `flags` and `pipeline_params`), material_user[1] = (sun light, 1: write linear light), [2] = (ambient light, 0), [3] = (toward the sun, zero: the environment's sun_direction), instance texel 6 = (height of the card's centre above the instance origin, hand over distance, dither phase, 0).

// Cast modes (the hook's SHADOW and DEPTH stages of rendering's scene drawer): material_user[0] = (the viewer's position, mode): 1 draws for a shadow cascade (the layer's camera is the light, so the viewer rides here), 2 writes the linear view depth for the occlusion prepass; both cut out at half visibility instead of the dither.

VARYING vec3 v_world_pos;
VARYING vec3 v_normal;
VARYING vec2 v_uv;
VARYING vec4 v_color;
VARYING vec3 v_light_clip;
FLAT_VARYING vec2 v_fade;

#ifdef R3D_VERTEX

vec3 cast_eye() {
	return ((material_user[0].w > 0.5 && material_user[0].w < 1.5) || material_user[0].w > 2.5) ? material_user[0].xyz : camera_position.xyz;
}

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
		float dist = length(cast_eye() - centre);
		visibility = clamp((params.y - dist) / (params.y - params.y / 1.08), 0.0, 1.0);
	}

	v_fade = vec2(visibility, params.z);
	gl_Position = view_proj * vec4(world, 1.0);
	v_light_clip = vec3(0.0, 0.0, 1.0);
	if (material_user[0].w > 2.5) {
		// mode 3: a local light's view moves into its tile of the atlas as the shapes' casters do (shapes_karl2d.glsl r_light_remap); material_user[1] = tile x, y, atlas width, height
		vec4 tile = material_user[1];
		gl_Position.x *= tile.z / tile.w;
		v_light_clip = vec3(gl_Position.xy, gl_Position.w);
		gl_Position.xy = gl_Position.xy * vec2(1024.0 / tile.z, 1024.0 / tile.w)
			+ gl_Position.w * vec2(1024.0 / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - 1024.0 / tile.w - 2.0 * tile.y / tile.w);
	}
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

const int BAYER[16] = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);

void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy);
	int phase = int(v_fade.y + 0.5);
	int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);
	float cast_mode = material_user[0].w;

	if (cast_mode > 0.5) {
		if (v_fade.x < 0.5) discard;
	} else if (v_fade.x <= (float(BAYER[index]) + 0.5) / 16.0) {
		discard;
	}

	vec4 base = tint;

	if (flags.x > 0.5) base *= texture(albedo_tex, v_uv);
	if (flags.y > 0.5) base *= v_color;
	if (flags.z > 0.0 && base.a < flags.z) discard;

	if (cast_mode > 2.5) {
		// a light's view: the neighbours of the tile are in reach of a big quad; the colour is the distance from the light (r_light_pack)
		if (any(greaterThan(abs(v_light_clip.xy), vec2(v_light_clip.z)))) discard;
		float packed_v = clamp(length(v_world_pos - camera_position.xyz) / 1024.0, 0.0, 0.99999);
		vec3 e = fract(packed_v * vec3(1.0, 255.0, 65025.0));
		e -= e.yzz * vec3(1.0 / 255.0, 1.0 / 255.0, 0.0);
		frag_color = vec4(e, 1.0);
		return;
	}
	if (cast_mode > 0.5) {
		frag_color = vec4(cast_mode > 1.5 ? -(view * vec4(v_world_pos, 1.0)).z : 0.0);
		return;
	}

	vec3 n = normalize(v_normal);

	// turned to the viewer by position, not by winding
	if (pipeline_params.x > 0.5 && dot(n, camera_position.xyz - v_world_pos) < 0.0) n = -n;

	vec3 to_sun = dot(material_user[3].xyz, material_user[3].xyz) > 0.0 ? normalize(material_user[3].xyz) : sun_direction.xyz;
	float ndl = max(dot(n, to_sun), 0.0);
	// the layer's sun shadow (1 when the layer has none); the viewer's depth picks the cascade
	float shadow = material_user[2].w > 0.5 ? r3d_sun_shadow(v_world_pos, n, ndl, -(view * vec4(v_world_pos, 1.0)).z) : 1.0;
	vec3 lit = pow(base.rgb, vec3(2.2)) * (material_user[2].xyz + material_user[1].xyz * ndl * shadow);
	frag_color = vec4(material_user[1].w > 0.5 ? lit : pow(lit, vec3(1.0 / 2.2)), 1.0);
}

#endif
