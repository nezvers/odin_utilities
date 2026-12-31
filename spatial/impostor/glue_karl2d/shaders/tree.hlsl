// The near mesh of an impostor card for the 3D layer of the Karl2D fork (HLSL, D3D11), a custom shader (`R3d_Shader_Source`): the same math as tree.glsl, see there. The backend compiles r3d_common_d3d11.hlsl followed by this file.

// Cast modes (the hook's SHADOW and DEPTH stages of rendering's scene drawer): material_user[0] = (the viewer's position, mode): 1 draws for a shadow cascade (the layer's camera is the light, so the viewer rides here), 2 writes the linear view depth for the occlusion prepass; both cut out at half visibility instead of the dither.

struct TREE_OUT {
	float4 clip : SV_Position;
	float3 world : TEXCOORD0;
	float3 normal : TEXCOORD1;
	float2 uv : TEXCOORD2;
	float4 color : COLOR0;
	nointerpolation float2 fade : TEXCOORD3;
	float3 lightclip : TEXCOORD4;
};

TREE_OUT vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float4 params = fetch_instance(v.instance, 6);
	float3 world = transform_point(r0, r1, r2, v.position);

	TREE_OUT o;
	o.clip = mul(view_proj, float4(world, 1));
	o.lightclip = float3(0, 0, 1);
	if (material_user[0].w > 2.5) {
		// mode 3: a local light's view moves into its tile of the atlas as the shapes' casters do (material_user[1] = tile x, y, atlas width, height)
		float4 tile = material_user[1];
		o.clip.x *= tile.z / tile.w;
		o.lightclip = float3(o.clip.xy, o.clip.w);
		o.clip.xy = o.clip.xy * float2(1024.0 / tile.z, 1024.0 / tile.w)
			+ o.clip.w * float2(1024.0 / tile.z + 2.0 * tile.x / tile.z - 1.0, 1.0 - 1024.0 / tile.w - 2.0 * tile.y / tile.w);
	}
	o.world = world;
	o.normal = normalize(transform_direction(r0, r1, r2, v.normal));
	o.uv = v.uv;
	o.color = v.color;

	// the mesh is whole to limit / 1.08 and gone at limit, the distance is the card's, from its centre
	float visibility = 1.0;

	if (params.y > 0.0) {
		float3 centre = float3(r0.w, r1.w + params.x, r2.w);
		float3 viewer = ((material_user[0].w > 0.5 && material_user[0].w < 1.5) || material_user[0].w > 2.5) ? material_user[0].xyz : camera_position.xyz;
		float dist = length(viewer - centre);
		visibility = saturate((params.y - dist) / (params.y - params.y / 1.08));
	}

	o.fade = float2(visibility, params.z);
	return o;
}

float4 ps_main(TREE_OUT i) : SV_Target {
	static const int bayer[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
	int2 pixel = int2(i.clip.xy);
	int phase = int(i.fade.y + 0.5);
	int index = ((pixel.x + phase) & 3) + (((pixel.y + (phase >> 2)) & 3) * 4);

	float cast_mode = material_user[0].w;

	if (cast_mode > 0.5) {
		if (i.fade.x < 0.5) discard;
	} else if (i.fade.x <= (float(bayer[index]) + 0.5) / 16.0) {
		discard;
	}

	float4 base = tint;

	if (flags.x > 0.5) base *= SAMPLE_MATERIAL(albedo_tex, i.uv);
	if (flags.y > 0.5) base *= i.color;
	if (flags.z > 0.0 && base.a < flags.z) discard;

	if (cast_mode > 2.5) {
		// a light's view: only what falls in the tile counts, the colour is the distance from the light (r_light_pack)
		if (any(abs(i.lightclip.xy) > i.lightclip.z)) discard;
		float packed_v = clamp(length(i.world - camera_position.xyz) / 1024.0, 0.0, 0.99999);
		float3 e = frac(packed_v * float3(1.0, 255.0, 65025.0));
		e -= e.yzz * float3(1.0 / 255.0, 1.0 / 255.0, 0.0);
		return float4(e, 1.0);
	}
	if (cast_mode > 0.5) {
		return float4(cast_mode > 1.5 ? -mul(view, float4(i.world, 1.0)).z : 0.0, 0.0, 0.0, 1.0);
	}

	float3 n = normalize(i.normal);

	// turned to the viewer by position, not by winding
	if (pipeline_params.x > 0.5 && dot(n, camera_position.xyz - i.world) < 0.0) n = -n;

	float3 to_sun = dot(material_user[3].xyz, material_user[3].xyz) > 0.0 ? normalize(material_user[3].xyz) : sun_direction.xyz;
	float ndl = max(dot(n, to_sun), 0.0);
	// the layer's sun shadow (1 when the layer has none); the viewer's depth picks the cascade
	float shadow = material_user[2].w > 0.5 ? r3d_sun_shadow(i.world, n, ndl, -mul(view, float4(i.world, 1.0)).z) : 1.0;
	float3 lit = pow(base.rgb, 2.2) * (material_user[2].xyz + material_user[1].xyz * ndl * shadow);
	return float4(material_user[1].w > 0.5 ? lit : pow(lit, 1.0 / 2.2), 1.0);
}
