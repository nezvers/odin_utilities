// Gaussian splats of `gaussian_splats` for the 3D layer of the Karl2D fork (GLSL, GL and WebGL2), a custom shader (`R3d_Shader_Source`), after null3D's splats.wgsl: the instance rows are the factored covariance (row r = the r components of the three axes, then the centre), the tint texel is the colour, the vertex stage repeats SplatProject (EWA: camera rotation, perspective Jacobian, 0.3 low pass, closed form ellipse) and spans the quad along the screen ellipse in pixels, the pixel stage is the falloff of ProjectedAlpha. The layer's own camera is not used: the picture is in pixels of the View.
// Per instance: texel 4 = (direction from the eye in the frame of the file, splat id or -1) for the spherical harmonics. Inputs: material_user[0] = (rotation row 0, focal x), [1] = (rotation row 1, focal y (negative: screen y is down)), [2] = (rotation row 2, width), [3] = (shift = -rotation * eye, height; negative when the target is flipped).

VARYING vec2 v_corner;
FLAT_VARYING vec4 v_colour;
FLAT_VARYING float v_depth;
FLAT_VARYING float v_extent;
FLAT_VARYING vec2 v_slope;
// a local light's view (material_user[1].x = 1 in a cascade): the clip position before it moves into its tile (x, y, w), the splat's centre for the distance
VARYING vec3 v_light_clip;
FLAT_VARYING vec3 v_centre;

#ifdef R3D_VERTEX

// Spherical harmonics (sh.odin): the coefficients of splat `id` are SH_TEXELS = 12 RGBA texels of the albedo texture (a float texture made by
// DrawerSetSh, degree 3 layout: red 0..14, green 15..29, blue 30..44), `d` is the unit direction from the eye in the frame of the file.
float sh_channel(float c[48], int o, vec3 d) {
	float x = d.x;
	float y = d.y;
	float z = d.z;
	float xx = x * x;
	float yy = y * y;
	float zz = z * z;
	float xy = x * y;
	float yz = y * z;
	float xz = x * z;
	float v = -0.4886025119029199 * y * c[o] + 0.4886025119029199 * z * c[o + 1] - 0.4886025119029199 * x * c[o + 2];
	v += 1.0925484305920792 * xy * c[o + 3] - 1.0925484305920792 * yz * c[o + 4] + 0.31539156525252005 * (2.0 * zz - xx - yy) * c[o + 5] - 1.0925484305920792 * xz * c[o + 6] + 0.5462742152960396 * (xx - yy) * c[o + 7];
	v += -0.5900435899266435 * y * (3.0 * xx - yy) * c[o + 8] + 2.890611442640554 * xy * z * c[o + 9] - 0.4570457994644658 * y * (4.0 * zz - xx - yy) * c[o + 10];
	v += 0.3731763325901154 * z * (2.0 * zz - 3.0 * xx - 3.0 * yy) * c[o + 11] - 0.4570457994644658 * x * (4.0 * zz - xx - yy) * c[o + 12] + 1.445305721320277 * z * (xx - yy) * c[o + 13] - 0.5900435899266435 * x * (xx - 3.0 * yy) * c[o + 14];
	return v;
}

vec3 sh_offset(vec3 d, int id) {
	ivec2 at = ivec2((id & 255) * 12, id >> 8);
	float c[48];
	for (int k = 0; k < 12; k++) {
		vec4 texel = texelFetch(albedo_tex, at + ivec2(k, 0), 0);
		c[4 * k] = texel.x;
		c[4 * k + 1] = texel.y;
		c[4 * k + 2] = texel.z;
		c[4 * k + 3] = texel.w;
	}
	return vec3(sh_channel(c, 0, d), sh_channel(c, 15, d), sh_channel(c, 30, d));
}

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
	vec2 size = vec2(material_user[2].w, abs(material_user[3].w));
	float flip = material_user[3].w < 0.0 ? -1.0 : 1.0; // a render texture is stored upside down on GL: the layer flips its projection, this shader flips its clip y
	vec3 shift = material_user[3].xyz;
	v_colour = fetch_instance(gl_InstanceID, 3);
	vec4 sh = fetch_instance(gl_InstanceID, 4); // direction in the file frame, splat id (negative: no harmonics)
	if (sh.w >= 0.0) {
		v_colour.rgb = clamp(v_colour.rgb + sh_offset(normalize(sh.xyz), int(sh.w + 0.5)), 0.0, 1.0);
	}
	v_corner = a_uv * 2.0 - 1.0;
	// a shadow cascade (material_user[3].w = 0, the cutoff in material_user[3].x): the layer's camera is the light and its projection orthographic, so the
	// covariance projects through the rows of view_proj with no perspective term; depth only
	if (material_user[3].w == 0.0) {
		vec4 lx = vec4(view_proj[0][0], view_proj[1][0], view_proj[2][0], view_proj[3][0]);
		vec4 ly = vec4(view_proj[0][1], view_proj[1][1], view_proj[2][1], view_proj[3][1]);
		vec4 lz = vec4(view_proj[0][2], view_proj[1][2], view_proj[2][2], view_proj[3][2]);
		vec3 cu = vec3(dot(lx.xyz, axis0), dot(lx.xyz, axis1), dot(lx.xyz, axis2));
		vec3 cv = vec3(dot(ly.xyz, axis0), dot(ly.xyz, axis1), dot(ly.xyz, axis2));
		float ca = dot(cu, cu) + 1e-6;
		float cb = dot(cu, cv);
		float cc = dot(cv, cv) + 1e-6;
		float cmid = 0.5 * (ca + cc);
		float cradius = sqrt(0.25 * (ca - cc) * (ca - cc) + cb * cb);
		float cl1 = cmid + cradius;
		float cl2 = max(cmid - cradius, 1e-9);
		vec2 cdir = abs(cb) > 1e-12 ? normalize(vec2(cb, cl1 - ca)) : (ca >= cc ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
		vec2 cmajor = cdir * 2.0 * sqrt(cl1);
		vec2 cminor = vec2(-cdir.y, cdir.x) * 2.0 * sqrt(cl2);
		vec4 c4 = vec4(centre, 1.0);
		v_light_clip = vec3(0.0, 0.0, 1.0);
		v_centre = centre;
		if (material_user[1].x > 0.5) {
			// a light's view: perspective, so the axes project through the derivative of x / w; the quad is laid out in the view's NDC and given its w back,
			// then moves into its tile as the shapes' casters do (shapes_karl2d.glsl r_light_remap): material_user[0].yzw = origin x, y and atlas width, [1].y = height
			vec4 lw = vec4(view_proj[0][3], view_proj[1][3], view_proj[2][3], view_proj[3][3]);
			float cw = max(dot(lw, c4), 1e-4);
			vec2 ndc = vec2(dot(lx, c4), dot(ly, c4)) / cw;
			vec3 wa = vec3(dot(lw.xyz, axis0), dot(lw.xyz, axis1), dot(lw.xyz, axis2));
			vec3 pu = (cu - ndc.x * wa) / cw;
			vec3 pv = (cv - ndc.y * wa) / cw;
			float pa = dot(pu, pu) + 1e-6;
			float pb = dot(pu, pv);
			float pc = dot(pv, pv) + 1e-6;
			float pmid = 0.5 * (pa + pc);
			float pradius = sqrt(0.25 * (pa - pc) * (pa - pc) + pb * pb);
			float pl1 = pmid + pradius;
			float pl2 = max(pmid - pradius, 1e-9);
			vec2 pdir = abs(pb) > 1e-12 ? normalize(vec2(pb, pl1 - pa)) : (pa >= pc ? vec2(1.0, 0.0) : vec2(0.0, 1.0));
			vec2 pmajor = pdir * 2.0 * sqrt(pl1);
			vec2 pminor = vec2(-pdir.y, pdir.x) * 2.0 * sqrt(pl2);
			vec2 xy = ndc + v_corner.x * pmajor + v_corner.y * pminor;
			gl_Position = vec4(xy * cw, dot(lz, c4), cw);
			vec4 tile = vec4(material_user[0].yzw, material_user[1].y);
			gl_Position.x *= tile.z / tile.w;
			v_light_clip = vec3(gl_Position.xy, gl_Position.w);
			float tile_size = 1024.0;
			gl_Position.xy = gl_Position.xy * vec2(tile_size / tile.z, tile_size / tile.w)
				+ gl_Position.w * vec2(tile_size / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - tile_size / tile.w - 2.0 * tile.y / tile.w);
			return;
		}
		gl_Position = vec4(vec2(dot(lx, c4), dot(ly, c4)) + v_corner.x * cmajor + v_corner.y * cminor, dot(lz, c4), 1.0);
		return;
	}
	vec3 t = vec3(dot(rot0, centre), dot(rot1, centre), dot(rot2, centre)) + shift;
	v_depth = t.z;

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
	// the depth given the pixel (project.odin): its mean moves along the quad by the slope, its spread is what the screen position leaves of the thickness
	vec3 zAxes = vec3(dot(rot2, axis0), dot(rot2, axis1), dot(rot2, axis2));
	vec2 sz = vec2(dot(zAxes, u), dot(zAxes, v));
	float det = max(a * c - b * b, 1e-12);
	vec2 slope = vec2(c * sz.x - b * sz.y, a * sz.y - b * sz.x) / det;
	v_extent = 2.0 * sqrt(max(dot(zAxes, zAxes) - dot(sz, slope), 0.0));
	v_slope = vec2(dot(slope, major), dot(slope, minor));
	vec2 px = size * 0.5 + focal * t.xy * iz + v_corner.x * major + v_corner.y * minor;
	// z = 1: the nearest depth (reversed Z), so a picture drawn under the splats with the 2D layer (the objects) does not hide them; the splats write no depth
	gl_Position = vec4(px.x / size.x * 2.0 - 1.0, flip * (1.0 - px.y / size.y * 2.0), 1.0, 1.0);
}

#endif

#ifdef R3D_FRAGMENT

layout(location = 0) out vec4 frag_color;

const float EDGE = 0.1353352832366127;

vec3 srgb_decode(vec3 c) {
	return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));
}

void main() {
	float r2 = dot(v_corner, v_corner);
	if (r2 >= 1.0) discard;
	float alpha = v_colour.a * (exp(-2.0 * r2) - EDGE) / (1.0 - EDGE);
	if (material_user[3].w == 0.0) {
		// a shadow cascade: depth only, where the splat is at least the cutoff opaque
		if (alpha < material_user[3].x) discard;
		if (material_user[1].x > 0.5) {
			// a light's view: the neighbours of the tile are in reach of a big quad, and the colour is the distance from the light (r_light_pack)
			if (any(greaterThan(abs(v_light_clip.xy), vec2(v_light_clip.z)))) discard;
			float v = clamp(length(v_centre - camera_position.xyz) / 1024.0, 0.0, 0.99999);
			vec3 e = fract(v * vec3(1.0, 255.0, 65025.0));
			e -= e.yzz * vec3(1.0 / 255.0, 1.0 / 255.0, 0.0);
			frag_color = vec4(e, 1.0);
			return;
		}
		frag_color = vec4(0.0);
		return;
	}
	// the fade at the objects (objects.odin): their depth is the emissive map (one float a pixel, row 0 on top), the softness is material.emissive.x;
	// emissive.y = 1: the depth is rendering's (HookScene: drawn by the graphics card, rows as the target's, 0 where nothing was drawn), any softness
	bool drawn = emissive_params.y > 0.5;
	if (emissive_params.w > 0.5 && (emissive_params.x > 0.0 || drawn)) {
		ivec2 size = textureSize(emissive_tex, 0);
		int width = int(material_user[2].w);
		int height = int(abs(material_user[3].w));
		int px = int(gl_FragCoord.x);
		// a render texture is stored upside down on GL (the vertex shader flips clip y then): its row r is the picture row r
		int py = (drawn || material_user[3].w < 0.0) ? int(gl_FragCoord.y) : height - 1 - int(gl_FragCoord.y);
		ivec2 at = ivec2(min(px * size.x / width, size.x - 1), min(py * size.y / height, size.y - 1));
		// the chord of the ellipsoid along this pixel's ray: its half length falls to 0 at the quad's edge
		float reach = v_extent * sqrt(1.0 - r2);
		float middle = v_depth + dot(v_slope, v_corner);
		float objects = texelFetch(emissive_tex, at, 0).r;
		objects = objects > 0.0 ? objects : 1e9;
		float fade = clamp((objects - (middle - reach)) / max(emissive_params.x + 2.0 * reach, 1e-6), 0.0, 1.0);
		alpha *= fade * fade * (3.0 - 2.0 * fade);
	}
	if (alpha < 1.0 / 255.0) discard;
	// emissive.z = 1: the target is linear light (rendering's float target), the colours are display colours; 2: premultiplied (the half pass's target)
	vec3 rgb = mod(emissive_params.z, 2.0) > 0.5 ? srgb_decode(v_colour.rgb) : v_colour.rgb;
	frag_color = vec4(emissive_params.z > 1.5 ? rgb * alpha : rgb, alpha);
}

#endif
