// rendering/glue_karl2d: the prepass of the ambient occlusion of a model (`ModelDraw(..., ambient_occlusion = true)`), a custom shader of the 3D layer (GL and
// WebGL 2; the backend puts the version header, R3D_VERTEX or R3D_FRAGMENT and the layer's r3d_common.glsl in front). It writes the positive linear view depth
// of the opaque and masked parts (a masked texel under its cutoff is cut, as in the picture). model_depth.hlsl is the D3D11 twin.

VARYING vec2 v_uv;
VARYING vec4 v_tint;
VARYING float v_view_depth;

#ifdef R3D_VERTEX

void main() {
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec3 world = transform_point(r0, r1, r2, a_position);
	v_uv = a_uv;
	v_tint = fetch_instance(gl_InstanceID, 3);
	v_view_depth = -(view * vec4(world, 1.0)).z;
	gl_Position = view_proj * vec4(world, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

void main() {
	vec4 base = tint * v_tint;
	if (flags.x > 0.5) {
		base *= texture(albedo_tex, v_uv);
	}
	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}
	frag_color = vec4(v_view_depth);
}

#endif
