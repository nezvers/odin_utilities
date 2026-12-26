package box3d_karl2d

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by the 3D layer of the Karl2D fork with its depth buffer and the official samples'
// shape shaders: a custom shader per kind (shaders/shapes_karl2d.glsl with shaders/shapes.glsl spliced in, shaders/shapes_karl2d.hlsl
// for D3D11), instances of six texels drawn with `r3d_draw_packed` (the layer cuts them into its own batches), the unit cube for cubes and
// impostor proxies, three corners for the triangles. Opaque first, then the transparent instances far to near, blended premultiplied
// (depth tested, not written), as the official renderer. Before them the shadow casters: in SIMPLE mode through the layer's own sun shadow
// (`r3d_shadow_begin`: a depth texture read with one hardware compare, `B3_LAYER_CASTER` shaders), in CASCADED mode once per cascade into
// the shadow map of scene_shadow.odin (RGBA8, the light depth packed), which the shapes read as their emissive map.

import "core:slice"
import "core:strings"
import k2 "../../karl2d"
import b3o ".."

@(private)
SHAPES_GLSL :: #load("shaders/shapes_karl2d.glsl", string)
@(private)
SHAPES_HLSL :: #load("shaders/shapes_karl2d.hlsl", string)
@(private)
MARKER :: "//B3_SHAPES"
@(private)
INSTANCE_TEXELS :: size_of(b3o.GpuInstance) / 16

@(private)
KIND_DEFINES := [b3o.GpuKind]string{.CUBE = "#define KIND_CUBE\n", .SPHERE = "#define KIND_SPHERE\n", .CAPSULE = "#define KIND_CAPSULE\n", .TRIANGLE = "#define KIND_TRIANGLE\n"}

Renderer :: struct {
    shaders:     [b3o.GpuKind]k2.R3d_Shader,
    sky:         k2.R3d_Shader,
    casters:     [b3o.GpuKind]k2.R3d_Shader,
    layer_casters: [b3o.GpuKind]k2.R3d_Shader,
    shadow:      k2.Render_Texture,
    shadow_size: int,
    ibl:         k2.Texture,             // the atlas of scene_ibl.odin, RGBA32F, read with texel fetches as the albedo map
    ibl_version: int,
    cube:        k2.R3d_Mesh,
    triangle:    k2.R3d_Mesh,
    target:      k2.Render_Texture,
    target_size: [2]int,
}

// After the window opened and the layer started (`r3d_init`). False when a shader did not compile.
RendererInit :: proc(r: ^Renderer) -> bool {
    text: string = SHAPES_GLSL
    at: int = strings.index(text, MARKER)
    assert(at >= 0)
    glsl_body: string = strings.concatenate({text[:at], b3o.GPU_SHAPES_GLSL, text[at + len(MARKER):]}, context.temp_allocator)
    shader :: proc(define, glsl_body: string) -> (k2.R3d_Shader, bool) {
        return k2.r3d_shader_create({
            glsl = strings.concatenate({define, glsl_body}, context.temp_allocator),
            hlsl = strings.concatenate({define, SHAPES_HLSL}, context.temp_allocator),
            instance_texels = INSTANCE_TEXELS,
        })
    }
    for kind in b3o.GpuKind {
        ok: bool
        r.shaders[kind], ok = shader(KIND_DEFINES[kind], glsl_body)
        if !ok { return false }
    }
    sky_ok: bool
    r.sky, sky_ok = shader("#define KIND_SKY\n", glsl_body)
    if !sky_ok { return false }
    for kind in b3o.GpuKind {
        ok: bool
        r.casters[kind], ok = shader(strings.concatenate({"#define B3_CASTER\n", KIND_DEFINES[kind]}, context.temp_allocator), glsl_body)
        if !ok { return false }
        r.layer_casters[kind], ok = shader(strings.concatenate({"#define B3_LAYER_CASTER\n", KIND_DEFINES[kind]}, context.temp_allocator), glsl_body)
        if !ok { return false }
    }
    corners: [8][3]f32 = b3o.GPU_CUBE_CORNERS
    indices16: [36]u16 = b3o.GPU_CUBE_INDICES
    vertices: [8]k2.R3d_Vertex
    for c, i in corners {
        vertices[i] = {position = c, normal = c * 2, color = {255, 255, 255, 255}}
    }
    indices: [36]u32
    for index, i in indices16 { indices[i] = u32(index) }
    ok: bool
    r.cube, ok = k2.r3d_mesh_create(vertices[:], indices[:])
    if !ok { return false }
    weights: [3][3]f32 = b3o.GPU_TRIANGLE_CORNERS
    corner_vertices: [3]k2.R3d_Vertex
    for w, i in weights {
        corner_vertices[i] = {position = w, normal = {0, 1, 0}, color = {255, 255, 255, 255}}
    }
    r.triangle, ok = k2.r3d_mesh_create(corner_vertices[:], {0, 1, 2})
    return ok
}

RendererUnload :: proc(r: ^Renderer) {
    for shader in r.shaders {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    if r.sky != {} { k2.r3d_shader_destroy(r.sky) }
    for shader in r.casters {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    for shader in r.layer_casters {
        if shader != {} { k2.r3d_shader_destroy(shader) }
    }
    if r.shadow.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(r.shadow) }
    if r.ibl != {} { k2.destroy_texture(r.ibl) }
    if r.cube != {} { k2.r3d_mesh_destroy(r.cube) }
    if r.triangle != {} { k2.r3d_mesh_destroy(r.triangle) }
    if r.target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(r.target) }
    r^ = {}
}

@(private)
drawKind :: proc(r: ^Renderer, kind: b3o.GpuKind, instances: []b3o.GpuInstance, frame: b3o.GpuFrame, blend: bool) {
    if len(instances) == 0 { return }
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = r.shaders[kind]
    material.unlit = true
    // the atlas is read with texel fetches; a NEAREST sampler also keeps the float texture complete in WebGL without float filtering
    material.albedo = r.ibl
    material.nearest = true
    if r.shadow_size > 0 { material.emissive_map = r.shadow.texture }
    // impostor boxes from the inside too (the eye may sit in one), mesh triangles from both sides; the cubes too, so their winding does
    // not have to match the layer's front face
    material.double_sided = true
    material.blend = blend
    material.blend_mode = .Premultiplied
    material.user[0] = {frame.sun_dir.x, frame.sun_dir.y, frame.sun_dir.z, 0}
    material.user[1] = frame.sun
    material.user[2] = {frame.tone.x, frame.tone.y, 0, 0}
    material.user[3] = frame.grid_offset
    mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
    k2.r3d_draw_packed(mesh, material, raw_data(instances), len(instances), INSTANCE_TEXELS)
}

// The shadow map: every opaque shape once per cascade into its quadrant (both faces; the casters cut what reaches past their cascade)
@(private)
drawShadows :: proc(r: ^Renderer, s: b3o.GpuShadow, camera: k2.R3d_Camera) {
    if r.shadow_size != s.map_size {
        if r.shadow.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(r.shadow) }
        r.shadow = k2.create_render_texture(s.map_size, s.map_size, format = .RGBA_8_Norm)
        r.shadow_size = s.map_size
    }
    k2.set_render_texture(r.shadow)
    k2.clear(k2.WHITE)
    k2.r3d_begin_scene(camera, k2.r3d_environment_default())
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        if len(opaque) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.casters[kind]
        material.unlit = true
        material.double_sided = true
        mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
        for c in 0 ..< s.count {
            offset, scale := b3o.GpuShadowQuadrant(s, c)
            material.user[0] = s.rows[c][0]
            material.user[1] = s.rows[c][1]
            material.user[2] = s.rows[c][2]
            material.user[3] = {offset.x, offset.y, scale, 0}
            k2.r3d_draw_packed(mesh, material, raw_data(opaque), len(opaque), INSTANCE_TEXELS)
        }
    }
    k2.r3d_end_scene()
}

// The SIMPLE mode through the layer: every opaque shape once into the layer's sun shadow map, which `environment` then carries into the scene
// (false: the layer made no map, the shapes are lit everywhere)
@(private)
drawLayerShadows :: proc(r: ^Renderer, camera: k2.R3d_Camera, environment: k2.R3d_Environment) -> bool {
    if !k2.r3d_shadow_begin(camera, environment) { return false }
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        if len(opaque) == 0 { continue }
        material: k2.R3d_Material = k2.r3d_material_default()
        material.shader = r.layer_casters[kind]
        material.unlit = true
        material.double_sided = true
        mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
        k2.r3d_draw_packed(mesh, material, raw_data(opaque), len(opaque), INSTANCE_TEXELS)
    }
    k2.r3d_shadow_end()
    return true
}

// sky.glsl, after the opaque shapes and before the transparent ones: one dummy instance, the triangle's corners in the material
@(private)
drawSky :: proc(r: ^Renderer, frame: b3o.GpuFrame, aspect: f32) {
    material: k2.R3d_Material = k2.r3d_material_default()
    material.shader = r.sky
    material.unlit = true
    material.double_sided = true
    material.albedo = r.ibl
    material.nearest = true
    corners: [3]b3o.Vec3 = b3o.GpuSkyCorners(frame, aspect)
    material.user[0] = {corners[0].x, corners[0].y, corners[0].z, frame.sky.x}
    material.user[1] = {corners[1].x, corners[1].y, corners[1].z, frame.sky.y}
    material.user[2] = {corners[2].x, corners[2].y, corners[2].z, frame.tone.x}
    material.user[3] = {frame.sun_dir.x, frame.sun_dir.y, frame.sun_dir.z, frame.tone.y}
    dummy: b3o.GpuInstance
    k2.r3d_draw_packed(r.triangle, material, &dummy, 1, INSTANCE_TEXELS)
}

// Draws the recorded scene into the renderer's render texture of `width` x `height` (made again when the size changes) over `background`
// and answers its texture (row 0 on top).
RendererDraw :: proc(r: ^Renderer, frame: b3o.GpuFrame, width, height: int, background: k2.Color) -> ^k2.Texture {
    if r.target.render_target == k2.RENDER_TARGET_NONE || r.target_size != {width, height} {
        if r.target.render_target != k2.RENDER_TARGET_NONE { k2.destroy_render_texture(r.target) }
        r.target = k2.create_render_texture(width, height, format = .RGBA_8_Norm)
        r.target_size = {width, height}
    }
    if r.ibl == {} || r.ibl_version != frame.ibl_version {
        if r.ibl == {} { r.ibl = k2.create_texture(b3o.GPU_IBL_WIDTH, b3o.GPU_IBL_HEIGHT, .RGBA_32_Float) }
        k2.update_texture(r.ibl, slice.to_bytes(b3o.GpuIblPixels()), {0, 0, b3o.GPU_IBL_WIDTH, b3o.GPU_IBL_HEIGHT})
        r.ibl_version = frame.ibl_version
    }
    camera: k2.R3d_Camera = {position = frame.eye, target = frame.target, up = frame.up, fov_y_degrees = frame.fov_degrees, near = frame.near, far = frame.far}
    environment: k2.R3d_Environment = k2.r3d_environment_default()
    environment.sun_direction = frame.sun_dir
    // SIMPLE is the layer's own sun shadow; the map of scene_shadow.odin stays for CASCADED (the row then says no shadows to the shapes)
    layer_shadow: bool = b3o.gpu_shadow_mode == .SIMPLE
    if layer_shadow { environment.shadow = {mode = .Simple, distance = b3o.GPU_SHADOW_SIMPLE_FAR, size = b3o.GPU_SHADOW_SIMPLE_SIZE} }
    shadow: b3o.GpuShadow = b3o.GpuShadowFit(frame, f32(width) / f32(max(height, 1)), .OFF if layer_shadow else b3o.gpu_shadow_mode)
    texels: [b3o.GPU_SHADOW_TEXELS][4]f32 = b3o.GpuShadowTexels(shadow, frame)
    k2.update_texture(r.ibl, slice.to_bytes(texels[:]), {0, b3o.GPU_SHADOW_ROW, b3o.GPU_SHADOW_TEXELS, 1})
    if shadow.count > 0 {
        drawShadows(r, shadow, camera)
    } else if r.shadow_size > 0 {
        // a map that is no longer drawn must not stay bound with old depths (the shader reads none with shadows off; this frees it)
        k2.destroy_render_texture(r.shadow)
        r.shadow = {}
        r.shadow_size = 0
    }
    k2.set_render_texture(r.target)
    // after the target is set: the layer fits the map to the aspect of the target
    if layer_shadow && !drawLayerShadows(r, camera, environment) { environment.shadow = {} }
    k2.clear(background)
    k2.r3d_begin_scene(camera, environment)
    for kind in b3o.GpuKind {
        opaque, _ := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, opaque, frame, false)
    }
    drawSky(r, frame, f32(width) / f32(max(height, 1)))
    for kind in b3o.GpuKind {
        _, clear := b3o.GpuSceneInstances(kind)
        drawKind(r, kind, clear, frame, true)
    }
    k2.r3d_end_scene()
    k2.set_render_texture(nil)
    return &r.target.texture
}
