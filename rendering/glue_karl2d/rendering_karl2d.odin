package render_karl2d

// The GPU renderer of `rendering` for Karl2D: a mesh of `render_mesh` (vertices, indices, parts) uploaded once through the 3D layer of the Karl2D fork (`karl2d.r3d_*`, branch
// `render3d`, not in upstream Karl2D), drawn from a `render_camera` orbit camera and lit the way `render_software` does (a light above the camera on the left, 0.22 ambient,
// the base color factor times the base color texture): the layer is given a ramp texture that makes its toon light a plain `max(dot(n, l), 0)`.
// Karl2D has to be started with `depth_test = true` and `karl2d.r3d_init()` called once.
//
// The normal map of a part bends the normal in the pixel shader of the layer (a tangent frame from the screen derivatives of the position and the uv: one frame per triangle).
// Shadows (`ModelDraw(..., shadows = .Hard)`): the model casts on itself through the sun shadow of the layer (`r3d_shadow_begin`, fitted to the view from the near plane to
// the far side of the model, hardware compares); in shadow the light ramp reads its floor, the ambient 0.22, and the highlight goes. Hard: the layer's Simple mode, one
// map, one compare; Soft: the same read with the layer's 16 tap kernel (`R3d_Shadow.soft`); Cascaded: its Cascaded mode, four cascades, with the kernel.
// Sky light (`ModelDraw(..., environment = pixels)`, pixels of `rlight.ENVIRONMENT_WIDTH * rlight.ENVIRONMENT_HEIGHT`): the image based light of a Preetham sky
// (`rlight.EnvironmentBake`, baked into the caller's pixels when the light moved, uploaded as an RGBA32F texture) in place of the flat ambient, through a
// custom shader of the layer (shaders/model_sky.glsl and .hlsl, rendering/shaders `r_ibl`; the layer's built-in shader is toon shaded), scaled to the flat
// ambient as on raylib (`rlight.EnvironmentAmbientScale`, in `material.user[0].x`); give a fixed
// `light_direction` with it, a light that follows the camera bakes again every frame (about 70 ms). The same light as the raylib glue's.
// Limits: Shaded only (no triangle colors, no normals as colors, no edges), a Mask part is cut out by the layer (`R3d_Material.cutout`), a Blend part is cut into pieces of 128 triangles and blended after the others, far to near by their centers (the pieces sort by center, so
// triangles inside one piece are not ordered), both sides of every part are drawn, emissive, occlusion and metal are the layer's own (`R3d_Material.emissive`, `occlusion_map`, `metal`: a GGX highlight as in the CPU renderer), triangles outside of every part are not drawn.

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import k2 "../../karl2d"
import rcam "../camera"
import rlight "../lighting"
import rmesh "../mesh"
import rshaders "../shaders"
import rtex "../texture"

NO_TEXTURE :: -1
BLEND_CHUNK_TRIANGLES :: 128     // a blended part is cut into pieces that are ordered far to near; a part is one piece for the layer
// A blended piece is drawn in two passes, its back faces first and then its front faces (three.js does it for double sided transparent
// materials, Filament's `twoPassesTwoSides`), so a far side never blends over a near one. The layer can cull back faces only, so the back
// faces are a mirror of the piece (`Chunk.back`: the winding turned, the normals negated), drawn one sided like the piece itself.
RAMP_SIZE :: 256

// A part of a mesh on the GPU
Chunk :: struct {
    mesh:    k2.R3d_Mesh,
    tint:    [4]f32,          // the factor of a textured part (linear, as the file has it), else the part color as it shows
    texture: int,             // the index in Model.textures or NO_TEXTURE
    normal_map: int,          // the index in Model.textures or NO_TEXTURE
    normal_scale: f32,
    cutout:  f32,                 // 0 for an opaque part
    blend:   bool,
    depth_first: bool,            // a blended piece drawn as one surface: its depth first, then its colour where the depth is equal (`rmesh.Part.depth_first`)
    double_sided: bool,
    nearest: bool,
    emissive: [3]f32,             // display space, added after the shading
    emissive_map: int,
    occlusion_map: int,
    occlusion_strength: f32,
    metallic, roughness: f32,
    metal_map: int,
    center:  [3]f32,
    sources: []u32,           // the vertex of `ModelUpload` behind each vertex of the mesh, for `ModelPose`
    back:    k2.R3d_Mesh,     // a blended piece's back faces as front faces (`blendMirror`); zero for other parts
}

// A mesh on the GPU, made by `ModelUpload`
Model :: struct {
    chunks:    []Chunk,
    textures:  []k2.Texture,  // one per image, TEXTURE_NONE where the image could not be read
    center:    [3]f32,        // the bounding sphere of the vertices: the shadow map reaches to its far side
    radius:    f32,
    allocator: runtime.Allocator,
    pose_version: u32,        // counts `ModelPose` calls: the scene drawer redraws the light views when it changes
}

SKY_GLSL :: #load("shaders/model_sky.glsl", string)
SKY_HLSL :: #load("shaders/model_sky.hlsl", string)
// The model shaders light the sun with Lambert (0.78 n.l) and scale the sky to the flat ambient, so their sky diffuse stays Lambert too:
// rendering/shaders' Burley factor is for the PBR shading of box3d, whose sun term is Burley
MODEL_IBL_LAMBERT :: "#define R_IBL_LAMBERT\n"
DEPTH_GLSL :: #load("shaders/model_depth.glsl", string)
DEPTH_HLSL :: #load("shaders/model_depth.hlsl", string)
LIGHTING_MARKER :: "//R_LIGHTING"

// The light ramp, the picture the model is drawn into when it is read back, the sky light (its shader, the atlas texture and what it was baked for)
// and its ambient occlusion (the passes and the prepass shader, made at the first draw that asks: `ao_state` 1 ready, -1 failed)
Renderer :: struct {
    ramp:   k2.Texture,
    target: RenderTarget,
    sky_shader:   k2.R3d_Shader,
    sky_atlas:    k2.Texture,
    sky:          rlight.Environment,
    sky_uploaded: int,
    sky_scale:    f32,
    ao:           AmbientOcclusion,
    ao_state:     int,
    ao_depth:     k2.R3d_Shader,
    // the quality (High from RendererInit), how the resolution is chosen (Auto: measured by `ao_auto` between two waits on `ao_probe`), and
    // whether the last `ModelDraw` darkened the sky light by it
    ao_quality:    rlight.GtaoQuality,
    ao_resolution: rlight.GtaoResolution,
    ao_auto:       rlight.GtaoAuto,
    ao_probe:      RenderTarget,
    ao_drawn:      bool,
}

// The ramp that turns the half Lambert of the layer (`n . l * 0.5 + 0.5`) into `max(n . l, 0)`. Call once after the window is open.
RendererInit :: proc(renderer: ^Renderer) {
    pixels: [RAMP_SIZE * 4]u8
    for i in 0 ..< RAMP_SIZE {
        t: f32 = f32(i) / f32(RAMP_SIZE - 1)
        value: u8 = u8(max(2 * t - 1, 0) * 255)
        // the shader samples the ramp with a repeating sampler: a light that hits a surface head on (t a hair over 1) wraps to the first texel and would leave a dark spot.
        // What faces away from the light head on is a back face, which is culled, so the first texel can take the value of the last one.
        if i == 0 { value = 255 }
        pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2], pixels[i * 4 + 3] = value, value, value, 255
    }
    renderer.ramp = k2.create_texture(RAMP_SIZE, 1, .RGBA_8_Norm)
    k2.update_texture(renderer.ramp, pixels[:], {0, 0, RAMP_SIZE, 1})
    k2.set_texture_filter(renderer.ramp, .Linear)
    renderer.ao_quality = rlight.GTAO_DEFAULT.quality
    // the sky light's shader: rendering's lighting text at its marker of both languages; without it a sky light draws as the plain look
    splice :: proc(text, lighting: string) -> string {
        at: int = strings.index(text, LIGHTING_MARKER)
        assert(at >= 0)
        return strings.concatenate({text[:at], lighting, text[at + len(LIGHTING_MARKER):]}, context.temp_allocator)
    }
    ok: bool
    renderer.sky_shader, ok = k2.r3d_shader_create({glsl = splice(SKY_GLSL, MODEL_IBL_LAMBERT + rshaders.LIGHTING_GLSL), hlsl = splice(SKY_HLSL, MODEL_IBL_LAMBERT + rshaders.LIGHTING_HLSL)})
    if !ok { renderer.sky_shader = {} }
}

RendererUnload :: proc(renderer: ^Renderer) {
    TargetUnload(&renderer.target)
    if renderer.ramp != k2.TEXTURE_NONE { k2.destroy_texture(renderer.ramp) }
    if renderer.sky_atlas != k2.TEXTURE_NONE { k2.destroy_texture(renderer.sky_atlas) }
    if renderer.sky_shader != {} { k2.r3d_shader_destroy(renderer.sky_shader) }
    AoUnload(&renderer.ao)
    TargetUnload(&renderer.ao_probe)
    if renderer.ao_depth != {} { k2.r3d_shader_destroy(renderer.ao_depth) }
    renderer^ = {}
}

// Puts the part ranges of a mesh on the GPU. `images` are the decoded textures of the parts (an empty one for an image that could not be read). `allocator` holds the
// chunk list and, while the upload runs, the vertices of one part. False when nothing could be uploaded.
ModelUpload :: proc(model: ^Model, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture, allocator: runtime.Allocator) -> bool {
    model.allocator = allocator
    if len(vertices) == 0 || len(indices) < 3 { return false }
    bounds_low, bounds_high: [3]f32 = vertices[0].position, vertices[0].position
    for v in vertices {
        bounds_low = {min(bounds_low.x, v.position.x), min(bounds_low.y, v.position.y), min(bounds_low.z, v.position.z)}
        bounds_high = {max(bounds_high.x, v.position.x), max(bounds_high.y, v.position.y), max(bounds_high.z, v.position.z)}
    }
    model.center = (bounds_low + bounds_high) * 0.5
    for v in vertices {
        d: [3]f32 = v.position - model.center
        model.radius = max(model.radius, math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z))
    }
    default_part: [1]rmesh.Part = {{index_offset = 0, index_count = len(indices), color = {1, 1, 1, 1}}}
    ranges: []rmesh.Part = parts if len(parts) > 0 else default_part[:]

    chunk_count: int
    for part in ranges {
        triangles: int = min(part.index_count, len(indices) - part.index_offset) / 3
        chunk_count += (triangles + BLEND_CHUNK_TRIANGLES - 1) / BLEND_CHUNK_TRIANGLES if part.alpha_mode == .Blend else 1
    }
    chunks, chunk_err := make([]Chunk, chunk_count, allocator)
    textures, texture_err := make([]k2.Texture, len(images), allocator)
    remap, remap_err := make([]u32, len(vertices), allocator)
    defer delete(remap, allocator)
    if chunk_err != nil || texture_err != nil || remap_err != nil { return false }
    model.chunks, model.textures = chunks, textures
    for i in 0 ..< len(remap) { remap[i] = max(u32) }
    for image, i in images {
        model.textures[i] = k2.TEXTURE_NONE
        if image.width <= 0 { continue }
        model.textures[i] = textureUpload(image)
    }

    made: int
    for part in ranges {
        count: int = min(part.index_count, len(indices) - part.index_offset) / 3 * 3
        if count < 3 { continue }
        local_indices, index_err := make([]u32, count, allocator)
        local_vertices, vertex_err := make([]k2.R3d_Vertex, count, allocator)     // a part has at most one new vertex per index
        local_sources, local_sources_err := make([]u32, count, allocator)
        defer delete(local_indices, allocator)
        defer delete(local_vertices, allocator)
        defer delete(local_sources, allocator)
        if index_err != nil || vertex_err != nil || local_sources_err != nil { return false }
        used: int
        for i in 0 ..< count {
            source: u32 = indices[part.index_offset + i]
            if remap[source] == max(u32) {
                v: rmesh.Vertex = vertices[source]
                local_vertices[used] = {position = v.position, normal = v.normal, uv = v.uv, color = {255, 255, 255, 255}}
                local_sources[used] = source
                remap[source] = u32(used)
                used += 1
            }
            local_indices[i] = remap[source]
        }
        for i in 0 ..< count { remap[indices[part.index_offset + i]] = max(u32) }

        // the layer culls back faces: a part is wound the way its vertex normals point (most of its triangles decide), so a mesh with the other winding is not seen from inside
        agree: int
        for t := 0; t + 2 < count; t += 3 {
            a, b, c: k2.R3d_Vertex = local_vertices[local_indices[t]], local_vertices[local_indices[t + 1]], local_vertices[local_indices[t + 2]]
            e1, e2: [3]f32 = b.position - a.position, c.position - a.position
            face: [3]f32 = {e1.y * e2.z - e1.z * e2.y, e1.z * e2.x - e1.x * e2.z, e1.x * e2.y - e1.y * e2.x}
            n: [3]f32 = a.normal + b.normal + c.normal
            agree += 1 if face.x * n.x + face.y * n.y + face.z * n.z >= 0 else -1
        }
        if agree < 0 {
            for t := 0; t + 2 < count; t += 3 { local_indices[t + 1], local_indices[t + 2] = local_indices[t + 2], local_indices[t + 1] }
        }

        texture: int = NO_TEXTURE
        alpha: f32 = clamp(part.color.a, 0, 1)
        tint: [4]f32 = {clamp(part.color.r, 0, 1), clamp(part.color.g, 0, 1), clamp(part.color.b, 0, 1), alpha}
        if image := part.image; image > 0 && image <= len(images) && model.textures[image - 1] != k2.TEXTURE_NONE {
            texture = image - 1
        } else if len(parts) > 0 {
            // the color the CPU renderer shows for a part without a texture (the linear factor as an sRGB color)
            tint = {srgb(part.color.r), srgb(part.color.g), srgb(part.color.b), alpha}
        } else {
            tint = {190.0 / 255, 198.0 / 255, 210.0 / 255, 1}
            alpha = 1
        }
        cutout: f32
        switch part.alpha_mode {
        case .Opaque:
        case .Mask: cutout = part.alpha_cutoff if part.alpha_cutoff > 0 else 0.5
        case .Blend:
        }
        normal_map: int = NO_TEXTURE
        if image := part.maps[.Normal]; image > 0 && image <= len(images) && model.textures[image - 1] != k2.TEXTURE_NONE { normal_map = image - 1 }
        emissive_map, occlusion_map, metal_map: int = NO_TEXTURE, NO_TEXTURE, NO_TEXTURE
        if image := part.maps[.Emissive]; image > 0 && image <= len(images) && model.textures[image - 1] != k2.TEXTURE_NONE { emissive_map = image - 1 }
        if image := part.maps[.Occlusion]; image > 0 && image <= len(images) && model.textures[image - 1] != k2.TEXTURE_NONE { occlusion_map = image - 1 }
        if image := part.maps[.MetallicRoughness]; image > 0 && image <= len(images) && model.textures[image - 1] != k2.TEXTURE_NONE { metal_map = image - 1 }
        nearest: bool
        for image in ([?]int{part.image, part.maps[.Normal], part.maps[.Emissive], part.maps[.Occlusion], part.maps[.MetallicRoughness]}) {
            if image > 0 && image <= len(images) && images[image - 1].filter == .Nearest { nearest = true }
        }
        step: int = BLEND_CHUNK_TRIANGLES * 3 if part.alpha_mode == .Blend else count
        piece_remap, piece_err := make([]u32, used, allocator)
        piece_vertices, piece_vertex_err := make([]k2.R3d_Vertex, min(step, count), allocator)
        piece_sources, piece_sources_err := make([]u32, min(step, count), allocator)
        defer delete(piece_remap, allocator)
        defer delete(piece_vertices, allocator)
        defer delete(piece_sources, allocator)
        if piece_err != nil || piece_vertex_err != nil || piece_sources_err != nil { return false }
        for start := 0; start < count; start += step {
            piece: []u32 = local_indices[start:min(start + step, count)]
            piece_indices, piece_index_err := make([]u32, len(piece), allocator)
            defer delete(piece_indices, allocator)
            if piece_index_err != nil { return false }
            for i in 0 ..< used { piece_remap[i] = max(u32) }
            piece_used: int
            low, high: [3]f32 = {max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}
            for index, i in piece {
                if piece_remap[index] == max(u32) {
                    piece_remap[index] = u32(piece_used)
                    piece_vertices[piece_used] = local_vertices[index]
                    piece_sources[piece_used] = local_sources[index]
                    piece_used += 1
                    position: [3]f32 = local_vertices[index].position
                    low = {min(low.x, position.x), min(low.y, position.y), min(low.z, position.z)}
                    high = {max(high.x, position.x), max(high.y, position.y), max(high.z, position.z)}
                }
                piece_indices[i] = piece_remap[index]
            }
            mesh, ok := k2.r3d_mesh_create(piece_vertices[:piece_used], piece_indices)
            if !ok { continue }
            back: k2.R3d_Mesh
            if part.alpha_mode == .Blend {
                back, ok = blendMirror(piece_vertices[:piece_used], piece_indices)
                if !ok { k2.r3d_mesh_destroy(mesh); continue }
            }
            sources, sources_err := slice.clone(piece_sources[:piece_used], allocator)
            if sources_err != nil { k2.r3d_mesh_destroy(mesh); if back != {} { k2.r3d_mesh_destroy(back) }; continue }
            model.chunks[made] = {sources = sources, mesh = mesh, back = back, tint = tint, texture = texture, normal_map = normal_map, normal_scale = part.normal_scale, cutout = cutout, blend = part.alpha_mode == .Blend, depth_first = part.depth_first, double_sided = true, nearest = nearest,
                emissive = {srgb(part.emissive[0]), srgb(part.emissive[1]), srgb(part.emissive[2])}, emissive_map = emissive_map, occlusion_map = occlusion_map, occlusion_strength = part.occlusion_strength if part.occlusion_strength > 0 else 1,
                metallic = part.metallic, roughness = part.roughness, metal_map = metal_map, center = (low + high) * 0.5}
            made += 1
        }
    }
    model.chunks = model.chunks[:made]
    return made > 0
}

// The back faces of a blended piece as a mesh of their own: the normals negated (`vertices` are changed) and each triangle wound the other way
// (`indices` are changed), so the layer's back face culling keeps exactly the faces it removes from the piece
@(private)
blendMirror :: proc(vertices: []k2.R3d_Vertex, indices: []u32) -> (k2.R3d_Mesh, bool) {
    for &v in vertices { v.normal = -v.normal }
    for t := 0; t + 2 < len(indices); t += 3 { indices[t + 1], indices[t + 2] = indices[t + 2], indices[t + 1] }
    return k2.r3d_mesh_create(vertices, indices)
}

@(private)
srgb :: proc(value: f32) -> f32 {
    return math.pow(clamp(value, 0, 1), 1.0 / 2.2)
}

// The image with all of its levels, so a far away surface is not noisy
@(private)
textureUpload :: proc(image: rtex.Texture) -> k2.Texture {
    levels: int = 1 if image.filter == .Nearest else min(1 + len(image.levels), k2.get_max_mip_levels(image.width, image.height))
    texture, ok := k2.create_texture(image.width, image.height, .RGBA_8_Norm, levels)
    if !ok { return k2.TEXTURE_NONE }
    k2.update_texture(texture, image.pixels, {0, 0, f32(image.width), f32(image.height)})
    for level, i in image.levels {
        if i + 1 >= levels { break }
        k2.update_texture(texture, level.pixels, {0, 0, f32(level.width), f32(level.height)}, mip_level = i + 1)
    }
    filter: k2.Texture_Filter = .Point if image.filter == .Nearest else .Linear
    k2.set_texture_sampler(texture, k2.Texture_Sampler{scale_down_filter = filter, scale_up_filter = filter, mip_filter = filter, wrap_x = .Repeat, wrap_y = .Repeat})
    return texture
}

// Moves the model to a new pose: `vertices` are the vertices of `ModelUpload` in the same order with new places and normals (an animated glTF
// model through `model_io.GltfPose`). Every chunk's mesh takes its vertices again (the fork's `r3d_mesh_update_vertices`, the copies in temporary
// memory); the bounds for the shadow map and the blend order follow. The winding chosen at the upload stays.
ModelPose :: proc(model: ^Model, vertices: []rmesh.Vertex) {
    if len(vertices) == 0 { return }
    model.pose_version += 1
    low, high: [3]f32 = {max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}
    for &chunk in model.chunks {
        posed: []k2.R3d_Vertex = make([]k2.R3d_Vertex, len(chunk.sources), context.temp_allocator)
        chunk_low, chunk_high: [3]f32 = {max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}
        for source, i in chunk.sources {
            assert(int(source) < len(vertices))
            v: rmesh.Vertex = vertices[source]
            posed[i] = {position = v.position, normal = v.normal, uv = v.uv, color = {255, 255, 255, 255}}
            chunk_low = {min(chunk_low.x, v.position.x), min(chunk_low.y, v.position.y), min(chunk_low.z, v.position.z)}
            chunk_high = {max(chunk_high.x, v.position.x), max(chunk_high.y, v.position.y), max(chunk_high.z, v.position.z)}
        }
        k2.r3d_mesh_update_vertices(chunk.mesh, 0, posed)
        if chunk.back != {} {
            for &v in posed { v.normal = -v.normal }
            k2.r3d_mesh_update_vertices(chunk.back, 0, posed)
        }
        chunk.center = (chunk_low + chunk_high) * 0.5
        low = {min(low.x, chunk_low.x), min(low.y, chunk_low.y), min(low.z, chunk_low.z)}
        high = {max(high.x, chunk_high.x), max(high.y, chunk_high.y), max(high.z, chunk_high.z)}
    }
    model.center = (low + high) * 0.5
    model.radius = 0
    for v in vertices {
        d: [3]f32 = v.position - model.center
        model.radius = max(model.radius, math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z))
    }
}

ModelUnload :: proc(model: ^Model) {
    for chunk in model.chunks {
        k2.r3d_mesh_destroy(chunk.mesh)
        if chunk.back != {} { k2.r3d_mesh_destroy(chunk.back) }
        delete(chunk.sources, model.allocator)
    }
    for texture in model.textures { if texture != k2.TEXTURE_NONE { k2.destroy_texture(texture) } }
    delete(model.chunks, model.allocator)
    delete(model.textures, model.allocator)
    model^ = {}
}

// Draws the model into the target that is current (the window, or a render texture) from the orbit camera, in the whole of it. The caller clears first.
// `material_maps` switches the emissive color and map, the occlusion map and the metal look; `shadows`: how the model casts on itself. `light_direction`: toward the
// light in world space, a sun that stays while the camera turns (zero: the light above the camera on the left, as the software renderer has it).
// `ambient_occlusion` (with `environment_pixels`): the sky light is darkened where the model hides it from itself, by the ground truth ambient occlusion
// of rendering/lighting (`AmbientOcclusion`, a depth prepass of the opaque and masked parts, `rlight.GtaoModelSettings` of the model's radius); its passes
// draw into targets of their own, so `target` names the render target the model is drawn into (nil: the window), which is set again after them.
ModelDraw :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, normal_maps: bool = true, material_maps: bool = true, shadows: rlight.ShadowQuality = .Off, light_direction: [3]f32 = {}, environment_pixels: [][4]f32 = nil, ambient_occlusion: bool = false, target: ^RenderTarget = nil) {
    basis: rcam.Basis = rcam.CameraBasis(camera)
    light: rcam.Vec3 = basis.forward * -1 + basis.up * 0.5 + basis.right * -0.35
    if light_direction != {} { light = light_direction }
    light = light / math.sqrt(light.x * light.x + light.y * light.y + light.z * light.z)
    view: k2.R3d_Camera = {
        position = basis.eye, target = camera.target, up = {0, 1, 0},
        fov_y_degrees = camera.fov * 180 / math.PI,
        near = camera.distance * 0.01, far = camera.distance * 100,
    }
    environment: k2.R3d_Environment = k2.r3d_environment_default()
    environment.sun_direction = light
    environment.sun_color = {1, 1, 1}
    environment.ambient_sky, environment.ambient_ground = {}, {}
    environment.fog_density = 0

    material: k2.R3d_Material = k2.r3d_material_default()
    material.ramp = renderer.ramp
    material.toon_ramp_mix = 1
    material.shade_floor = 0.22
    material.rim_color = {}
    material.outline_width = 0
    sky: bool = environment_pixels != nil && renderer.sky_shader != {}
    if sky {
        rlight.EnvironmentUpdate(&renderer.sky, environment_pixels, light, rlight.SKY_TURBIDITY)
        if renderer.sky_atlas == k2.TEXTURE_NONE {
            renderer.sky_atlas = k2.create_texture(rlight.ENVIRONMENT_WIDTH, rlight.ENVIRONMENT_HEIGHT, .RGBA_32_Float)
        }
        if renderer.sky_uploaded != renderer.sky.version {
            k2.update_texture(renderer.sky_atlas, slice.to_bytes(environment_pixels[:rlight.ENVIRONMENT_WIDTH * rlight.ENVIRONMENT_HEIGHT]), {0, 0, rlight.ENVIRONMENT_WIDTH, rlight.ENVIRONMENT_HEIGHT})
            renderer.sky_uploaded = renderer.sky.version
            renderer.sky_scale = rlight.EnvironmentAmbientScale(environment_pixels, 0.22)
        }
    }
    if shadows != .Off && model.radius > 0 {
        to_center: [3]f32 = model.center - basis.eye
        distance: f32 = math.sqrt(to_center.x * to_center.x + to_center.y * to_center.y + to_center.z * to_center.z) + model.radius * 1.05
        if shadows == .Cascaded {
            environment.shadow = {mode = .Cascaded, distance = distance, size = 4096, cascades = rlight.SHADOW_CASCADES_MAX, split_near = view.near, soft = true}
        } else {
            // Soft on a coarser map, as on raylib: a 7 texel kernel on 2048 texels around one model blurs under a pixel
            environment.shadow = {mode = .Simple, distance = distance, size = 1024 if shadows == .Soft else 0, soft = shadows == .Soft}
        }
        if k2.r3d_shadow_begin(view, environment) {
            for c in 0 ..< k2.r3d_shadow_cascades() {
                k2.r3d_shadow_cascade(c)
                // the layer leaves the blended materials out of the map itself
                for chunk in model.chunks {
                    chunkMaterial(&material, model, chunk, false, false)
                    k2.r3d_draw_one(chunk.mesh, material, 1)
                }
            }
            k2.r3d_shadow_end()
        }
    }
    occlusion: bool = sky && ambient_occlusion && drawOcclusion(renderer, model, camera, view, target)
    renderer.ao_drawn = occlusion
    k2.r3d_begin_scene(view, environment)
    order, order_err := make([]int, len(model.chunks), context.temp_allocator)
    if order_err != nil { return }
    opaque: int
    for chunk, i in model.chunks { if !chunk.blend { order[opaque] = i; opaque += 1 } }
    count: int = opaque
    for chunk, i in model.chunks { if chunk.blend { order[count] = i; count += 1 } }
    distance :: proc(model: Model, index: int, eye: [3]f32) -> f32 {
        d: [3]f32 = model.chunks[index].center - eye
        return d.x * d.x + d.y * d.y + d.z * d.z
    }
    for i in opaque + 1 ..< count {
        held: int = order[i]
        j: int = i
        for j > opaque && distance(model, order[j - 1], basis.eye) < distance(model, held, basis.eye) {
            order[j] = order[j - 1]
            j -= 1
        }
        order[j] = held
    }
    if sky {
        material.shader = renderer.sky_shader
        material.ramp = renderer.sky_atlas
        material.user[0].x = renderer.sky_scale
    }
    for index in order[:opaque] {
        chunkMaterial(&material, model, model.chunks[index], normal_maps, material_maps)
        material.user[0].y = 0
        material.user_texture = k2.TEXTURE_NONE
        if occlusion {
            material.user[0].y = 1
            material.user_texture = renderer.ao.result
        }
        k2.r3d_draw_one(model.chunks[index].mesh, material, 1)
    }
    // the blended pieces: all back faces far to near, then all front faces far to near; not in the prepass, so without the AO
    for front in ([2]bool{false, true}) {
        if front {
            // the depth first pieces: the nearest layer of all of them into the depth buffer (no colour), so their colour below passes the equal test once
            for index in order[opaque:count] {
                chunk: Chunk = model.chunks[index]
                if !chunk.depth_first { continue }
                chunkMaterial(&material, model, chunk, normal_maps, material_maps)
                material.user[0].y = 0
                material.user_texture = k2.TEXTURE_NONE
                material.blend, material.depth_only, material.double_sided = false, true, true
                k2.r3d_draw_one(chunk.mesh, material, 1)
            }
        }
        for index in order[opaque:count] {
            chunk: Chunk = model.chunks[index]
            chunkMaterial(&material, model, chunk, normal_maps, material_maps)
            material.user[0].y = 0
            material.user_texture = k2.TEXTURE_NONE
            material.double_sided = false
            if chunk.depth_first {
                // one surface: its colour in the front pass where the depth is equal (the layer's test passes equal)
                if !front { continue }
                material.double_sided = true
            }
            k2.r3d_draw_one(chunk.mesh if front else chunk.back, material, 1)
        }
    }
    k2.r3d_end_scene()
}

// The ambient occlusion of the model for the view: the linear depth of its opaque and masked parts into the prepass target (the size of `target`, else of
// the window), then the passes, and `target` set again; the visibility is `renderer.ao.result`. The passes and the prepass shader are made at the first
// call. False when they could not be made.
@(private)
drawOcclusion :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, view: k2.R3d_Camera, target: ^RenderTarget) -> bool {
    if renderer.ao_state == 0 {
        renderer.ao_state = -1
        ok: bool
        renderer.ao_depth, ok = k2.r3d_shader_create({glsl = DEPTH_GLSL, hlsl = DEPTH_HLSL})
        if !ok { renderer.ao_depth = {} }
        if ok && AoLoad(&renderer.ao) { renderer.ao_state = 1 }
    }
    if renderer.ao_state != 1 || model.radius <= 0 { return false }
    size: [2]int = target.size if target != nil else {k2.get_screen_width(), k2.get_screen_height()}
    if !AoFit(&renderer.ao, size.x, size.y) { return false }
    settings: rlight.GtaoSettings = rlight.GtaoModelSettings(model.radius)
    settings.quality = renderer.ao_quality
    // Auto times the prepass and the passes at full resolution on a few draws, between two waits for the GPU
    time_it: bool = rlight.GtaoResolve(&renderer.ao_auto, renderer.ao_resolution, &settings, size.x, size.y)
    start: time.Tick
    if time_it {
        time_it = GpuWait(&renderer.ao_probe)
        start = time.tick_now()
    }
    AoDepthBegin(&renderer.ao)
    k2.r3d_begin_scene(view, k2.r3d_environment_default())
    material: k2.R3d_Material = k2.r3d_material_default()
    for chunk in model.chunks {
        if chunk.blend { continue }
        chunkMaterial(&material, model, chunk, false, false)
        material.shader = renderer.ao_depth
        material.unlit = true
        k2.r3d_draw_one(chunk.mesh, material, 1)
    }
    k2.r3d_end_scene()
    AoRun(&renderer.ao, settings, camera.fov * 180 / math.PI, view)
    if time_it && GpuWait(&renderer.ao_probe) {
        rlight.GtaoAutoAdd(&renderer.ao_auto, f32(time.duration_milliseconds(time.tick_since(start))))
    }
    if target != nil { k2.set_render_texture(target.texture) }
    return renderer.ao.result != {}
}

// The last `ModelDraw` darkened the sky light by the ambient occlusion, and whether it was made at half resolution (`renderer.ao_resolution` Half,
// or Auto that decided so)
ModelOcclusion :: proc(renderer: ^Renderer) -> (drawn: bool, half: bool) {
    return renderer.ao_drawn, renderer.ao_drawn && renderer.ao.result_half
}

// The material of a part: its color and texture, cutout or blend, and the maps that are switched on
@(private)
chunkMaterial :: proc(material: ^k2.R3d_Material, model: Model, chunk: Chunk, normal_maps, material_maps: bool) {
    material.tint = chunk.tint
    material.albedo = k2.TEXTURE_NONE if chunk.texture == NO_TEXTURE else model.textures[chunk.texture]
    material.cutout = chunk.cutout
    // an opaque part ignores the alpha of its factor, as the others do
    if chunk.cutout == 0 && !chunk.blend { material.tint.a = 1 }
    material.blend = chunk.blend
    material.double_sided = chunk.double_sided
    material.nearest = chunk.nearest
    material.normal_map = k2.TEXTURE_NONE
    if normal_maps && chunk.normal_map != NO_TEXTURE {
        material.normal_map = model.textures[chunk.normal_map]
        material.normal_scale = chunk.normal_scale
    }
    material.emissive, material.emissive_map, material.occlusion_map, material.metal, material.metal_map = {}, k2.TEXTURE_NONE, k2.TEXTURE_NONE, false, k2.TEXTURE_NONE
    if material_maps {
        material.emissive = chunk.emissive
        if chunk.emissive_map != NO_TEXTURE { material.emissive_map = model.textures[chunk.emissive_map] }
        if chunk.occlusion_map != NO_TEXTURE {
            material.occlusion_map = model.textures[chunk.occlusion_map]
            material.occlusion_strength = chunk.occlusion_strength
        }
        if chunk.metallic > 0 || chunk.metal_map != NO_TEXTURE {
            material.metal = true
            material.metallic, material.roughness = chunk.metallic, chunk.roughness
            if chunk.metal_map != NO_TEXTURE { material.metal_map = model.textures[chunk.metal_map] }
        }
    }
}

// Draws the model into a render texture of this size and copies it to `pixels` (RGBA 8 bits, top row first, width * height * 4) over `background`: a picture for the
// places that want pixels (a texture of the demo kit, a test).
ModelPixels :: proc(renderer: ^Renderer, model: Model, camera: rcam.Camera, width, height: int, background: [4]u8, pixels: []u8, normal_maps: bool = true, material_maps: bool = true, shadows: rlight.ShadowQuality = .Off, light_direction: [3]f32 = {}, environment_pixels: [][4]f32 = nil, ambient_occlusion: bool = false) {
    assert(len(pixels) >= width * height * 4)
    if !TargetFit(&renderer.target, width, height) { return }
    k2.set_render_texture(renderer.target.texture)
    k2.clear({background.r, background.g, background.b, background.a})
    ModelDraw(renderer, model, camera, normal_maps, material_maps, shadows, light_direction, environment_pixels, ambient_occlusion, &renderer.target)
    TargetRead(&renderer.target, pixels)
    k2.set_render_texture(nil)
}
