package box3d_karl2d

// The GPU scene of box3d_odin (scene_gpu.odin) drawn by the 3D layer of the Karl2D fork with its depth buffer and the official samples'
// shape shaders: a custom shader per kind (shaders/shapes_karl2d.glsl with shaders/shapes.glsl spliced in, shaders/shapes_karl2d.hlsl
// for D3D11), instances of six texels drawn with `r3d_draw_packed` (the layer cuts them into its own batches), the unit cube for cubes and
// impostor proxies, three corners for the triangles. Opaque first, then the transparent instances far to near, blended premultiplied
// (depth tested, not written), as the official renderer. Before them the shadow casters, into the layer's sun shadow (`r3d_shadow_begin`, a
// depth texture read with hardware compares; `B3_LAYER_CASTER` shaders): SIMPLE one map, CASCADED the four cascades of scene_shadow.odin
// (same splits and fit) in its quadrants, every opaque shape once per cascade.

import "core:slice"
import "core:strings"
import k2 "../../karl2d"
import b3o ".."
import rshaders "../../rendering/shaders"

@(private)
SHAPES_GLSL :: #load("shaders/shapes_karl2d.glsl", string)
@(private)
SHAPES_HLSL :: #load("shaders/shapes_karl2d.hlsl", string)
@(private)
MARKER :: "//B3_SHAPES"
@(private)
LIGHTING_MARKER :: "//R_LIGHTING"
@(private)
INSTANCE_TEXELS :: size_of(b3o.GpuInstance) / 16

@(private)
KIND_DEFINES := [b3o.GpuKind]string{.CUBE = "#define KIND_CUBE\n", .SPHERE = "#define KIND_SPHERE\n", .CAPSULE = "#define KIND_CAPSULE\n", .TRIANGLE = "#define KIND_TRIANGLE\n"}

Renderer :: struct {
    shaders:     [b3o.GpuKind]k2.R3d_Shader,
    sky:         k2.R3d_Shader,
    casters:     [b3o.GpuKind]k2.R3d_Shader,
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
    // rendering's shared lighting in HLSL, at its marker (the GLSL has it in front of GPU_SHAPES_GLSL)
    hlsl: string = SHAPES_HLSL
    hlsl_at: int = strings.index(hlsl, LIGHTING_MARKER)
    assert(hlsl_at >= 0)
    hlsl_body: string = strings.concatenate({hlsl[:hlsl_at], rshaders.LIGHTING_HLSL, hlsl[hlsl_at + len(LIGHTING_MARKER):]}, context.temp_allocator)
    shader :: proc(define, glsl_body, hlsl_body: string) -> (k2.R3d_Shader, bool) {
        return k2.r3d_shader_create({
            glsl = strings.concatenate({define, glsl_body}, context.temp_allocator),
            hlsl = strings.concatenate({define, hlsl_body}, context.temp_allocator),
            instance_texels = INSTANCE_TEXELS,
        })
    }
    for kind in b3o.GpuKind {
        ok: bool
        r.shaders[kind], ok = shader(KIND_DEFINES[kind], glsl_body, hlsl_body)
        if !ok { return false }
    }
    sky_ok: bool
    r.sky, sky_ok = shader("#define KIND_SKY\n", glsl_body, hlsl_body)
    if !sky_ok { return false }
    for kind in b3o.GpuKind {
        ok: bool
        r.casters[kind], ok = shader(strings.concatenate({"#define B3_LAYER_CASTER\n", KIND_DEFINES[kind]}, context.temp_allocator), glsl_body, hlsl_body)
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

// The casters into the layer's sun shadow, every opaque shape once per cascade (the layer gives each its quadrant's viewport), which
// `environment` then carries into the scene (false: the layer made no map, the shapes are lit everywhere)
@(private)
drawShadows :: proc(r: ^Renderer, camera: k2.R3d_Camera, environment: k2.R3d_Environment) -> bool {
    if !k2.r3d_shadow_begin(camera, environment) { return false }
    for c in 0 ..< k2.r3d_shadow_cascades() {
        k2.r3d_shadow_cascade(c)
        for kind in b3o.GpuKind {
            opaque, _ := b3o.GpuSceneInstances(kind)
            if len(opaque) == 0 { continue }
            material: k2.R3d_Material = k2.r3d_material_default()
            material.shader = r.casters[kind]
            material.unlit = true
            material.double_sided = true
            mesh: k2.R3d_Mesh = r.triangle if kind == .TRIANGLE else r.cube
            k2.r3d_draw_packed(mesh, material, raw_data(opaque), len(opaque), INSTANCE_TEXELS)
        }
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
    // the modes of scene_shadow.odin as the layer's sun shadow: the same distances, map sizes, splits (PSSM from SPLIT_NEAR) and texel snap
    switch b3o.gpu_shadow_mode {
    case .OFF:
    case .SIMPLE:
        environment.shadow = {mode = .Simple, distance = b3o.GPU_SHADOW_SIMPLE_FAR, size = b3o.GPU_SHADOW_SIMPLE_SIZE}
    case .CASCADED:
        environment.shadow = {
            mode = .Cascaded, distance = b3o.GPU_SHADOW_SPLIT_FAR, size = 2 * b3o.GPU_SHADOW_CASCADE_SIZE, cascades = b3o.GPU_SHADOW_CASCADES,
            split_near = b3o.GPU_SHADOW_SPLIT_NEAR, split_lambda = b3o.GPU_SHADOW_LAMBDA,
        }
    }
    k2.set_render_texture(r.target)
    // after the target is set: the layer fits the map to the aspect of the target
    if environment.shadow.mode != .Off && !drawShadows(r, camera, environment) { environment.shadow = {} }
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
