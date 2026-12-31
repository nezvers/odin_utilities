package render_karl2d

// Models of `ModelUpload` in the scene of a `SceneDrawer`, as glue_raylib/scene_models.odin: drawn with everything the shapes get (the casters
// of the layer's sun shadow, the AO and MSAA prepasses, the multisampled float target lit by rendering/shaders `brdf_evaluate` with the sky's
// `r_ibl`, tone mapped once). The shading is the `KIND_MODEL` branch of shapes_karl2d.glsl / .hlsl; the part's maps go through the layer's
// material slots, the sky atlas through the ramp texture and the ambient occlusion through the user texture. The casters are the layer's own
// material (they cut Mask parts and leave Blend parts out). A Blend part is drawn after the transparent shapes, its chunks far to near among
// themselves. Each model's transform is one instance in a buffer of the drawer (`SceneConfig.model_capacity`), written once a frame: a draw
// from the caller's memory maps the layer's whole instance texture on D3D11 (`r3d_draw_packed`, about 0.17 ms a call).

import "core:math"
import k2 "../../karl2d"
import rscene "../scene"

// A model in the scene: an uploaded model (`ModelUpload`, posed by `ModelPose`) and where it stands (column vectors: world = transform *
// local, a uniform scale)
SceneModel :: struct {
    model:     ^Model,
    transform: matrix[4, 4]f32,
}

// The most models a drawer takes (`SceneConfig.model_capacity`)
SCENE_MODELS_MAX :: 16
// The roughness of a part that has neither a factor nor a map: zero means "not set" in `rmesh.Part`, and the shapes' plain material is 0.55
SCENE_MODEL_ROUGHNESS :: 0.55

@(private)
SceneModelPass :: enum {
    OPAQUE,     // the opaque and masked chunks
    DEPTH,      // the same into the AO prepass target (linear view depth)
    PREPASS,    // the same depth only into the multisampled target
    BLEND,      // the blended chunks, far to near
}

@(private)
sceneLinear :: proc(value: f32) -> f32 {
    return math.pow(max(value, 0), 2.2)
}

// The models of this frame into their instance buffers, outside of a scene. Answers how many are drawn.
@(private)
sceneModelsUpload :: proc(r: ^SceneDrawer, models: []SceneModel) -> int {
    count: int = min(len(models), r.model_capacity)
    for i in 0 ..< count {
        instance: k2.R3d_Instance = k2.r3d_instance_from_matrix(k2.Mat4(models[i].transform))
        k2.r3d_instance_buffer_update(r.model_buffers[i], 0, &instance, 1)
    }
    return count
}

// The material of a part for the model shaders
@(private)
sceneModelMaterial :: proc(r: ^SceneDrawer, model: ^Model, chunk: Chunk, frame: rscene.Frame, shader: k2.R3d_Shader, ao: bool) -> k2.R3d_Material {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = shader
    material.unlit = true
    material.double_sided = true
    material.ramp = r.ibl
    material.tint = chunk.tint
    textured: bool = chunk.texture != NO_TEXTURE
    // the part colour of an untextured part is kept as it shows (sRGB); the shading takes linear light
    if !textured { material.tint.rgb = {sceneLinear(chunk.tint.r), sceneLinear(chunk.tint.g), sceneLinear(chunk.tint.b)} }
    if chunk.cutout == 0 && !chunk.blend { material.tint.a = 1 }
    material.albedo = model.textures[chunk.texture] if textured else k2.TEXTURE_NONE
    material.nearest = chunk.nearest
    material.cutout = chunk.cutout
    material.blend = chunk.blend
    material.blend_mode = .Premultiplied
    if chunk.normal_map != NO_TEXTURE {
        material.normal_map = model.textures[chunk.normal_map]
        material.normal_scale = chunk.normal_scale
    }
    material.emissive = {sceneLinear(chunk.emissive.x), sceneLinear(chunk.emissive.y), sceneLinear(chunk.emissive.z)}
    if chunk.emissive_map != NO_TEXTURE { material.emissive_map = model.textures[chunk.emissive_map] }
    if chunk.occlusion_map != NO_TEXTURE {
        material.occlusion_map = model.textures[chunk.occlusion_map]
        material.occlusion_strength = chunk.occlusion_strength
    }
    // always on, so the shader reads its metallic and roughness from the material: the factor, else 1 with a map, else the plain material
    has_map: bool = chunk.metal_map != NO_TEXTURE
    material.metal = true
    material.metallic = chunk.metallic if chunk.metallic > 0 else (1 if has_map else 0)
    material.roughness = chunk.roughness if chunk.roughness > 0 else (1 if has_map else SCENE_MODEL_ROUGHNESS)
    if has_map { material.metal_map = model.textures[chunk.metal_map] }
    material.user[0] = {frame.sun_dir.x, frame.sun_dir.y, frame.sun_dir.z, 0}
    material.user[1] = frame.sun
    use_ao: bool = ao && !chunk.blend
    // the light views' atlas goes where the part has no map of its own (the occlusion map, its strength tiny, so the shading barely reads it): w says it is there
    light: bool = r.light_shadowed && chunk.occlusion_map == NO_TEXTURE && !chunk.blend
    if light {
        material.occlusion_map = r.light_atlas.texture.texture
        material.occlusion_strength = 1e-7 // the layer turns 0 into 1: this keeps the read (and its effect) far below one 8 bit step
    }
    material.user[2] = {frame.tone.x, frame.tone.y, 1 if use_ao else 0, 1 if light else 0}
    if use_ao { material.user_texture = r.ao.result }
    return material
}

// Draws the chunks of the models that `pass` takes, inside a scene; `count` models are in their buffers
@(private)
sceneModelsDraw :: proc(r: ^SceneDrawer, models: []SceneModel, count: int, pass: SceneModelPass, frame: rscene.Frame) {
    if count == 0 { return }
    ao: bool = frame.ao && r.ao.result != {}
    shader: k2.R3d_Shader = r.model_shader if pass == .OPAQUE || pass == .BLEND else r.model_depth
    if pass != .BLEND {
        for i in 0 ..< count {
            model: ^Model = models[i].model
            for chunk in model.chunks {
                if chunk.blend { continue }
                material: k2.R3d_Material = sceneModelMaterial(r, model, chunk, frame, shader, ao)
                material.depth_only = pass == .PREPASS
                k2.r3d_draw_buffer(chunk.mesh, material, r.model_buffers[i], 1)
            }
        }
        return
    }
    // the blended chunks of every model, far to near by their placed centres
    Blended :: struct {
        model, chunk: int,
        distance:     f32,
    }
    order: [dynamic]Blended
    order.allocator = context.temp_allocator
    for i in 0 ..< count {
        for chunk, c in models[i].model.chunks {
            if !chunk.blend { continue }
            m: matrix[4, 4]f32 = models[i].transform
            p: [4]f32 = m * [4]f32{chunk.center.x, chunk.center.y, chunk.center.z, 1}
            d: [3]f32 = p.xyz - frame.eye
            held: Blended = {i, c, d.x * d.x + d.y * d.y + d.z * d.z}
            append(&order, held)
            j: int = len(order) - 1
            for j > 0 && order[j - 1].distance < held.distance {
                order[j] = order[j - 1]
                j -= 1
            }
            order[j] = held
        }
    }
    // back faces first (the mirror of each piece, rendering_karl2d.odin), then front faces, one sided
    for front in ([2]bool{false, true}) {
        if front {
            // the depth first pieces: the nearest layer of all of them into the depth buffer (the depth shader, no colour) before any of their colour
            for b in order {
                model: ^Model = models[b.model].model
                chunk: Chunk = model.chunks[b.chunk]
                if !chunk.depth_first { continue }
                depth: k2.R3d_Material = sceneModelMaterial(r, model, chunk, frame, r.model_depth, ao)
                depth.blend, depth.depth_only, depth.double_sided = false, true, true
                k2.r3d_draw_buffer(chunk.mesh, depth, r.model_buffers[b.model], 1)
            }
        }
        for b in order {
            model: ^Model = models[b.model].model
            chunk: Chunk = model.chunks[b.chunk]
            material: k2.R3d_Material = sceneModelMaterial(r, model, chunk, frame, shader, ao)
            material.double_sided = false
            if chunk.depth_first {
                // one surface: its colour in the front pass where the depth is equal
                if !front { continue }
                material.double_sided = true
            }
            k2.r3d_draw_buffer(chunk.mesh if front else chunk.back, material, r.model_buffers[b.model], 1)
        }
    }
}

// The models into a local light's view: their distance from the light into the tile of `tile` (origin, atlas size), parts cut by their alpha
@(private)
sceneModelsLightCast :: proc(r: ^SceneDrawer, models: []SceneModel, count: int, tile: [4]f32) {
    for i in 0 ..< count {
        model: ^Model = models[i].model
        for chunk in model.chunks {
            if chunk.blend { continue }
            material: k2.R3d_Material = k2.r3d_material_default()
            chunkMaterial(&material, model^, chunk, false, false)
            material.shader = r.model_light
            material.unlit = true
            material.double_sided = true
            material.user[0] = tile
            k2.r3d_draw_buffer(chunk.mesh, material, r.model_buffers[i], 1)
        }
    }
}

// The models into the current cascade of the layer's sun shadow, with the layer's own material (it cuts Mask parts, skips blended ones)
@(private)
sceneModelsCast :: proc(r: ^SceneDrawer, models: []SceneModel, count: int) {
    for i in 0 ..< count {
        model: ^Model = models[i].model
        for chunk in model.chunks {
            if chunk.blend { continue }
            material: k2.R3d_Material = k2.r3d_material_default()
            chunkMaterial(&material, model^, chunk, false, false)
            material.double_sided = true
            k2.r3d_draw_buffer(chunk.mesh, material, r.model_buffers[i], 1)
        }
    }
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
