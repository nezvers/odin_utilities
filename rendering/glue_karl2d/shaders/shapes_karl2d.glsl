// The GPU scene of rendering/scene for the 3D layer of the Karl2D fork (GLSL, GL and WebGL2), a custom shader per kind: the glue puts
// `#define KIND_CUBE`, `KIND_SPHERE`, `KIND_CAPSULE`, `KIND_TRIANGLE` or `KIND_SKY` in front, and the arithmetic of rendering/shaders/shapes.glsl goes
// in at the marker line in the fragment part. Instances are six texels (`rscene.Instance`). The albedo map is the sky atlas of
// rendering/scene (texel fetches). material_user of the shapes: [0].xyz the direction toward the sun, [1].rgb the sun's radiance, [2].xy AgX
// exposure and saturation, [3] the grid offset; of the sky: [0..2].xyz the corners of the sky triangle (`rscene.SkyCorners`), [3].xyz the sun,
// w of [0] .. [3] turbidity, fade, exposure, saturation. The layer's projection is reverse-Z with GL's clip range: an impostor writes
// ndc z * 0.5 + 0.5, the sky the far plane (0). Shadows are the layer's sun shadow (`r3d_shadow_begin`, SIMPLE one map, CASCADED one per
// quadrant): `R_LAYER_CASTER` in front makes the caster of the kind (the light's view_proj of the cascade, only the depth counts, spheres
// and capsules traced along the sun), and the shapes read the map through R_SUN_SHADOW_HOOK: SIMPLE with the single tap of shapes.glsl, CASCADED with
// the official kernel of shapes.glsl whose taps are one hardware compare each (R_SHADOW_TAP).
// `KIND_MODEL`: a part of an uploaded model (`SceneModel`, rendering_karl2d's `Chunk`), drawn with `r3d_draw_one` (its transform in the instance
// rows); the layer's material carries the part (albedo, normal, metal, emissive and occlusion maps, cutout, blend), the sky atlas is the ramp
// texture and the ambient occlusion the user texture, since the albedo and occlusion slots are the part's. Its light is the shapes' r_shade
// with the part's maps, as glue_raylib/scene_models.odin; its casters are the layer's own (they cut Mask parts).

// the head texel of the lights row (count, tile size, flip), set once a frame by the drawer: see R_LIGHT_HEAD in shapes.glsl
uniform vec4 shader_uniforms[1];
#define R_LIGHT_HEAD shader_uniforms[0]

VARYING vec3 v_world;
FLAT_VARYING vec3 v_center;
FLAT_VARYING vec4 v_params;
FLAT_VARYING vec3 v_row0;
FLAT_VARYING vec3 v_row1;
FLAT_VARYING vec3 v_row2;
FLAT_VARYING vec4 v_color;
FLAT_VARYING vec4 v_material;
#if defined(KIND_MODEL)
VARYING vec3 v_normal;
VARYING vec2 v_uv;
#endif
#if defined(R_LIGHT_VIEW)
// the clip position of the view before it moves into its tile: x, y and w, interpolated so that the pixel can tell where it left the tile
VARYING vec3 v_light_clip;
#endif

#ifdef R3D_VERTEX

#if defined(R_LIGHT_VIEW)
// The view of a local light is drawn into its tile of the atlas (the layer has no viewport): material_user[0] = tile origin x and y in texels,
// atlas width and height. The layer's camera takes the aspect of the atlas, the view needs a square one.
void r_light_remap() {
	vec4 tile = material_user[0];
	gl_Position.x *= tile.z / tile.w;
	v_light_clip = vec3(gl_Position.xy, gl_Position.w);
	float tile_size = 1024.0;
	gl_Position.xy = gl_Position.xy * vec2(tile_size / tile.z, tile_size / tile.w)
		+ gl_Position.w * vec2(tile_size / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - tile_size / tile.w - 2.0 * tile.y / tile.w);
}
#endif

void main() {
#if defined(KIND_MODEL)
	vec4 m0 = fetch_instance(gl_InstanceID, 0);
	vec4 m1 = fetch_instance(gl_InstanceID, 1);
	vec4 m2 = fetch_instance(gl_InstanceID, 2);
	v_world = transform_point(m0, m1, m2, a_position);
	v_normal = transform_direction(m0, m1, m2, a_normal);
	v_uv = a_uv;
	gl_Position = view_proj * vec4(v_world, 1.0);
#if defined(R_LIGHT_VIEW)
	r_light_remap();
#endif
	return;
#endif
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
	gl_Position = view_proj * vec4(world, 1.0);
#if defined(R_TILE_CLEAR)
	// the clear of a tile (KIND_TRIANGLE's mesh, one corner of a triangle that covers the tile a vertex): x is divided by the remap's aspect factor
	gl_Position = vec4((a_position.y * 4.0 - 1.0) * material_user[0].w / material_user[0].z, a_position.z * 4.0 - 1.0, 0.0, 1.0);
#endif
#if defined(R_LIGHT_VIEW)
	r_light_remap();
#endif
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

#if defined(KIND_MODEL)
#define R_IBL_TEXEL(p) texelFetch(ramp_tex, p, 0)
#define R_AO_TERM (material_user[2].z > 0.5 ? texelFetch(user_tex, ivec2(gl_FragCoord.xy), 0).r : 1.0)
#else
#define R_IBL_TEXEL(p) texelFetch(albedo_tex, p, 0)
// the visibility of the ambient occlusion, in the occlusion map when material_user[2].z is 1
#define R_AO_TERM (material_user[2].z > 0.5 ? texelFetch(occlusion_tex, ivec2(gl_FragCoord.xy), 0).r : 1.0)
#endif
// the prepass of the ambient occlusion writes the linear view depth instead of the shade
#if defined(R_DEPTH_ONLY)
#define R_OUT(world, shaded) frag_color = vec4(-(view * vec4(world, 1.0)).z)
#else
#define R_OUT(world, shaded) frag_color = (shaded)
#endif
#define R_SUN_SHADOW_HOOK r_layer_shadow
#define R_SHADOW_TAP r_layer_tap

// a tap of the kernel on the layer's map: origin.x is the cascade, its quadrant; the tap stays half a texel inside it
float r_layer_tap(vec2 uv, float ref, ivec2 origin, int size) {
	float edge = 0.5 / float(size);
	vec2 quadrant = vec2(float(origin.x % 2), float(origin.x / 2));
	return textureLod(shadow_map, vec3((clamp(uv, edge, 1.0 - edge) + quadrant) * sun_shadow_info.z, ref), 0.0);
}

// A distance from a light in the colour of an 8 bit target (24 bits in red, green and blue, alpha 1 so that the copy into the atlas blends
// nothing): a float target would need float blending in a browser. 0 stays "nothing drawn".
const float R_LIGHT_DIST_MAX = 1024.0;
vec4 r_light_pack(float d) {
	float v = clamp(d / R_LIGHT_DIST_MAX, 0.0, 0.99999);
	vec3 e = fract(v * vec3(1.0, 255.0, 65025.0));
	e -= e.yzz * vec3(1.0 / 255.0, 1.0 / 255.0, 0.0);
	return vec4(e, 1.0);
}
// The atlas of the light views: the emissive map of a shape; a model's part has its own emissive map, so the glue puts the atlas in its occlusion map
// (occlusion strength tiny: the part's shading does not read it) when the part has none, and says so in material_user[2].w; other parts are lit
#if defined(KIND_MODEL)
#define R_LIGHT_ATLAS occlusion_tex
#else
#define R_LIGHT_ATLAS emissive_tex
#endif
// The shadows of the local lights (rendering/scene light_shadow.odin): the views' distances from the light, copied side by side into the
// emissive map (a float target, row 0 on top, 0 where nothing was drawn); a manual compare of the four texels around the pixel, weighted
// bilinearly, since a layer texture is no comparison sampler. `dist` is the distance of the moved pixel from the light.
#define R_LIGHT_SHADOW_TAP r_light_tap
float r_light_lit(ivec2 at, ivec2 origin, int size, float dist, float bias) {
	vec3 e = texelFetch(R_LIGHT_ATLAS, origin + clamp(at, ivec2(0), ivec2(size - 1)), 0).rgb;
	float stored = dot(e, vec3(1.0, 1.0 / 255.0, 1.0 / 65025.0)) * R_LIGHT_DIST_MAX;
	return (stored <= 0.0 || dist <= stored + bias) ? 1.0 : 0.0;
}
float r_light_tap(vec2 uv, float ref, float dist, ivec2 origin, int size) {
#if defined(KIND_MODEL)
	if (material_user[2].w < 0.5) { return 1.0; }
#endif
#ifdef R_LIGHT_ATLAS_UP
	// rows count from the bottom of the atlas: the view's tile is mirrored with it
	origin.y = textureSize(R_LIGHT_ATLAS, 0).y - size - origin.y;
	vec2 p = uv * float(size) - 0.5;
#else
	vec2 p = vec2(uv.x, 1.0 - uv.y) * float(size) - 0.5;
#endif
	ivec2 at = ivec2(floor(p));
	vec2 f = p - floor(p);
	float bias = 0.01 + 0.004 * dist;
	float a = mix(r_light_lit(at, origin, size, dist, bias), r_light_lit(at + ivec2(1, 0), origin, size, dist, bias), f.x);
	float b = mix(r_light_lit(at + ivec2(0, 1), origin, size, dist, bias), r_light_lit(at + ivec2(1, 1), origin, size, dist, bias), f.x);
	return mix(a, b, f.y);
}

float r_shadow_pcf(vec2 uv, float ref, float scale, ivec2 origin, int size);

// r_shadow_cascade of shapes.glsl on the layer's cascade c: `pcf` false is SIMPLE's single tap with its offset of one texel
float r_layer_cascade(int c, vec3 world, vec3 N, float n_dot_l, bool pcf) {
	int size = int(sun_shadow_info.z / sun_shadow_info.y + 0.5);
	float texel_world = sun_shadow_texels[c];
	float scale = pcf ? clamp(sun_shadow_texels.x / texel_world, 0.25, 1.0) : 1.0;
	float sin_theta = sqrt(max(1.0 - n_dot_l * n_dot_l, 0.0));
	float radius = pcf ? 3.0 * scale : 1.0;
	vec4 clip = sun_shadow_matrices[c] * vec4(world + N * ((radius + 0.5) * 1.41421 * sin_theta * texel_world), 1.0);
	vec3 ndc = clip.xyz / clip.w;
	vec2 uv = ndc.xy * 0.5 + 0.5;
	float depth = (ndc.z - sun_shadow_params.x) / (sun_shadow_params.y - sun_shadow_params.x);
	if (depth < 0.0 || depth > 1.0) {
		return 1.0;
	}
	float reach = (radius + 1.0) / float(size);
	if (any(lessThan(uv, vec2(-reach))) || any(greaterThan(uv, vec2(1.0 + reach)))) {
		return 1.0;
	}
	if (!pcf) {
		return r_layer_tap(uv, depth + sun_shadow_biases[c], ivec2(c, 0), size);
	}
	return r_shadow_pcf(uv, depth + sun_shadow_biases[c], scale, ivec2(c, 0), size);
}

// SIMPLE: box3d's single tap on the layer's one map (raylib's arithmetic; the layer's own `r3d_sun_shadow` darkened lit walls under a low
// sun); CASCADED: the cascade of the view distance with the official kernel, the last 10 % of a
// cascade blended into the next (r_shadow of shapes.glsl)
// it always answers: the packed map of shapes.glsl is raylib's
bool r_layer_shadow(vec3 world, vec3 N, float n_dot_l, out float value) {
	value = 1.0;
	int count = int(sun_shadow_info.x + 0.5);
	if (count == 0) {
		return true;
	}
	float view_z = -(view * vec4(world, 1.0)).z;
	// one call site of the cascade kernel, in a loop of one or two turns (the second is the blend into the next cascade): the Mali compiler of the
	// phone inlines every call site and failed to link the program with three
	int c = 0;
	int turns = 1;
	float blend = 0.0;
	bool pcf = count > 1;
	if (pcf) {
		c = r3d_sun_shadow_cascade(view_z);
		if (c < count - 1) {
			float far_z = sun_shadow_splits[c];
			float near_z = c == 0 ? 0.0 : sun_shadow_splits[max(c - 1, 0)];
			float blend_start = mix(far_z, near_z, 0.1);
			if (view_z > blend_start) {
				turns = 2;
				blend = (view_z - blend_start) / (far_z - blend_start);
			}
		}
	}
	for (int k = 0; k < turns; k++) {
		float v = r_layer_cascade(min(c + k, 3), world, N, n_dot_l, pcf);
		value = k == 0 ? v : mix(value, v, blend);
	}
	return true;
}
//R_SHAPES

#if defined(R_LAYER_CASTER)
void main() {
#if defined(R_LIGHT_VIEW)
	// the tile's neighbours are in reach of a big triangle: only what falls in the tile counts
	if (any(greaterThan(abs(v_light_clip.xy), vec2(v_light_clip.z)))) {
		discard;
	}
#if defined(R_TILE_CLEAR)
	frag_color = vec4(0.0);
	return;
#endif
	// the view of a local light: the camera is the light, the colour is the distance of the surface from it
	vec3 light_pos = camera_position.xyz;
	float light_dist = length(v_world - light_pos);
#if defined(KIND_MODEL)
	// a Mask part is cut by its alpha
	vec4 cut = tint;
	if (flags.x > 0.5) { cut *= vec4(1.0, 1.0, 1.0, texture(albedo_tex, v_uv).a); }
	if (flags.z > 0.0 && cut.a < flags.z) { discard; }
#endif
#endif
#if defined(KIND_SPHERE) || defined(KIND_CAPSULE)
#if defined(R_LIGHT_VIEW)
	vec3 rd = (v_world - light_pos) / max(light_dist, 1e-6);
#else
	vec3 rd = -sun_direction.xyz;
#endif
#if defined(KIND_CAPSULE)
	float extent = v_params.x + v_params.y;
#else
	float extent = v_params.x;
#endif
	// from outside of the proxy box: without culling its back faces are drawn too
#if defined(R_LIGHT_VIEW)
	vec3 ro = light_pos;
#else
	vec3 ro = v_world - rd * (4.0 * extent);
#endif
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	vec3 n;
	bool hit = r_capsule_hit(ro, rd, v_center, vec3(v_row0.x, v_row1.x, v_row2.x), v_params.x, v_params.y, t, n, coverage);
#else
	bool hit = r_sphere_hit(ro, rd, v_center, v_params.x, t, coverage);
#endif
	if (!hit || coverage < 0.5) {
		discard;
	}
	vec4 clip = view_proj * vec4(ro + t * rd, 1.0);
	gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;
#if defined(R_LIGHT_VIEW)
	light_dist = t;
#endif
#endif
#if defined(R_LIGHT_VIEW)
	frag_color = r_light_pack(light_dist);
#else
	frag_color = vec4(0.0);
#endif
}
#else
void main() {
	vec3 eye = camera_position.xyz;
	vec3 sun_dir = material_user[0].xyz;
	vec4 sun = material_user[1];
	vec2 tone = material_user[2].xy;
#if defined(KIND_MODEL)
	// the base colour texture is sRGB, the factor linear (the glue decodes an untextured part's colour)
	vec4 base = tint;
	if (flags.x > 0.5) {
		vec4 texel = texture(albedo_tex, v_uv);
		base *= vec4(pow(texel.rgb, vec3(2.2)), texel.a);
	}
	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}
#if defined(R_DEPTH_ONLY)
	R_OUT(v_world, vec4(0.0));
#else
	vec3 V = normalize(eye - v_world);
	vec3 n = normalize(v_normal);
	if (dot(n, V) < 0.0) {
		n = -n;
	}
	vec3 surface_n = n;
	if (normal_params.x > 0.5) {
		// the frame from the screen derivatives, as model_sky.glsl
		vec3 dp1 = dFdx(v_world);
		vec3 dp2 = dFdy(v_world);
		vec2 duv1 = dFdx(v_uv);
		vec2 duv2 = dFdy(v_uv);
		float det = duv1.x * duv2.y - duv2.x * duv1.y;
		vec3 tangent = (dp1 * duv2.y - dp2 * duv1.y) / (abs(det) > 1e-20 ? det : 1.0);
		vec3 bitangent_ref = -(dp2 * duv1.x - dp1 * duv2.x) / (abs(det) > 1e-20 ? det : 1.0);
		if (abs(det) > 1e-20 && dot(tangent, tangent) > 1e-20) {
			vec3 t = normalize(tangent - n * dot(n, tangent));
			vec3 b = cross(n, t);
			if (dot(b, bitangent_ref) < 0.0) {
				b = -b;
			}
			vec3 local = texture(normal_tex, v_uv).rgb * 2.0 - 1.0;
			vec3 bent = t * (local.x * normal_params.y) + b * (local.y * normal_params.y) + n * local.z;
			if (dot(bent, bent) > 1e-12) {
				n = normalize(bent);
			}
		}
	}
	// the glue always sets the metal fields: the part's factors, or what the plain material has
	float metallic = surface_params.z;
	float roughness = surface_params.w;
	if (surface_params.y > 1.5) {
		vec3 mr = texture(metal_tex, v_uv).rgb;
		roughness *= mr.g;
		metallic *= mr.b;
	}
	metallic = clamp(metallic, 0.0, 1.0);
	roughness = clamp(roughness, 0.0, 1.0);
	float occlusion = 1.0;
	if (surface_params.x > 0.0) {
		occlusion -= surface_params.x * (1.0 - texture(occlusion_tex, v_uv).r);
	}
	vec3 emissive = emissive_params.rgb;
	if (emissive_params.a > 0.5) {
		emissive *= pow(texture(emissive_tex, v_uv).rgb, vec3(2.2));
	}
	float n_dot_l = max(dot(surface_n, sun_dir), 0.0);
	float shadow = n_dot_l > 0.0 ? r_shadow(v_world, eye, surface_n, n_dot_l) : 1.0;
	vec3 direct = brdf_evaluate(n, V, sun_dir, sun.rgb * shadow, base.rgb, metallic, roughness) + r_local_lights(v_world, n, V, base.rgb, metallic, roughness);
	vec3 ambient = base.rgb * sun.a;
	if (sun.a <= 0.0) { ambient = r_ibl(n, V, base.rgb, metallic, roughness); }
	ambient *= R_AO_TERM * occlusion;
	float alpha = pipeline_params.y > 0.5 ? base.a : 1.0;
	frag_color = vec4(r_tonemap(direct + ambient + emissive, tone) * alpha, alpha);
#endif
#elif defined(KIND_SKY)
	frag_color = r_sky(v_world, material_user[3].xyz, vec2(material_user[0].w, material_user[1].w), vec2(material_user[2].w, material_user[3].w));
	gl_FragDepth = 0.0;
#elif defined(KIND_TRIANGLE)
	vec3 n = normalize(v_params.xyz);
	if (dot(n, eye - v_world) < 0.0) {
		n = -n;
	}
	vec3 base = r_ground(v_world, n, v_color.rgb, v_material, material_user[3]);
	R_OUT(v_world, r_shade(n, normalize(eye - v_world), sun_dir, sun, base, v_material, v_color.a, tone, v_world, eye));
#elif defined(KIND_CUBE)
	vec3 n = r_flat_normal(v_world, eye);
	R_OUT(v_world, r_shade(n, normalize(eye - v_world), sun_dir, sun, v_color.rgb, v_material, v_color.a, tone, v_world, eye));
#else
	vec3 rd = normalize(v_world - eye);
	float t;
	float coverage;
#if defined(KIND_CAPSULE)
	vec3 n;
	vec3 axis = vec3(v_row0.x, v_row1.x, v_row2.x);
	bool hit = r_capsule_hit(eye, rd, v_center, axis, v_params.x, v_params.y, t, n, coverage);
	vec3 surface = r_ring_surface(r_to_object(n, v_row0, v_row1, v_row2), v_color.rgb, 0.0);
#else
	bool hit = r_sphere_hit(eye, rd, v_center, v_params.x, t, coverage);
	vec3 n = normalize(eye + t * rd - v_center);
	vec3 surface = r_ring_surface(r_to_object(n, v_row0, v_row1, v_row2), v_color.rgb, 1.0);
#endif
	if (!hit) {
		discard;
	}
	vec3 world = eye + t * rd;
	vec4 clip = view_proj * vec4(world, 1.0);
	gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;
	// multisampled with alpha-to-coverage (material_user[2].w 1): the colour stays whole and the alpha carries the coverage, which the
	// hardware turns into covered samples; else the silhouette is blended by its coverage
	bool a2c = material_user[2].w > 0.5;
	vec4 shaded = r_shade(n, -rd, sun_dir, sun, surface, v_material, v_color.a * (a2c ? 1.0 : coverage), tone, world, eye);
	if (a2c) { shaded.a *= coverage; }
	R_OUT(world, shaded);
#endif
}
#endif

#endif
