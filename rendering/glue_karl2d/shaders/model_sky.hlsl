// rendering/glue_karl2d: a model lit by the sky, the D3D11 twin of model_sky.glsl (same arithmetic: change both). The backend compiles the layer's
// r3d_common_d3d11.hlsl followed by this file; the glue splices rendering/shaders/lighting.hlsl at the R_LIGHTING line.

#define R_IBL_TEXEL(p) ramp_tex.Load(int3(p, 0))
//R_LIGHTING

struct V2P {
	float4 clip : SV_Position;
	float3 world : TEXCOORD0;
	float3 normal : TEXCOORD1;
	float2 uv : TEXCOORD2;
	float4 tint : COLOR0;
	float view_depth : TEXCOORD3;
};

V2P vs_main(VS_IN v) {
	float4 r0 = fetch_instance(v.instance, 0);
	float4 r1 = fetch_instance(v.instance, 1);
	float4 r2 = fetch_instance(v.instance, 2);
	float3 world = transform_point(r0, r1, r2, v.position);
	V2P o;
	o.clip = mul(view_proj, float4(world, 1.0));
	o.world = world;
	o.normal = normalize(transform_direction(r0, r1, r2, v.normal));
	o.uv = v.uv;
	o.tint = fetch_instance(v.instance, 3);
	o.view_depth = -mul(view, float4(world, 1.0)).z;
	return o;
}

float4 ps_main(V2P i) : SV_Target {
	float4 base = tint * i.tint;
	if (flags.x > 0.5) {
		base *= SAMPLE_MATERIAL(albedo_tex, i.uv);
	}
	if (flags.z > 0.0 && base.a < flags.z) {
		discard;
	}
	float3 n = normalize(i.normal);
	float3 v = normalize(camera_position.xyz - i.world);
	if (pipeline_params.x > 0.5 && dot(n, v) < 0.0) {
		n = -n;
	}
	float3 surface_n = n;
	if (normal_params.x > 0.5) {
		float3 dp1 = ddx(i.world);
		float3 dp2 = ddy(i.world);
		float2 duv1 = ddx(i.uv);
		float2 duv2 = ddy(i.uv);
		float det = duv1.x * duv2.y - duv2.x * duv1.y;
		float safe = abs(det) > 1e-20 ? det : 1.0;
		float3 tangent = (dp1 * duv2.y - dp2 * duv1.y) / safe;
		float3 bitangent_ref = -(dp2 * duv1.x - dp1 * duv2.x) / safe;
		if (abs(det) > 1e-20 && dot(tangent, tangent) > 1e-20) {
			float3 t = normalize(tangent - n * dot(n, tangent));
			float3 b = cross(n, t);
			if (dot(b, bitangent_ref) < 0.0) {
				b = -b;
			}
			float3 local = SAMPLE_MATERIAL(normal_tex, i.uv).rgb * 2.0 - 1.0;
			float3 bent = t * (local.x * normal_params.y) + b * (local.y * normal_params.y) + n * local.z;
			if (dot(bent, bent) > 1e-12) {
				n = normalize(bent);
			}
		}
	}
	float3 l = sun_direction.xyz;
	float ndl = dot(n, l);
	float shadowed = r3d_sun_shadow(i.world, surface_n, dot(surface_n, l), i.view_depth);
	float direct = 0.78 * max(ndl, 0.0) * shadowed;
	float ao = 1.0;
	if (material_user[0].y > 0.5) {
		ao = min(occlusion_tex.Load(int3(int2(i.clip.xy), 0)).r, 1.0);
	} else if (surface_params.x > 0.0) {
		ao -= surface_params.x * (1.0 - SAMPLE_MATERIAL(occlusion_tex, i.uv).r);
	}
	float metallic = 0.0;
	float roughness = 1.0;
	float3 spec = float3(0.0, 0.0, 0.0);
	if (surface_params.y > 0.5) {
		metallic = surface_params.z;
		roughness = surface_params.w;
		if (surface_params.y > 1.5) {
			float3 mr = SAMPLE_MATERIAL(metal_tex, i.uv).rgb;
			roughness *= mr.g;
			metallic *= mr.b;
		}
		metallic = saturate(metallic);
		roughness = saturate(roughness);
		float3 hv = normalize(l + v);
		float shininess = 4.0 + 252.0 * (1.0 - roughness) * (1.0 - roughness);
		float highlight = ndl > 0.0 ? pow(saturate(dot(n, hv)), shininess) * shadowed : 0.0;
		spec = (0.04 * (1.0 - metallic) + base.rgb * metallic) * highlight;
	}
	float3 emit = emissive_params.rgb;
	if (emissive_params.a > 0.5) {
		emit *= SAMPLE_MATERIAL(emissive_tex, i.uv).rgb;
	}
	float3 color = base.rgb * direct * (1.0 - 0.65 * metallic) + r_ibl(n, v, base.rgb, metallic, roughness) * (material_user[0].x * ao) + spec + emit;
	return float4(color, base.a);
}
