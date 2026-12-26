// The GPU scene of box3d_odin for the 3D layer of the Karl2D fork (GLSL, GL and WebGL2), a custom shader per kind: the glue puts
// `#define KIND_CUBE`, `KIND_SPHERE`, `KIND_CAPSULE`, `KIND_TRIANGLE` or `KIND_SKY` in front, and the arithmetic of shaders/shapes.glsl goes
// in at the marker line in the fragment part. Instances are six texels (scene_gpu.odin GpuInstance). The albedo map is the IBL atlas of
// scene_ibl.odin (texel fetches). material_user of the shapes: [0].xyz the direction toward the sun, [1].rgb the sun's radiance, [2].xy AgX
// exposure and saturation, [3] the grid offset; of the sky: [0..2].xyz the corners of the sky triangle (GpuSkyCorners), [3].xyz the sun,
// w of [0] .. [3] turbidity, fade, exposure, saturation. The layer's projection is reverse-Z with GL's clip range: an impostor writes
// ndc z * 0.5 + 0.5, the sky the far plane (0). The emissive map is the shadow map of scene_shadow.odin (texel fetches). `B3_CASTER` in
// front makes the shadow caster of the kind: material_user [0..2] the light rows of the cascade, [3] its offset.xy and scale in the map;
// the camera is not used. `B3_LAYER_CASTER` in front makes the caster for the layer's own sun shadow pass (`r3d_shadow_begin`, the SIMPLE
// mode): the light's view_proj, only the depth counts, spheres and capsules are traced along the sun; the shapes then read that map
// through `r3d_sun_shadow` (B3_SUN_SHADOW_HOOK) while the layer's shadow is on.

VARYING vec3 v_world;
FLAT_VARYING vec3 v_center;
FLAT_VARYING vec4 v_params;
FLAT_VARYING vec3 v_row0;
FLAT_VARYING vec3 v_row1;
FLAT_VARYING vec3 v_row2;
FLAT_VARYING vec4 v_color;
FLAT_VARYING vec4 v_material;

#ifdef R3D_VERTEX

void main() {
#if defined(KIND_SKY)
	v_world = material_user[0].xyz * a_position.x + material_user[1].xyz * a_position.y + material_user[2].xyz * a_position.z;
	gl_Position = view_proj * vec4(v_world, 0.0);
	gl_Position.z = 0.0;
	return;
#endif
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec4 params = fetch_instance(gl_InstanceID, 4);
	vec3 world;
#if defined(KIND_TRIANGLE)
	world = r0.xyz * a_position.x + r1.xyz * a_position.y + r2.xyz * a_position.z;
#elif defined(KIND_CUBE)
	vec4 p = vec4(a_position, 1.0);
	world = vec3(dot(r0, p), dot(r1, p), dot(r2, p));
#else
	vec3 center = vec3(r0.w, r1.w, r2.w);
#if defined(KIND_CAPSULE)
	vec3 obj = vec3(a_position.x * 2.0 * (params.x + params.y), a_position.y * 2.0 * params.y, a_position.z * 2.0 * params.y);
#else
	vec3 obj = a_position * 2.0 * params.x;
#endif
	world = center + vec3(dot(r0.xyz, obj), dot(r1.xyz, obj), dot(r2.xyz, obj));
#endif
	v_world = world;
	v_center = vec3(r0.w, r1.w, r2.w);
	v_params = params;
	v_row0 = r0.xyz;
	v_row1 = r1.xyz;
	v_row2 = r2.xyz;
	v_color = fetch_instance(gl_InstanceID, 3);
	v_material = fetch_instance(gl_InstanceID, 5);
#if defined(B3_CASTER)
	vec4 w = vec4(world, 1.0);
	vec3 l = vec3(dot(material_user[0], w), dot(material_user[1], w), dot(material_user[2], w));
	gl_Position = vec4(l.xy * material_user[3].z + material_user[3].xy, 1.0 - 2.0 * l.z, 1.0);
#else
	gl_Position = view_proj * vec4(world, 1.0);
#endif
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

#define B3_IBL_TEXEL(p) texelFetch(albedo_tex, p, 0)
#define B3_SHADOW_TEXEL(p) texelFetch(emissive_tex, p, 0)
#define B3_SHADOW_FLIP_Y 0
#define B3_CASTER_REVERSE_Z 1
#define B3_SUN_SHADOW_HOOK b3_layer_shadow
bool b3_layer_shadow(vec3 world, vec3 N, float n_dot_l, out float value) {
	value = 1.0;
	if (sun_shadow_info.x < 0.5) {
		return false;
	}
	value = r3d_sun_shadow(world, N, n_dot_l, -(view * vec4(world, 1.0)).z);
	return true;
}
//B3_SHAPES

#if defined(B3_LAYER_CASTER)
void main() {
#if defined(KIND_SPHERE) || defined(KIND_CAPSULE)
	vec3 rd = -sun_direction.xyz;
#if defined(KIND_CAPSULE)
	float extent = v_params.x + v_params.y;
#else
	float extent = v_params.x;
#endif
	// from outside of the proxy box: without culling its back faces are drawn too
	vec3 ro = v_world - rd * (4.0 * extent);
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	vec3 n;
	bool hit = b3_capsule_hit(ro, rd, v_center, vec3(v_row0.x, v_row1.x, v_row2.x), v_params.x, v_params.y, t, n, coverage);
#else
	bool hit = b3_sphere_hit(ro, rd, v_center, v_params.x, t, coverage);
#endif
	if (!hit || coverage < 0.5) {
		discard;
	}
	vec4 clip = view_proj * vec4(ro + t * rd, 1.0);
	gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;
#endif
	frag_color = vec4(0.0);
}
#elif defined(B3_CASTER)

// the layer has no viewport: a shape larger than its cascade would reach into the next quadrant of the map
void main() {
	vec4 w = vec4(v_world, 1.0);
	if (abs(dot(material_user[0], w)) > 1.0 || abs(dot(material_user[1], w)) > 1.0) {
		discard;
	}
	float d;
#if defined(KIND_CUBE) || defined(KIND_TRIANGLE)
	d = b3_caster_window_depth(gl_FragCoord.z);
#elif defined(KIND_CAPSULE)
	if (!b3_caster_hit(v_world, material_user[2], v_center, vec3(v_row0.x, v_row1.x, v_row2.x), v_params.x, v_params.y, true, d)) {
		discard;
	}
	gl_FragDepth = b3_caster_window_depth(d);
#else
	if (!b3_caster_hit(v_world, material_user[2], v_center, vec3(0.0), 0.0, v_params.x, false, d)) {
		discard;
	}
	gl_FragDepth = b3_caster_window_depth(d);
#endif
	frag_color = vec4(b3_shadow_pack(d), 1.0);
}
#else
void main() {
	vec3 eye = camera_position.xyz;
	vec3 sun_dir = material_user[0].xyz;
	vec4 sun = material_user[1];
	vec2 tone = material_user[2].xy;
#if defined(KIND_SKY)
	frag_color = b3_sky(v_world, material_user[3].xyz, vec2(material_user[0].w, material_user[1].w), vec2(material_user[2].w, material_user[3].w));
	gl_FragDepth = 0.0;
#elif defined(KIND_TRIANGLE)
	vec3 n = normalize(v_params.xyz);
	if (dot(n, eye - v_world) < 0.0) {
		n = -n;
	}
	vec3 base = b3_ground(v_world, n, v_color.rgb, v_material, material_user[3]);
	frag_color = b3_shade(n, normalize(eye - v_world), sun_dir, sun, base, v_material, v_color.a, tone, v_world, eye);
#elif defined(KIND_CUBE)
	vec3 n = b3_flat_normal(v_world, eye);
	frag_color = b3_shade(n, normalize(eye - v_world), sun_dir, sun, v_color.rgb, v_material, v_color.a, tone, v_world, eye);
#else
	vec3 rd = normalize(v_world - eye);
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	vec3 n;
	vec3 axis = vec3(v_row0.x, v_row1.x, v_row2.x);
	bool hit = b3_capsule_hit(eye, rd, v_center, axis, v_params.x, v_params.y, t, n, coverage);
	vec3 surface = b3_ring_surface(b3_to_object(n, v_row0, v_row1, v_row2), v_color.rgb, 0.0);
#else
	bool hit = b3_sphere_hit(eye, rd, v_center, v_params.x, t, coverage);
	vec3 n = normalize(eye + t * rd - v_center);
	vec3 surface = b3_ring_surface(b3_to_object(n, v_row0, v_row1, v_row2), v_color.rgb, 1.0);
#endif
	if (!hit) {
		discard;
	}
	vec3 world = eye + t * rd;
	vec4 clip = view_proj * vec4(world, 1.0);
	gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;
	frag_color = b3_shade(n, -rd, sun_dir, sun, surface, v_material, v_color.a * coverage, tone, world, eye);
#endif
}
#endif

#endif
