// rendering/glue_karl2d: a model lit by the sky (`ModelDraw(..., environment = pixels)`), a custom shader of the 3D layer (GL and WebGL 2; the backend puts the
// version header, R3D_VERTEX or R3D_FRAGMENT and the layer's r3d_common.glsl in front). The glue splices rendering/shaders/lighting.glsl at the
// R_LIGHTING line. The same light as the raylib glue's shader with its environment on: the sun term of the plain look (0.78 * n.l, in shadow
// none), the image based light of the atlas (`r_ibl`, scaled by `material_user[0].x` to the brightness of the flat 0.22 ambient) in place of it, darkened by the occlusion map, the metal highlight and
// the emissive colour on top. The atlas is bound as the ramp texture (the built-in toon light is not used here). With `ambient_occlusion` the layer's user
// texture holds the visibility of the ambient occlusion passes (material_user[0].y), which multiplies the part's occlusion map. model_sky.hlsl is the D3D11 twin.

VARYING vec3 v_world_pos;
VARYING vec3 v_normal;
VARYING vec2 v_uv;
VARYING vec4 v_tint;
VARYING float v_view_depth;

#ifdef R3D_VERTEX

void main() {
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec3 world = transform_point(r0, r1, r2, a_position);
	v_world_pos = world;
	v_normal = normalize(transform_direction(r0, r1, r2, a_normal));
	v_uv = a_uv;
	v_tint = fetch_instance(gl_InstanceID, 3);
	v_view_depth = -(view * vec4(world, 1.0)).z;
	gl_Position = view_proj * vec4(world, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

#define R_IBL_TEXEL(p) texelFetch(ramp_tex, p, 0)
//R_LIGHTING

layout(location = 0) out vec4 frag_color;

void main() {
	vec4 base = tint * v_tint;
	if (flags.x > 0.5) {
		base *= texture(albedo_tex, v_uv);
	}
	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}
	vec3 n = normalize(v_normal);
	vec3 v = normalize(camera_position.xyz - v_world_pos);
	if (pipeline_params.x > 0.5 && dot(n, v) < 0.0) {
		n = -n;
	}
	vec3 surface_n = n;
	if (normal_params.x > 0.5) {
		// the frame from the screen derivatives, as the layer's built-in shader has it
		vec3 dp1 = dFdx(v_world_pos);
		vec3 dp2 = dFdy(v_world_pos);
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
	vec3 l = sun_direction.xyz;
	float ndl = dot(n, l);
	float shadowed = r3d_sun_shadow(v_world_pos, surface_n, dot(surface_n, l), v_view_depth);
	float direct = 0.78 * max(ndl, 0.0) * shadowed;
	// the part's occlusion map, times the visibility of the ambient occlusion passes when material_user[0].y says so (the layer's user texture,
	// read at the pixel; kept under 1, XeGTAO's goes up to its occlusion scale 1.5, so it only takes light away), as raylib's shader has them
	float ao = 1.0;
	if (surface_params.x > 0.0) {
		ao -= surface_params.x * (1.0 - texture(occlusion_tex, v_uv).r);
	}
	if (material_user[0].y > 0.5) {
		ao *= min(texelFetch(user_tex, ivec2(gl_FragCoord.xy), 0).r, 1.0);
	}
	float metallic = 0.0;
	float roughness = 1.0;
	vec3 spec = vec3(0.0);
	if (surface_params.y > 0.5) {
		metallic = surface_params.z;
		roughness = surface_params.w;
		if (surface_params.y > 1.5) {
			vec3 mr = texture(metal_tex, v_uv).rgb;
			roughness *= mr.g;
			metallic *= mr.b;
		}
		metallic = clamp(metallic, 0.0, 1.0);
		roughness = clamp(roughness, 0.0, 1.0);
		vec3 hv = normalize(l + v);
		float shininess = 4.0 + 252.0 * (1.0 - roughness) * (1.0 - roughness);
		float highlight = ndl > 0.0 ? pow(clamp(dot(n, hv), 0.0, 1.0), shininess) * shadowed : 0.0;
		spec = (vec3(0.04 * (1.0 - metallic)) + base.rgb * metallic) * highlight;
	}
	vec3 emit = emissive_params.rgb;
	if (emissive_params.a > 0.5) {
		emit *= texture(emissive_tex, v_uv).rgb;
	}
	vec3 color = base.rgb * direct * (1.0 - 0.65 * metallic) + r_ibl(n, v, base.rgb, metallic, roughness) * (material_user[0].x * ao) + spec + emit;
	frag_color = vec4(color, base.a);
}

#endif
