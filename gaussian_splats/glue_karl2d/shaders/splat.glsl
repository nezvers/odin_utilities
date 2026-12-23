// Gaussian splats of `gaussian_splats` for the 3D layer of the Karl2D fork (GLSL, GL and WebGL2), a custom shader (`R3d_Shader_Source`), after null3D's splats.wgsl: the instance rows are the factored covariance (row r = the r components of the three axes, then the centre), the tint texel is the colour, the vertex stage repeats SplatProject (EWA: camera rotation, perspective Jacobian, 0.3 low pass, closed form ellipse) and spans the quad along the screen ellipse in pixels, the pixel stage is the falloff of ProjectedAlpha. The layer's own camera is not used: the picture is in pixels of the View.
// Inputs: material_user[0] = (rotation row 0, focal x), [1] = (rotation row 1, focal y (negative: screen y is down)), [2] = (rotation row 2, width), [3] = (shift = -rotation * eye, height).

VARYING vec2 v_corner;
FLAT_VARYING vec4 v_colour;

#ifdef R3D_VERTEX

void main() {
	vec4 r0 = fetch_instance(gl_InstanceID, 0);
	vec4 r1 = fetch_instance(gl_InstanceID, 1);
	vec4 r2 = fetch_instance(gl_InstanceID, 2);
	vec3 centre = vec3(r0.w, r1.w, r2.w);
	vec3 axis0 = vec3(r0.x, r1.x, r2.x);
	vec3 axis1 = vec3(r0.y, r1.y, r2.y);
	vec3 axis2 = vec3(r0.z, r1.z, r2.z);
	vec3 rot0 = material_user[0].xyz;
	vec3 rot1 = material_user[1].xyz;
	vec3 rot2 = material_user[2].xyz;
	vec2 focal = vec2(material_user[0].w, material_user[1].w);
	vec2 size = vec2(material_user[2].w, material_user[3].w);
	vec3 shift = material_user[3].xyz;
	v_colour = fetch_instance(gl_InstanceID, 3);
	v_corner = a_uv * 2.0 - 1.0;
	vec3 t = vec3(dot(rot0, centre), dot(rot1, centre), dot(rot2, centre)) + shift;

	if (t.z < 1e-4) {
		gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
		return;
	}

	vec2 limit = 1.3 * size * 0.5 / abs(focal);
	float x = clamp(t.x / t.z, -limit.x, limit.x) * t.z;
	float y = clamp(t.y / t.z, -limit.y, limit.y) * t.z;
	float iz = 1.0 / t.z;
	vec3 row0 = vec3(focal.x * iz, 0.0, -focal.x * x * iz * iz);
	vec3 row1 = vec3(0.0, focal.y * iz, -focal.y * y * iz * iz);
	vec3 m0 = vec3(dot(rot0, axis0), dot(rot1, axis0), dot(rot2, axis0));
	vec3 m1 = vec3(dot(rot0, axis1), dot(rot1, axis1), dot(rot2, axis1));
	vec3 m2 = vec3(dot(rot0, axis2), dot(rot1, axis2), dot(rot2, axis2));
	vec3 u = vec3(dot(row0, m0), dot(row0, m1), dot(row0, m2));
	vec3 v = vec3(dot(row1, m0), dot(row1, m1), dot(row1, m2));
	float a = dot(u, u) + 0.3;
	float b = dot(u, v);
	float c = dot(v, v) + 0.3;
	float mid = 0.5 * (a + c);
	float radius = sqrt(0.25 * (a - c) * (a - c) + b * b);
	float l1 = mid + radius;
	float l2 = max(mid - radius, 1e-6);
	vec2 dir = abs(b) > 1e-12 ? normalize(vec2(b, l1 - a)) : (a >= c ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
	vec2 major = dir * 2.0 * sqrt(l1);
	vec2 minor = vec2(-dir.y, dir.x) * 2.0 * sqrt(l2);
	vec2 px = size * 0.5 + focal * t.xy * iz + v_corner.x * major + v_corner.y * minor;
	gl_Position = vec4(px.x / size.x * 2.0 - 1.0, 1.0 - px.y / size.y * 2.0, 0.0, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

const float EDGE = 0.1353352832366127;

void main() {
	float r2 = dot(v_corner, v_corner);
	if (r2 >= 1.0) discard;
	float alpha = v_colour.a * (exp(-2.0 * r2) - EDGE) / (1.0 - EDGE);
	if (alpha < 1.0 / 255.0) discard;
	frag_color = vec4(v_colour.rgb, alpha);
}

#endif
