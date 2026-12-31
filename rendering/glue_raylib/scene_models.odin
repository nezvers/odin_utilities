package render_raylib

// Models of `ModelUpload` in the scene of a `SceneDrawer`: drawn with everything the shapes get (the sun's casters, the AO and MSAA
// prepasses, the multisampled float target lit by rendering/shaders `brdf_evaluate` with the sky's `r_ibl`, tone mapped once), so a textured
// and posed model stands in the scene as its shapes do. Its own maps as `ModelDraw` has them: the base colour texture (sRGB, decoded in the
// shader), the normal map with the tangents of the upload, the metallic roughness map, the emissive and occlusion maps; a Mask part is cut
// out everywhere (casters and prepasses too), a Blend part is drawn after the transparent shapes, its chunks far to near among themselves
// (not interleaved with the transparent shapes: a scene that needs that sorts by hand). Both faces, the normal turned toward the eye, as
// `ModelDraw`. The model's vertices are in its own space; `SceneModel.transform` places it (column vectors: world = transform * local, a
// uniform scale, so the normals take its upper 3x3).

import "core:math"
import rl "vendor:raylib"
import "vendor:raylib/rlgl"
import rscene "../scene"

// A model in the scene: an uploaded model (`ModelUpload`, posed by `ModelPose`) and where it stands
SceneModel :: struct {
    model:     ^Model,
    transform: matrix[4, 4]f32,
}

// The roughness of a part that has neither a factor nor a map: zero means "not set" in `rmesh.Part`, and the shapes' plain material is 0.55
SCENE_MODEL_ROUGHNESS :: 0.55

// raylib's attribute locations of `UploadMesh`: position 0, texture coordinate 1, normal 2, tangent 4. `R_CASTER`: placed by the light rows
// into the cascade's viewport as the shapes' casters are. The same text for every pass keeps the depth of the prepasses equal to the shading's.
@(private)
SCENE_MODEL_VERTEX :: `
layout(location = 0) in vec3 in_pos;
layout(location = 1) in vec2 in_uv;
layout(location = 2) in vec3 in_normal;
layout(location = 4) in vec4 in_tangent;
uniform mat4 u_view_proj;
uniform mat4 u_model;
uniform vec4 u_light[4];
uniform vec4 u_persp;
out vec3 v_world;
out vec2 v_uv;
out vec3 v_normal;
out vec4 v_tangent;
invariant gl_Position;
void main() {
	vec4 world = u_model * vec4(in_pos, 1.0);
	mat3 m = mat3(u_model);
	v_world = world.xyz;
	v_uv = in_uv;
	v_normal = m * in_normal;
	v_tangent = vec4(m * in_tangent.xyz, in_tangent.w);
#ifdef R_CASTER
	vec3 l = vec3(dot(u_light[0], world), dot(u_light[1], world), dot(u_light[2], world));
	if (u_persp.w > 0.5) {
		gl_Position = vec4(dot(u_light[0], world), dot(u_light[1], world), dot(u_light[2], world), dot(u_light[3], world));
	} else {
		gl_Position = vec4(l.xy * u_light[3].z + u_light[3].xy, 2.0 * l.z - 1.0, 1.0);
	}
#else
	gl_Position = u_view_proj * world;
#endif
}
`

// After the scene's fragment head and shapes text (sceneProgramLoad): the base colour of the part, cut by its alpha, then the light of
// r_shade with the part's maps (the sky part darkened by the AO term and the occlusion map, the emissive colour added before the tone map)
@(private)
SCENE_MODEL_FRAGMENT :: `
in vec3 v_world;
in vec2 v_uv;
in vec3 v_normal;
in vec4 v_tangent;
uniform sampler2D u_albedo;
uniform sampler2D u_normal_map;
uniform sampler2D u_metal_map;
uniform sampler2D u_emissive_map;
uniform sampler2D u_occlusion_map;
uniform vec4 u_color;     // linear base factor and alpha
uniform vec4 u_part;      // normal map scale (0: none), alpha cutoff (0: none), blended (1), occlusion map strength (0: none)
uniform float u_side;     // 0 every face; a blended chunk's passes: 1 the faces whose normal faces away from the eye, 2 those that face it
uniform vec4 u_surface;   // metallic, roughness, metal map (1), emissive map (1)
uniform vec3 u_emissive;  // linear
void main() {
	vec4 texel = texture(u_albedo, v_uv);
	vec4 base = vec4(pow(texel.rgb, vec3(2.2)), texel.a) * u_color;
	if (u_part.y > 0.0 && base.a < u_part.y) {
		discard;
	}
#if defined(R_CASTER)
	out_color = vec4(gl_FragCoord.z);
#elif defined(R_DEPTH_ONLY)
	R_OUT(v_world, vec4(0.0));
#else
	vec3 V = normalize(u_eye - v_world);
	vec3 n = normalize(v_normal);
	vec3 b0 = cross(n, v_tangent.xyz) * v_tangent.w;
	if (u_side > 0.5 && (dot(n, V) < 0.0) != (u_side < 1.5)) {
		discard;
	}
	if (dot(n, V) < 0.0) {
		n = -n;
	}
	vec3 surface_n = n;
	if (u_part.x > 0.0 && dot(v_tangent.xyz, v_tangent.xyz) > 1e-20) {
		vec3 t = normalize(v_tangent.xyz - n * dot(n, v_tangent.xyz));
		vec3 b = cross(n, t);
		if (dot(b, b0) < 0.0) {
			b = -b;
		}
		vec3 local = texture(u_normal_map, v_uv).rgb * 2.0 - 1.0;
		vec3 bent = t * (local.x * u_part.x) + b * (local.y * u_part.x) + n * local.z;
		if (dot(bent, bent) > 1e-12) {
			n = normalize(bent);
		}
	}
	float metallic = u_surface.x;
	float roughness = u_surface.y;
	if (u_surface.z > 0.5) {
		vec3 mr = texture(u_metal_map, v_uv).rgb;
		roughness *= mr.g;
		metallic *= mr.b;
	}
	metallic = clamp(metallic, 0.0, 1.0);
	roughness = clamp(roughness, 0.0, 1.0);
	float occlusion = 1.0;
	if (u_part.w > 0.0) {
		occlusion -= u_part.w * (1.0 - texture(u_occlusion_map, v_uv).r);
	}
	vec3 emissive = u_emissive;
	if (u_surface.w > 0.5) {
		emissive *= pow(texture(u_emissive_map, v_uv).rgb, vec3(2.2));
	}
	float n_dot_l = max(dot(surface_n, u_sun_dir), 0.0);
	float shadow = n_dot_l > 0.0 ? r_shadow(v_world, u_eye, surface_n, n_dot_l) : 1.0;
	vec3 direct = brdf_evaluate(n, V, u_sun_dir, u_sun.rgb * shadow, base.rgb, metallic, roughness) + r_local_lights(v_world, n, V, base.rgb, metallic, roughness);
	vec3 ambient = base.rgb * u_sun.a;
	if (u_sun.a <= 0.0) { ambient = r_ibl(n, V, base.rgb, metallic, roughness); }
	ambient *= R_AO_TERM * occlusion;
	float alpha = u_part.z > 0.5 ? base.a : 1.0;
	out_color = vec4(r_tonemap(direct + ambient + emissive, u_tone) * alpha, alpha);
#endif
}
`

// The model programs: the scene program's uniforms and the part's own
SceneModelProgram :: struct {
    using base: SceneProgram,
    model, color, part, surface, emissive, side: i32,
    albedo, normal_map, metal_map, emissive_map, occlusion_map: i32,
}

// What `SceneModelsDraw` draws of the models
@(private)
SceneModelPass :: enum {
    OPAQUE,     // the opaque and masked chunks
    DEPTH,      // the same, with a depth only program (the AO prepass, the MSAA prepass)
    BLEND,      // the blended chunks, far to near
}

// The texture units of the parts: 0 to 3 are the scene's (sky atlas, shadow map, AO, the lights' shadow map)
@(private)
SCENE_MODEL_UNIT :: 4

@(private)
sceneModelProgramLoad :: proc(p: ^SceneModelProgram, define: string) -> bool {
    if !sceneProgramLoadFrom(&p.base, SCENE_MODEL_VERTEX, SCENE_MODEL_FRAGMENT, define, vertex_head = "#version 330\n") { return false }
    p.model = rl.GetShaderLocation(p.shader, "u_model")
    p.color = rl.GetShaderLocation(p.shader, "u_color")
    p.part = rl.GetShaderLocation(p.shader, "u_part")
    p.side = rl.GetShaderLocation(p.shader, "u_side")
    p.surface = rl.GetShaderLocation(p.shader, "u_surface")
    p.emissive = rl.GetShaderLocation(p.shader, "u_emissive")
    p.albedo = rl.GetShaderLocation(p.shader, "u_albedo")
    p.normal_map = rl.GetShaderLocation(p.shader, "u_normal_map")
    p.metal_map = rl.GetShaderLocation(p.shader, "u_metal_map")
    p.emissive_map = rl.GetShaderLocation(p.shader, "u_emissive_map")
    p.occlusion_map = rl.GetShaderLocation(p.shader, "u_occlusion_map")
    return true
}

// The shading, depth only and caster programs of the models
@(private)
sceneModelsLoad :: proc(r: ^SceneDrawer) -> bool {
    return sceneModelProgramLoad(&r.model_programs[.OPAQUE], "") && sceneModelProgramLoad(&r.model_programs[.DEPTH], "#define R_DEPTH_ONLY\n") &&
        sceneModelProgramLoad(&r.model_caster, "#define R_CASTER\n")
}

@(private)
sceneModelsUnload :: proc(r: ^SceneDrawer) {
    for p in r.model_programs {
        if p.shader.id != 0 { rl.UnloadShader(p.shader) }
    }
    if r.model_caster.shader.id != 0 { rl.UnloadShader(r.model_caster.shader) }
}

// The base colour factor in linear light: a textured part keeps the factor of the file (linear), an untextured one shows its colour as an
// sRGB colour (ModelUpload), decoded here
@(private)
sceneChunkColor :: proc(chunk: Chunk) -> [4]f32 {
    c: [4]f32 = {f32(chunk.color.r), f32(chunk.color.g), f32(chunk.color.b), f32(chunk.color.a)} / 255
    if chunk.texture == NO_TEXTURE { c.rgb = {math.pow(c.r, 2.2), math.pow(c.g, 2.2), math.pow(c.b, 2.2)} }
    return c
}

// Binds a part's texture at its unit (the white texture where the part has none)
@(private)
sceneModelTexture :: proc(location: i32, unit: i32, model: ^Model, index: int) {
    rlgl.ActiveTextureSlot(unit)
    rlgl.EnableTexture(rlgl.GetTextureIdDefault() if index == NO_TEXTURE else model.textures[index].id)
    value: i32 = unit
    rlgl.SetUniform(location, &value, i32(rl.ShaderUniformDataType.SAMPLER2D), 1)
}

// The uniforms and textures of one chunk; the program is enabled
@(private)
sceneModelChunkUse :: proc(p: ^SceneModelProgram, model: ^Model, chunk: Chunk) {
    color: [4]f32 = sceneChunkColor(chunk)
    cutoff: f32 = chunk.alpha_cutoff if chunk.alpha_mode == .Mask else 0
    occlusion: f32 = chunk.occlusion_strength if chunk.occlusion_map != NO_TEXTURE else 0
    part: [4]f32 = {chunk.normal_scale if chunk.normal_map != NO_TEXTURE else 0, cutoff, 1 if chunk.alpha_mode == .Blend else 0, occlusion}
    // zero factors mean "not set" (rmesh.Part): a map alone multiplies the glTF defaults of 1
    has_map: bool = chunk.metal_map != NO_TEXTURE
    metallic: f32 = chunk.metallic if chunk.metallic > 0 else (1 if has_map else 0)
    roughness: f32 = chunk.roughness if chunk.roughness > 0 else (1 if has_map else SCENE_MODEL_ROUGHNESS)
    surface: [4]f32 = {metallic, roughness, 1 if has_map else 0, 1 if chunk.emissive_map != NO_TEXTURE else 0}
    // the chunk keeps its emissive colour in display space (ModelDraw adds it after the shading)
    emissive: [3]f32 = {math.pow(chunk.emissive.r, 2.2), math.pow(chunk.emissive.g, 2.2), math.pow(chunk.emissive.b, 2.2)}
    rlgl.SetUniform(p.color, &color, i32(rl.ShaderUniformDataType.VEC4), 1)
    rlgl.SetUniform(p.part, &part, i32(rl.ShaderUniformDataType.VEC4), 1)
    rlgl.SetUniform(p.surface, &surface, i32(rl.ShaderUniformDataType.VEC4), 1)
    rlgl.SetUniform(p.emissive, &emissive, i32(rl.ShaderUniformDataType.VEC3), 1)
    sceneModelTexture(p.albedo, SCENE_MODEL_UNIT, model, chunk.texture)
    sceneModelTexture(p.normal_map, SCENE_MODEL_UNIT + 1, model, chunk.normal_map)
    sceneModelTexture(p.metal_map, SCENE_MODEL_UNIT + 2, model, chunk.metal_map)
    sceneModelTexture(p.emissive_map, SCENE_MODEL_UNIT + 3, model, chunk.emissive_map)
    sceneModelTexture(p.occlusion_map, SCENE_MODEL_UNIT + 4, model, chunk.occlusion_map)
    rlgl.ActiveTextureSlot(0)
}

@(private)
sceneChunkDraw :: proc(chunk: Chunk) {
    if rlgl.EnableVertexArray(chunk.mesh.vaoId) {
        rlgl.DrawVertexArrayElements(0, chunk.mesh.triangleCount * 3, nil)
        rlgl.DisableVertexArray()
    }
}

// The chunks of the models for a pass, both faces; the caller has set the depth state (and the blend for BLEND)
@(private)
sceneModelsDraw :: proc(r: ^SceneDrawer, models: []SceneModel, pass: SceneModelPass, frame: rscene.Frame, view_proj: rl.Matrix) {
    if len(models) == 0 { return }
    p: ^SceneModelProgram = &r.model_programs[.DEPTH if pass == .DEPTH else .OPAQUE]
    sceneProgramUse(r, &p.base, frame, view_proj)
    rlgl.DisableBackfaceCulling()
    every_side: f32 = 0
    rlgl.SetUniform(p.side, &every_side, i32(rl.ShaderUniformDataType.FLOAT), 1)
    if pass != .BLEND {
        for m in models {
            transform: matrix[4, 4]f32 = m.transform
            rlgl.SetUniformMatrix(p.model, rl.Matrix(transform))
            for chunk in m.model.chunks {
                if chunk.alpha_mode == .Blend { continue }
                sceneModelChunkUse(p, m.model, chunk)
                sceneChunkDraw(chunk)
            }
        }
    } else {
        // the blended chunks of every model, far to near by their centres (insertion sort: a scene has a handful)
        Blended :: struct { model: int, chunk: int, distance: f32 }
        order: [dynamic]Blended
        order.allocator = context.temp_allocator
        for m, mi in models {
            for chunk, ci in m.model.chunks {
                if chunk.alpha_mode != .Blend { continue }
                center: [4]f32 = m.transform * [4]f32{chunk.center.x, chunk.center.y, chunk.center.z, 1}
                d: [3]f32 = center.xyz - frame.eye
                item: Blended = {mi, ci, d.x * d.x + d.y * d.y + d.z * d.z}
                append(&order, item)
                for j := len(order) - 1; j > 0 && order[j - 1].distance < order[j].distance; j -= 1 {
                    order[j - 1], order[j] = order[j], order[j - 1]
                }
            }
        }
        // back faces far to near, then front faces far to near (rendering_raylib.odin)
        for side in ([2]f32{1, 2}) {
            pass_side: f32 = side
            rlgl.SetUniform(p.side, &pass_side, i32(rl.ShaderUniformDataType.FLOAT), 1)
            for b in order {
                m: SceneModel = models[b.model]
                if m.model.chunks[b.chunk].depth_first { continue }
                transform: matrix[4, 4]f32 = m.transform
                rlgl.SetUniformMatrix(p.model, rl.Matrix(transform))
                sceneModelChunkUse(p, m.model, m.model.chunks[b.chunk])
                sceneChunkDraw(m.model.chunks[b.chunk])
            }
        }
        rlgl.SetUniform(p.side, &every_side, i32(rl.ShaderUniformDataType.FLOAT), 1)
        // the depth first chunks: the nearest surface of all of them into the depth buffer with the colour kept (factors zero and one), then their colour far
        // to near where the depth is equal, premultiplied as the caller set it up
        rl.EndBlendMode()
        rlgl.SetBlendFactorsSeparate(rlgl.ZERO, rlgl.ONE, rlgl.ZERO, rlgl.ONE, rlgl.FUNC_ADD, rlgl.FUNC_ADD)
        rl.BeginBlendMode(.CUSTOM_SEPARATE)
        rlgl.EnableDepthMask()
        for pass in 0 ..< 2 {
            if pass == 1 {
                rl.EndBlendMode()
                rl.BeginBlendMode(.ALPHA_PREMULTIPLY)
                rlgl.DisableDepthMask()
            }
            for b in order {
                m: SceneModel = models[b.model]
                chunk: Chunk = m.model.chunks[b.chunk]
                if !chunk.depth_first { continue }
                transform: matrix[4, 4]f32 = m.transform
                rlgl.SetUniformMatrix(p.model, rl.Matrix(transform))
                sceneModelChunkUse(p, m.model, chunk)
                sceneChunkDraw(chunk)
            }
        }
    }
    rlgl.EnableBackfaceCulling()
    rlgl.DisableShader()
}

// The opaque and masked chunks into the shadow map's cascade that is bound (`light`: the rows and the viewport of `sceneDrawShadows`)
@(private)
sceneModelsCast :: proc(r: ^SceneDrawer, models: []SceneModel, light: ^[4][4]f32, persp: [4]f32) {
    p: ^SceneModelProgram = &r.model_caster
    rlgl.EnableShader(p.shader.id)
    rlgl.SetUniform(p.light, light, i32(rl.ShaderUniformDataType.VEC4), 4)
    persp_value: [4]f32 = persp
    rlgl.SetUniform(p.persp, &persp_value, i32(rl.ShaderUniformDataType.VEC4), 1)
    for m in models {
        transform: matrix[4, 4]f32 = m.transform
        rlgl.SetUniformMatrix(p.model, rl.Matrix(transform))
        for chunk in m.model.chunks {
            if chunk.alpha_mode == .Blend { continue }
            sceneModelChunkUse(p, m.model, chunk)
            sceneChunkDraw(chunk)
        }
    }
    rlgl.DisableShader()
}

// The models as casters of the light views: a sphere round each (the radius of the bind pose, twice, since a pose reaches further) and the word
// that changes with its placement and pose, so a view that cannot see a model keeps its key while the model moves
sceneModelsLightCasters :: proc(models: []SceneModel, out: []rscene.LightCaster) -> []rscene.LightCaster {
    n: int = min(len(models), len(out))
    for i in 0 ..< n {
        m: SceneModel = models[i]
        t: matrix[4, 4]f32 = m.transform
        c: [3]f32 = m.model.center
        scale: f32 = math.sqrt(t[0, 0] * t[0, 0] + t[1, 0] * t[1, 0] + t[2, 0] * t[2, 0])
        h: u64 = 0xcbf29ce484222325
        words: [^]u64 = cast([^]u64)&t
        for k in 0 ..< size_of(t) / 8 { h = (h ~ words[k]) * 0x100000001b3 }
        h = (h ~ u64(uintptr(m.model)) ~ u64(m.model.pose_version) << 32) * 0x100000001b3
        out[i] = {
            centre = {t[0, 0] * c.x + t[0, 1] * c.y + t[0, 2] * c.z + t[0, 3], t[1, 0] * c.x + t[1, 1] * c.y + t[1, 2] * c.z + t[1, 3], t[2, 0] * c.x + t[2, 1] * c.y + t[2, 2] * c.z + t[2, 3]},
            radius = 2 * m.model.radius * scale,
            key = h,
        }
    }
    return out[:n]
}

// What the light views of the models depend on: where each stands and its pose
sceneModelsLightKey :: proc(models: []SceneModel) -> u64 {
    h: u64 = u64(len(models))
    for m in models {
        t: matrix[4, 4]f32 = m.transform
        words: [^]u64 = cast([^]u64)&t
        for i in 0 ..< size_of(t) / 8 { h = (h ~ words[i]) * 0x100000001b3 }
        h = (h ~ u64(uintptr(m.model)) ~ u64(m.model.pose_version) << 32) * 0x100000001b3
    }
    return h
}
