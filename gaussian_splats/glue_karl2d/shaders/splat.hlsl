// Gaussian splats of `gaussian_splats` for the 3D layer of the Karl2D fork (HLSL, D3D11), a custom shader (`R3d_Shader_Source`): the same math as splat.glsl, see there. The backend compiles r3d_common_d3d11.hlsl followed by this file.

struct SPLAT_OUT {
	float4 clip : SV_Position;
	float2 corner : TEXCOORD0;
	nointerpolation float4 colour : TEXCOORD1;
	nointerpolation float depth : TEXCOORD2;
	nointerpolation float extent : TEXCOORD3;
	nointerpolation float2 slope : TEXCOORD4;
	float3 lightclip : TEXCOORD5;
	nointerpolation float3 centre : TEXCOORD6;
};

// Spherical harmonics (sh.odin): see splat.glsl. The coefficients are 12 RGBA texels of the albedo texture a splat.
float sh_channel(float c[48], int o, float3 d) {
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

float3 sh_offset(float3 d, int id) {
	int2 at = int2((id & 255) * 12, id >> 8);
	float c[48];
	[unroll] for (int k = 0; k < 12; k++) {
		float4 texel = albedo_tex.Load(int3(at.x + k, at.y, 0));
		c[4 * k] = texel.x;
		c[4 * k + 1] = texel.y;
		c[4 * k + 2] = texel.z;
		c[4 * k + 3] = texel.w;
	}
	return float3(sh_channel(c, 0, d), sh_channel(c, 15, d), sh_channel(c, 30, d));
}

SPLAT_OUT vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float3 centre = float3(r0.w, r1.w, r2.w);
	float3 axis0 = float3(r0.x, r1.x, r2.x);
	float3 axis1 = float3(r0.y, r1.y, r2.y);
	float3 axis2 = float3(r0.z, r1.z, r2.z);
	float3 rot0 = material_user[0].xyz;
	float3 rot1 = material_user[1].xyz;
	float3 rot2 = material_user[2].xyz;
	float2 focal = float2(material_user[0].w, material_user[1].w);
	float2 size = float2(material_user[2].w, material_user[3].w);
	float3 shift = material_user[3].xyz;

	SPLAT_OUT o;
	o.colour = fetch_instance(v.instance, 3);
	float4 sh = fetch_instance(v.instance, 4);
	if (sh.w >= 0.0) {
		o.colour.rgb = clamp(o.colour.rgb + sh_offset(normalize(sh.xyz), int(sh.w + 0.5)), 0.0, 1.0);
	}
	o.corner = v.uv * 2.0 - 1.0;
	o.clip = float4(2.0, 2.0, 2.0, 1.0);
	o.depth = 0.0;
	o.extent = 0.0;
	o.slope = float2(0.0, 0.0);
	o.lightclip = float3(0.0, 0.0, 1.0);
	o.centre = centre;
	// a shadow cascade (material_user[3].w = 0, the cutoff in material_user[3].x): the layer's camera is the light and its projection orthographic, so the
	// covariance projects through the rows of view_proj with no perspective term; depth only
	if (material_user[3].w == 0.0) {
		float3 cu = float3(dot(view_proj[0].xyz, axis0), dot(view_proj[0].xyz, axis1), dot(view_proj[0].xyz, axis2));
		float3 cv = float3(dot(view_proj[1].xyz, axis0), dot(view_proj[1].xyz, axis1), dot(view_proj[1].xyz, axis2));
		float ca = dot(cu, cu) + 1e-6;
		float cb = dot(cu, cv);
		float cc = dot(cv, cv) + 1e-6;
		float cmid = 0.5 * (ca + cc);
		float cradius = sqrt(0.25 * (ca - cc) * (ca - cc) + cb * cb);
		float cl1 = cmid + cradius;
		float cl2 = max(cmid - cradius, 1e-9);
		float2 cdir = abs(cb) > 1e-12 ? normalize(float2(cb, cl1 - ca)) : (ca >= cc ? float2(1.0, 0.0) : float2(0.0, 1.0));
		float2 cmajor = cdir * 2.0 * sqrt(cl1);
		float2 cminor = float2(-cdir.y, cdir.x) * 2.0 * sqrt(cl2);
		float4 c4 = float4(centre, 1.0);
		float4 lit = mul(view_proj, c4);
		if (material_user[1].x > 0.5) {
			// a light's view: see splat.glsl
			float cw = max(lit.w, 1e-4);
			float2 ndc = lit.xy / cw;
			float3 wa = float3(dot(view_proj[3].xyz, axis0), dot(view_proj[3].xyz, axis1), dot(view_proj[3].xyz, axis2));
			float3 pu = (cu - ndc.x * wa) / cw;
			float3 pv = (cv - ndc.y * wa) / cw;
			float pa = dot(pu, pu) + 1e-6;
			float pb = dot(pu, pv);
			float pc = dot(pv, pv) + 1e-6;
			float pmid = 0.5 * (pa + pc);
			float pradius = sqrt(0.25 * (pa - pc) * (pa - pc) + pb * pb);
			float pl1 = pmid + pradius;
			float pl2 = max(pmid - pradius, 1e-9);
			float2 pdir = abs(pb) > 1e-12 ? normalize(float2(pb, pl1 - pa)) : (pa >= pc ? float2(1.0, 0.0) : float2(0.0, 1.0));
			float2 pmajor = pdir * 2.0 * sqrt(pl1);
			float2 pminor = float2(-pdir.y, pdir.x) * 2.0 * sqrt(pl2);
			float2 xy = ndc + o.corner.x * pmajor + o.corner.y * pminor;
			o.clip = float4(xy * cw, lit.z, cw);
			float4 tile = float4(material_user[0].yzw, material_user[1].y);
			o.clip.x *= tile.z / tile.w;
			o.lightclip = float3(o.clip.xy, o.clip.w);
			float tile_size = 1024.0;
			o.clip.xy = o.clip.xy * float2(tile_size / tile.z, tile_size / tile.w)
				+ o.clip.w * float2(tile_size / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - tile_size / tile.w - 2.0 * tile.y / tile.w);
			return o;
		}
		o.clip = float4(lit.xy + o.corner.x * cmajor + o.corner.y * cminor, lit.z, 1.0);
		return o;
	}
	float3 t = float3(dot(rot0, centre), dot(rot1, centre), dot(rot2, centre)) + shift;
	o.depth = t.z;

	if (t.z < 1e-4) {
		return o;
	}

	float2 limit = 1.3 * size * 0.5 / abs(focal);
	float x = clamp(t.x / t.z, -limit.x, limit.x) * t.z;
	float y = clamp(t.y / t.z, -limit.y, limit.y) * t.z;
	float iz = 1.0 / t.z;
	float3 row0 = float3(focal.x * iz, 0.0, -focal.x * x * iz * iz);
	float3 row1 = float3(0.0, focal.y * iz, -focal.y * y * iz * iz);
	float3 m0 = float3(dot(rot0, axis0), dot(rot1, axis0), dot(rot2, axis0));
	float3 m1 = float3(dot(rot0, axis1), dot(rot1, axis1), dot(rot2, axis1));
	float3 m2 = float3(dot(rot0, axis2), dot(rot1, axis2), dot(rot2, axis2));
	float3 u = float3(dot(row0, m0), dot(row0, m1), dot(row0, m2));
	float3 w = float3(dot(row1, m0), dot(row1, m1), dot(row1, m2));
	float a = dot(u, u) + 0.3;
	float b = dot(u, w);
	float c = dot(w, w) + 0.3;
	float mid = 0.5 * (a + c);
	float radius = sqrt(0.25 * (a - c) * (a - c) + b * b);
	float l1 = mid + radius;
	float l2 = max(mid - radius, 1e-6);
	float2 dir = abs(b) > 1e-12 ? normalize(float2(b, l1 - a)) : (a >= c ? float2(1.0, 0.0) : float2(0.0, 1.0));
	float2 major = dir * 2.0 * sqrt(l1);
	float2 minor = float2(-dir.y, dir.x) * 2.0 * sqrt(l2);
	// the depth given the pixel (project.odin): its mean moves along the quad by the slope, its spread is what the screen position leaves of the thickness
	float3 z_axes = float3(dot(rot2, axis0), dot(rot2, axis1), dot(rot2, axis2));
	float2 sz = float2(dot(z_axes, u), dot(z_axes, w));
	float det = max(a * c - b * b, 1e-12);
	float2 slope = float2(c * sz.x - b * sz.y, a * sz.y - b * sz.x) / det;
	o.extent = 2.0 * sqrt(max(dot(z_axes, z_axes) - dot(sz, slope), 0.0));
	o.slope = float2(dot(slope, major), dot(slope, minor));
	float2 px = size * 0.5 + focal * t.xy * iz + o.corner.x * major + o.corner.y * minor;
	// z = 1: the nearest depth (reversed Z), so a picture drawn under the splats with the 2D layer (the objects) does not hide them; the splats write no depth
	o.clip = float4(px.x / size.x * 2.0 - 1.0, 1.0 - px.y / size.y * 2.0, 1.0, 1.0);
	return o;
}

static const float EDGE = 0.1353352832366127;

float3 srgb_decode(float3 c) {
	return lerp(c / 12.92, pow((c + 0.055) / 1.055, 2.4), step(0.04045, c));
}

float4 ps_main(SPLAT_OUT i) : SV_Target {
	float r2 = dot(i.corner, i.corner);
	if (r2 >= 1.0) discard;
	float alpha = i.colour.a * (exp(-2.0 * r2) - EDGE) / (1.0 - EDGE);
	if (material_user[3].w == 0.0) {
		// a shadow cascade: depth only, where the splat is at least the cutoff opaque
		if (alpha < material_user[3].x) discard;
		if (material_user[1].x > 0.5) {
			if (any(abs(i.lightclip.xy) > i.lightclip.z)) discard;
			float v = clamp(length(i.centre - camera_position.xyz) / 1024.0, 0.0, 0.99999);
			float3 e = frac(v * float3(1.0, 255.0, 65025.0));
			e -= e.yzz * float3(1.0 / 255.0, 1.0 / 255.0, 0.0);
			return float4(e, 1.0);
		}
		return float4(0.0, 0.0, 0.0, 0.0);
	}
	// the fade at the objects (objects.odin): their depth is the emissive map (one float a pixel, row 0 on top), the softness is material.emissive.x;
	// emissive.y = 1: the depth is rendering's (HookScene: drawn by the graphics card, 0 where nothing was drawn), any softness
	if (emissive_params.w > 0.5 && (emissive_params.x > 0.0 || emissive_params.y > 0.5)) {
		uint size_x, size_y;
		emissive_tex.GetDimensions(size_x, size_y);
		int width = int(material_user[2].w);
		int height = int(abs(material_user[3].w));
		int px = int(i.clip.x);
		int py = int(i.clip.y);
		int2 at = int2(min(px * int(size_x) / width, int(size_x) - 1), min(py * int(size_y) / height, int(size_y) - 1));
		// the chord of the ellipsoid along this pixel's ray: its half length falls to 0 at the quad's edge
		float reach = i.extent * sqrt(1.0 - r2);
		float middle = i.depth + dot(i.slope, i.corner);
		float objects = emissive_tex.Load(int3(at, 0)).r;
		objects = objects > 0.0 ? objects : 1e9;
		float fade = clamp((objects - (middle - reach)) / max(emissive_params.x + 2.0 * reach, 1e-6), 0.0, 1.0);
		alpha *= fade * fade * (3.0 - 2.0 * fade);
	}
	if (alpha < 1.0 / 255.0) discard;
	// emissive.z = 1: the target is linear light (rendering's float target), the colours are display colours; 2: premultiplied (the half pass's target)
	float3 rgb = fmod(emissive_params.z, 2.0) > 0.5 ? srgb_decode(i.colour.rgb) : i.colour.rgb;
	return float4(emissive_params.z > 1.5 ? rgb * alpha : rgb, alpha);
}
